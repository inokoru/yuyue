#!/usr/bin/env node
/**
 * Layer 5: Cross-device S3 (AWS Signature Version 4) sync E2E harness driven by real `yuyue-cli`.
 *
 * Starts an embedded S3-compatible HTTP server with independent Node.js AWS SigV4 signature
 * verification (GET ListObjectsV2 with pagination + prefix + delimiter, GET/PUT/DELETE objects),
 * and drives two real `yuyue-cli` libraries using `yuyue s3-tool` (which calls `yuyue-core::s3`
 * directly for SigV4 signing, streaming SHA-256, and XML parsing).
 *
 * Scenarios verified:
 *  1. s3.sigv4_auth_and_pagination  — Rejects invalid secret with 403 SignatureDoesNotMatch;
 *                                     lists UTF-8 prefix (`语阅/`) across paginated continuation tokens
 *  2. s3.custom_user_agent          — Rejects default UA with 401 when gateway enforces a UA whitelist,
 *                                     and succeeds with custom User-Agent (e.g. `S3Drive/1.0`)
 *  3. s3.bidirectional_sync         — Device A imports book & progress -> S3 -> Device B pulls & imports
 *  4. s3.idempotent_reconvergence   — Disjoint edits on two devices converge cleanly and repeat sync is idempotent
 *
 * Usage:
 *   node scripts/sync-s3-e2e.mjs
 *   node scripts/sync-s3-e2e.mjs --cli path/to/yuyue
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

const ACCESS_KEY = 'AKIA_YUYUE_E2E_TEST';
const SECRET_KEY = 'Secret/Key+With/Special=Chars+1234567890';
const BUCKET = 'yuyue-sync-e2e';
const REGION = 'us-east-1';
const PREFIX = '语阅';

function sha256Hex(buf) {
  return crypto.createHash('sha256').update(buf).digest('hex');
}

function hmacSha256(key, msg) {
  return crypto.createHmac('sha256', key).update(msg).digest();
}

function uriEncode(str, encodeSlash = true) {
  const bytes = Buffer.from(str, 'utf8');
  let out = '';
  for (const b of bytes) {
    const ch = String.fromCharCode(b);
    const unreserved =
      (b >= 0x41 && b <= 0x5a) ||
      (b >= 0x61 && b <= 0x7a) ||
      (b >= 0x30 && b <= 0x39) ||
      ch === '-' ||
      ch === '_' ||
      ch === '.' ||
      ch === '~' ||
      (!encodeSlash && ch === '/');
    out += unreserved ? ch : `%${b.toString(16).toUpperCase().padStart(2, '0')}`;
  }
  return out;
}

function xmlEscape(s) {
  return s
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;');
}

/**
 * Independent Node.js AWS SigV4 verifier for our embedded mock S3 server.
 */
function verifySigV4(req, bodyBuf, expectedAk, expectedSk) {
  const auth = req.headers.authorization || '';
  const m = /^AWS4-HMAC-SHA256 Credential=([^/]+)\/(\d{8})\/([^/]+)\/s3\/aws4_request,\s*SignedHeaders=([^,]+),\s*Signature=([0-9a-f]{64})$/.exec(auth);
  if (!m) {
    return { ok: false, code: 'AuthorizationHeaderMalformed', message: 'Malformed Authorization header' };
  }
  const [, ak, dateStamp, region, signedHeadersRaw, gotSig] = m;
  if (ak !== expectedAk) {
    return { ok: false, code: 'InvalidAccessKeyId', message: 'The AWS Access Key Id you provided does not exist.' };
  }
  const amzDate = req.headers['x-amz-date'] || '';
  const payloadHash = req.headers['x-amz-content-sha256'] || '';
  if (!amzDate.startsWith(dateStamp)) {
    return { ok: false, code: 'SignatureDoesNotMatch', message: 'Date header mismatch' };
  }
  const actualSha = sha256Hex(bodyBuf);
  if (payloadHash !== 'UNSIGNED-PAYLOAD' && payloadHash !== actualSha) {
    return { ok: false, code: 'XAmzContentSHA256Mismatch', message: `Payload hash mismatch: ${payloadHash} != ${actualSha}` };
  }

  const rawUrl = req.url || '/';
  const qIdx = rawUrl.indexOf('?');
  const canonicalUri = qIdx >= 0 ? rawUrl.slice(0, qIdx) : rawUrl;
  const rawQuery = qIdx >= 0 ? rawUrl.slice(qIdx + 1) : '';
  const queryPairs = rawQuery
    ? rawQuery
        .split('&')
        .filter(Boolean)
        .map((pair) => {
          const eq = pair.indexOf('=');
          return eq >= 0 ? [pair.slice(0, eq), pair.slice(eq + 1)] : [pair, ''];
        })
        .sort((a, b) => (a[0] === b[0] ? a[1].localeCompare(b[1]) : a[0].localeCompare(b[0])))
    : [];
  const canonicalQuery = queryPairs.map(([k, v]) => `${k}=${v}`).join('&');

  const signedHeaders = signedHeadersRaw.split(';');
  const canonicalHeaders =
    signedHeaders
      .map((name) => `${name}:${String(req.headers[name] || '').trim()}`)
      .join('\n') + '\n';

  const canonicalRequest = [
    req.method || 'GET',
    canonicalUri,
    canonicalQuery,
    canonicalHeaders,
    signedHeadersRaw,
    payloadHash,
  ].join('\n');

  const scope = `${dateStamp}/${region}/s3/aws4_request`;
  const stringToSign = [
    'AWS4-HMAC-SHA256',
    amzDate,
    scope,
    sha256Hex(Buffer.from(canonicalRequest, 'utf8')),
  ].join('\n');

  const kDate = hmacSha256(Buffer.from(`AWS4${expectedSk}`, 'utf8'), dateStamp);
  const kRegion = hmacSha256(kDate, region);
  const kService = hmacSha256(kRegion, 's3');
  const kSigning = hmacSha256(kService, 'aws4_request');
  const expectedSig = hmacSha256(kSigning, stringToSign).toString('hex');

  if (gotSig !== expectedSig) {
    return { ok: false, code: 'SignatureDoesNotMatch', message: 'Calculated signature does not match' };
  }
  return { ok: true };
}

function startS3Server(expectedBucket, expectedAk, expectedSk) {
  /** @type {Map<string, { data: Buffer, etag: string, lastModified: string }>} */
  const store = new Map();
  /** @type {string | null} */
  let requiredUserAgent = null;

  const sendXmlError = (res, status, code, message) => {
    const xml = `<?xml version="1.0" encoding="UTF-8"?><Error><Code>${xmlEscape(code)}</Code><Message>${xmlEscape(message)}</Message></Error>`;
    res.writeHead(status, { 'Content-Type': 'application/xml' });
    res.end(xml);
  };

  const server = http.createServer((req, res) => {
    const chunks = [];
    req.on('data', (c) => chunks.push(c));
    req.on('end', () => {
      const body = Buffer.concat(chunks);
      if (requiredUserAgent && req.headers['user-agent'] !== requiredUserAgent) {
        return sendXmlError(res, 401, 'Unauthorized', `Unexpected User-Agent: ${req.headers['user-agent'] || ''}`);
      }
      const auth = verifySigV4(req, body, expectedAk, expectedSk);
      if (!auth.ok) {
        return sendXmlError(res, 403, auth.code, auth.message);
      }

      const urlObj = new URL(req.url || '/', `http://${req.headers.host}`);
      const segments = urlObj.pathname
        .split('/')
        .filter(Boolean)
        .map((s) => decodeURIComponent(s));

      if (segments.length === 0 || segments[0] !== expectedBucket) {
        return sendXmlError(res, 404, 'NoSuchBucket', 'Bucket not found');
      }

      const key = segments.slice(1).join('/');
      const method = req.method || 'GET';

      // ListObjectsV2
      if (method === 'GET' && key === '' && urlObj.searchParams.get('list-type') === '2') {
        const prefix = urlObj.searchParams.get('prefix') || '';
        const delimiter = urlObj.searchParams.get('delimiter') || '';
        const maxKeys = Math.max(1, Number(urlObj.searchParams.get('max-keys') || '1000'));
        const token = urlObj.searchParams.get('continuation-token') || '';
        const startIndex = token ? Number(token) : 0;

        const matching = [...store.entries()]
          .filter(([k]) => {
            if (prefix && !k.startsWith(prefix)) return false;
            const rel = prefix ? k.slice(prefix.length) : k;
            if (delimiter && rel.includes(delimiter)) return false;
            return rel.length > 0;
          })
          .sort((a, b) => a[0].localeCompare(b[0]));

        const slice = matching.slice(startIndex, startIndex + maxKeys);
        const isTruncated = startIndex + maxKeys < matching.length;
        const nextToken = isTruncated ? String(startIndex + maxKeys) : '';

        const contentsXml = slice
          .map(
            ([k, entry]) =>
              `<Contents><Key>${xmlEscape(k)}</Key><LastModified>${entry.lastModified}</LastModified><ETag>"${entry.etag}"</ETag><Size>${entry.data.length}</Size></Contents>`,
          )
          .join('');
        const xml =
          `<?xml version="1.0" encoding="UTF-8"?>` +
          `<ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">` +
          `<Name>${xmlEscape(expectedBucket)}</Name>` +
          `<Prefix>${xmlEscape(prefix)}</Prefix>` +
          `<IsTruncated>${isTruncated ? 'true' : 'false'}</IsTruncated>` +
          (isTruncated ? `<NextContinuationToken>${nextToken}</NextContinuationToken>` : '') +
          contentsXml +
          `</ListBucketResult>`;
        res.writeHead(200, { 'Content-Type': 'application/xml' });
        res.end(xml);
        return;
      }

      if (method === 'PUT' && key) {
        const etag = crypto.createHash('md5').update(body).digest('hex');
        store.set(key, {
          data: body,
          etag,
          lastModified: new Date().toISOString(),
        });
        res.writeHead(200, { ETag: `"${etag}"` });
        res.end();
        return;
      }

      if (method === 'GET' && key) {
        const entry = store.get(key);
        if (!entry) return sendXmlError(res, 404, 'NoSuchKey', 'Key not found');
        res.writeHead(200, { ETag: `"${entry.etag}"`, 'Content-Length': String(entry.data.length) });
        res.end(entry.data);
        return;
      }

      if (method === 'DELETE' && key) {
        store.delete(key);
        res.writeHead(204);
        res.end();
        return;
      }

      sendXmlError(res, 405, 'MethodNotAllowed', 'Method not allowed');
    });
  });

  return new Promise((resolve) => {
    server.listen(0, '127.0.0.1', () => {
      const addr = server.address();
      resolve({
        endpoint: `http://127.0.0.1:${addr.port}`,
        store,
        setRequiredUserAgent: (ua) => {
          requiredUserAgent = ua;
        },
        close: () => new Promise((r) => server.close(() => r())),
      });
    });
  });
}

function findCli() {
  const idx = process.argv.indexOf('--cli');
  if (idx > 0 && process.argv[idx + 1]) return process.argv[idx + 1];
  const ext = process.platform === 'win32' ? '.exe' : '';
  const debugBin = path.join(ROOT, 'core', 'target', 'debug', `yuyue${ext}`);
  if (fs.existsSync(debugBin)) return debugBin;
  const releaseBin = path.join(ROOT, 'core', 'target', 'release', `yuyue${ext}`);
  if (fs.existsSync(releaseBin)) return releaseBin;
  console.log('Building yuyue-cli...');
  const build = spawnSync('cargo', ['build', '-p', 'yuyue-cli', '--locked'], {
    cwd: path.join(ROOT, 'core'),
    stdio: 'inherit',
  });
  assert.equal(build.status, 0, 'cargo build -p yuyue-cli failed');
  return debugBin;
}

function cli(bin, args, input = undefined) {
  return execFileSync(bin, args, {
    encoding: 'utf8',
    input,
    maxBuffer: 20 * 1024 * 1024,
  });
}

function s3Tool(bin, payload) {
  return JSON.parse(cli(bin, ['s3-tool'], JSON.stringify(payload)));
}

async function sendSigned(signed, body = undefined) {
  const res = await fetch(signed.url, {
    method: signed.method,
    headers: signed.headers,
    body,
  });
  const buf = Buffer.from(await res.arrayBuffer());
  return { status: res.status, body: buf };
}

async function s3ListAll(bin, config, maxKeys = 1000) {
  const items = new Map();
  let token = null;
  for (let i = 0; i < 100; i++) {
    const signed = s3Tool(bin, {
      op: 'sign_list',
      config,
      continuation_token: token,
      max_keys: maxKeys,
    });
    const res = await sendSigned(signed);
    assert.equal(res.status, 200, `ListObjectsV2 failed (${res.status}): ${res.body.toString()}`);
    const page = s3Tool(bin, {
      op: 'parse_list',
      xml: res.body.toString('utf8'),
      prefix: config.prefix,
    });
    for (const item of page.items) items.set(item.name, item.tag);
    if (!page.next_continuation_token || page.next_continuation_token === token) break;
    token = page.next_continuation_token;
  }
  return items;
}

async function s3PutBytes(bin, config, name, data) {
  const buf = Buffer.isBuffer(data) ? data : Buffer.from(data, 'utf8');
  const signed = s3Tool(bin, {
    op: 'sign_object',
    config,
    method: 'PUT',
    name,
    payload_sha256_hex: sha256Hex(buf),
  });
  const res = await sendSigned(signed, buf);
  assert.equal(res.status, 200, `PUT ${name} failed (${res.status}): ${res.body.toString()}`);
}

async function s3GetBytes(bin, config, name) {
  const signed = s3Tool(bin, {
    op: 'sign_object',
    config,
    method: 'GET',
    name,
    payload_sha256_hex: '',
  });
  const res = await sendSigned(signed);
  assert.equal(res.status, 200, `GET ${name} failed (${res.status}): ${res.body.toString()}`);
  return res.body;
}

async function syncDevice(bin, libDir, deviceId, config, bookFilePath = null) {
  const remote = await s3ListAll(bin, config);
  const mine = `${deviceId}.yuyue-sync.json`;

  // Pull peers
  for (const [name] of remote) {
    if (!name.endsWith('.yuyue-sync.json') || name === mine) continue;
    const bytes = await s3GetBytes(bin, config, name);
    const tmp = path.join(libDir, `.in-${name}`);
    fs.writeFileSync(tmp, bytes);
    cli(bin, ['import-changes', libDir, tmp]);
    fs.unlinkSync(tmp);
  }

  // Push own op log
  const exported = cli(bin, ['export', libDir]);
  await s3PutBytes(bin, config, mine, exported);

  // Upload book file if present locally and missing remotely
  if (bookFilePath) {
    const listed = cli(bin, ['list', libDir]);
    const idMatch = /^([0-9a-f]{16,})\s+/m.exec(listed);
    if (idMatch) {
      const bookId = idMatch[1];
      const bookObj = `${bookId}.book.epub`;
      if (!remote.has(bookObj)) {
        const { sha256 } = s3Tool(bin, { op: 'sha256_file', path: bookFilePath });
        const bytes = fs.readFileSync(bookFilePath);
        assert.equal(sha256, sha256Hex(bytes));
        await s3PutBytes(bin, config, bookObj, bytes);
      }
    }
  } else {
    // Download remote book file if library doesn't have it yet
    for (const [name] of remote) {
      if (!name.includes('.book.')) continue;
      const tmpBook = path.join(libDir, 'downloaded.epub');
      fs.writeFileSync(tmpBook, await s3GetBytes(bin, config, name));
      cli(bin, ['import', libDir, tmpBook]);
      fs.unlinkSync(tmpBook);
    }
  }
}

async function main() {
  const bin = findCli();
  assert.ok(fs.existsSync(FIXTURE_EPUB), `missing fixture ${FIXTURE_EPUB}`);

  const s3 = await startS3Server(BUCKET, ACCESS_KEY, SECRET_KEY);
  const work = fs.mkdtempSync(path.join(os.tmpdir(), 'yuyue-s3-e2e-'));
  const libA = path.join(work, 'devA');
  const libB = path.join(work, 'devB');
  fs.mkdirSync(libA, { recursive: true });
  fs.mkdirSync(libB, { recursive: true });

  const config = {
    endpoint: s3.endpoint,
    bucket: BUCKET,
    access_key_id: ACCESS_KEY,
    secret_access_key: SECRET_KEY,
    region: REGION,
    prefix: PREFIX,
    addressing: 'auto',
  };

  try {
    // 1. s3.sigv4_auth_and_pagination
    const badCfg = { ...config, secret_access_key: 'wrong-secret' };
    const badSigned = s3Tool(bin, { op: 'sign_list', config: badCfg, max_keys: 1 });
    const badRes = await sendSigned(badSigned);
    assert.equal(badRes.status, 403);
    assert.ok(badRes.body.toString('utf8').includes('SignatureDoesNotMatch'));

    await s3PutBytes(bin, config, 'probe-1.txt', 'one');
    await s3PutBytes(bin, config, 'probe-2.txt', 'two');
    await s3PutBytes(bin, config, 'probe-3.txt', 'three');
    const paginated = await s3ListAll(bin, config, 1);
    assert.equal(paginated.size, 3, 'ListObjectsV2 pagination with max-keys=1 must return all 3 objects');
    for (const name of ['probe-1.txt', 'probe-2.txt', 'probe-3.txt']) {
      const del = s3Tool(bin, { op: 'sign_object', config, method: 'DELETE', name, payload_sha256_hex: '' });
      const r = await sendSigned(del);
      assert.equal(r.status, 204);
    }
    console.log('✓ s3.sigv4_auth_and_pagination');

    // 2. s3.custom_user_agent
    s3.setRequiredUserAgent('S3Drive/1.0');
    const defaultUaReq = s3Tool(bin, { op: 'sign_list', config, max_keys: 1 });
    assert.equal(defaultUaReq.headers['User-Agent'], 'Yuyue/1.0');
    const rejectedUaRes = await sendSigned(defaultUaReq);
    assert.equal(rejectedUaRes.status, 401, 'Gateway requiring S3Drive/1.0 must reject default User-Agent with 401');

    const customUaCfg = { ...config, user_agent: 'S3Drive/1.0' };
    const customUaReq = s3Tool(bin, { op: 'sign_list', config: customUaCfg, max_keys: 1 });
    assert.equal(customUaReq.headers['User-Agent'], 'S3Drive/1.0');
    const acceptedUaRes = await sendSigned(customUaReq);
    assert.equal(acceptedUaRes.status, 200, 'Custom User-Agent must pass strict gateway whitelist');
    await s3PutBytes(bin, customUaCfg, 'ua-probe.txt', 'ok');
    assert.equal((await s3GetBytes(bin, customUaCfg, 'ua-probe.txt')).toString('utf8'), 'ok');
    const delUaProbe = s3Tool(bin, { op: 'sign_object', config: customUaCfg, method: 'DELETE', name: 'ua-probe.txt', payload_sha256_hex: '' });
    assert.equal((await sendSigned(delUaProbe)).status, 204);
    s3.setRequiredUserAgent(null);
    console.log('✓ s3.custom_user_agent');

    // 3. s3.bidirectional_sync
    cli(bin, ['--device', 'MacBook', '--platform', 'macos', 'import', libA, FIXTURE_EPUB]);
    const listA = cli(bin, ['list', libA]);
    const bookId = /^([0-9a-f]{16,})\s+/m.exec(listA)?.[1];
    assert.ok(bookId, 'Device A should have imported book');
    cli(bin, ['progress', libA, bookId, '1', '5']);
    cli(bin, ['word', libA, bookId, '1', '5', 'resilient', 'rɪˈzɪljənt', '有韧性的', 'A resilient sync protocol.']);

    await syncDevice(bin, libA, 'devA', config, FIXTURE_EPUB);
    await syncDevice(bin, libB, 'devB', config, null);

    const listB = cli(bin, ['list', libB]);
    assert.ok(listB.includes(bookId), 'Device B must receive synced book via S3');
    const wordsB = cli(bin, ['words', libB]);
    assert.ok(wordsB.includes('resilient'), 'Device B must receive synced vocabulary via S3');
    console.log('✓ s3.bidirectional_sync');

    // 3. s3.idempotent_reconvergence
    cli(bin, ['word', libB, bookId, '1', '6', 'idempotent', '-', '幂等的', 'Sync is idempotent.']);
    await syncDevice(bin, libB, 'devB', config, null);
    await syncDevice(bin, libA, 'devA', config, null);
    const wordsA = cli(bin, ['words', libA]);
    assert.ok(wordsA.includes('resilient') && wordsA.includes('idempotent'), 'Both devices must converge on both words');

    // Repeat sync must be idempotent
    const beforeCount = s3.store.size;
    await syncDevice(bin, libA, 'devA', config, null);
    await syncDevice(bin, libB, 'devB', config, null);
    assert.equal(s3.store.size, beforeCount);
    console.log('✓ s3.idempotent_reconvergence');
  } finally {
    await s3.close();
    fs.rmSync(work, { recursive: true, force: true });
  }
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
