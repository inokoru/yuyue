#!/usr/bin/env node
// Copies the built WebView reader bundle from reader/dist into web/dist/reader.
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const srcDir = path.join(root, 'reader', 'dist');
const dstDir = path.join(root, 'web', 'dist', 'reader');

fs.mkdirSync(dstDir, { recursive: true });
for (const file of ['reader.js', 'reader.css']) {
  const src = path.join(srcDir, file);
  if (!fs.existsSync(src)) {
    console.error(`Missing ${src} — run "(cd reader && pnpm build)" first.`);
    process.exit(1);
  }
  fs.copyFileSync(src, path.join(dstDir, file));
  console.log(`Synced ${path.relative(root, path.join(dstDir, file))}`);
}
