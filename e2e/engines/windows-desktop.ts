/**
 * Native Windows desktop engine for e2e (`spiVersion: 1`, `platform: 'windows'`).
 *
 * Bridges Windows WinUI 3 (`Yuyue.exe`) via Windows UI Automation + Win32 SendInput +
 * window PNG capture until upstream `@e2e-dev/desktop` publishes its official
 * `@e2e-dev/desktop-win32-x64` native driver (currently reserved at 0.0.0).
 *
 * Features:
 * - Full `e2e/engine` contract: `observe`, `locate`, `perform`, `performAt`, `keyboard`,
 *   `artifacts.screenshot`, `session.restart`, `doctor`, and contributed `yuyueWin` fixture.
 * - Always isolates tests in a temporary `--library <dir>` (never touches the real user library).
 * - Supports pre-seeding `windows-prefs.json` (`theme`, `prefs`) for Release & Debug parity.
 * - Scans `yuyue.log` on close / teardown and fails immediately on fatal/unhandled crashes.
 */
import { type ChildProcess, spawn, spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import readline from 'node:readline';
import { fileURLToPath } from 'node:url';
import {
  ConfigurationError,
  defineEngine,
  EngineError,
  parseKey,
  readPngSize,
  resolveExpression,
  sleep,
  TestError,
  type EngineAttemptContext,
  type EngineCleanupContext,
  type EngineDisposeContext,
  type EngineDoctorCheck,
  type EngineFixtureContext,
  type EngineHandle,
  type EngineInitInfo,
  type EngineObserveOptions,
  type EngineSnapshot,
  type KeyModifier,
  type KeyName,
  type LocatorAction,
  type LocatorActionKind,
  type LocatorExpression,
  type NodeRef,
  type OperationContext,
  type PointerAction,
  type PointerActionKind,
  type SelectOption,
  type SemanticNode,
  type ViewportPoint,
} from 'e2e/engine';
import { resolveBookFixture, resolveWindowsExePath } from '../helpers/app-paths.ts';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const HELPER_SCRIPT = path.join(HERE, 'windows-uia-helper.ps1');

const ACTIONS: readonly LocatorActionKind[] = [
  'tap',
  'doubleTap',
  'secondaryTap',
  'hover',
  'fill',
  'clear',
  'check',
  'uncheck',
  'focus',
  'scrollIntoView',
  'selectOption',
  'swipe',
  'press',
];

const POINTER_ACTIONS: readonly PointerActionKind[] = [
  'tap',
  'doubleTap',
  'secondaryTap',
  'hover',
  'dragTo',
  'swipe',
  'swipeTo',
];

const VK_MAP: Readonly<Record<KeyName, number>> = {
  Enter: 0x0d,
  Escape: 0x1b,
  Tab: 0x09,
  Backspace: 0x08,
  Delete: 0x2e,
  Insert: 0x2d,
  Space: 0x20,
  ArrowUp: 0x26,
  ArrowDown: 0x28,
  ArrowLeft: 0x25,
  ArrowRight: 0x27,
  Home: 0x24,
  End: 0x23,
  PageUp: 0x21,
  PageDown: 0x22,
  F1: 0x70,
  F2: 0x71,
  F3: 0x72,
  F4: 0x73,
  F5: 0x74,
  F6: 0x75,
  F7: 0x76,
  F8: 0x77,
  F9: 0x78,
  F10: 0x79,
  F11: 0x7a,
  F12: 0x7b,
};

const MODIFIER_VK: Readonly<Record<KeyModifier, number>> = {
  Shift: 0x10,
  Control: 0x11,
  Alt: 0x12,
  Meta: 0x5b,
  ControlOrMeta: 0x11, // Control on Windows
};

export interface WindowsDesktopOptions {
  readonly maxDepth?: number;
  readonly maxNodes?: number;
  readonly settle?: number | false;
}

export interface YuyueWindowsLaunchOptions {
  readonly exePath?: string;
  readonly libraryDir?: string;
  readonly reuseLibrary?: boolean;
  readonly seedDemo?: boolean;
  readonly fixtures?: readonly string[];
  readonly open?: string;
  readonly theme?: 'light' | 'dark';
  readonly tab?: string;
  readonly view?: 'grid' | 'list';
  readonly settings?: boolean | string;
  readonly settingsDialog?: 'companion-catalog' | 'voice-catalog' | 'voice-picker';
  readonly panel?: string;
  readonly leftPanel?: string;
  readonly listenBar?: boolean;
  readonly prefs?: Readonly<Record<string, unknown>>;
  readonly extraArgs?: readonly string[];
  readonly waitMs?: number;
}

export interface YuyueWindowsCloseOptions {
  readonly keepLibrary?: boolean;
  readonly ignoreCrashLog?: boolean;
}

export interface YuyueWindowsLaunchResult {
  readonly pid: number;
  readonly exePath: string;
  readonly libraryDir: string;
  readonly args: readonly string[];
}

export interface YuyueWindowsFixture {
  launch(options?: YuyueWindowsLaunchOptions): Promise<YuyueWindowsLaunchResult>;
  close(options?: YuyueWindowsCloseOptions): Promise<void>;
  checkLog(): Promise<void>;
  pressKey(key: string): Promise<void>;
  typeText(text: string, options?: { readonly replace?: boolean }): Promise<void>;
  readonly libraryDir: string | null;
}

export interface WindowsDesktopFixtures {
  readonly yuyueWin: YuyueWindowsFixture;
}

export interface WindowsDesktopEngine
  extends EngineHandle<WindowsDesktopFixtures, 'windows', 'attempt'> {}

interface HelperRawNode {
  id: string;
  role?: string;
  name?: string;
  text?: string;
  value?: string;
  testId?: string;
  states?: Record<string, boolean>;
  rect?: { x: number; y: number; width: number; height: number };
  children?: HelperRawNode[];
}

interface HelperResponse {
  ok?: boolean;
  ready?: boolean;
  error?: string;
  message?: string;
  title?: string;
  viewport?: { width: number; height: number };
  truncated?: boolean;
  root?: HelperRawNode;
  pixels?: { width: number; height: number; masked: number };
}

class UiaHelperClient {
  private proc: ChildProcess | null = null;
  private rl: readline.Interface | null = null;
  private queue: Promise<unknown> = Promise.resolve();
  private pendingResolve: ((line: string) => void) | null = null;
  private pendingReject: ((err: Error) => void) | null = null;
  private lineBuffer: string[] = [];

  async ensureStarted(signal?: AbortSignal): Promise<void> {
    if (this.proc && this.proc.exitCode === null) return;
    if (process.platform !== 'win32') {
      throw new ConfigurationError(
        'UNSUPPORTED_CAPABILITY',
        'target "windows" can only run on Windows (current OS: ' + process.platform + ')',
      );
    }

    const proc = spawn(
      'powershell.exe',
      ['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', HELPER_SCRIPT],
      { stdio: ['pipe', 'pipe', 'pipe'], windowsHide: true },
    );
    this.proc = proc;
    this.lineBuffer = [];

    let stderrTail = '';
    proc.stderr?.on('data', (chunk: Buffer) => {
      stderrTail = (stderrTail + chunk.toString('utf8')).slice(-2000);
    });
    proc.on('exit', (code) => {
      if (this.pendingReject) {
        const rej = this.pendingReject;
        this.pendingReject = null;
        this.pendingResolve = null;
        rej(new EngineError('ENGINE_FAILURE', `Windows UIA helper exited (code ${code}): ${stderrTail}`, { retryable: false }));
      }
      this.proc = null;
      this.rl?.close();
      this.rl = null;
    });

    const rl = readline.createInterface({ input: proc.stdout! });
    this.rl = rl;
    rl.on('line', (line) => {
      if (this.pendingResolve) {
        const res = this.pendingResolve;
        this.pendingResolve = null;
        this.pendingReject = null;
        res(line);
      } else {
        this.lineBuffer.push(line);
      }
    });

    const readyLine = await this.readLine(20_000, signal);
    const parsed = JSON.parse(readyLine) as HelperResponse;
    if (!parsed.ready) {
      throw new EngineError('ENGINE_FAILURE', `Windows UIA helper failed to initialize: ${readyLine}`, {
        retryable: false,
      });
    }
  }

  private readLine(timeoutMs: number, signal?: AbortSignal): Promise<string> {
    if (this.lineBuffer.length > 0) {
      return Promise.resolve(this.lineBuffer.shift()!);
    }
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        this.pendingResolve = null;
        this.pendingReject = null;
        reject(new EngineError('OPERATION_TIMEOUT', `Windows UIA helper timed out after ${timeoutMs}ms`, { retryable: false }));
      }, timeoutMs);

      const onAbort = () => {
        clearTimeout(timer);
        this.pendingResolve = null;
        this.pendingReject = null;
        reject(new EngineError('CANCELLED', 'Windows UIA helper operation cancelled', { retryable: false }));
      };
      signal?.addEventListener('abort', onAbort, { once: true });

      this.pendingResolve = (line) => {
        clearTimeout(timer);
        signal?.removeEventListener('abort', onAbort);
        resolve(line);
      };
      this.pendingReject = (err) => {
        clearTimeout(timer);
        signal?.removeEventListener('abort', onAbort);
        reject(err);
      };
    });
  }

  request(payload: Record<string, unknown>, timeoutMs = 15_000, signal?: AbortSignal): Promise<HelperResponse> {
    const run = async (): Promise<HelperResponse> => {
      await this.ensureStarted(signal);
      if (!this.proc?.stdin || this.proc.exitCode !== null) {
        throw new EngineError('ENGINE_FAILURE', 'Windows UIA helper is not running', { retryable: false });
      }
      this.proc.stdin.write(JSON.stringify(payload) + '\n', 'utf8');
      const raw = await this.readLine(timeoutMs, signal);
      return JSON.parse(raw) as HelperResponse;
    };
    const next = this.queue.then(run, run);
    this.queue = next.catch(() => {});
    return next;
  }

  async dispose(): Promise<void> {
    const proc = this.proc;
    this.proc = null;
    if (!proc || proc.exitCode !== null) return;
    try {
      proc.stdin?.write('{"cmd":"quit"}\n', 'utf8');
      proc.stdin?.end();
    } catch {
      // ignore
    }
    await sleep(150).catch(() => {});
    if (proc.exitCode === null) {
      try {
        proc.kill('SIGTERM');
      } catch {
        // ignore
      }
    }
    this.rl?.close();
    this.rl = null;
  }
}

function toSemanticNode(raw: HelperRawNode): SemanticNode {
  return {
    ref: { id: raw.id, revision: '' },
    ...(raw.role !== undefined ? { role: raw.role } : {}),
    ...(raw.name !== undefined ? { name: raw.name } : {}),
    ...(raw.text !== undefined ? { text: raw.text } : {}),
    ...(raw.value !== undefined ? { value: raw.value } : {}),
    ...(raw.testId !== undefined ? { testId: raw.testId } : {}),
    ...(raw.states !== undefined ? { states: raw.states } : {}),
    ...(raw.rect !== undefined ? { rect: raw.rect } : {}),
    ...(raw.children !== undefined && raw.children.length > 0
      ? { children: raw.children.map(toSemanticNode) }
      : {}),
  };
}

function optionLabel(option: SelectOption): string {
  if (typeof option === 'string') return option;
  if ('label' in option && option.label !== undefined) return option.label;
  if ('value' in option && option.value !== undefined) return option.value;
  throw new EngineError('UNSUPPORTED_CAPABILITY', 'Windows desktop selectOption supports label/value only (not index)', {
    retryable: false,
  });
}

function encodeKeyPayload(key: string): { vk: number; char: string; modifiers: number[] } {
  const parsed = parseKey(key);
  if (!parsed) {
    throw new EngineError('UNSUPPORTED_CAPABILITY', `Invalid key expression: "${key}"`, { retryable: false });
  }
  const modifiers = parsed.modifiers.map((m) => MODIFIER_VK[m]);
  // Block Alt+F4 so tests end the app via yuyueWin.close() / teardown cleanly
  if (
    parsed.key.kind === 'named' &&
    parsed.key.name === 'F4' &&
    parsed.modifiers.includes('Alt')
  ) {
    throw new EngineError('UNSUPPORTED_CAPABILITY', 'Alt+F4 is blocked; use yuyueWin.close() to exit the app', {
      retryable: false,
    });
  }
  if (parsed.key.kind === 'named') {
    const vk = VK_MAP[parsed.key.name];
    if (!vk) {
      throw new EngineError('UNSUPPORTED_CAPABILITY', `Unsupported named key on Windows: "${parsed.key.name}"`, {
        retryable: false,
      });
    }
    return { vk, char: '', modifiers };
  }
  return { vk: 0, char: parsed.key.char, modifiers };
}

function seedWindowsPrefs(
  libraryDir: string,
  theme?: 'light' | 'dark',
  prefsOverride?: Readonly<Record<string, unknown>>,
): void {
  if (!theme && !prefsOverride) return;
  const prefsPath = path.join(libraryDir, 'windows-prefs.json');
  let current: Record<string, unknown> = {};
  if (fs.existsSync(prefsPath)) {
    try {
      const parsed = JSON.parse(fs.readFileSync(prefsPath, 'utf8'));
      if (parsed && typeof parsed === 'object' && !Array.isArray(parsed)) {
        current = parsed as Record<string, unknown>;
      }
    } catch {
      current = {};
    }
  }
  if (theme) current.ThemeMode = theme;
  if (prefsOverride) Object.assign(current, prefsOverride);
  fs.writeFileSync(prefsPath, JSON.stringify(current, null, 2), 'utf8');
}

const FATAL_LOG_RE =
  /\[(STARTUP_FATAL|APPDOMAIN|TASK|FATAL|READER_INIT|MIGRATION_ERROR)\]|Unhandled/i;

function readCrashLogSnippet(libraryDir: string): string {
  const logPath = path.join(libraryDir, 'yuyue.log');
  if (!fs.existsSync(logPath)) return '';
  try {
    const content = fs.readFileSync(logPath, 'utf8').trim();
    return content.length > 2000 ? content.slice(-2000) : content;
  } catch {
    return '';
  }
}

function findFatalCrashEntries(libraryDir: string): string | null {
  const logPath = path.join(libraryDir, 'yuyue.log');
  if (!fs.existsSync(logPath)) return null;
  try {
    const content = fs.readFileSync(logPath, 'utf8');
    if (!FATAL_LOG_RE.test(content)) return null;
    const matchedLines = content
      .split(/\r?\n/)
      .filter((line) => FATAL_LOG_RE.test(line))
      .slice(-20);
    const tail = content.trim().slice(-1200);
    return [...matchedLines, '--- log tail ---', tail].join('\n');
  } catch {
    return null;
  }
}

class WindowsDesktopSurface {
  private readonly maxDepth: number;
  private readonly maxNodes: number;
  private readonly settleMs: number;
  private readonly helper = new UiaHelperClient();

  private projectRoot = '';
  private configuredAppPath = '';
  private configuredLaunchArgs: readonly string[] = [];
  private env: Readonly<Record<string, string | undefined>> = {};

  private artifactsDir = '';
  private appLogFn: EngineAttemptContext['appLog'] | null = null;
  private screenshotSeq = 0;

  private appProcess: ChildProcess | null = null;
  private _libraryDir: string | null = null;
  private ownsLibraryDir = false;

  constructor(options: WindowsDesktopOptions) {
    this.maxDepth = options.maxDepth ?? 28;
    this.maxNodes = options.maxNodes ?? 4000;
    this.settleMs = options.settle === false ? 0 : (options.settle ?? 150);
  }

  get libraryDir(): string | null {
    return this._libraryDir;
  }

  async init(info: EngineInitInfo): Promise<void> {
    if (process.platform !== 'win32') {
      throw new ConfigurationError(
        'UNSUPPORTED_CAPABILITY',
        `target "${info.targetName}" runs native Windows apps and requires Windows (current OS: ${process.platform})`,
      );
    }
    this.projectRoot = info.projectRoot;
    this.env = info.env;
    this.configuredAppPath = info.app.appPath
      ? path.resolve(info.projectRoot, info.app.appPath)
      : resolveWindowsExePath(info.env);
    this.configuredLaunchArgs = info.app.launchArguments ?? [];
    await this.helper.ensureStarted(info.signal);
  }

  async startAttempt(context: EngineAttemptContext): Promise<void> {
    this.artifactsDir = context.artifactsDir;
    this.appLogFn = context.appLog;
    this.screenshotSeq = 0;
    context.environment({
      os: `Windows (${os.release()})`,
      driver: 'windows-uia-engine',
      exe: path.basename(this.configuredAppPath || 'Yuyue.exe'),
    });
  }

  async endAttempt(_context: EngineCleanupContext): Promise<void> {
    const crash = await this.stopProcess(true, true);
    if (crash && this.appLogFn) {
      this.appLogFn({ source: 'error', level: 'error', text: `yuyue.log fatal:\n${crash}` });
    }
    this.appLogFn = null;
  }

  async dispose(_context: EngineDisposeContext): Promise<void> {
    await this.stopProcess(true, false);
    await this.helper.dispose();
  }

  private requirePid(): number {
    if (!this.appProcess?.pid || this.appProcess.exitCode !== null) {
      throw new EngineError('INVALID_STATE', 'Yuyue.exe is not running; call app.open() or yuyueWin.launch() first', {
        retryable: false,
      });
    }
    return this.appProcess.pid;
  }

  private resolveExe(explicitPath?: string): string {
    if (explicitPath) {
      const resolved = path.isAbsolute(explicitPath)
        ? explicitPath
        : path.resolve(this.projectRoot, explicitPath);
      if (fs.existsSync(resolved)) return resolved;
      throw new EngineError('ENGINE_FAILURE', `Specified Yuyue.exe does not exist: ${resolved}`, { retryable: false });
    }
    if (this.configuredAppPath && fs.existsSync(this.configuredAppPath)) {
      return this.configuredAppPath;
    }
    const fallback = resolveWindowsExePath(this.env);
    if (fs.existsSync(fallback)) return fallback;
    throw new EngineError(
      'ENGINE_FAILURE',
      '未找到 Yuyue.exe。请先构建 Windows 端（dotnet build windows/Yuyue/Yuyue.csproj -c Release -p:Platform=x64 -p:RuntimeIdentifier=win-x64），或在 e2e/.env 中设置 YUYUE_WIN_EXE。',
      { retryable: false },
    );
  }

  async launchApp(
    options: YuyueWindowsLaunchOptions = {},
    signal?: AbortSignal,
  ): Promise<YuyueWindowsLaunchResult> {
    const shouldReuse = Boolean(options.reuseLibrary && this._libraryDir);
    await this.stopProcess(!shouldReuse, false);

    const exePath = this.resolveExe(options.exePath);

    let libraryDir: string;
    if (options.libraryDir) {
      libraryDir = path.isAbsolute(options.libraryDir)
        ? options.libraryDir
        : path.resolve(this.projectRoot, options.libraryDir);
      fs.mkdirSync(libraryDir, { recursive: true });
      this.ownsLibraryDir = false;
    } else if (shouldReuse && this._libraryDir) {
      libraryDir = this._libraryDir;
    } else {
      libraryDir = fs.mkdtempSync(path.join(os.tmpdir(), 'yuyue-e2e-win-'));
      this.ownsLibraryDir = true;
    }
    this._libraryDir = libraryDir;

    seedWindowsPrefs(libraryDir, options.theme, options.prefs);

    const args: string[] = ['--library', libraryDir, ...this.configuredLaunchArgs];
    if (options.seedDemo) args.push('--seed-demo');
    if (options.theme === 'dark') args.push('--dark');
    if (options.theme === 'light') args.push('--light');
    if (options.tab) args.push('--tab', options.tab);
    if (options.view) args.push('--view', options.view);
    if (options.open) args.push('--open', options.open);
    if (options.panel) args.push('--panel', options.panel);
    if (options.leftPanel) args.push('--left-panel', options.leftPanel);
    if (options.listenBar) args.push('--listen-bar');
    if (options.settings === true) {
      args.push('--settings');
    } else if (typeof options.settings === 'string' && options.settings.trim()) {
      args.push('--settings', options.settings.trim());
    }
    if (options.settingsDialog) {
      args.push('--settings-dialog', options.settingsDialog);
    }
    if (options.extraArgs?.length) {
      args.push(...options.extraArgs);
    }
    if (options.fixtures?.length) {
      for (const item of options.fixtures) {
        args.push(resolveBookFixture(item));
      }
    }

    const child = spawn(exePath, args, {
      cwd: path.dirname(exePath),
      stdio: 'ignore',
      windowsHide: false,
    });
    if (!child.pid) {
      throw new EngineError('ENGINE_FAILURE', `启动 Yuyue.exe 失败: ${exePath}`, { retryable: false });
    }
    this.appProcess = child;

    const focusRes = await this.helper.request(
      { cmd: 'focus', pid: child.pid, timeoutMs: 15_000 },
      20_000,
      signal,
    );
    await sleep(options.waitMs ?? 1800, signal);

    if (child.exitCode !== null) {
      const logTail = readCrashLogSnippet(libraryDir);
      throw new EngineError(
        'ENGINE_FAILURE',
        `Yuyue.exe 启动后提前退出 (exitCode=${child.exitCode})${logTail ? `\nyuyue.log:\n${logTail}` : ''}`,
        { retryable: false },
      );
    }

    if (!focusRes.ok) {
      const logTail = readCrashLogSnippet(libraryDir);
      throw new EngineError(
        'ENGINE_FAILURE',
        `Yuyue.exe (PID ${child.pid}) 未在 15s 内创建主窗口 (${focusRes.error || 'unknown'})${logTail ? `\nyuyue.log:\n${logTail}` : ''}`,
        { retryable: false },
      );
    }

    return { pid: child.pid, exePath, libraryDir, args };
  }

  async stopProcess(cleanupLibrary: boolean, checkCrashLog: boolean): Promise<string | null> {
    const proc = this.appProcess;
    this.appProcess = null;

    if (proc?.pid && proc.exitCode === null) {
      // Send WM_CLOSE first so MainWindow OnClosing persists LastOpenTabs and SQLite flushes cleanly.
      try {
        await this.helper.request({ cmd: 'close', pid: proc.pid, timeoutMs: 4000 }, 5000);
      } catch {
        // fall through to taskkill below
      }
      if (proc.exitCode === null) {
        spawnSync('taskkill', ['/PID', String(proc.pid), '/T', '/F'], {
          stdio: 'ignore',
          windowsHide: true,
        });
        await sleep(450).catch(() => {});
      }
    }

    const crashReport =
      checkCrashLog && this._libraryDir ? findFatalCrashEntries(this._libraryDir) : null;

    if (cleanupLibrary && this.ownsLibraryDir && this._libraryDir) {
      const dirToDelete = this._libraryDir;
      this._libraryDir = null;
      this.ownsLibraryDir = false;
      for (let attempt = 0; attempt < 5; attempt++) {
        try {
          fs.rmSync(dirToDelete, { recursive: true, force: true });
          break;
        } catch {
          await sleep(300).catch(() => {});
        }
      }
    }

    return crashReport;
  }

  async closeApp(options: YuyueWindowsCloseOptions = {}): Promise<void> {
    const crash = await this.stopProcess(!options.keepLibrary, !options.ignoreCrashLog);
    if (crash) {
      throw new TestError('ASSERTION_FAILED', `运行期间在 yuyue.log 检测到未捕获异常或致命错误:\n${crash}`);
    }
  }

  async checkLog(): Promise<void> {
    if (!this._libraryDir) return;
    const crash = findFatalCrashEntries(this._libraryDir);
    if (crash) {
      throw new TestError('ASSERTION_FAILED', `yuyue.log 检测到致命异常:\n${crash}`);
    }
  }

  async restart(context: OperationContext): Promise<void> {
    // On first app.open() in an attempt `_libraryDir` is null -> creates a fresh temp library.
    // On subsequent app.restart() calls in the same attempt -> preserves persisted library state.
    await this.launchApp({ reuseLibrary: Boolean(this._libraryDir) }, context.signal);
  }

  async observe(context: OperationContext, options?: EngineObserveOptions): Promise<EngineSnapshot> {
    const pid = this.requirePid();
    let tempPng: string | null = null;
    try {
      if (options?.pixels) {
        tempPng = path.join(os.tmpdir(), `yuyue-e2e-obs-${pid}-${Date.now()}-${Math.random().toString(36).slice(2)}.png`);
      }
      const res = await this.helper.request(
        {
          cmd: 'snapshot',
          pid,
          maxDepth: this.maxDepth,
          maxNodes: this.maxNodes,
          pixelsPath: tempPng,
        },
        Math.max(5_000, context.timeoutMs),
        context.signal,
      );
      if (!res.ok || !res.root || !res.viewport) {
        if (res.error === 'APP_NOT_OPEN') {
          throw new EngineError('INVALID_STATE', 'Yuyue.exe window is not available', { retryable: false });
        }
        throw new EngineError('ENGINE_FAILURE', res.message || `Windows snapshot failed (${res.error})`, {
          retryable: false,
        });
      }

      const root = toSemanticNode(res.root);
      let pixels: EngineSnapshot['pixels'];
      let maskedRegionCount: number | undefined;
      if (tempPng && fs.existsSync(tempPng)) {
        const bytes = new Uint8Array(fs.readFileSync(tempPng));
        const size = readPngSize(bytes) ?? {
          width: res.pixels?.width ?? res.viewport.width,
          height: res.pixels?.height ?? res.viewport.height,
        };
        pixels = {
          data: bytes,
          mediaType: 'image/png',
          width: size.width,
          height: size.height,
          scale: 1,
        };
        maskedRegionCount = res.pixels?.masked ?? 0;
      }

      return {
        location: res.title ? `Yuyue › ${res.title}` : 'Yuyue',
        root,
        viewport: res.viewport,
        ...(res.truncated ? { truncated: true } : {}),
        ...(pixels !== undefined ? { pixels, maskedRegionCount } : {}),
      };
    } finally {
      if (tempPng) {
        try {
          fs.rmSync(tempPng, { force: true });
        } catch {
          // ignore
        }
      }
    }
  }

  async locate(expression: LocatorExpression, context: OperationContext): Promise<readonly SemanticNode[]> {
    const snap = await this.observe(context);
    return resolveExpression(expression, [snap.root]);
  }

  private async maybeSettle(context: OperationContext): Promise<void> {
    if (context.origin === 'agent' && this.settleMs > 0) {
      await sleep(this.settleMs, context.signal);
    }
  }

  private handleActionError(res: HelperResponse, kind: string): never {
    if (res.error === 'NODE_STALE') {
      throw new EngineError('NODE_STALE', `Element is no longer available for ${kind}`, { retryable: true });
    }
    if (res.error === 'APP_NOT_OPEN') {
      throw new EngineError('INVALID_STATE', 'Yuyue.exe window is not open', { retryable: false });
    }
    if (res.error === 'UNSUPPORTED_CAPABILITY') {
      throw new EngineError('UNSUPPORTED_CAPABILITY', res.message || `Windows desktop engine cannot perform ${kind}`, {
        retryable: false,
      });
    }
    throw new EngineError('NOT_ACTIONABLE', res.message || `Windows action "${kind}" failed (${res.error})`, {
      retryable: false,
    });
  }

  async perform(ref: NodeRef, action: LocatorAction, context: OperationContext): Promise<void> {
    const pid = this.requirePid();
    const payload: Record<string, unknown> = {
      cmd: 'perform',
      pid,
      nodeId: ref.id,
      kind: action.kind,
      value: '',
      direction: 'down',
      vk: 0,
      char: '',
      modifiers: [],
    };

    switch (action.kind) {
      case 'fill':
        payload.value = action.value;
        break;
      case 'selectOption':
        payload.value = optionLabel(action.value);
        break;
      case 'swipe':
        payload.direction = action.direction;
        break;
      case 'press': {
        const keyInfo = encodeKeyPayload(action.key);
        payload.vk = keyInfo.vk;
        payload.char = keyInfo.char;
        payload.modifiers = keyInfo.modifiers;
        break;
      }
      case 'tap':
      case 'doubleTap':
      case 'secondaryTap':
      case 'hover':
      case 'clear':
      case 'focus':
      case 'check':
      case 'uncheck':
      case 'scrollIntoView':
        break;
      default:
        throw new EngineError('UNSUPPORTED_CAPABILITY', `Windows desktop engine cannot perform ${action.kind}`, {
          retryable: false,
        });
    }

    const res = await this.helper.request(payload, Math.max(5_000, context.timeoutMs), context.signal);
    if (!res.ok) this.handleActionError(res, action.kind);
    await this.maybeSettle(context);
  }

  async performAt(point: ViewportPoint, action: PointerAction, context: OperationContext): Promise<void> {
    const pid = this.requirePid();
    const payload: Record<string, unknown> = {
      cmd: 'performAt',
      pid,
      x: Math.round(point.x),
      y: Math.round(point.y),
      kind: action.kind,
      toX: 0,
      toY: 0,
      direction: 'down',
    };

    if (action.kind === 'dragTo' || action.kind === 'swipeTo') {
      payload.toX = Math.round(action.target.x);
      payload.toY = Math.round(action.target.y);
    } else if (action.kind === 'swipe') {
      payload.direction = action.direction;
    }

    const res = await this.helper.request(payload, Math.max(5_000, context.timeoutMs), context.signal);
    if (!res.ok) this.handleActionError(res, action.kind);
    await this.maybeSettle(context);
  }

  async typeText(
    text: string,
    options: { readonly replace: boolean },
    context: OperationContext,
  ): Promise<void> {
    const pid = this.requirePid();
    const res = await this.helper.request(
      { cmd: 'keyboardType', pid, text, replace: options.replace },
      Math.max(5_000, context.timeoutMs),
      context.signal,
    );
    if (!res.ok) this.handleActionError(res, 'keyboard.type');
    await this.maybeSettle(context);
  }

  async pressKey(key: string, context: OperationContext): Promise<void> {
    const pid = this.requirePid();
    const keyInfo = encodeKeyPayload(key);
    const res = await this.helper.request(
      { cmd: 'keyboardPress', pid, ...keyInfo },
      Math.max(5_000, context.timeoutMs),
      context.signal,
    );
    if (!res.ok) this.handleActionError(res, 'keyboard.press');
    await this.maybeSettle(context);
  }

  async screenshot(_label: string | undefined, context: OperationContext): Promise<string> {
    const pid = this.requirePid();
    this.screenshotSeq += 1;
    const relPath = `screenshots/${String(this.screenshotSeq).padStart(3, '0')}.png`;
    const absPath = path.join(this.artifactsDir, relPath);
    const res = await this.helper.request(
      { cmd: 'screenshot', pid, outPath: absPath },
      Math.max(5_000, context.timeoutMs),
      context.signal,
    );
    if (!res.ok) this.handleActionError(res, 'screenshot');
    return relPath;
  }

  createFixture(context: EngineFixtureContext): YuyueWindowsFixture {
    const surface = this;
    const raw: YuyueWindowsFixture = {
      get libraryDir() {
        return surface.libraryDir;
      },
      async launch(options?: YuyueWindowsLaunchOptions) {
        return surface.launchApp(options ?? {}, context.signal);
      },
      async close(options?: YuyueWindowsCloseOptions) {
        return surface.closeApp(options ?? {});
      },
      async checkLog() {
        return surface.checkLog();
      },
      async pressKey(key: string) {
        return surface.pressKey(key, context.operation());
      },
      async typeText(text: string, options?: { readonly replace?: boolean }) {
        return surface.typeText(text, { replace: Boolean(options?.replace) }, context.operation());
      },
    };
    return context.fixture('yuyueWin', raw, {
      launch: {
        kind: 'resource',
        label: (opts) => {
          const parts: string[] = [];
          if (opts?.theme) parts.push(`theme=${opts.theme}`);
          if (opts?.settings) parts.push(`settings=${String(opts.settings)}`);
          if (opts?.fixtures?.length) parts.push(`fixtures=${opts.fixtures.join(',')}`);
          if (opts?.reuseLibrary) parts.push('reuseLibrary');
          return parts.join(' ') || 'isolated';
        },
        timeout: 45_000,
      },
      close: {
        kind: 'resource',
        label: (opts) => (opts?.keepLibrary ? 'keepLibrary' : 'cleanup'),
      },
      checkLog: {
        kind: 'assertion',
        verifies: true,
        label: () => 'yuyue.log clean',
      },
      pressKey: {
        kind: 'resource',
        label: (key) => key,
      },
      typeText: {
        kind: 'resource',
        label: (text) => text.slice(0, 32),
      },
    });
  }
}

export function windowsDesktop(options: WindowsDesktopOptions = {}): WindowsDesktopEngine {
  const surface = new WindowsDesktopSurface(options);
  return defineEngine<WindowsDesktopFixtures, 'windows', 'attempt'>({
    name: 'windows-desktop-uia',
    version: '0.1.0',
    spiVersion: 1,
    platform: 'windows',
    workers: 1,
    isolation: 'attempt',
    validateApp(app, { targetName }) {
      if (app.url !== undefined) {
        throw new ConfigurationError('INVALID_CONFIG', `target "${targetName}" cannot set app.url on windowsDesktop()`);
      }
      if (app.appPath === undefined) {
        throw new ConfigurationError('INVALID_CONFIG', `target "${targetName}" requires app.appPath pointing to Yuyue.exe`);
      }
      if (!/\.exe$/i.test(app.appPath)) {
        throw new ConfigurationError('INVALID_CONFIG', `target "${targetName}" app.appPath must end in .exe, got ${JSON.stringify(app.appPath)}`);
      }
    },
    async doctor(info): Promise<readonly EngineDoctorCheck[]> {
      const checks: EngineDoctorCheck[] = [];
      if (process.platform !== 'win32') {
        return [
          {
            id: 'platform',
            status: 'fail',
            message: `Windows desktop engine requires Windows (current OS: ${process.platform})`,
          },
        ];
      }
      checks.push({ id: 'platform', status: 'pass', message: `Windows (${os.release()})` });

      const exePath = info.app.appPath
        ? path.resolve(info.projectRoot, info.app.appPath)
        : resolveWindowsExePath(info.env);
      if (fs.existsSync(exePath)) {
        const st = fs.statSync(exePath);
        checks.push({
          id: 'app-path',
          status: 'pass',
          message: `${exePath} (built ${st.mtime.toLocaleString()})`,
        });
      } else {
        checks.push({
          id: 'app-path',
          status: 'fail',
          message: `Missing Yuyue.exe at ${exePath}. Build with: dotnet build windows/Yuyue/Yuyue.csproj -c Release -p:Platform=x64 -p:RuntimeIdentifier=win-x64`,
        });
      }

      if (fs.existsSync(HELPER_SCRIPT)) {
        const probe = spawnSync(
          'powershell.exe',
          ['-NoProfile', '-NonInteractive', '-Command', 'Add-Type -AssemblyName UIAutomationClient; Write-Output ok'],
          { encoding: 'utf8', windowsHide: true, timeout: 10_000 },
        );
        if (probe.status === 0 && (probe.stdout || '').includes('ok')) {
          checks.push({ id: 'uia-driver', status: 'pass', message: 'Windows UI Automation ready' });
        } else {
          checks.push({
            id: 'uia-driver',
            status: 'fail',
            message: `PowerShell UIAutomationClient check failed: ${(probe.stderr || probe.stdout || '').trim()}`,
          });
        }
      } else {
        checks.push({ id: 'uia-driver', status: 'fail', message: `Missing helper script ${HELPER_SCRIPT}` });
      }

      return checks;
    },
    init: (info) => surface.init(info),
    startAttempt: (context) => surface.startAttempt(context),
    endAttempt: (context) => surface.endAttempt(context),
    dispose: (context) => surface.dispose(context),
    observe: (context, observeOptions) => surface.observe(context, observeOptions),
    locate: (expression, context) => surface.locate(expression, context),
    perform: (ref, action, context) => surface.perform(ref, action, context),
    actions: ACTIONS,
    performAt: (point, action, context) => surface.performAt(point, action, context),
    pointerActions: POINTER_ACTIONS,
    keyboard: {
      type: (text, keyboardOptions, context) => surface.typeText(text, keyboardOptions, context),
      press: (key, context) => surface.pressKey(key, context),
    },
    session: {
      restart: (context) => surface.restart(context),
    },
    artifacts: {
      screenshot: (label, context) => surface.screenshot(label, context),
    },
    fixtures: {
      yuyueWin: (context) => surface.createFixture(context),
    },
  });
}

export default windowsDesktop;
