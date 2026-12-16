import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const HELPERS_DIR = path.dirname(fileURLToPath(import.meta.url));
export const E2E_ROOT = path.resolve(HELPERS_DIR, '..');
export const REPO_ROOT = path.resolve(E2E_ROOT, '..');
export const FIXTURES_DIR = path.join(REPO_ROOT, 'fixtures');
export const FIXTURES_BOOKS_DIR = path.join(FIXTURES_DIR, 'books');
export const READER_DIR = path.join(REPO_ROOT, 'reader');

export const WINDOWS_DEFAULT_RELEASE_EXE = path.join(
  REPO_ROOT,
  'windows',
  'Yuyue',
  'bin',
  'x64',
  'Release',
  'net8.0-windows10.0.22621.0',
  'win-x64',
  'Yuyue.exe',
);

export const WINDOWS_DEFAULT_DEBUG_EXE = path.join(
  REPO_ROOT,
  'windows',
  'Yuyue',
  'bin',
  'x64',
  'Debug',
  'net8.0-windows10.0.22621.0',
  'win-x64',
  'Yuyue.exe',
);

function findExeRecursively(dir: string): string | null {
  if (!fs.existsSync(dir)) return null;
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const fullPath = path.join(dir, entry.name);
    if (entry.isFile() && entry.name.toLowerCase() === 'yuyue.exe') {
      return fullPath;
    }
    if (entry.isDirectory()) {
      const found = findExeRecursively(fullPath);
      if (found) return found;
    }
  }
  return null;
}

/**
 * Resolves the Windows Yuyue.exe path deterministically from env or local build output.
 * Always returns a path (falling back to the expected build path if not built yet) so
 * `e2e.config.ts` loads cleanly on every OS and `e2e doctor` reports the exact missing path.
 */
export function resolveWindowsExePath(
  env: Readonly<Record<string, string | undefined>> = process.env,
  explicitPath?: string,
): string {
  const buildPref = (env.YUYUE_BUILD || 'release').trim().toLowerCase();
  const orderedDefaults =
    buildPref === 'debug'
      ? [WINDOWS_DEFAULT_DEBUG_EXE, WINDOWS_DEFAULT_RELEASE_EXE]
      : [WINDOWS_DEFAULT_RELEASE_EXE, WINDOWS_DEFAULT_DEBUG_EXE];

  const candidates = [explicitPath, env.YUYUE_WIN_EXE, env.YUYUE_EXE, ...orderedDefaults].filter(
    (p): p is string => Boolean(p && p.trim()),
  );

  for (const candidate of candidates) {
    const resolved = path.isAbsolute(candidate) ? candidate : path.resolve(REPO_ROOT, candidate);
    if (fs.existsSync(resolved)) return resolved;
  }

  const discovered = findExeRecursively(path.join(REPO_ROOT, 'windows', 'Yuyue', 'bin'));
  if (discovered) return discovered;

  return orderedDefaults[0];
}

/**
 * Resolves the macOS Debug Yuyue.app bundle path if built locally, or returns undefined
 * so the target can fall back to `bundleId: 'app.yuyue.Yuyue'`.
 */
export function resolveMacAppPath(
  env: Readonly<Record<string, string | undefined>> = process.env,
): string | undefined {
  const explicit = env.YUYUE_MAC_APP?.trim();
  if (explicit) {
    return path.isAbsolute(explicit) ? explicit : path.resolve(REPO_ROOT, explicit);
  }

  const dbg = path.join(REPO_ROOT, 'apple', 'build', 'dd', 'Build', 'Products', 'Debug', 'Yuyue.app');
  const rel = path.join(REPO_ROOT, 'apple', 'build', 'dd', 'Build', 'Products', 'Release', 'Yuyue.app');
  const order = (env.YUYUE_BUILD || 'debug').trim().toLowerCase() === 'release' ? [rel, dbg] : [dbg, rel];
  for (const candidate of order) {
    if (fs.existsSync(candidate)) return candidate;
  }

  if (process.platform === 'darwin') {
    const ddRoot = path.join(os.homedir(), 'Library', 'Developer', 'Xcode', 'DerivedData');
    if (fs.existsSync(ddRoot)) {
      const entries = fs.readdirSync(ddRoot).filter((e) => e.startsWith('Yuyue-')).sort();
      for (const entry of entries) {
        for (const cfg of ['Debug', 'Release']) {
          const candidate = path.join(ddRoot, entry, 'Build', 'Products', cfg, 'Yuyue.app');
          if (fs.existsSync(candidate)) return candidate;
        }
      }
    }
  }

  return undefined;
}

/**
 * Deterministic isolated library path for macOS Debug runs (`-debugLibrary`).
 * Never touches the user's real library; `scripts/run-e2e.mjs` can override via YUYUE_MAC_LIBRARY_DIR.
 */
export function resolveMacIsolatedLibraryDir(
  env: Readonly<Record<string, string | undefined>> = process.env,
): string {
  const explicit = env.YUYUE_MAC_LIBRARY_DIR?.trim();
  if (explicit) {
    return path.isAbsolute(explicit) ? explicit : path.resolve(REPO_ROOT, explicit);
  }
  return path.join(os.tmpdir(), 'yuyue-e2e-mac-library');
}

export function resolveAndroidApkPath(
  env: Readonly<Record<string, string | undefined>> = process.env,
): string | undefined {
  const explicit = env.YUYUE_ANDROID_APK?.trim();
  if (explicit) {
    return path.isAbsolute(explicit) ? explicit : path.resolve(REPO_ROOT, explicit);
  }
  const debugApk = path.join(REPO_ROOT, 'android', 'app', 'build', 'outputs', 'apk', 'debug', 'app-debug.apk');
  return fs.existsSync(debugApk) ? debugApk : undefined;
}

export function resolveIosAppPath(
  env: Readonly<Record<string, string | undefined>> = process.env,
): string | undefined {
  const explicit = env.YUYUE_IOS_APP?.trim();
  if (explicit) {
    return path.isAbsolute(explicit) ? explicit : path.resolve(REPO_ROOT, explicit);
  }
  const simApp = path.join(
    REPO_ROOT,
    'apple',
    'build',
    'dd-ios',
    'Build',
    'Products',
    'Debug-iphonesimulator',
    'Yuyue.app',
  );
  return fs.existsSync(simApp) ? simApp : undefined;
}

export function resolveBookFixture(nameOrPath: string): string {
  const candidate = path.isAbsolute(nameOrPath)
    ? nameOrPath
    : nameOrPath.startsWith('books/') || nameOrPath.startsWith('books\\')
      ? path.join(FIXTURES_DIR, nameOrPath)
      : path.join(FIXTURES_BOOKS_DIR, nameOrPath);
  if (!fs.existsSync(candidate)) {
    throw new Error(`测试夹具文件不存在: ${candidate}`);
  }
  return candidate;
}

export function toConfigRelativePath(absPath: string): string {
  return path.relative(E2E_ROOT, absPath);
}
