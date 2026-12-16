import { expect, test as base } from 'e2e';
import type { WindowsDesktopFixtures } from '../engines/windows-desktop.ts';

export const ALL_NATIVE_PLATFORMS = ['windows', 'macos', 'android', 'ios'] as const;

/**
 * Extended `test` typed with the Windows desktop lifecycle fixture (`yuyueWin`).
 * Used by `tests/windows/*.e2e.ts` for isolated Release/Debug visual acceptance runs.
 */
export const winTest = base.extend<WindowsDesktopFixtures>();
export { expect };

export function pause(ms: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, ms));
}
