#!/usr/bin/env node
/**
 * Unified CLI launcher for Yuyue's e2e (`e2e-inc/e2e`) test suite.
 *
 * Handles platform preflight (Android fixture push / --apk / --fresh, iOS Simulator
 * fixture staging, macOS isolated `-debugLibrary` temp dir cleanup, Windows build mode)
 * and delegates execution directly to the local `e2e` binary.
 *
 * Examples:
 *   node scripts/run-e2e.mjs --target web
 *   node scripts/run-e2e.mjs --target web --headed
 *   node scripts/run-e2e.mjs --target windows --release --tag windows-release
 *   node scripts/run-e2e.mjs --target windows --release --smoke
 *   node scripts/run-e2e.mjs --target windows --release --settings
 *   node scripts/run-e2e.mjs --target macos
 *   node scripts/run-e2e.mjs --target android --apk ../android/app/build/outputs/apk/debug/app-debug.apk --fresh
 *   node scripts/run-e2e.mjs --target ios
 */
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const E2E_DIR = path.resolve(HERE, '..');
const REPO_ROOT = path.resolve(E2E_DIR, '..');
const FIXTURES_BOOKS_DIR = path.join(REPO_ROOT, 'fixtures', 'books');

const STANDARD_FIXTURES = [
  'beiying-gbk.txt',
  'beiying.epub',
  'empty.txt',
  'broken.epub',
  'hongloumeng.epub',
  'great-gatsby.epub',
  'sample.pdf',
  'lecture-1.md',
  'dash-dialogue.txt',
];

function runCmd(cmd, args, opts = {}) {
  return spawnSync(cmd, args, {
    encoding: 'utf8',
    windowsHide: true,
    ...opts,
  });
}

function findE2eBin() {
  const local = path.join(
    E2E_DIR,
    'node_modules',
    '.bin',
    process.platform === 'win32' ? 'e2e.cmd' : 'e2e',
  );
  if (fs.existsSync(local)) return local;
  return process.platform === 'win32' ? 'npx.cmd' : 'npx';
}

function prepareAndroid(env, { apkPath, fresh, noPush }) {
  const adb = env.ANDROID_ADB_PATH || 'adb';
  const devicesRes = runCmd(adb, ['devices']);
  if (devicesRes.error || devicesRes.status !== 0) {
    console.warn(`! adb 不可用（${devicesRes.error?.message || (devicesRes.stderr || '').trim()}），将跳过夹具推送并交给 e2e 自行检测设备。`);
    return;
  }
  const ready = [];
  for (const line of (devicesRes.stdout || '').split(/\r?\n/).slice(1)) {
    const m = /^(\S+)\s+device\b/.exec(line.trim());
    if (m) ready.push(m[1]);
  }
  if (!ready.length) return;

  const deviceId = env.E2E_ANDROID_DEVICE || ready[0];
  if (apkPath) {
    const absApk = path.isAbsolute(apkPath) ? apkPath : path.resolve(E2E_DIR, apkPath);
    if (!fs.existsSync(absApk)) {
      throw new Error(`指定的 APK 不存在: ${absApk}`);
    }
    console.log(`▸ Installing APK on ${deviceId}: ${absApk}`);
    const inst = runCmd(adb, ['-s', deviceId, 'install', '-r', absApk], { stdio: 'inherit' });
    if (inst.status !== 0) throw new Error('adb install 失败');
  }
  if (fresh) {
    console.log(`▸ Clearing app.yuyue data on ${deviceId} (--fresh)`);
    runCmd(adb, ['-s', deviceId, 'shell', 'pm', 'clear', 'app.yuyue']);
  }
  if (!noPush) {
    runCmd(adb, ['-s', deviceId, 'shell', 'mkdir', '-p', '/sdcard/Download/yuyue-fixtures']);
    let pushed = 0;
    for (const file of STANDARD_FIXTURES) {
      const src = path.join(FIXTURES_BOOKS_DIR, file);
      if (!fs.existsSync(src)) continue;
      const res = runCmd(adb, ['-s', deviceId, 'push', src, `/sdcard/Download/yuyue-fixtures/${file}`]);
      if (res.status === 0) pushed++;
    }
    console.log(`▸ Pushed ${pushed} fixture(s) to ${deviceId}:/sdcard/Download/yuyue-fixtures/`);
  }
}

function prepareIos({ fresh, noPush }) {
  if (process.platform !== 'darwin') return;
  const containerRes = runCmd('xcrun', ['simctl', 'get_app_container', 'booted', 'app.yuyue.Yuyue', 'data']);
  if (containerRes.status !== 0 || !(containerRes.stdout || '').trim()) {
    console.warn(
      '! 未检测到已启动的 iOS Simulator 或未安装 app.yuyue.Yuyue；跳过夹具拷贝与 --fresh 清理。请先启动模拟器并安装 Debug 包。',
    );
    return;
  }
  const containerDir = containerRes.stdout.trim();
  if (fresh) {
    console.log('▸ Resetting iOS Simulator app data (--fresh)');
    runCmd('xcrun', ['simctl', 'terminate', 'booted', 'app.yuyue.Yuyue']);
    const libDir = path.join(containerDir, 'Library', 'Application Support', 'Yuyue');
    if (fs.existsSync(libDir)) {
      fs.rmSync(libDir, { recursive: true, force: true });
    }
  }
  if (noPush) return;
  const docsDir = path.join(containerDir, 'Documents', 'yuyue-fixtures');
  fs.mkdirSync(docsDir, { recursive: true });
  let staged = 0;
  for (const file of STANDARD_FIXTURES) {
    const src = path.join(FIXTURES_BOOKS_DIR, file);
    if (!fs.existsSync(src)) continue;
    fs.copyFileSync(src, path.join(docsDir, file));
    staged++;
  }
  console.log(`▸ Staged ${staged} fixture(s) into Simulator Documents/yuyue-fixtures/`);
}

function findMacDebugApp(env) {
  const explicit = env.YUYUE_MAC_APP?.trim();
  if (explicit) {
    const resolved = path.isAbsolute(explicit) ? explicit : path.resolve(REPO_ROOT, explicit);
    if (!fs.existsSync(resolved)) {
      throw new Error(`YUYUE_MAC_APP 不存在: ${resolved}`);
    }
    if (/[/\\]Release[/\\]/i.test(resolved) && env.YUYUE_ALLOW_UNISOLATED_MAC !== '1') {
      throw new Error(
        `拒绝在 macOS E2E 中启动 Release 包 (${resolved})：-debugLibrary 仅在 Debug 构建生效，启动 Release 会修改你的真实书库。`,
      );
    }
    return resolved;
  }

  const repoDbg = path.join(REPO_ROOT, 'apple', 'build', 'dd', 'Build', 'Products', 'Debug', 'Yuyue.app');
  if (fs.existsSync(repoDbg)) return repoDbg;

  const ddRoot = path.join(os.homedir(), 'Library', 'Developer', 'Xcode', 'DerivedData');
  if (fs.existsSync(ddRoot)) {
    const entries = fs.readdirSync(ddRoot).filter((e) => e.startsWith('Yuyue-')).sort();
    for (const entry of entries) {
      const candidate = path.join(ddRoot, entry, 'Build', 'Products', 'Debug', 'Yuyue.app');
      if (fs.existsSync(candidate)) return candidate;
    }
  }
  return null;
}

function main() {
  const rawArgs = process.argv.slice(2);
  const env = { ...process.env };
  const passThrough = [];

  let target = null;
  let apkPath = null;
  let fresh = false;
  let noPush = false;
  let presetFiles = [];

  for (let i = 0; i < rawArgs.length; i++) {
    const a = rawArgs[i];
    if (a === '--release') {
      env.YUYUE_WIN_BUILD = 'release';
    } else if (a === '--debug-build') {
      env.YUYUE_WIN_BUILD = 'debug';
    } else if (a === '--smoke') {
      presetFiles = [
        'tests/windows/01-shelf-smoke.e2e.ts',
        'tests/windows/04-settings-and-persistence.e2e.ts',
      ];
    } else if (a === '--settings') {
      presetFiles = [
        'tests/windows/04-settings-and-persistence.e2e.ts',
        'tests/windows/05-companion-and-listening.e2e.ts',
        'tests/windows/06-export-sync-and-about.e2e.ts',
      ];
    } else if (a === '--apk') {
      apkPath = rawArgs[++i] || null;
    } else if (a === '--fresh') {
      fresh = true;
    } else if (a === '--no-push') {
      noPush = true;
    } else if (a === '--target') {
      target = rawArgs[++i] || null;
      if (target) passThrough.push('--target', target);
    } else if (a.startsWith('--target=')) {
      target = a.slice('--target='.length);
      passThrough.push(a);
    } else {
      passThrough.push(a);
    }
  }

  let tempMacContainerDir = null;
  try {
    if (target === 'android') {
      prepareAndroid(env, { apkPath: apkPath || env.YUYUE_ANDROID_APK, fresh, noPush });
    } else if (target === 'ios') {
      prepareIos({ fresh, noPush });
    } else if (target === 'macos') {
      const macDbg = findMacDebugApp(env);
      if (!macDbg) {
        console.error(
          '未找到 Debug 版 macOS Yuyue.app。为保护真实书库，E2E 拒绝回退到已安装的正式版 App。\n' +
            '请先构建 Debug 包：\n' +
            '  cd apple && xcodegen && xcodebuild -project Yuyue.xcodeproj -scheme Yuyue -configuration Debug -destination "platform=macOS" -derivedDataPath build/dd CODE_SIGNING_ALLOWED=NO build',
        );
        process.exit(2);
      }
      env.YUYUE_MAC_APP = macDbg;
      if (!env.YUYUE_MAC_LIBRARY_DIR) {
        const runTag = `yuyue-e2e-${process.pid}-${Date.now()}`;
        env.YUYUE_MAC_LIBRARY_DIR = `~/${runTag}`;
        tempMacContainerDir = path.join(
          os.homedir(),
          'Library',
          'Containers',
          'app.yuyue.Yuyue',
          'Data',
          runTag,
        );
        console.log(`▸ Using sandbox-isolated macOS -debugLibrary ${env.YUYUE_MAC_LIBRARY_DIR} (-debugNoKeychain 1)`);
      }
    } else if (target === 'web') {
      const distJs = path.join(REPO_ROOT, 'reader', 'dist', 'reader.js');
      if (!fs.existsSync(distJs)) {
        console.error('缺少 reader/dist/reader.js，请先在 reader/ 目录运行 `pnpm install && pnpm build`。');
        process.exit(2);
      }
    }

    const bin = findE2eBin();
    const prefix = bin.endsWith('npx') || bin.endsWith('npx.cmd') ? ['e2e'] : [];
    const args = [...prefix, 'run', ...presetFiles, ...passThrough];

    const res = spawnSync(bin, args, {
      cwd: E2E_DIR,
      env,
      stdio: 'inherit',
      shell: process.platform === 'win32' && bin.endsWith('.cmd'),
    });
    process.exit(res.status ?? 1);
  } finally {
    if (tempMacContainerDir) {
      try {
        fs.rmSync(tempMacContainerDir, { recursive: true, force: true });
      } catch {
        // ignore
      }
    }
  }
}

try {
  main();
} catch (err) {
  console.error(err instanceof Error ? err.message : String(err));
  process.exit(1);
}
