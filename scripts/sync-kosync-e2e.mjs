#!/usr/bin/env node
/**
 * Layer 5: Cross-device KOReader Progress Sync (KOSync API v1 / BookOrbit) E2E harness
 * driven by real `yuyue-cli` processes.
 *
 * Starts an embedded strict KOSync HTTP server (matching BookOrbit's `/api/v1/koreader`
 * routes and KOReader's official `sync.koreader.rocks` protocol):
 *   - Enforces `Accept: application/vnd.koreader.v1+json` (412 otherwise)
 *   - Enforces `x-auth-user` + `x-auth-key` == md5(password) (401 otherwise)
 *   - Supports `GET /api/v1/koreader/users/auth`
 *   - Supports `GET /api/v1/koreader/syncs/progress/:document` (`{}` when absent)
 *   - Supports `PUT /api/v1/koreader/syncs/progress` (404 when BookOrbit-mode unknown hash)
 *
 * Scenarios verified:
 *  1. kosync.auth_and_headers        — Verifies Accept v1 header, md5(password) auth, 401/412 rejection, OPDS URL inference
 *  2. kosync.epub_xpointer_roundtrip — Device A pushes EPUB position with CREngine XPointer -> BookOrbit server -> Device B pulls & lands on exact section/sentence
 *  3. kosync.causality_and_idempotency — Older remote timestamp never regresses local progress; unchanged position skips redundant PUT; 404 unknown book on BookOrbit is handled cleanly
 *
 * Usage:
 *   node scripts/sync-kosync-e2e.mjs
 *   node scripts/sync-kosync-e2e.mjs --cli path/to/yuyue
 */

import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import fs from 'node:fs';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import { execFileSync, spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const FIXTURE_EPUB = path.join(ROOT, 'fixtures', 'books', 'beiying.epub');

const USER = 'bookorbit-reader';
const PASS = 'orbit-secret-pass';
const PASS_MD5 = crypto.createHash('md5').update(PASS, 'utf8').digest('hex');
const ACCEPT = 'application/vnd.koreader.v1+json';

function computePartialMd5(filePath) {
  const offsets = [0, 1024, 4096, 16384, 65536, 262144, 1048576, 4194304, 16777216, 67108864, 268435456, 1073741824];
  const fd = fs.openSync(filePath, 'r');
  try {
    const size = fs.fstatSync(fd).size;
    const hash = crypto.createHash('md5');
    const buf = Buffer.alloc(1024);
    for (const offset of offsets) {
      if (offset >= size) break;
      const n = fs.readSync(fd, buf, 0, 1024, offset);
      if (n <= 0) break;
      hash.update(buf.subarray(0, n));
    }
    return hash.digest('hex');
  } finally {
    fs.closeSync(fd);
  }
}

function startMockKosyncServer(knownDocuments) {
  /** @type {Map<string, any>} */
  const progressMap = new Map();
  let nextTs = Math.floor(Date.now() / 1000) + 120;

  const sendJson = (res, status, obj) => {
    const body = JSON.stringify(obj);
    res.writeHead(status, { 'Content-Type': 'application/json' });
    res.end(body);
  };

  const server = http.createServer((req, res) => {
    const accept = String(req.headers.accept || '');
    if (!accept.includes(ACCEPT)) {
      return sendJson(res, 412, { message: 'Missing required Accept header' });
    }
    const user = String(req.headers['x-auth-user'] || '');
    const key = String(req.headers['x-auth-key'] || '');
    if (user !== USER || key !== PASS_MD5) {
      return sendJson(res, 401, { message: 'Unauthorized' });
    }

    const url = new URL(req.url || '/', 'http://127.0.0.1');
    if (req.method === 'GET' && url.pathname === '/api/v1/koreader/users/auth') {
      return sendJson(res, 200, { authorized: 'OK', username: user });
    }

    const getMatch = /^\/api\/v1\/koreader\/syncs\/progress\/([^/]+)$/.exec(url.pathname);
    if (req.method === 'GET' && getMatch) {
      const doc = decodeURIComponent(getMatch[1]);
      const found = progressMap.get(doc);
      return sendJson(res, 200, found || {});
    }

    if (req.method === 'PUT' && url.pathname === '/api/v1/koreader/syncs/progress') {
      const chunks = [];
      req.on('data', (c) => chunks.push(c));
      req.on('end', () => {
        let body;
        try {
          body = JSON.parse(Buffer.concat(chunks).toString('utf8'));
        } catch {
          return sendJson(res, 400, { message: 'Invalid JSON' });
        }
        const doc = String(body.document || '');
        if (knownDocuments && !knownDocuments.has(doc)) {
          return sendJson(res, 404, { message: 'Book not found for the given document hash' });
        }
        nextTs += 10;
        const stored = {
          document: doc,
          percentage: Number(body.percentage ?? 0),
          progress: String(body.progress ?? ''),
          device: String(body.device ?? 'Unknown'),
          device_id: String(body.device_id ?? ''),
          timestamp: nextTs,
        };
        progressMap.set(doc, stored);
        return sendJson(res, 200, { document: doc, timestamp: nextTs });
      });
      return;
    }

    sendJson(res, 404, { message: 'Route not found' });
  });

  return new Promise((resolve) => {
    server.listen(0, '127.0.0.1', () => {
      const addr = server.address();
      resolve({
        baseUrl: `http://127.0.0.1:${addr.port}/api/v1/koreader`,
        progressMap,
        close: () => new Promise((r) => server.close(() => r())),
      });
    });
  });
}

function resolveCliPath() {
  const idx = process.argv.indexOf('--cli');
  if (idx !== -1 && process.argv[idx + 1]) return path.resolve(process.argv[idx + 1]);
  const bin = process.platform === 'win32' ? 'yuyue.exe' : 'yuyue';
  const debugBin = path.join(ROOT, 'core', 'target', 'debug', bin);
  if (fs.existsSync(debugBin)) return debugBin;
  execFileSync('cargo', ['build', '-p', 'yuyue-cli', '--locked'], {
    cwd: path.join(ROOT, 'core'),
    stdio: 'inherit',
  });
  return debugBin;
}

function runCli(cli, args, stdinObj) {
  const res = spawnSync(cli, args, {
    encoding: 'utf8',
    input: stdinObj !== undefined ? JSON.stringify(stdinObj) : undefined,
  });
  if (res.status !== 0) {
    throw new Error(`yuyue ${args.join(' ')} failed (${res.status}): ${res.stderr}`);
  }
  return res.stdout;
}

function kosyncTool(cli, payload) {
  return JSON.parse(runCli(cli, ['kosync-tool'], payload));
}

async function httpExec(reqSpec) {
  const res = await fetch(reqSpec.url, {
    method: reqSpec.method,
    headers: reqSpec.headers,
    body: reqSpec.body ?? undefined,
  });
  return { status: res.status, text: await res.text() };
}

async function main() {
  const cli = resolveCliPath();
  assert(fs.existsSync(FIXTURE_EPUB), `Missing fixture: ${FIXTURE_EPUB}`);
  const expectedPartialMd5 = computePartialMd5(FIXTURE_EPUB);

  const server = await startMockKosyncServer(new Set([expectedPartialMd5]));
  const work = fs.mkdtempSync(path.join(os.tmpdir(), 'yuyue-kosync-e2e-'));
  const libA = path.join(work, 'devA');
  const libB = path.join(work, 'devB');

  try {
    const config = {
      server_url: server.baseUrl,
      username: USER,
      password: PASS,
      device_name: 'MacBook Air',
      match_mode: 'binary',
    };

    // 1. Auth, headers, error rejection, and BookOrbit/Komga OPDS inference.
    const authReq = kosyncTool(cli, { op: 'auth_request', config });
    const authResp = await httpExec(authReq);
    assert.equal(authResp.status, 200, `expected 200 auth, got ${authResp.status}: ${authResp.text}`);

    const badPassReq = kosyncTool(cli, {
      op: 'auth_request',
      config: { ...config, password: 'wrong' },
    });
    assert.equal((await httpExec(badPassReq)).status, 401);

    const noAcceptResp = await fetch(`${server.baseUrl}/users/auth`, {
      headers: { 'x-auth-user': USER, 'x-auth-key': PASS_MD5 },
    });
    assert.equal(noAcceptResp.status, 412);

    const inferred = kosyncTool(cli, {
      op: 'infer_opds',
      opds_url: 'https://orbit.example.com/api/v1/opds',
    });
    assert.equal(inferred.server_url, 'https://orbit.example.com/api/v1/koreader');
    console.log('✓ kosync.auth_and_headers');

    // 2. EPUB XPointer push from Device A -> BookOrbit KOSync -> Device B pull.
    const importA = runCli(cli, ['import', libA, FIXTURE_EPUB, '--device', 'MacBook Air', '--platform', 'macos']);
    const bookId = importA.trim().split(/\s+/)[0];
    runCli(cli, ['import', libB, FIXTURE_EPUB, '--device', 'Kobo Boox', '--platform', 'android']);

    const hashA = kosyncTool(cli, { op: 'book_hash', library: libA, book_id: bookId, match_mode: 'binary' });
    assert.equal(hashA.document, expectedPartialMd5, 'Rust partialMD5 must match independent JS partialMD5');

    // Move Device A into a real text sentence inside beiying.epub.
    const tocOut = runCli(cli, ['toc', libA, bookId]);
    const secLine = tocOut.split('\n').find((l) => l.startsWith('#') && !l.includes('0 sentences'));
    assert(secLine, `no text section in fixture: ${tocOut}`);
    const targetSec = Number(/^#(\d+)/.exec(secLine)[1]);
    const sentsOut = runCli(cli, ['sentences', libA, bookId, String(targetSec)]).trim().split('\n');
    const targetSent = Math.min(3, Math.max(0, sentsOut.length - 1));
    runCli(cli, ['progress', libA, bookId, String(targetSec), String(targetSent), '--device', 'MacBook Air', '--platform', 'macos']);

    const prep = kosyncTool(cli, {
      op: 'prepare_push',
      library: libA,
      book_id: bookId,
      match_mode: 'binary',
      device_name: 'MacBook Air',
    });
    assert(prep.payload, 'expected non-null push payload');
    assert(prep.payload.progress.startsWith('/body/DocFragment['), `expected CREngine XPointer, got ${prep.payload.progress}`);

    const putReq = kosyncTool(cli, { op: 'put_request', config, payload: prep.payload });
    const putResp = await httpExec(putReq);
    assert.equal(putResp.status, 200, `PUT failed: ${putResp.status} ${putResp.text}`);
    const serverTs = JSON.parse(putResp.text).timestamp;
    kosyncTool(cli, {
      op: 'mark_pushed',
      library: libA,
      book_id: bookId,
      document: prep.payload.document,
      section: prep.payload.section,
      sentence: prep.payload.sentence,
      server_timestamp: serverTs,
    });

    // Device B pulls from server.
    const getReq = kosyncTool(cli, { op: 'get_request', config, document: expectedPartialMd5 });
    const getResp = await httpExec(getReq);
    assert.equal(getResp.status, 200);
    const pull = kosyncTool(cli, { op: 'apply_pull', library: libB, book_id: bookId, body: getResp.text });
    assert.equal(pull.status, 'applied');
    assert.equal(pull.section, targetSec);
    assert.equal(pull.sentence, targetSent);

    const latestB = kosyncTool(cli, { op: 'latest_progress', library: libB, book_id: bookId }).progress;
    assert(latestB && !latestB.this_device);
    assert.equal(latestB.device_name, 'MacBook Air');
    assert.equal(latestB.section, targetSec);
    assert.equal(latestB.sentence, targetSent);
    console.log('✓ kosync.epub_xpointer_roundtrip');

    // 3. Causality, deduplication, and BookOrbit 404 unknown-book resilience.
    const prepAgain = kosyncTool(cli, {
      op: 'prepare_push',
      library: libA,
      book_id: bookId,
      match_mode: 'binary',
      device_name: 'MacBook Air',
    });
    assert.equal(prepAgain.payload, null, 'unchanged position must skip redundant PUT');

    const pullAgain = kosyncTool(cli, { op: 'apply_pull', library: libB, book_id: bookId, body: getResp.text });
    assert.equal(pullAgain.status, 'unchanged', 'repeat pull of identical remote state must be idempotent');

    const stalePull = kosyncTool(cli, {
      op: 'apply_pull',
      library: libB,
      book_id: bookId,
      body: JSON.stringify({
        document: expectedPartialMd5,
        percentage: 0.01,
        progress: '/body/DocFragment[1]/body',
        device: 'Old Device',
        device_id: 'old-dev',
        timestamp: 1600000000,
      }),
    });
    assert.equal(stalePull.status, 'unchanged', 'older timestamp must never regress progress');

    const unknownPut = kosyncTool(cli, {
      op: 'put_request',
      config,
      payload: { ...prep.payload, document: '00000000000000000000000000000000' },
    });
    assert.equal((await httpExec(unknownPut)).status, 404);
    console.log('✓ kosync.causality_and_idempotency');
    console.log('All KOSync E2E scenarios passed.');
  } finally {
    await server.close();
    fs.rmSync(work, { recursive: true, force: true });
  }
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
