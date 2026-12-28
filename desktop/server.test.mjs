import test from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { request } from 'node:https';
import { connect } from 'node:tls';
import { mkdtempSync, readFileSync, writeFileSync, rmSync, existsSync, readdirSync, utimesSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { start, proof } from './server.mjs';

const sha = (b) => createHash('sha1').update(b).digest('hex');
const PNG = Buffer.concat([Buffer.from([0x89, 0x50, 0x4e, 0x47]), Buffer.from('picture one')]);
const taken = Date.UTC(2026, 11, 28, 9) / 1000;

async function world(fn, options = {}) {
  const out = mkdtempSync(join(tmpdir(), 'st-'));
  let s = await start({ out, port: 0, minFree: 0, log: () => {}, ...options });
  let token = '';
  const call = (method, path, body, auth = token) => new Promise((ok, no) => {
    const data = Buffer.isBuffer(body) ? body : body === undefined ? undefined : JSON.stringify(body);
    const r = request({ host: '127.0.0.1', port: s.port, method, path, rejectUnauthorized: false, agent: false, headers: { authorization: `Bearer ${auth}`, ...(data ? { 'content-length': Buffer.byteLength(data) } : {}) } }, (res) => {
      let t = '';
      res.on('data', (d) => (t += d)).on('end', () => ok({ status: res.statusCode, ...JSON.parse(t) }));
    });
    r.on('error', no);
    r.end(data);
  });
  const pair = async (code = s.code()) => {
    const p = proof(code, 'phone', s.fingerprint);
    const r = await call('POST', '/pair', { proof: p });
    if (r.token) token = r.token;
    return r;
  };
  const send = (bytes, name = sha(bytes), bucket = 'keep') => call('POST', `/shot?sha=${name}&bucket=${bucket}&created=${taken}`, bytes);
  const catalog = () => JSON.parse(readFileSync(join(out, 'catalog.json'), 'utf8'));
  const restart = async () => { await s.close(); s = await start({ out, port: 0, minFree: 0, log: () => {}, ...options }); };
  try {
    await fn({ out, call, pair, send, catalog, restart, server: () => s });
  } finally {
    await s.close();
    rmSync(out, { recursive: true, force: true });
  }
}
const onlyPicture = (out, c) => join(out, Object.values(c.files)[0].places.find((p) => p.node === 'laptop').path);

test('nothing works before pairing, and a code works once', () => world(async ({ call, pair, send, server }) => {
  assert.equal((await send(PNG)).status, 401);
  assert.equal((await call('GET', '/links')).status, 401);
  const code = server().code();
  const r = await pair(code);
  assert.equal(r.proof, proof(code, 'laptop', server().fingerprint));
  assert.equal((await pair(code)).status, 403);
}));
test('guessing codes is stopped', () => world(async ({ pair }) => {
  for (let k = 0; k < 5; k++) assert.equal((await pair('wrong')).status, 403);
  assert.equal((await pair()).status, 429);
}));
test('a picture is saved, checked, and still known after a restart', () => world(async ({ out, call, pair, send, catalog, restart }) => {
  await pair();
  assert.equal((await send(PNG)).copied, true);
  assert.deepEqual(readFileSync(onlyPicture(out, catalog())), PNG);
  assert.match(onlyPicture(out, catalog()).replaceAll('\\', '/'), /Keep\/2026-12\/2026-12-28-09-00-00_\w{8}\.png$/);
  await restart();
  assert.deepEqual((await call('POST', '/have', { shas: [sha(PNG), sha('x')] })).have, [sha(PNG)]);
  assert.deepEqual((await call('POST', '/check', { shas: [sha(PNG)] })).ok, [sha(PNG)]);
}));
test('a damaged upload is refused and leaves nothing behind', () => world(async ({ out, pair, send }) => {
  await pair();
  assert.equal((await send(PNG, sha('something else'))).status, 422);
  assert.equal(existsSync(join(out, 'Keep')), false);
  assert.deepEqual(readdirSync(join(out, '.private')).filter((f) => f.endsWith('.part')), []);
}));
test('a changed or deleted laptop copy is never called safe', () => world(async ({ out, call, pair, send, catalog }) => {
  await pair();
  await send(PNG);
  const path = onlyPicture(out, catalog());
  writeFileSync(path, 'changed');
  assert.deepEqual((await call('POST', '/check', { shas: [sha(PNG)] })).ok, []);
  assert.deepEqual((await call('POST', '/have', { shas: [sha(PNG)] })).have, []);
  await send(PNG); // sending again repairs it
  assert.deepEqual((await call('POST', '/check', { shas: [sha(PNG)] })).ok, [sha(PNG)]);
  rmSync(path);
  assert.deepEqual((await call('POST', '/check', { shas: [sha(PNG)] })).ok, []);
}));
test('a damaged laptop copy is asked for again', () => world(async ({ out, call, pair, send, catalog }) => {
  await pair();
  await send(PNG);
  const path = onlyPicture(out, catalog());
  const have = async () => (await call('POST', '/have', { shas: [sha(PNG)] })).have.length;
  assert.equal(await have(), 1);
  writeFileSync(path, 'short');
  assert.equal(await have(), 0);
  writeFileSync(path, Buffer.alloc(PNG.length)); // same size, written later
  utimesSync(path, new Date(), new Date(Date.now() + 60_000));
  assert.equal(await have(), 0);
  await send(PNG);
  assert.equal(await have(), 1);
}));
test('private and tossed pictures are refused', () => world(async ({ pair, send }) => {
  await pair();
  for (const b of ['private', 'toss', '../x']) assert.equal((await send(PNG, sha(PNG), encodeURIComponent(b))).status, 400);
}));
test('a nearly full drive stops the copy', () => world(async ({ pair, send }) => {
  await pair();
  assert.equal((await send(PNG)).status, 507);
}, { minFree: 1e18 }));
test('the list and the bin reach the catalog, and formulas cannot run', () => world(async ({ out, call, pair, send, catalog }) => {
  await pair();
  await send(PNG);
  await call('POST', '/list', { items: [{ title: '=HYPERLINK("x")', due: '2027-01-05', sha: sha(PNG), bucket: 'keep' }], binned: [sha(PNG)] });
  assert.match(readFileSync(join(out, 'Opportunities.csv'), 'utf8'), /"2027-01-05","'=HYPERLINK\(""x""\)".*"Keep\/2026-12\//);
  const f = Object.values(catalog().files)[0];
  assert.deepEqual(f.places.map((p) => [p.node, p.state]), [['laptop', 'checked'], ['phone', 'in bin']]);
  assert.equal((await call('POST', '/list', { items: 5 })).status, 400);
  assert.equal((await call('POST', '/have', { shas: ['../../x'] })).status, 400);
}));
test('a broken or stalled request from a stranger stops nothing', () => world(async ({ call, pair, send, server }) => {
  await pair();
  const raw = (text) => { const c = connect({ host: '127.0.0.1', port: server().port, rejectUnauthorized: false }, () => c.write(text)); c.on('error', () => {}); return c; };
  const open = [raw('GET // HTTP/1.1\r\nHost: x\r\n\r\n'), raw('POST /pair HTTP/1.1\r\nHost: x\r\nContent-Length: 100\r\n\r\n{')];
  await new Promise((r) => setTimeout(r, 300));
  const t = Date.now();
  assert.equal((await send(PNG)).copied, true);
  assert.ok(Date.now() - t < 3000);
  assert.equal((await call('GET', '/constructor')).status, 404);
  for (const c of open) c.destroy();
}));
test('a catalog damaged by a power cut is restored from its backup', () => world(async ({ out, call, pair, send, restart }) => {
  await pair();
  await send(PNG);
  await restart(); // a good start makes the backup
  for (const f of ['catalog.json', '.private/phones.json']) writeFileSync(join(out, f), '');
  await restart();
  assert.deepEqual((await call('POST', '/check', { shas: [sha(PNG)] })).ok, [sha(PNG)]);
}));
test('two uploads at once both reach the catalog', () => world(async ({ call, pair, send }) => {
  await pair();
  const many = Array.from({ length: 6 }, (_, k) => Buffer.concat([PNG, Buffer.from([k])]));
  await Promise.all(many.map((b) => send(b)));
  assert.equal((await call('POST', '/check', { shas: many.map(sha) })).ok.length, 6);
}));
test('links from the Instagram tool are passed on', () => {
  const dir = mkdtempSync(join(tmpdir(), 'st-in-'));
  const inbox = join(dir, 'inbox.json');
  writeFileSync(inbox, JSON.stringify({ items: [{ url: 'https://example.org/a', note: 'Bursary', deadline: '2027-01-05', warnings: [], status: 'new' }, { url: 'https://example.org/b', status: 'new' }] }));
  return world(async ({ call, pair }) => {
    await pair();
    assert.deepEqual((await call('GET', '/links')).links, [{ url: 'https://example.org/a', title: 'Bursary', due: '2027-01-05', warnings: [] }]);
  }, { inbox }).finally(() => rmSync(dir, { recursive: true, force: true }));
});
