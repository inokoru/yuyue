import type { ModelInstance } from 'e2e';
import { anthropic } from '@ai-sdk/anthropic';
import { google } from '@ai-sdk/google';
import { openai } from '@ai-sdk/openai';
import { createOpenAICompatible } from '@ai-sdk/openai-compatible';
import { openrouter } from '@openrouter/ai-sdk-provider';
import { gateway } from 'ai';
import { chatgpt } from 'e2e/oauth/chatgpt';
import { copilot } from 'e2e/oauth/copilot';
import { opencodeConsole } from 'e2e/oauth/opencode-console';

export interface ResolvedModels {
  readonly model?: ModelInstance;
  readonly judge?: ModelInstance;
}

function buildModelFromEnv(
  env: Readonly<Record<string, string | undefined>>,
  modelOverride?: string,
): ModelInstance | undefined {
  const explicitModel = modelOverride?.trim() || env.E2E_MODEL?.trim();

  // 1. OpenAI-compatible endpoint (ModelScope, DashScope, BigModel, Ollama, vLLM, LM Studio)
  const compatBaseUrl = env.E2E_OPENAI_COMPATIBLE_BASE_URL?.trim();
  if (compatBaseUrl) {
    const modelId = explicitModel;
    if (!modelId) return undefined;
    const structured =
      (env.E2E_OPENAI_COMPATIBLE_STRUCTURED_OUTPUTS || 'true').trim().toLowerCase() !== 'false';
    const apiKey = env.E2E_OPENAI_COMPATIBLE_API_KEY?.trim();
    const provider = createOpenAICompatible({
      name: 'openai-compatible',
      baseURL: compatBaseUrl,
      supportsStructuredOutputs: structured,
      ...(apiKey ? { apiKey } : {}),
    });
    return provider.chatModel(modelId);
  }

  // 2. Subscription login via `e2e login`
  const sub = env.E2E_SUBSCRIPTION?.trim().toLowerCase();
  if (sub === 'chatgpt' || sub === 'openai') {
    return chatgpt(explicitModel || 'gpt-5.4');
  }
  if (sub === 'copilot' || sub === 'github-copilot') {
    return copilot(explicitModel || 'claude-sonnet-4.5');
  }
  if (sub === 'opencode-console' || sub === 'opencode') {
    return opencodeConsole(explicitModel || 'deepseek-v3.2');
  }

  // 3. Direct AI SDK providers / Gateways
  if (env.OPENROUTER_API_KEY?.trim()) {
    return openrouter(explicitModel || 'google/gemini-2.5-flash');
  }
  if (env.OPENAI_API_KEY?.trim()) {
    return openai(explicitModel || 'gpt-4.1-mini');
  }
  if (env.ANTHROPIC_API_KEY?.trim()) {
    return anthropic(explicitModel || 'claude-sonnet-4-5');
  }
  if (env.GOOGLE_GENERATIVE_AI_API_KEY?.trim()) {
    return google(explicitModel || 'gemini-2.5-flash');
  }
  if (env.AI_GATEWAY_API_KEY?.trim()) {
    return gateway(explicitModel || 'openai/gpt-4.1-mini');
  }

  return undefined;
}

/**
 * Resolves the configured agent model (and optional separate judge model) from env.
 * Returns `{}` when no model is configured so deterministic locator tests and
 * `--strict-cache` replay runs work with zero API keys.
 */
export function resolveModelsFromEnv(
  env: Readonly<Record<string, string | undefined>> = process.env,
): ResolvedModels {
  const model = buildModelFromEnv(env);
  if (!model) return {};
  const judgeId = env.E2E_JUDGE_MODEL?.trim();
  const judge = judgeId ? buildModelFromEnv(env, judgeId) : undefined;
  return {
    model,
    ...(judge ? { judge } : {}),
  };
}

export function hasConfiguredModel(
  env: Readonly<Record<string, string | undefined>> = process.env,
): boolean {
  return resolveModelsFromEnv(env).model !== undefined;
}
