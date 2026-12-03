import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import { once } from 'node:events';
import { mkdtemp, mkdir, readFile, rm, symlink, writeFile, link } from 'node:fs/promises';
import { request } from 'node:http';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createInterface } from 'node:readline';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import { MarkdownStore } from '../../Sources/RepoPressWorkbenchServer/markdown-store.mjs';
import { createWorkbenchServer } from '../../Sources/RepoPressWorkbenchServer/server.mjs';

async function fixture(t) {
  const root = await mkdtemp(join(tmpdir(), 'repopress-standalone-test-'));
  t.after(() => rm(root, { recursive: true }));
  const content = join(root, 'articles');
  await mkdir(content);
  return { root, content };
}

async function listen(t, content, options = {}) {
  const app = createWorkbenchServer({ store: new MarkdownStore(content, 'Fixture site'), ...options });
  await once(app.listen(0), 'listening');
  t.after(() => app.server.listening ? app.close() : undefined);
  const origin = `http://127.0.0.1:${app.server.address().port}`;
  async function api(route, body = {}, token, overrides = {}) {
    const data = JSON.stringify(body);
    return new Promise((resolve, reject) => {
      const req = request(`${origin}/api/${route}`, {
        method: 'POST',
        headers: {
          origin, 'Content-Type': 'application/json', 'Content-Length': Buffer.byteLength(data),
          ...(token ? { Authorization: `Bearer ${token}` } : {}),
          ...overrides
        }
      }, async res => {
        try {
          const parts = [];
          for await (const part of res) parts.push(part);
          resolve({ status: res.statusCode, data: JSON.parse(Buffer.concat(parts)) });
        } catch (error) { reject(error); }
      });
      req.on('error', reject);
      req.end(data);
    });
  }
  async function pair() {
    const link = new URL(app.issuePairingLink({ local: true }));
    const code = new URLSearchParams(link.hash.slice(1)).get('code');
    const { status, data } = await api('pair', { code });
    assert.equal(status, 200);
    assert.match(data.token, /^[a-f0-9]{64}$/u);
    return { token: data.token, code };
  }
  return { app, api, pair, origin };
}

test('serves the shared workbench and restricts pairing and API calls to its own origin', async t => {
  const { content } = await fixture(t);
  const { app, api, pair, origin } = await listen(t, content);
  assert.equal(app.server.address().address, '127.0.0.1');
  const page = await fetch(origin);
  assert.equal(page.status, 200);
  assert.match(page.headers.get('content-security-policy'), /frame-ancestors 'none'/u);
  const html = await page.text();
  assert.match(html, /data-workbench-host="linux"/u);
  for (const match of html.matchAll(/(?:src|href)="(\/[^"]+)"/gu)) {
    const asset = await fetch(origin + match[1]);
    assert.equal(asset.status, 200, match[1]);
    await asset.arrayBuffer();
  }
  assert.equal((await api('list')).status, 401);
  const { token, code } = await pair();
  assert.equal((await api('pair', { code })).status, 401);
  assert.equal((await api('list', {}, token, { origin: 'https://unpaired.invalid' })).status, 403);
  const list = await api('list', {}, token);
  assert.deepEqual(list.data.areas, ['writing']);
  assert.equal((await api('save', {}, token, { 'x-repopress-site': 'old-site' })).status, 412);
  assert.equal((await api('publish/confirm', {}, token)).status, 404);
  assert.equal((await api('logout', {}, token)).status, 200);
  assert.equal((await api('list', {}, token)).status, 401);
});

test('two browser sessions cannot overwrite the same revision, and saved files survive restart', async t => {
  const { content } = await fixture(t);
  const directory = join(content, 'posts');
  await mkdir(directory);
  const path = join(directory, 'first.md');
  const original = '\uFEFF---\r\n# comment\r\ntitle: "Original title"\r\nunknown: [保留]\r\n---\r\n\r\nOld text\r\n';
  await writeFile(path, original);
  const a = await listen(t, content);
  const first = (await a.pair()).token;
  const second = (await a.pair()).token;
  const list = (await a.api('list', {}, first)).data;
  const [row] = list.drafts;
  assert.equal(row.title, 'Original title');
  assert.equal(row.folder, 'posts');
  const firstCopy = (await a.api('open', { id: row.id }, first)).data;
  const secondCopy = (await a.api('open', { id: row.id }, second)).data;
  assert.equal(firstCopy.version, secondCopy.version);
  assert.equal((await a.api('save', { ...firstCopy, body: '\uD800' }, first)).status, 400);
  assert.equal(await readFile(path, 'utf8'), original);
  assert.equal((await a.api('save', firstCopy, first)).data.version, firstCopy.version);
  const changed = text => ({ ...firstCopy, body: firstCopy.body.replace('Old text', text) });
  const replies = await Promise.all([
    a.api('save', changed('First writer'), first),
    a.api('save', changed('Second writer'), second)
  ]);
  assert.deepEqual(replies.map(reply => reply.status).sort(), [200, 409]);
  const winner = replies[0].status === 200 ? 'First writer' : 'Second writer';
  assert.equal(await readFile(path, 'utf8'), original.replace('Old text', winner));
  const creation = { title: '新文章', requestID: randomUUID() };
  const created = await a.api('create', creation, first);
  assert.equal(created.status, 200);
  assert.equal(created.data.body, '# 新文章\n\n');
  assert.notEqual(created.data.id, row.id);
  await a.app.close();

  const b = await listen(t, content);
  assert.equal((await b.api('list', {}, first)).status, 401);
  const fresh = (await b.pair()).token;
  assert.equal((await b.api('create', creation, fresh)).data.id, created.data.id);
  const reopened = (await b.api('list', {}, fresh)).data;
  assert.equal(reopened.siteID, list.siteID);
  assert.equal(reopened.recoveryScope, list.recoveryScope);
  assert.equal(reopened.drafts.length, 2);
  assert.match((await b.api('open', { id: row.id }, fresh)).data.body, new RegExp(winner, 'u'));
  const hits = (await b.api('search', { query: '[保留]' }, fresh)).data.hits;
  assert.deepEqual(hits.map(hit => [hit.id, hit.field]), [[row.id, 'body']]);
  await writeFile(path, original.replace('Old text', 'Another local edit'));
  assert.equal((await b.api('save', changed('Stale writer'), fresh)).status, 409);
  assert.equal(await readFile(path, 'utf8'), original.replace('Old text', 'Another local edit'));
});

test('a reverse proxy origin has its own pairing and cannot reuse a local session', async t => {
  const { content } = await fixture(t);
  const external = 'https://workbench.example.invalid';
  const { app, api, pair } = await listen(t, content, { origin: external });
  const link = new URL(app.issuePairingLink());
  const code = new URLSearchParams(link.hash.slice(1)).get('code');
  const externalHeaders = { host: link.host, origin: external };
  assert.equal(link.origin, external);
  assert.equal((await api('pair', { code })).status, 401);
  const paired = await api('pair', { code }, undefined, externalHeaders);
  assert.equal(paired.status, 200);
  assert.equal((await api('list', {}, paired.data.token)).status, 401);
  assert.equal((await api('list', {}, paired.data.token, externalHeaders)).status, 200);
  const { token } = await pair();
  assert.equal((await api('list', {}, token, externalHeaders)).status, 401);
  assert.equal((await api('list', {}, token)).status, 200);
});

test('article scope excludes hidden directories, escaped identities, links and oversized data', async t => {
  const { root, content } = await fixture(t);
  const outside = join(root, 'outside.md');
  await writeFile(outside, 'Outside content');
  await link(outside, join(content, 'hard.md'));
  await symlink(outside, join(content, 'soft.md'));
  await symlink(root, join(content, 'parent'));
  await mkdir(join(content, '.private'));
  await writeFile(join(content, '.private', 'hidden.md'), 'Hidden content');
  await writeFile(join(content, 'large.md'), Buffer.alloc(1024 * 1024 + 1));
  const { api, pair } = await listen(t, content);
  const { token } = await pair();
  assert.deepEqual((await api('list', {}, token)).data.drafts, []);
  for (const path of ['hard.md', 'soft.md', 'parent/outside.md', '.private/hidden.md', '../outside.md', 'large.md']) {
    assert.equal((await api('open', { id: Buffer.from(path).toString('base64url') }, token)).status, 404, path);
  }
  assert.equal(await readFile(outside, 'utf8'), 'Outside content');
});

test('events announce a real save to other tabs and stop after session logout', async t => {
  const { content } = await fixture(t);
  const { api, pair, origin } = await listen(t, content);
  const { token } = await pair();
  const stream = await fetch(`${origin}/api/events`, {
    method: 'POST',
    headers: { origin, 'Content-Type': 'application/json', Authorization: `Bearer ${token}`, 'X-RepoPress-Tab': 'watcher' },
    body: '{}'
  });
  assert.equal(stream.status, 200);
  const reader = stream.body.getReader();
  const read = async () => new TextDecoder().decode((await reader.read()).value);
  assert.match(await read(), /: connected/u);
  const { data: entry } = await api('create', { title: 'First draft' }, token, { 'X-RepoPress-Tab': 'writer' });
  assert.match(await read(), /drafts-changed/u);
  assert.equal((await api('save', { ...entry, body: 'New text' }, token, { 'X-RepoPress-Tab': 'writer' })).status, 200);
  assert.match(await read(), /drafts-changed/u);
  assert.equal((await api('logout', {}, token)).status, 200);
  assert.equal((await reader.read()).done, true);
});

test('the documented CLI serves an isolated folder and exits cleanly', { timeout: 10_000 }, async t => {
  const { content } = await fixture(t);
  const entry = fileURLToPath(new URL('../../Sources/RepoPressWorkbenchServer/main.mjs', import.meta.url));
  const child = spawn(process.execPath, [entry, '--content', content, '--port', '0'], {
    stdio: ['ignore', 'pipe', 'pipe']
  });
  const finished = once(child, 'exit');
  t.after(async () => {
    if (child.exitCode === null && child.signalCode === null) child.kill('SIGTERM');
    await finished;
  });
  const output = createInterface({ input: child.stdout });
  const link = new URL(await Promise.race([
    once(output, 'line').then(([line]) => line.replace('Pair within two minutes: ', '')),
    finished.then(() => { throw new Error('The workbench CLI exited before serving.'); })
  ]));
  const page = await fetch(link.origin);
  assert.equal(page.status, 200);
  assert.match(await page.text(), /data-workbench-host="linux"/u);
  child.kill('SIGTERM');
  assert.deepEqual(await finished, [0, null]);
});
