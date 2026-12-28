#!/usr/bin/env node
// Receives screenshots from the phone over your own Wi-Fi and keeps a checked copy. No packages, no cloud.
// Rule for the whole file: say "copied" only after reading the saved file back from disk and matching its hash.
import { createServer } from 'node:https';
import { createHash, createHmac, randomBytes, randomInt, timingSafeEqual, X509Certificate } from 'node:crypto';
import { execFileSync } from 'node:child_process';
import { copyFileSync, createReadStream, createWriteStream, existsSync, mkdirSync, readFileSync, renameSync, rmSync, writeFileSync, appendFileSync, statSync, statfsSync } from 'node:fs';
import { pipeline } from 'node:stream/promises';
import { homedir, hostname, networkInterfaces } from 'node:os';
import { dirname, join, relative, resolve, sep } from 'node:path';
import { fileURLToPath } from 'node:url';

const MAX_IMAGE = 40e6;
const MAX_JSON = 20e6;
const ALPHABET = 'abcdefghjkmnpqrstuvwxyz23456789';
export const newCode = () => Array.from({ length: 12 }, () => ALPHABET[randomInt(ALPHABET.length)]).join('');
const save = (path, text) => {
  writeFileSync(`${path}.tmp`, text, { flush: true });
  renameSync(`${path}.tmp`, path);
};
/** Reads a JSON file, or its backup if a power cut damaged it. The good one becomes the new backup. */
const load = (path, empty) => {
  for (const p of [path, `${path}.bak`]) {
    if (!existsSync(p)) continue;
    try {
      const data = JSON.parse(readFileSync(p, 'utf8'));
      if (p === path) copyFileSync(p, `${path}.bak`);
      return data;
    } catch {
      copyFileSync(p, `${p}.damaged`);
    }
  }
  return empty;
};
const failure = (status, message) => Object.assign(new Error(message), { status });
const hashes = async (path) => {
  const sha1 = createHash('sha1');
  const sha256 = createHash('sha256');
  let size = 0;
  for await (const part of createReadStream(path)) {
    sha1.update(part);
    sha256.update(part);
    size += part.length;
  }
  return { sha1: sha1.digest('hex'), sha256: sha256.digest('hex'), size };
};
const same = (a, b) => {
  const [x, y] = [a, b].map((s) => createHash('sha256').update(String(s)).digest());
  return timingSafeEqual(x, y);
};
/** Both sides prove they know the code and see the same certificate, so nobody can sit in between. */
export const proof = (code, who, fingerprint) => createHmac('sha256', code).update(`${who}|${fingerprint}`).digest('hex');

function certificate(dir) {
  const key = join(dir, 'key.pem');
  const cert = join(dir, 'cert.pem');
  if (!existsSync(key) || !existsSync(cert)) {
    const tool = ['C:/Program Files/Git/usr/bin/openssl.exe', 'C:/Program Files/Git/mingw64/bin/openssl.exe'].find(existsSync) ?? 'openssl';
    try {
      execFileSync(tool, ['req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-keyout', key, '-out', cert, '-days', '3650', '-subj', '/CN=screenshot-triage'], { stdio: 'pipe', env: { ...process.env, MSYS_NO_PATHCONV: '1' } });
    } catch (e) {
      throw new Error(`Could not make the security certificate. Install Git for Windows, which includes openssl. (${e.message.split('\n')[0]})`);
    }
  }
  return { key: readFileSync(key), cert: readFileSync(cert), fingerprint: createHash('sha256').update(new X509Certificate(readFileSync(cert)).raw).digest('hex') };
}

export async function start({ out, port = 8765, inbox, minFree = 2e9, code = newCode(), log = console.log, now = () => new Date() }) {
  out = resolve(out);
  const priv = join(out, '.private');
  mkdirSync(priv, { recursive: true });
  const tls = certificate(priv);
  const tokenFile = join(priv, 'phones.json'); // only hashes of the phone keys
  const phones = load(tokenFile, []);
  const catalogFile = join(out, 'catalog.json');
  // The shape the file-ledger project needs: files by content hash, each with its places and whether the copy was checked.
  const catalog = load(catalogFile, { version: 1, nodes: {}, files: {} });
  const bySha1 = new Map(Object.entries(catalog.files).map(([sha256, f]) => [f.sha1, sha256]));
  const audit = (what) => appendFileSync(join(out, 'history.jsonl'), `${JSON.stringify({ at: now().toISOString(), ...what })}\n`);
  const place = (f, node) => f.places.find((p) => p.node === node);
  const setPlace = (f, node, fields) => {
    const p = place(f, node);
    p ? Object.assign(p, fields) : f.places.push({ node, ...fields });
  };
  let dirty = false;
  const flush = () => {
    if (dirty) save(catalogFile, `${JSON.stringify(catalog, null, 1)}\n`);
    dirty = false;
  };
  const wrong = new Map(); // wrong codes, counted for each address so a stranger cannot lock you out

  /** Reads the copy again from disk. Anything but a perfect match is "not copied". */
  const check = async (sha1) => {
    const f = catalog.files[bySha1.get(sha1)];
    const p = f && place(f, 'laptop');
    if (!p) return false;
    const full = resolve(out, p.path);
    const ok = existsSync(full) && (await hashes(full)).sha1 === sha1;
    Object.assign(p, { state: ok ? 'checked' : 'missing', checkedAt: now().toISOString() });
    dirty = true;
    return ok;
  };

  const body = async (req, max) => {
    const parts = [];
    let n = 0;
    for await (const p of req) {
      if ((n += p.length) > max) throw failure(413, 'Too big.');
      parts.push(p);
    }
    try {
      return Object(JSON.parse(Buffer.concat(parts).toString('utf8')));
    } catch {
      throw failure(400, 'Bad request.');
    }
  };
  const shaList = (x) => {
    if (!Array.isArray(x) || x.length > 50000 || !x.every((s) => /^[0-9a-f]{40}$/.test(s))) throw failure(400, 'Bad request.');
    return x;
  };

  const receive = async (req) => {
    const tmp = join(priv, `${randomBytes(8).toString('hex')}.part`);
    try {
      let n = 0;
      await pipeline(req, async function* (parts) {
        for await (const p of parts) {
          if ((n += p.length) > MAX_IMAGE) throw failure(413, 'Image too big.');
          yield p;
        }
      }, createWriteStream(tmp, { flush: true }));
      return tmp;
    } catch (e) {
      rmSync(tmp, { force: true });
      throw e;
    }
  };

  const routes = {
    'POST /pair': async ({ proof: p, name }, url, from) => {
      if ((wrong.get(from) ?? 0) >= 5) return [429, { error: 'Too many wrong codes. Restart the laptop program for a new code.' }];
      if (!same(p, proof(code, 'phone', tls.fingerprint))) {
        wrong.set(from, (wrong.get(from) ?? 0) + 1);
        return [403, { error: 'Wrong code.' }];
      }
      const token = randomBytes(32).toString('hex');
      phones.push({ name: String(name ?? 'phone').slice(0, 40), hash: createHash('sha256').update(token).digest('hex'), since: now().toISOString() });
      save(tokenFile, JSON.stringify(phones));
      const answer = proof(code, 'laptop', tls.fingerprint); // needs the code itself, which a stranger on the Wi-Fi never sees
      code = newCode(); // each code works once
      log('Phone connected.');
      return [200, { token, proof: answer }];
    },
    // Which of these are already here? Quick answer, for deciding what to send.
    'POST /have': async ({ shas }) => {
      const here = (s) => {
        const f = catalog.files[bySha1.get(s)];
        const p = f && place(f, 'laptop');
        if (p?.state !== 'checked') return false;
        // Changed size, or written to since it was checked: ask for it again, which repairs it.
        const now = statSync(resolve(out, p.path), { throwIfNoEntry: false });
        return Boolean(now) && now.size === f.size && now.mtimeMs <= Date.parse(p.checkedAt) + 2000;
      };
      return [200, { have: shaList(shas).filter(here) }];
    },
    // Slow and careful: asked right before the phone lets go of its own copy.
    'POST /check': async ({ shas }) => {
      const ok = [];
      for (const s of shaList(shas)) if (await check(s)) ok.push(s);
      flush();
      return [200, { ok }];
    },
    'POST /shot': async (tmp, url) => {
      const sha1 = url.searchParams.get('sha') ?? '';
      const bucket = url.searchParams.get('bucket') ?? '';
      const taken = new Date(Number(url.searchParams.get('created')) * 1000);
      if (!/^[0-9a-f]{40}$/.test(sha1) || !['keep', 'maybe'].includes(bucket) || Number.isNaN(+taken)) return [400, { error: 'Bad request.' }];
      if (await check(sha1)) {
        flush();
        return [200, { copied: true }];
      }
      {
        const h = await hashes(tmp);
        if (h.sha1 !== sha1) return [422, { error: 'The copy did not match. Nothing was saved.' }];
        const type = readFileSync(tmp).subarray(0, 12);
        const ext = type[0] === 0x89 ? 'png' : type[0] === 0xff ? 'jpg' : type.subarray(8, 12).toString() === 'WEBP' ? 'webp' : 'img';
        const folder = join(out, bucket === 'keep' ? 'Keep' : 'Maybe', taken.toISOString().slice(0, 7));
        mkdirSync(folder, { recursive: true });
        const path = join(folder, `${taken.toISOString().slice(0, 19).replace(/[:T]/g, '-')}_${sha1.slice(0, 8)}.${ext}`);
        renameSync(tmp, path);
        const f = (catalog.files[h.sha256] ??= { sha1, size: h.size, taken: taken.toISOString(), places: [] });
        setPlace(f, 'laptop', { path: relative(out, path).split(sep).join('/'), state: 'checked', checkedAt: now().toISOString() });
        setPlace(f, 'phone', { state: 'present' });
        bySha1.set(sha1, h.sha256);
        dirty = true;
        flush();
        audit({ did: 'copied', sha256: h.sha256 });
        return [200, { copied: true }];
      }
    },
    // The list for reading on the laptop, and what the phone has put in its bin.
    'POST /list': async ({ items, binned = [] }) => {
      if (!Array.isArray(items)) return [400, { error: 'Bad request.' }];
      for (const s of shaList(binned)) {
        const f = catalog.files[bySha1.get(s)];
        if (!f || place(f, 'phone')?.state === 'in bin') continue;
        setPlace(f, 'phone', { state: 'in bin', since: now().toISOString() });
        audit({ did: 'phone moved its copy to the bin', sha256: bySha1.get(s) });
      }
      catalog.nodes = { laptop: { type: 'pc', name: hostname(), lastSeen: now().toISOString() }, phone: { type: 'phone', lastSeen: now().toISOString() } };
      dirty = true;
      flush();
      const cell = (v) => {
        const s = String(v ?? '').slice(0, 500);
        return `"${(/^[=+\-@\t\r]/.test(s) ? `'${s}` : s).replace(/"/g, '""')}"`; // stops Excel running text as a formula
      };
      const file = (i) => {
        const f = catalog.files[bySha1.get(i.sha)];
        return f ? place(f, 'laptop')?.path : '';
      };
      const rows = items.map((i) => [i.due, i.title, i.link, i.warnings, i.mark, i.bucket, file(i)].map(cell).join(','));
      const table = join(out, 'Opportunities.csv');
      const text = `\ufeffdeadline,title,link,check first,mark,pile,picture\r\n${rows.join('\r\n')}\r\n`;
      try {
        save(table, text);
      } catch {
        rmSync(`${table}.tmp`, { force: true });
        return [200, { saved: 0, note: 'Opportunities.csv is open on the laptop. Close it and copy again to refresh it.' }]; // Excel locks the file
      }
      return [200, { saved: items.length }];
    },
    // Links from social-link-aggregator, so saved Reels show up on the phone too.
    'GET /links': async () => {
      if (!inbox || !existsSync(inbox)) return [200, { links: [] }];
      const { items } = JSON.parse(readFileSync(inbox, 'utf8'));
      const pick = items.filter((i) => i.status !== 'done' && (i.deadline || i.opportunity || i.commentWord));
      return [200, { links: pick.slice(0, 5000).map((i) => ({ url: i.url, title: i.note || i.creator || i.url, due: i.deadline, comment: i.commentWord, warnings: i.warnings })) }];
    },
  };

  // Uploads are received side by side, so a slow or hostile one holds up nobody.
  // The work on the catalog then happens one at a time.
  let queue = Promise.resolve();
  const inTurn = (work) => (queue = queue.then(work, work));
  const answer = async (req) => {
    if (!URL.canParse(req.url, 'https://laptop')) throw failure(400, 'Bad request.');
    const url = new URL(req.url, 'https://laptop');
    const name = `${req.method} ${url.pathname}`;
    const from = req.socket.remoteAddress;
    if (name === 'POST /pair') {
      const slow = setTimeout(() => req.destroy(), 10_000);
      const data = await body(req, 2000).finally(() => clearTimeout(slow));
      return routes[name](data, url, from);
    }
    const token = createHash('sha256').update((req.headers.authorization ?? '').replace(/^Bearer /, '')).digest('hex');
    if (!phones.some((p) => same(p.hash, token))) return [401, { error: 'Connect the phone again.' }];
    if (!Object.hasOwn(routes, name)) return [404, { error: 'Not found.' }];
    if (name !== 'POST /shot') {
      const data = req.method === 'POST' ? await body(req, MAX_JSON) : {};
      return inTurn(() => routes[name](data, url));
    }
    const size = Number(req.headers['content-length'] ?? 0);
    if (size > MAX_IMAGE) return [413, { error: 'Image too big.' }];
    const disk = statfsSync(out);
    if (disk.bavail * disk.bsize - size < minFree) return [507, { error: 'The laptop drive is nearly full. Free some space, or choose another drive with --out.' }];
    const tmp = await receive(req);
    try {
      return await inTurn(() => routes[name](tmp, url));
    } finally {
      rmSync(tmp, { force: true });
    }
  };
  const server = createServer({ key: tls.key, cert: tls.cert }, (req, res) => {
    const reply = ([status, data]) => {
      if (res.headersSent || res.destroyed) return;
      res.writeHead(status, { 'content-type': 'application/json', ...(status >= 400 ? { connection: 'close' } : {}) });
      res.end(JSON.stringify(data));
    };
    answer(req).then(reply, (e) => {
      if (!e.status && !req.destroyed) log(`Problem: ${e.message}`);
      reply([e.status ?? 500, { error: e.status ? e.message : 'The laptop could not do that. See its window.' }]);
    });
  });
  server.requestTimeout = 120_000;
  await new Promise((ok, no) => server.once('error', no).listen(port, '0.0.0.0', ok));
  return { server, port: server.address().port, fingerprint: tls.fingerprint, code: () => code, close: () => new Promise((r) => { server.close(r); server.closeAllConnections(); }) };
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const arg = (n) => (process.argv.includes(n) ? process.argv[process.argv.indexOf(n) + 1] : undefined);
  const here = dirname(fileURLToPath(import.meta.url));
  const out = arg('--out') ?? join(homedir(), 'Pictures', 'Screenshot Triage');
  try {
    const s = await start({ out, port: Number(arg('--port') ?? 8765), inbox: arg('--inbox') ?? join(here, '..', '..', 'social-link-aggregator', 'data', 'inbox.json') });
    const addresses = Object.values(networkInterfaces()).flat().filter((a) => a.family === 'IPv4' && !a.internal).map((a) => a.address);
    console.log(`Ready. Pictures go to: ${resolve(out)}\n\nOn the phone: Screenshot Triage > Laptop.\n  Address: ${addresses.map((a) => `${a}:${s.port}`).join('  or  ') || 'no network found'}\n  Code:    ${s.code().match(/.{4}/g).join('-')}\n\nThe code is only needed the first time. Keep this window open while copying. Ctrl+C stops it.`);
  } catch (e) {
    console.error(e.code === 'EADDRINUSE' ? 'It is already running in another window.' : `Stopped: ${e.message}`);
    process.exitCode = 1;
  }
}
