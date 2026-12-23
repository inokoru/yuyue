import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { defineConfig } from 'e2e';
import { desktop } from '@e2e-dev/desktop';
import { htmlReporter } from '@e2e-dev/html-reporter';
import { mobile } from '@e2e-dev/mobile';
import { mobileTools } from '@e2e-dev/mobile/tools';
import { web } from '@e2e-dev/web';
import { windowsDesktop } from './engines/windows-desktop.ts';
import {
  resolveAndroidApkPath,
  resolveIosAppPath,
  resolveMacAppPath,
  resolveMacIsolatedLibraryDir,
  resolveWindowsExePath,
  toConfigRelativePath,
} from './helpers/app-paths.ts';
import { resolveModelsFromEnv } from './helpers/model.ts';

const CONFIG_DIR = path.dirname(fileURLToPath(import.meta.url));
const ENV_FILE = path.join(CONFIG_DIR, '.env');
if (fs.existsSync(ENV_FILE)) {
  process.loadEnvFile(ENV_FILE);
}

const windowsExePath = resolveWindowsExePath(process.env);
const macAppPath = resolveMacAppPath(process.env);
const macIsolatedLib = resolveMacIsolatedLibraryDir(process.env);
const androidApkPath = resolveAndroidApkPath(process.env);
const iosAppPath = resolveIosAppPath(process.env);

const rawWebPort = process.env.YUYUE_WEB_PORT?.trim();
const fixedWebPort = rawWebPort && /^\d+$/.test(rawWebPort) ? Number(rawWebPort) : undefined;
const webUrl = fixedWebPort
  ? `http://127.0.0.1:${fixedWebPort}/demo/`
  : 'http://127.0.0.1:0/demo/';

const androidEngine = mobile({
  platform: 'android',
  device: process.env.E2E_ANDROID_DEVICE?.trim() || undefined,
});

const iosEngine = mobile({
  platform: 'ios',
  device: process.env.E2E_IOS_DEVICE?.trim() || undefined,
});

const resolvedModels = resolveModelsFromEnv(process.env);

export default defineConfig({
  projectId: 'yuyue',
  tests: 'tests/**/*.e2e.ts',
  timeout: 240_000,
  launchTimeout: 90_000,
  actionTimeout: 30_000,
  assertionTimeout: 10_000,
  cleanupTimeout: 30_000,
  workers: 1,
  trace: 'retain-on-failure',
  video: 'off',
  reporters: ['list', 'junit', htmlReporter({ media: 'link' })],
  targets: [
    {
      name: 'windows',
      engine: windowsDesktop({ maxDepth: 28, settle: 150 }),
      app: {
        appPath: toConfigRelativePath(windowsExePath),
        identity: 'yuyue-windows',
      },
    },
    {
      name: 'macos',
      engine: desktop({ physicalInput: true, maxDepth: 32, settle: 150 }),
      app: {
        bundleId: 'app.yuyue.Yuyue',
        ...(macAppPath ? { appPath: toConfigRelativePath(macAppPath) } : {}),
        launchArguments: ['-debugLibrary', macIsolatedLib, '-debugNoKeychain', '1'],
        identity: 'yuyue-macos',
      },
    },
    {
      name: 'android',
      engine: androidEngine,
      app: {
        bundleId: 'app.yuyue',
        ...(androidApkPath ? { appPath: toConfigRelativePath(androidApkPath) } : {}),
        identity: 'yuyue-android',
      },
    },
    {
      name: 'ios',
      engine: iosEngine,
      app: {
        bundleId: 'app.yuyue.Yuyue',
        ...(iosAppPath ? { appPath: toConfigRelativePath(iosAppPath) } : {}),
        identity: 'yuyue-ios',
      },
    },
    {
      name: 'web',
      engine: web({
        browser: 'chromium',
        viewport: { width: 1280, height: 820 },
      }),
      app: {
        url: webUrl,
        command: {
          executable: process.execPath,
          args: ['../reader/scripts/serve.mjs', '--port', '{port}'],
          ...(fixedWebPort ? { reuseExisting: true } : {}),
        },
        identity: 'yuyue-web-reader',
      },
    },
  ],
  agents: {
    default: {
      ...resolvedModels,
      tools: mobileTools(androidEngine, iosEngine),
      context:
        '被测应用是「语阅 Yuyue」（跨平台本地读书、听书与笔记阅读器，支持浅色/深色主题与中英文界面）。' +
        '书页正文渲染在系统 WebView 中；若无障碍树未展开正文内容，可结合 screenshot 与视觉校验核对版式、纸张色调、划线高亮与墨线跟读。' +
        '测试夹具书籍位于 fixtures/books/（Android 设备在 /sdcard/Download/yuyue-fixtures/，iOS 模拟器在 Documents/yuyue-fixtures/）。',
      maxSteps: 30,
      maxModelCalls: 30,
      judgmentTimeout: 45_000,
    },
  },
});
