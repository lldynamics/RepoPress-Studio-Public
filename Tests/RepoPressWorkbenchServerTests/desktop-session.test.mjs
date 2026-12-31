import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { mkdtemp, mkdir, readFile, rm, writeFile } from 'node:fs/promises';
import { createServer } from 'node:net';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createInterface } from 'node:readline';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

const entry = fileURLToPath(new URL('../../Sources/RepoPressWorkbenchServer/desktop/session.mjs', import.meta.url));

async function setup(t) {
  const root = await mkdtemp(join(tmpdir(), 'repopress-control-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  const folder = join(root, '文稿 space');
  await mkdir(folder);
  const file = join(folder, 'one.md');
  await writeFile(file, '# First\n');
  return { folder, file, data: join(root, 'state') };
}

async function launch(t, paths) {
  const child = spawn(process.execPath, [entry, paths.folder, paths.data]);
  const ended = once(child, 'close');
  t.after(async () => {
    if (child.exitCode === null && !child.signalCode) child.kill('SIGKILL');
    await ended;
  });
  const responses = createInterface({ input: child.stdout })[Symbol.asyncIterator]();
  async function link() {
    const { value } = await responses.next();
    assert.ok(/^http:\/\/127\.0\.0\.1:\d+\/#code=[0-9a-f]{64}$/u.test(value), 'expected a local link');
    return new URL(value);
  }
  const first = await link();
  const origin = first.origin;
  async function call(path, body = {}, token) {
    const headers = { origin, 'content-type': 'application/json' };
    if (token) headers.authorization = 'Bearer ' + token;
    const res = await fetch(origin + '/api/' + path, { method: 'POST', headers, body: JSON.stringify(body) });
    return { status: res.status, data: await res.json() };
  }
  const pair = url => call('pair', { code: url.hash.slice('#code='.length) });
  async function stop() {
    child.stdin.end();
    assert.deepEqual(await ended, [0, null]);
    await assert.rejects(fetch(origin), TypeError);
  }
  return { first, origin, call, pair, stop, reopen() { child.stdin.write('open\n'); return link(); } };
}

test('desktop serves the local web app shell without putting credentials into assets or launch metadata',
  { timeout: 20000 }, async t => {
    const app = await launch(t, await setup(t));
    const page = await (await fetch(app.origin)).text();
    assert.ok(page.includes('data-workbench-edition="desktop"'));
    assert.ok(page.includes('data-workbench-mode="full"'));
    const manifest = await (await fetch(app.origin + '/manifest.webmanifest')).json();
    assert.equal(manifest.name, 'RepoPress Studio');
    assert.equal(manifest.start_url, '/');
    assert.equal(manifest.display, 'standalone');
    assert.equal(manifest.share_target, undefined);
    assert.ok(manifest.icons.some(icon => icon.sizes === '256x256'));
    const worker = await (await fetch(app.origin + '/sw.js')).text();
    assert.ok(worker.includes('repopress-shell-'));
    for (const asset of [page, JSON.stringify(manifest), worker]) {
      assert.ok(!asset.includes(app.first.hash.slice('#code='.length)));
    }
    const res = await fetch(app.origin + '/api/pair', {
      method: 'POST', headers: { origin: 'https://example.org', 'content-type': 'application/json' },
      body: JSON.stringify({ code: app.first.hash.slice('#code='.length) })
    });
    assert.equal(res.status, 403);
    assert.equal((await app.pair(app.first)).status, 200);
    await app.stop();
  });

test('desktop control owns a private listener, issues one-use links and preserves edits across restart',
  { timeout: 20000 }, async t => {
    const paths = await setup(t);
    const a = await launch(t, paths);
    assert.equal((await a.call('list')).status, 401);
    const { data: { token }, status } = await a.pair(a.first);
    assert.equal(status, 200);
    assert.equal((await a.pair(a.first)).status, 401);
    const second = await a.reopen();
    assert.equal(second.origin, a.origin);
    assert.ok(second.hash !== a.first.hash);
    assert.equal((await a.pair(second)).status, 200);
    const list = (await a.call('list', {}, token)).data;
    assert.equal(list.capabilities.singlePublish, false);
    assert.equal(list.capabilities.publishAll, false);
    const id = list.drafts[0].id;
    const doc = (await a.call('open', { id }, token)).data;
    assert.equal((await a.call('save', { ...doc, body: '保留这次写作' }, token)).status, 200);
    await a.stop();
    assert.match(await readFile(paths.file, 'utf8'), /保留这次写作/u);
    const b = await launch(t, paths);
    assert.equal(b.origin, a.origin);
    assert.equal((await b.call('list', {}, token)).status, 401);
    const fresh = (await b.pair(b.first)).data.token;
    assert.match((await b.call('open', { id }, fresh)).data.body, /保留这次写作/u);
    await b.stop();
  });

test('desktop restart never connects to or stops the new owner of its old port',
  { timeout: 20000 }, async t => {
    const paths = await setup(t);
    const a = await launch(t, paths);
    await a.stop();
    let connections = 0;
    const other = createServer(socket => { connections++; socket.destroy(); });
    t.after(() => other.close());
    await once(other.listen(Number(a.first.port), '127.0.0.1'), 'listening');
    const b = await launch(t, paths);
    assert.notEqual(b.origin, a.origin);
    assert.equal((await b.pair(b.first)).status, 200);
    await b.stop();
    assert.ok(other.listening);
    assert.equal(connections, 0);
  });
