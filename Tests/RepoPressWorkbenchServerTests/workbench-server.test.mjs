import assert from 'node:assert/strict';
import { execFileSync, spawn } from 'node:child_process';
import { createHash, randomUUID } from 'node:crypto';
import { once } from 'node:events';
import fs from 'node:fs';
import { createRequire, syncBuiltinESMExports } from 'node:module';
import { chmod, link, mkdir, mkdtemp, readFile, rename, rm, stat, symlink, utimes, writeFile } from 'node:fs/promises';
import { createServer as createHttpServer, request } from 'node:http';
import { request as httpsRequest } from 'node:https';
import { constants as osConstants, tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { createInterface } from 'node:readline';
import test from 'node:test';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { Worker } from 'node:worker_threads';
import { gunzipSync } from 'node:zlib';
const tabKey = label => createHash('sha256').update(label).digest('hex');
import { AIService } from '../../Sources/RepoPressWorkbenchServer/ai-service.mjs';
import { buildRepoConfig, detectSSG, loadConfigFile } from '../../Sources/RepoPressWorkbenchServer/config.mjs';
import { openWorkbenchDatabase } from '../../Sources/RepoPressWorkbenchServer/database.mjs';
import { startControlSocket, sendControlCommand } from '../../Sources/RepoPressWorkbenchServer/control-socket.mjs';
import { buildCompletions, computeLineDiff } from '../../Sources/RepoPressWorkbenchServer/editor-helpers.mjs';
import { parseMarkdownDocument, serializeMarkdownDocument } from '../../Sources/RepoPressWorkbenchServer/front-matter.mjs';
import { eventWriter } from '../../Sources/RepoPressWorkbenchServer/http-transport.mjs';
import { GitService } from '../../Sources/RepoPressWorkbenchServer/git-service.mjs';
import { LibraryStore } from '../../Sources/RepoPressWorkbenchServer/library-store.mjs';
import './desktop-session.test.mjs';
import './library-note-creation.test.mjs';
import './article-integrity.test.mjs';
import './scoped-search.test.mjs';
import { fileID, MarkdownStore } from '../../Sources/RepoPressWorkbenchServer/markdown-store.mjs';
import { renderMarkdownPreview, renderRichTextHTML, renderStandaloneHTML } from '../../Sources/RepoPressWorkbenchServer/markdown-preview.mjs';
import { probeRasterDimensions, validateStaticSVG } from '../../Sources/RepoPressWorkbenchServer/media-store.mjs';
import { encodeQRMatrix, renderTerminalQR } from '../../Sources/RepoPressWorkbenchServer/qr-code.mjs';
import { ReadingStore } from '../../Sources/RepoPressWorkbenchServer/reading-store.mjs';
import { createWorkbenchServer } from '../../Sources/RepoPressWorkbenchServer/server.mjs';
import { SiteService } from '../../Sources/RepoPressWorkbenchServer/site-service.mjs';
import { assertSafeRemoteURL, isBlockedIPv6, safeRemoteFetch } from '../../Sources/RepoPressWorkbenchServer/ssrf-fetch.mjs';
import { decodeWorkspaceExchange } from '../../Sources/RepoPressWorkbenchServer/workspace-exchange.mjs';

test('activity counts agree with version history for repeated, one-sided and budget-limited edits', () => {
  for (const [before, after] of [
    ['a\nb\na', 'b\na\nb'], ['same', 'same'], ['start\nend', 'start\nnew\nend'],
    ['keep\n' + '删\n'.repeat(4000), 'keep\n'], ['x\n'.repeat(600), 'y\n'.repeat(600)]
  ]) {
    const diff = computeLineDiff(before, after);
    const counts = computeLineDiff(before, after, { includeLines: false });
    assert.equal(counts.added, diff.lines.filter(line => line.kind === 'added').length);
    assert.equal(counts.removed, diff.lines.filter(line => line.kind === 'removed').length);
    assert.deepEqual(counts, { added: diff.added, removed: diff.removed });
  }
});

async function fixture(t) {
  const root = await mkdtemp(join(tmpdir(), 'repopress-standalone-test-'));
  t.after(() => rm(root, { recursive: true }));
  const content = join(root, 'articles');
  await mkdir(content);
  return { root, content };
}

test('inventory scans read each file once and never open attachments or construct editor documents', async t => {
  const {content} = await fixture(t);
  const database = openWorkbenchDatabase(null);
  t.after(() => database.close());
  const store = new MarkdownStore(content, 'Fixture', {structured:true, database});
  const local = store.create('Local needle', randomUUID(), {localDraft:true});
  await writeFile(join(content, 'a.md'), '\uFEFF---\r\ntitle: First\r\nslug: needle\r\n---\r\n\r\n![alt](./large.png)\r\n');
  await writeFile(join(content, 'b.md'), '+++\ntitle = "Second"\n+++\n\n[[First]] 中文 needle');
  await writeFile(join(content, 'c.md'), '---\ntitle: "invalid\n---\n\nneedle');
  const docs = store.paths().map(path => store.open(fileID(path)));
  const read = store.read.bind(store);
  let reads = 0, opened = 0;
  store.read = (...args) => { reads++; return read(...args); };
  store.document = store.localDraftDocument = () => { opened++; throw Error('unexpected editor read'); };
  const {hits} = store.search('needle', {includeTitle:true});
  assert.equal(reads,3);
  assert.deepEqual(hits.map(h=>h.title), docs.map(d=>d.title));
  assert.equal(hits.find(h=>h.id===fileID('a.md')).field,'slug');
  assert.equal(hits.find(h=>h.id===fileID('b.md')).start,docs.find(d=>d.id===fileID('b.md')).body.indexOf('needle'));
  reads = 0;
  const localHits = store.search('needle',{includeLocal:true}).hits;
  assert.equal(reads,3);
  assert.equal(localHits.length,4);
  assert.equal(localHits.at(-1).id,local.id);
  assert.ok(localHits.every(hit => !('title' in hit)));
  reads = 0;
  const links = store.articleBacklinks(fileID('a.md'));
  assert.deepEqual(links.incoming.map(row=>row.title),['Second']);
  assert.equal(reads,3);
  reads = 0;
  const stats = store.writingStats();
  assert.equal(stats.summary.totalArticles,3);
  assert.equal(stats.summary.localDraftCount,1);
  assert.equal(reads,3);
  assert.equal(opened,0);
});

test('lightweight search still enforces the cumulative body budget even for unmatched articles', async t => {
  const {content} = await fixture(t);
  const store = new MarkdownStore(content, 'Fixture', {structured:true});
  const bytes = Buffer.alloc(1024 * 1024, 'a');
  store.paths = () => Array.from({length:17}, (_,i) => i + '.md');
  store.read = id => ({relative:Buffer.from(id,'base64url').toString(), bytes});
  assert.throws(() => store.search('missing phrase'), {status:413});
});

test('article search scopes categories, tags, exclusions and quoted body text to their fields', async t => {
  const { content } = await fixture(t);
  for (const [name, category, tags, body] of [
    ['match', '读书', '速记', '📖 A+B phrase'],
    ['excluded', '读书', '速记, 旧版', '📖 A+B phrase'],
    ['other', '日常', '速记', '读书 A+B phrase'],
    ['title', '读书', '速记', 'Only the title matches']
  ]) {
    await writeFile(join(content, name + '.md'),
      '---\ntitle: A+B phrase\ncategories: [' + category + ']\ntags: [' + tags + ']\n---\n\n' + body);
  }
  const store = new MarkdownStore(content, 'Search', {structured:true});
  const {hits} = store.search('category:读书 tag:速记 -tag:旧版 body:"a+b phrase"');
  assert.equal(hits.length, 1);
  assert.equal(hits[0].id, fileID('match.md'));
  assert.equal(hits[0].field, 'body');
  assert.equal(hits[0].match, 'A+B phrase');
  assert.equal(hits[0].start, store.open(hits[0].id).body.indexOf('A+B phrase'));
  assert.equal(store.search('-tag:旧版').hits.length, 3);
  assert.equal(store.search('A+B phrase').hits.length, 4);
  assert.equal(store.search('category:').hits.length, 0);
  const raw = new MarkdownStore(content, 'Source');
  assert.equal(raw.search('body:"Only the title"').hits.length, 1);
  assert.equal(raw.search('tag:速记').hits.length, 0);
});

test('writing status compares the full Markdown file and invalidates cached Git blob hashes', async t => {
  const { content } = await fixture(t);
  const store = new MarkdownStore(content, 'Writing', { structured: true });
  const relative = '文章.md';
  const id = fileID(relative);
  const path = join(content, relative);
  const text = '---\ntitle: Article\ndraft: false\n---\n\n' + '正文'.repeat(5000) + 'A';
  for (const algorithm of ['sha1', 'sha256']) {
    await writeFile(path, text);
    const hash = createHash(algorithm).update('blob ' + Buffer.byteLength(text) + '\0').update(text).digest('hex');
    const publication = { blobs: new Map([[id, hash]]), deployed: false };
    const stage = () => store.list({ publication }).drafts[0].publicationStage;
    assert.equal(stage(), 'pushed');
    assert.equal(store.open(id, { publication }).publicationStage, 'pushed');
    publication.deployed = true;
    assert.equal(stage(), 'deployed');
    await writeFile(path + '.tmp', text.slice(0, -1) + 'B');
    await rename(path + '.tmp', path);
    assert.equal(stage(), 'pendingChanges');
    assert.equal(store.open(id, { publication }).publicationStage, 'pendingChanges');
    publication.blobs.clear();
    assert.equal(stage(), 'ready');
    assert.equal(store.list().drafts[0].articleState, undefined);
    assert.equal(store.open(id).publicationStage, undefined);
  }
});

test('long front matter and new articles retain the same state on list and open', async t => {
  const { content } = await fixture(t);
  const store = new MarkdownStore(content, 'Long', { structured: true });
  const doc = '---\ntitle: Long\ndraft: false\nsummary: ' + '雪'.repeat(5800) + '\n---\n\n正文';
  await writeFile(join(content, 'long.md'), doc);
  const publication = { blobs: new Map() };
  const row = store.list({ publication }).drafts[0];
  const opened = store.open(row.id, { publication });
  assert.equal(row.title, 'Long');
  assert.equal(row.siteDraft, false);
  assert.equal(row.articleState, 'ready');
  assert.equal(row.publicationStage, opened.publicationStage);
});

test('metadata review never expands an empty selection and rejects a changed preview', async t => {
  const { store, content } = await reviewWorkspace(t);
  const path = join(content, 'one.md');
  const original = '---\ntitle: One\ntags: [old]\n---\n\nBody';
  await writeFile(path, original);
  const op = { scope: 'selected', ids: [fileID('one.md')], renameTagFrom: 'old', renameTagTo: 'new' };
  assert.throws(() => store.batchUpdateMetadata({ ...op, ids: [] }), { status: 400 });
  assert.throws(() => store.batchUpdateMetadata({ ...op, renameTagTo: ' ' }), { status: 400 });
  const preview = store.batchUpdateMetadata({ ...op, preview: true });
  assert.equal(preview.updated, 1);
  assert.equal(await readFile(path, 'utf8'), original);
  await writeFile(path, original + ' changed');
  assert.throws(() => store.batchUpdateMetadata({ ...op, expected: preview.digest }), { status: 409 });
  assert.equal(await readFile(path, 'utf8'), original + ' changed');
  const next = store.batchUpdateMetadata({ ...op, preview: true });
  assert.equal(store.batchUpdateMetadata({ ...op, expected: next.digest }).updated, 1);
  assert.deepEqual(store.open(op.ids[0]).tags, ['new']);
});

test('metadata API requires explicit scope, preview and confirmation, with no writes after scope drift', async t => {
  const { root, content } = await fixture(t);
  const config = buildRepoConfig({ repoPath:root, contentDir:'articles', dataDir:join(root, 'state'), port:0 });
  const { api, pair } = await listenConfig(t, config);
  const { token } = await pair();
  const path = join(content,'one.md');
  const original = '---\ntitle: One\ntags: [old]\n---\n\nbody';
  await writeFile(path,original);
  const op = { scope:'all', ids:[], addTags:['winter'] };
  assert.equal((await api('metadata-batch', op, token)).status, 400);
  const preview = (await api('metadata-batch', {...op, preview:true}, token)).data;
  assert.equal(preview.updated, 1);
  const confirm = { ...op, confirmed:true, expected:preview.digest };
  await writeFile(join(content,'two.md'),original);
  assert.equal((await api('metadata-batch', confirm, token)).status, 409);
  assert.equal(await readFile(path,'utf8'),original);
  const next = (await api('metadata-batch', {...op, preview:true}, token)).data;
  assert.equal((await api('metadata-batch',{...confirm,expected:next.digest},token)).data.updated,2);
  assert.match(await readFile(path,'utf8'), /winter/u);
});

test('review filters reuse unchanged text but recheck changed files and independent image changes', async t => {
  const { root, store, content } = await reviewWorkspace(t);
  execFileSync('git', ['init', '--quiet', '-b', 'main', root]);
  const siteConfig = { id:store.siteID, repoPath:root, capabilities:{allowGitPush:true} };
  let imageAvailable = true;
  const git = new GitService({ siteConfig, markdownStore:store,
    mediaStore:{ resolveImageReference:()=>imageAvailable ? 'image.png' : null } });
  const text = '---\ntitle: One\nsummary: Weather\ndraft: false\n---\n\n';
  await writeFile(join(content,'one.md'),text+'Snow');
  await writeFile(join(content,'two.md'),text+'![snow](image.png)');
  const original = store.open.bind(store);
  const opened = [];
  store.open = (id, opts) => { opened.push(id); return original(id,opts); };
  async function check() {
    const rows = store.list().drafts;
    await git.reviewWritingList(rows,'checkFailed');
    return rows.filter(row=>row.reviewMatch).map(row=>row.id).sort();
  }
  assert.deepEqual(await check(),[]);
  opened.length=0;
  imageAvailable=false;
  assert.deepEqual(await check(),[fileID('two.md')]);
  assert.deepEqual(opened,[fileID('two.md')]);
  await writeFile(join(content,'one.md'),text);
  assert.deepEqual(await check(),[fileID('one.md'),fileID('two.md')].sort());
});

function pairedApi(origin, token) {
  return async (route, body = {}) => {
    const r = await fetch(origin + '/api/' + route, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', Origin: origin, Authorization: `Bearer ${token}` },
      body: JSON.stringify(body)
    });
    return { status: r.status, json: await r.json() };
  };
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
          resolve({ status: res.statusCode, headers: res.headers, data: JSON.parse(Buffer.concat(parts)) });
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

test('isolated matching enforces a deadline, releases capacity and preserves rule order', async () => {
  const { withRegexWorker } = await import('../../Sources/RepoPressWorkbenchServer/regex-work.mjs');
  const { applyFeedRules } = await import('../../Sources/RepoPressWorkbenchServer/reading-extensions.mjs');
  const job = { kind: 'feed', items: [], rules: [], feedTitle: '' };
  await assert.rejects(withRegexWorker(run => run(job), 0), error => error.status === 408);
  const result = await applyFeedRules([
    { enabled: 1, field: 'title', operator: 'regex', pattern: '^news', action: 'addTag', action_value: 'topic' },
    { enabled: 1, field: 'tag', operator: 'equals', pattern: 'topic', action: 'star' }
  ], [{ title: 'News item', body: '', tags: [] }], 'feed', '');
  assert.deepEqual(result, [{ read: 0, starred: 1, tags: ['topic'] }]);
});

test('local drafts retain legacy content on migration and private status on restart', async t => {
  const { content } = await fixture(t);
  const dir = await mkdtemp(join(tmpdir(), 'draft-privacy-'));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const open = () => openWorkbenchDatabase(dir);
  const make = database => new MarkdownStore(content, 'Fixture', { structured: true, database });
  let database = open();
  try {
    const legacy = make(database).create('Existing draft', randomUUID(), { localDraft: true });
    database.db.exec('ALTER TABLE local_drafts DROP COLUMN is_private');
    database.close();
    database = open();
    const store = make(database);
    assert.equal(store.open(legacy.id).title, legacy.title);
    assert.equal(store.open(legacy.id).isPrivate, false);
    store.save({ id: legacy.id, version: legacy.version, body: 'Content', isPrivate: true });
    database.close();
    database = open();
    assert.equal(make(database).open(legacy.id).isPrivate, true);
  } finally { database.close(); }
});

test('local drafts retain privacy across save, translation and site transfer', async t => {
  const { content } = await fixture(t);
  const database = openWorkbenchDatabase(null);
  t.after(() => database.close());
  const store = new MarkdownStore(content, 'Fixture', { structured: true, database });
  const draft = store.create('Private', randomUUID(), { localDraft: true });
  const first = store.save({ id: draft.id, version: draft.version, isPrivate: true, body: 'Draft' });
  const saved = store.save({ id: draft.id, version: first.version, body: 'Changed' });
  assert.equal(store.open(saved.id).isPrivate, true);
  assert.equal(store.createTranslation({ id: saved.id }).draft.isPrivate, true);
  const site = store.transferToSite({ id: draft.id, version: saved.version, siteID: store.siteID, confirmed: true });
  assert.equal(site.isPrivate, true);
  assert.equal(store.createTranslation({ id: site.id }).draft.isPrivate, true);
});

test('a failed activity write rolls back the local draft so the same revision can be retried', async t => {
  const { content } = await fixture(t);
  const database = openWorkbenchDatabase(null);
  t.after(() => database.close());
  const store = new MarkdownStore(content, 'Fixture', { structured: true, database });
  const draft = store.create('Draft', randomUUID(), { localDraft: true });
  const edit = { id: draft.id, version: draft.version, body: 'Edited' };
  database.db.exec(`CREATE TEMP TRIGGER fail_activity BEFORE INSERT ON edit_activity
    BEGIN SELECT RAISE(ABORT, 'fixture activity failure'); END`);
  assert.throws(() => store.save(edit), /fixture activity failure/u);
  assert.equal(store.open(draft.id).version, draft.version);
  assert.equal(store.open(draft.id).body, draft.body);
  database.db.exec('DROP TRIGGER fail_activity');
  assert.equal(store.save(edit).body, edit.body);
  assert.throws(() => store.save(edit), error => error.status === 409);
  assert.equal(database.db.prepare('SELECT COUNT(*) AS n FROM edit_activity').get().n, 1);
});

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

test('a split UTF-8 request keeps its title and observes logout before the body finishes', async t => {
  const { content } = await fixture(t);
  const { app, api, pair, origin } = await listen(t, content);
  const { token } = await pair();
  async function createInParts(title, logout) {
    const bytes = Buffer.from(JSON.stringify({ title, requestID: randomUUID() }));
    const split = bytes.indexOf('📚') + 1;
    const started = once(app.server, 'request');
    const req = request(origin + '/api/create', {
      method: 'POST',
      headers: { origin, authorization: `Bearer ${token}`, 'content-type': 'application/json', 'content-length': bytes.length }
    });
    const response = once(req, 'response');
    try {
      req.write(bytes.subarray(0, split));
      await started;
      if (logout) assert.equal((await api('logout', {}, token)).status, 200);
      req.end(bytes.subarray(split));
      const [res] = await response;
      const chunks = [];
      for await (const chunk of res) chunks.push(chunk);
      return { status: res.statusCode, data: JSON.parse(Buffer.concat(chunks)) };
    } finally {
      req.destroy();
    }
  }
  const created = await createInParts('资料📚', false);
  assert.equal(created.status, 200);
  assert.equal(created.data.title, '资料📚');
  assert.equal((await createInParts('撤销📚', true)).status, 401);
  const fresh = await pair();
  assert.deepEqual((await api('list', {}, fresh.token)).data.drafts.map(item => item.title), ['资料📚']);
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
  assert.equal((await a.api('create', { ...creation, localDraft: true }, first)).status, 403);
  assert.equal((await a.api('create', { ...creation, localDraft: 'yes' }, first)).status, 400);
  assert.equal((await a.api('list', {}, first)).data.drafts.length, 1);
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

test('restarting the listener on another port refreshes the permitted local origin', async t => {
  const { content } = await fixture(t);
  const { app, pair } = await listen(t, content);
  const { token } = await pair();
  const reservation = createHttpServer();
  await once(reservation.listen(0, '127.0.0.1'), 'listening');
  const port = reservation.address().port;
  await Promise.all([app.server, reservation].map(server => new Promise(resolve => server.close(resolve))));
  await once(app.listen(port), 'listening');
  const origin = `http://127.0.0.1:${port}`;
  const headers = { origin, authorization: `Bearer ${token}`, 'content-type': 'application/json' };
  const stale = await fetch(origin + '/api/list', { method: 'POST', headers, body: '{}' });
  assert.equal(stale.status, 401);
  const link = new URL(app.issuePairingLink({ local: true }));
  assert.equal(link.origin, origin);
  const code = new URLSearchParams(link.hash.slice(1)).get('code');
  const renewed = await fetch(origin + '/api/pair', { method: 'POST', headers, body: JSON.stringify({ code }) });
  assert.equal(renewed.status, 200);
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
    headers: { origin, 'Content-Type': 'application/json', Authorization: `Bearer ${token}`, 'X-RepoPress-Tab': tabKey('watcher') },
    body: '{}'
  });
  assert.equal(stream.status, 200);
  const reader = stream.body.getReader();
  const read = async () => new TextDecoder().decode((await reader.read()).value);
  assert.match(await read(), /: connected/u);
  const { data: entry } = await api('create', { title: 'First draft' }, token, { 'X-RepoPress-Tab': tabKey('writer') });
  assert.match(await read(), /drafts-changed/u);
  assert.equal((await api('save', { ...entry, body: 'New text' }, token, { 'X-RepoPress-Tab': tabKey('writer') })).status, 200);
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


async function listenConfig(t, config, extraOptions = {}, createServer = createWorkbenchServer) {
  const app = createServer({ config, ...extraOptions });
  await once(app.listen(0, config.listen.host), 'listening');
  t.after(() => app.close());
  const port = app.server.address().port;
  const localOrigin = `http://127.0.0.1:${port}`;
  async function api(route, body = {}, token, overrides = {}) {
    const data = JSON.stringify(body);
    const targetOrigin = overrides.origin || localOrigin;
    return new Promise((resolve, reject) => {
      const req = request(`${localOrigin}/api/${route}`, {
        method: 'POST',
        headers: {
          host: new URL(targetOrigin).host,
          origin: targetOrigin,
          'Content-Type': 'application/json',
          'Content-Length': Buffer.byteLength(data),
          ...(token ? { Authorization: `Bearer ${token}` } : {}),
          ...overrides
        }
      }, async res => {
        try {
          const parts = [];
          for await (const part of res) parts.push(part);
          resolve({ status: res.statusCode, headers: res.headers, data: res.headers['content-type'] === 'application/zip' ? Buffer.concat(parts) : JSON.parse(Buffer.concat(parts)) });
        } catch (error) { reject(error); }
      });
      req.on('error', reject);
      req.end(data);
    });
  }
  async function pair({ local = true, headers = {}, name = '' } = {}) {
    const link = new URL(app.issuePairingLink({ local }));
    const code = new URLSearchParams(link.hash.slice(1)).get('code');
    const reqHeaders = { host: link.host, origin: link.origin, ...headers };
    const { status, data } = await api('pair', { code, name }, undefined, reqHeaders);
    assert.equal(status, 200);
    assert.match(data.token, /^[a-f0-9]{64}$/u);
    assert.match(data.device.id, /^[0-9A-F]{8}$/u);
    return { token: data.token, device: data.device, origin: link.origin, headers: reqHeaders };
  }
  return { app, api, pair, origin: localOrigin, port };
}

test('writing handoff follows a successful browser save across devices and restarts, scoped to the current site and revision', async t => {
  const { root } = await fixture(t);
  const sites = [];
  for (const name of ['Alpha', 'Bravo']) {
    const repoPath = join(root, name);
    await mkdir(join(repoPath, 'content', 'posts'), { recursive: true });
    await writeFile(join(repoPath, 'hugo.toml'), `title = "${name}"\n`);
    await writeFile(join(repoPath, 'content', 'posts', 'same.md'), '---\r\ntitle: Example\r\n---\r\n\r\nBefore');
    sites.push({ id: randomUUID(), name, repoPath, capabilities: { allowSiteSwitch: true } });
  }
  const cfgPath = join(root, 'workbench.json');
  await writeFile(cfgPath, JSON.stringify({ version: 1, dataDir: join(root, 'data'), sites }));
  let run = await listenConfig(t, loadConfigFile(cfgPath));
  const writer = await run.pair({ name: 'Study Mac' });
  let reader = await run.pair({ name: 'Phone' });
  const list = async () => {
    const response = await run.api('list', {}, reader.token);
    assert.equal(response.status, 200);
    return response.data;
  };
  const id = fileID('same.md');
  const { version } = (await run.api('open', { id }, writer.token)).data;
  const input = { id, version, body: '标题\n📑saved body', caret: 5, deviceName: 'ignored', deviceID: '12345678' };
  assert.equal((await list()).handoff, undefined);
  const saved = await run.api('save', input, writer.token, { 'X-RepoPress-Site': sites[0].id });
  assert.equal(saved.status, 200);
  const handoff = (await list()).handoff;
  assert.deepEqual(handoff, {
    id, version: saved.data.version, caret: 5, savedAt: new Date(handoff.savedAt).toISOString(),
    deviceID: writer.device.id, deviceName: writer.device.name
  });
  const stored = run.app.database.getState(`writing-handoff:${sites[0].id}`);
  assert.ok(!stored.includes('saved body') && !stored.includes(writer.token));
  assert.equal((await run.api('save', { ...input, caret: 0 }, reader.token)).status, 409);
  assert.deepEqual((await list()).handoff, handoff);
  assert.equal((await run.api('site/switch', { siteID: sites[1].id }, writer.token)).status, 200);
  assert.equal((await list()).handoff, undefined);
  assert.equal((await run.api('save', input, writer.token, { 'X-RepoPress-Site': sites[0].id })).status, 412);
  assert.equal((await run.api('site/switch', { siteID: sites[0].id }, writer.token)).status, 200);
  await run.app.close();
  run = await listenConfig(t, loadConfigFile(cfgPath));
  reader = await run.pair();
  assert.deepEqual((await list()).handoff, handoff);
  const path = join(sites[0].repoPath, 'content', 'posts', 'same.md');
  assert.match(await readFile(path, 'utf8'), /标题\r\n📑saved body/u);
  await writeFile(path, '# External revision');
  assert.equal((await list()).handoff, undefined);
  await rename(path, join(root, 'moved.md'));
  assert.equal((await list()).handoff, undefined);
});

test('writing handoff validates UTF-16 offsets and visibility and never blocks saving or listing', async t => {
  const { root } = await fixture(t);
  const repoPath = join(root, 'site');
  await mkdir(join(repoPath, 'content', 'posts'), { recursive: true });
  await writeFile(join(repoPath, 'hugo.toml'), 'title = "Demo"\n');
  const { app, pair, api } = await listenConfig(t, buildRepoConfig({ repoPath, dataDir: join(root, 'data'), port: 0 }));
  const { token } = await pair();
  const list = async (includeLocal = false) => {
    const response = await api('list', { includeLocal }, token);
    assert.equal(response.status, 200);
    return response.data;
  };
  const key = `writing-handoff:${(await list()).siteID}`;
  let article = (await api('create', { title: 'Note', requestID: randomUUID() }, token)).data;
  const save = async (caret, extra = {}) => {
    const response = await api('save', { id: article.id, version: article.version, body: '💡', caret, ...extra }, token);
    assert.equal(response.status, 200);
    article = response.data;
  };
  for (const caret of [undefined, null, '0', -1, 1, 1.5, 3]) {
    await save(caret);
    assert.equal((await list()).handoff, undefined);
  }
  await save(0, { isPrivate: true });
  assert.equal(article.isPrivate, true);
  assert.equal(app.database.getState(key), null);
  await save(0, { isPrivate: false });
  assert.equal((await list()).handoff.caret, 0);
  await save(2, { isPrivate: true });
  assert.equal((await list()).handoff, undefined);
  article = (await api('create', { title: 'Local', requestID: randomUUID(), localDraft: true }, token)).data;
  await save(4, { body: '💡\r\nx' });
  assert.equal((await list()).handoff, undefined);
  assert.equal((await list(true)).handoff.caret, 4);
  app.database.setState(key, '{ broken');
  assert.equal((await list(true)).handoff, undefined);
  const write = t.mock.method(app.database, 'setState', () => { throw new Error('checkpoint unavailable'); });
  await save(2);
  assert.equal(write.mock.callCount(), 1);
  write.mock.restore();
  assert.equal((await api('open', { id: article.id }, token)).data.body, '💡');
  assert.equal((await list(true)).handoff, undefined);
});

test('M1: SSG detection and multi-site config validation', async t => {
  const root = await mkdtemp(join(tmpdir(), 'repopress-ssg-test-'));
  t.after(() => rm(root, { recursive: true }));

  const zola = join(root, 'zola-site');
  await mkdir(join(zola, 'content', 'posts'), { recursive: true });
  await mkdir(join(zola, 'static', 'images'), { recursive: true });
  await writeFile(join(zola, 'config.toml'), 'base_url = "https://zola.example"\n');
  assert.equal(detectSSG(zola).ssg, 'zola');
  assert.equal(detectSSG(zola).frontMatterFormat, 'toml');

  const hugo = join(root, 'hugo-site');
  await mkdir(join(hugo, 'content', 'posts'), { recursive: true });
  await writeFile(join(hugo, 'hugo.toml'), 'title = "Hugo"\n');
  assert.equal(detectSSG(hugo).ssg, 'hugo');

  const astro = join(root, 'astro-site');
  await mkdir(join(astro, 'src', 'content', 'blog'), { recursive: true });
  await writeFile(join(astro, 'astro.config.mjs'), 'export default {};\n');
  assert.equal(detectSSG(astro).ssg, 'astro');
  assert.equal(detectSSG(astro).contentDir, 'src/content/blog');

  const jinfang = join(root, 'jinfang-site');
  await mkdir(join(jinfang, 'engine'), { recursive: true });
  await mkdir(join(jinfang, 'content', 'posts'), { recursive: true });
  await writeFile(join(jinfang, 'engine', 'dev.mjs'), '// dev\n');
  assert.equal(detectSSG(jinfang).ssg, 'jinfang');

  // Reject escaping contentDir and non-loopback host without TLS or HTTPS origin
  const badConfig = join(root, 'bad.json');
  await writeFile(badConfig, JSON.stringify({
    version: 1,
    dataDir: join(root, 'data'),
    sites: [{ name: 'Bad', repoPath: zola, contentDir: '../outside' }]
  }));
  assert.throws(() => loadConfigFile(badConfig), /invalid path component/u);

  const badListen = join(root, 'bad-listen.json');
  await writeFile(badListen, JSON.stringify({
    version: 1,
    dataDir: join(root, 'data'),
    listen: { host: '0.0.0.0', port: 0 },
    sites: [{ name: 'Zola', repoPath: zola }]
  }));
  assert.throws(() => loadConfigFile(badListen), /requires an HTTPS --origin/u);
});

test('SSE buffers slow connections until the outstanding count or UTF-8 byte bound', () => {
  for (const [message, limit] of [['x', 64], ['📝'.repeat(65_536), 4]]) {
    const callbacks = [];
    const response = {
      destroyed: false,
      destroy() { this.destroyed = true; },
      write(_value, done) { callbacks.push(done); return false; }
    };
    const send = eventWriter(response);
    for (let i = 0; i < limit; i++) send(message);
    callbacks.shift()();
    send(message);
    assert.equal(response.destroyed, false);
    send('x');
    assert.equal(response.destroyed, true);
    assert.equal(callbacks.length, limit);
  }
});

test('M1: full-mode static assets support ETag, gzip, 304 and Mermaid diagram sandbox', async t => {
  const root = await mkdtemp(join(tmpdir(), 'repopress-assets-test-'));
  t.after(() => rm(root, { recursive: true }));
  const repo = join(root, 'site');
  const dataDir = join(root, 'data');
  await mkdir(join(repo, 'content', 'posts'), { recursive: true });
  await writeFile(join(repo, 'hugo.toml'), 'title = "Demo"\n');

  const cfg = buildRepoConfig({ repoPath: repo, dataDir, port: 0 });
  const { origin } = await listenConfig(t, cfg);

  const page = await fetch(origin);
  assert.equal(page.status, 200);
  const html = await page.text();
  assert.match(html, /data-workbench-host="linux" data-workbench-mode="full"/u);
  assert.equal(html.includes('workbench-standalone.css'), false);
  const paths = [...html.matchAll(/(?:src|href)="(\/static\/[a-f0-9]{32}\/workbench[^"]+)"/gu)].map(m=>m[1]);
  const worker = await (await fetch(origin+'/sw.js')).text();
  assert.ok(paths.some(p=>p.endsWith('/workbench.js')));
  assert.ok(paths.some(p=>p.endsWith('/workbench-layout.css')));
  for (const path of paths) {
    assert.ok(worker.includes(path),path);
    const asset = await fetch(origin+path);
    assert.equal(asset.status,200);
    assert.equal(createHash('sha256').update(Buffer.from(await asset.arrayBuffer())).digest('hex').slice(0,32),path.split('/')[2]);
  }
  const etag = page.headers.get('etag');
  assert.ok(etag);
  const notModified = await fetch(origin, { headers: { 'If-None-Match': etag } });
  assert.equal(notModified.status, 304);

  for (const value of ['*', 'W/' + etag, '"old", w/' + etag + ', "other"']) {
    const response = await fetch(origin, { headers: { 'If-None-Match': value } });
    assert.equal(response.status, 304);
  }
  assert.match(page.headers.get('content-security-policy'), /media-src https:;/u);

  // Verify raw gzip negotiation
  const gz = await new Promise((resolve, reject) => {
    const req = request(`${origin}/workbench.js`, { headers: { 'Accept-Encoding': 'gzip' } }, async res => {
      const parts = [];
      for await (const chunk of res) parts.push(chunk);
      resolve({ status: res.statusCode, encoding: res.headers['content-encoding'], etag: res.headers.etag, body: Buffer.concat(parts) });
    });
    req.on('error', reject);
    req.end();
  });
  assert.equal(gz.status, 200);
  assert.equal(gz.encoding, 'gzip');
  assert.ok(gunzipSync(gz.body).toString('utf8').includes('RepoPressCore'));
  const identity = await fetch(`${origin}/workbench.js`, { headers: { 'Accept-Encoding': 'identity', 'If-None-Match': gz.etag } });
  assert.equal(identity.status, 200);
  assert.equal(identity.headers.get('content-encoding'), null);
  assert.deepEqual(Buffer.from(await identity.arrayBuffer()), gunzipSync(gz.body));
  assert.equal((await fetch(`${origin}/workbench.js`, {
    headers: { 'Accept-Encoding': 'gzip', 'If-None-Match': gz.etag }
  })).status, 304);

  const diagram = await fetch(`${origin}/diagram.html`);
  assert.equal(diagram.status, 200);
  assert.match(diagram.headers.get('content-security-policy'), /sandbox allow-scripts;/u);
  assert.match(diagram.headers.get('content-security-policy'), /frame-ancestors 'self'/u);
  assert.equal(diagram.headers.get('x-frame-options'), 'SAMEORIGIN');
  assert.equal((await fetch(`${origin}/mermaid.min.js`)).status, 200);
  assert.equal((await fetch(`${origin}/workbench-diagram.js`)).status, 200);
});

test('M1: remembered devices persist across restart, rename works, and plain LAN HTTP downgrades high-risk actions', async t => {
  const root = await mkdtemp(join(tmpdir(), 'repopress-auth-test-'));
  t.after(() => rm(root, { recursive: true }));
  const siteA = join(root, 'site-a');
  const siteB = join(root, 'site-b');
  const dataDir = join(root, 'data');
  await mkdir(join(siteA, 'content', 'posts'), { recursive: true });
  await mkdir(join(siteB, 'content', 'posts'), { recursive: true });
  await mkdir(join(siteA, '.git'), { recursive: true });
  await writeFile(join(siteA, 'hugo.toml'), 'title = "Site A"\n');
  await writeFile(join(siteB, 'hugo.toml'), 'title = "Site B"\n');
  await writeFile(join(siteA, 'content', 'posts', 'a.md'), '---\ntitle: "Alpha"\n---\n\nAlpha content\n');
  await writeFile(join(siteB, 'content', 'posts', 'b.md'), '---\ntitle: "Beta"\n---\n\nBeta needle\n');

  const cfgPath = join(root, 'workbench.json');
  const httpsOrigin = 'https://studio.example.invalid';
  await writeFile(cfgPath, JSON.stringify({
    version: 1,
    dataDir,
    listen: { host: '127.0.0.1', port: 0, origin: httpsOrigin },
    sites: [
      { id: '11111111-1111-4111-8111-111111111111', name: 'Site A', repoPath: siteA, capabilities: { allowGitPush: true, allowSiteSwitch: true } },
      { id: '22222222-2222-4222-8222-222222222222', name: 'Site B', repoPath: siteB, capabilities: { allowGitPush: true, allowSiteSwitch: true } }
    ]
  }));

  const cfg1 = loadConfigFile(cfgPath);
  const run1 = await listenConfig(t, cfg1);
  const paired = await run1.pair({ local: false, name: 'iPad Pro' });
  assert.equal(paired.device.name, 'iPad Pro');

  // Rename device & reject invalid control characters
  assert.equal((await run1.api('device', { name: 'Bad\nName' }, paired.token, paired.headers)).status, 400);
  const renamed = await run1.api('device', { name: 'My iPad' }, paired.token, paired.headers);
  assert.equal(renamed.status, 200);
  assert.equal(renamed.data.device.name, 'My iPad');

  // Remember over HTTPS via client-generated X-RepoPress-Device + HttpOnly __Host-RepoPressDevice cookie
  const deviceUUID = randomUUID();
  const rem = await run1.api('remember', {}, paired.token, { ...paired.headers, 'X-RepoPress-Device': deviceUUID });
  assert.equal(rem.status, 200);
  assert.equal(rem.data.deviceKey, undefined);
  const setCookie = Array.isArray(rem.headers['set-cookie']) ? rem.headers['set-cookie'][0] : rem.headers['set-cookie'];
  assert.match(String(setCookie || ''), /^__Host-RepoPressDevice=[a-f0-9]{64}; Path=\/; HttpOnly; Secure; SameSite=Strict;/u);
  const cookiePair = String(setCookie).split(';')[0];

  // Old temporary bearer token is dropped after remember; X-RepoPress-Device alone WITHOUT HttpOnly cookie is rejected
  assert.equal((await run1.api('list', {}, paired.token, paired.headers)).status, 401);
  assert.equal((await run1.api('list', {}, undefined, { ...paired.headers, 'X-RepoPress-Device': deviceUUID })).status, 401);
  const devHeaders = { ...paired.headers, 'X-RepoPress-Device': deviceUUID, Cookie: cookiePair };
  const list1 = await run1.api('list', {}, undefined, devHeaders);
  assert.equal(list1.status, 200);
  assert.equal(list1.data.device.name, 'My iPad');
  assert.equal(list1.data.capabilities.singlePublish, true);
  assert.equal(list1.data.capabilities.siteSwitch, true);

  // Cross-site search and site switch
  const cross = await run1.api('search-sites', { query: 'needle', confirmed: true }, undefined, devHeaders);
  assert.equal(cross.status, 200);
  assert.equal(cross.data.items.length, 1);
  assert.equal(cross.data.items[0].site, 'Site B');

  const sw = await run1.api('site/switch', { siteID: '22222222-2222-4222-8222-222222222222' }, undefined, devHeaders);
  assert.equal(sw.status, 200);
  assert.equal(sw.data.switched, true);
  await run1.app.close();

  // Restart server with the same dataDir: remembered device AND active site survive!
  const run2 = await listenConfig(t, loadConfigFile(cfgPath));
  const list2 = await run2.api('list', {}, undefined, devHeaders);
  assert.equal(list2.status, 200);
  assert.equal(list2.data.siteName, 'Site B');
  assert.equal(list2.data.device.name, 'My iPad');

  // Logout revokes the remembered device
  assert.equal((await run2.api('logout', {}, undefined, devHeaders)).status, 200);
  assert.equal((await run2.api('list', {}, undefined, devHeaders)).status, 401);
  await run2.app.close();

  // Plain LAN HTTP mode: remembers via server-generated X-RepoPress-LAN-Device AND blocks high-risk capabilities
  const lanOrigin = 'http://studio.local:18463';
  const lanCfg = loadConfigFile(cfgPath, { origin: lanOrigin, allowPlainLanHttp: true });
  const lanRun = await listenConfig(t, lanCfg);
  const lanPair = await lanRun.pair({ local: false });
  const lanRem = await lanRun.api('remember', {}, lanPair.token, lanPair.headers);
  assert.equal(lanRem.status, 200);
  assert.match(lanRem.data.deviceKey, /^[0-9a-f]{64}$/u);

  const lanDevHeaders = { ...lanPair.headers, 'X-RepoPress-LAN-Device': lanRem.data.deviceKey };
  const lanList = await lanRun.api('list', {}, undefined, lanDevHeaders);
  assert.equal(lanList.status, 200);
  assert.equal(lanList.data.capabilities.plainHTTP, true);
  assert.equal(lanList.data.capabilities.singlePublish, false);
  assert.equal(lanList.data.capabilities.publishAll, false);
  assert.equal(lanList.data.capabilities.buildCheck, false);
  assert.equal(lanList.data.capabilities.siteSwitch, false);
  for (const route of ['publish/prepare', 'publish/confirm', 'site/publish-all', 'site/preflight',
    'site/conflict-resolve', 'site/branch-switch', 'site/pull', 'site/git-continue', 'site/git-abort', 'site/rollback']) {
    assert.equal((await lanRun.api(route, {}, undefined, lanDevHeaders)).status, 403, route);
  }
  assert.equal((await lanRun.api('site/switch', { siteID: '11111111-1111-4111-8111-111111111111' }, undefined, lanDevHeaders)).status, 403);
});

test('M1: YAML and TOML front matter lossless editing and malformed fallback', async t => {
  const root = await mkdtemp(join(tmpdir(), 'repopress-fm-test-'));
  t.after(() => rm(root, { recursive: true }));
  const zolaRepo = join(root, 'zola');
  const dataDir = join(root, 'data');
  await mkdir(join(zolaRepo, 'content', 'posts'), { recursive: true });
  await writeFile(join(zolaRepo, 'config.toml'), 'base_url = "https://blog.example"\n');

  const yamlPath = join(zolaRepo, 'content', 'posts', 'yaml-post.md');
  const yamlOrig = '\uFEFF---\r\n# keep comment\r\ntitle: "Hello YAML"\r\ncustom_unknown: [1, 2]\r\ntags: ["swift"]\r\ndraft: true\r\n---\r\n\r\nBody line 1\r\n';
  await writeFile(yamlPath, yamlOrig);

  const tomlPath = join(zolaRepo, 'content', 'posts', 'toml-post.md');
  const tomlOrig = '+++\ntitle = "Hello TOML"\ndraft = false\n\n[taxonomies]\ntags = ["linux"]\n\n[extra]\ntoc = true\n+++\n\nTOML body\n';
  await writeFile(tomlPath, tomlOrig);

  const brokenPath = join(zolaRepo, 'content', 'posts', 'broken.md');
  const brokenOrig = '---\ntitle: "Unclosed front matter\nStill broken\n';
  await writeFile(brokenPath, brokenOrig);

  const cfg = buildRepoConfig({ repoPath: zolaRepo, dataDir, port: 0 });
  const { api, pair } = await listenConfig(t, cfg);
  const { token } = await pair();

  const listed = (await api('list', {}, token)).data;
  const yamlRow = listed.drafts.find(d => d.title === 'Hello YAML');
  const tomlRow = listed.drafts.find(d => d.title === 'Hello TOML');
  const brokenRow = listed.drafts.find(d => d.id === Buffer.from('broken.md').toString('base64url'));
  assert.ok(yamlRow && tomlRow && brokenRow);

  // Body-only YAML edit preserves comments, unknown fields, BOM and CRLF verbatim
  const yamlDoc = (await api('open', { id: yamlRow.id }, token)).data;
  assert.equal(yamlDoc.body, 'Body line 1\n');
  assert.deepEqual(yamlDoc.tags, ['swift']);
  assert.equal(yamlDoc.siteDraft, true);
  assert.equal(yamlDoc.seo.cards.length, 2);

  const yamlSaved = (await api('save', { ...yamlDoc, body: 'Body line 1 updated\n', tags: ['swift', 'linux'], siteDraft: false }, token)).data;
  assert.equal(yamlSaved.siteDraft, false);
  const yamlDisk = await readFile(yamlPath, 'utf8');
  assert.ok(yamlDisk.startsWith('\uFEFF---\r\n'));
  assert.ok(yamlDisk.includes('# keep comment\r\n'));
  assert.ok(yamlDisk.includes('custom_unknown: [1, 2]\r\n'));
  assert.ok(yamlDisk.includes('draft: false\r\n'));
  assert.ok(yamlDisk.includes('Body line 1 updated\r\n'));

  // TOML [taxonomies] update preserves [extra] verbatim
  const tomlDoc = (await api('open', { id: tomlRow.id }, token)).data;
  assert.deepEqual(tomlDoc.tags, ['linux']);
  await api('save', { ...tomlDoc, tags: ['linux', 'zola'], summary: 'Short desc' }, token);
  const tomlDisk = await readFile(tomlPath, 'utf8');
  assert.ok(tomlDisk.includes('[extra]\ntoc = true'));
  assert.ok(tomlDisk.includes('tags = ["linux", "zola"]'));
  assert.ok(tomlDisk.includes('description = "Short desc"'));

  // Malformed front matter falls back to sourceOnly without clobbering
  const brokenDoc = (await api('open', { id: brokenRow.id }, token)).data;
  assert.equal(brokenDoc.sourceOnly, true);
  assert.equal(brokenDoc.body, brokenOrig);
  const brokenSaved = (await api('save', { id: brokenDoc.id, version: brokenDoc.version, body: brokenOrig + 'Appended\n' }, token)).data;
  assert.equal(brokenSaved.body, brokenOrig + 'Appended\n');
});

test('article completions reuse listed headers and follow external edits, moves and access changes', async t => {
  const { root, content } = await fixture(t);
  const store = new MarkdownStore(content, 'Completion test', { structured: true });
  const fixed = new Date('2020-01-01T00:00:00Z');
  const article = (title, slug) => `---\ntitle: ${title}\nslug: ${slug}\n---\n`;
  const note = join(content, 'note.md');
  const other = join(content, 'other.md');
  await writeFile(note, article('Alpha', 'first'));
  await writeFile(other, article('Gamma', 'third'));
  await utimes(note, fixed, fixed);
  await utimes(other, fixed, fixed);
  store.list();
  const parsed = t.mock.method(store, 'row');
  const candidates = () => Array.from(store.completionArticles(), ({ title, route }) => [title, route]);
  assert.deepEqual(candidates(), [['Alpha', '/first'], ['Gamma', '/third']]);
  assert.equal(parsed.mock.callCount(), 0);

  // An editor can overwrite equal-length content and restore the exact original mtime.
  await writeFile(note, article('Zebra', 'later'));
  await utimes(note, fixed, fixed);
  assert.deepEqual(candidates(), [['Gamma', '/third'], ['Zebra', '/later']]);
  assert.equal(parsed.mock.callCount(), 1);
  await writeFile(join(root, 'replacement'), article('Bravo', 'other'));
  await utimes(join(root, 'replacement'), fixed, fixed);
  await rename(join(root, 'replacement'), note);
  assert.deepEqual(candidates(), [['Bravo', '/other'], ['Gamma', '/third']]);
  assert.equal(parsed.mock.callCount(), 2);

  await utimes(other, fixed, new Date('2021-01-01T00:00:00Z'));
  await mkdir(join(content, 'archive'));
  const moved = join(content, 'archive', 'renamed.md');
  await rename(note, moved);
  assert.deepEqual(candidates(), [['Gamma', '/third'], ['Bravo', '/archive/other']]);
  await link(moved, join(root, 'outside-link'));
  assert.deepEqual(candidates(), [['Gamma', '/third']]);
  await rm(join(root, 'outside-link'));
  assert.equal(candidates().length, 2);
  await rm(moved);
  await symlink(other, moved);
  assert.deepEqual(candidates(), [['Gamma', '/third']]);

  if (process.getuid?.() !== 0) {
    await chmod(other, 0o000);
    try { assert.throws(candidates, { code: 'EACCES' }); }
    finally { await chmod(other, 0o600); }
  }
  await rm(other);
  assert.deepEqual(candidates(), []);
  await rename(content, join(root, 'previous-root'));
  await mkdir(content);
  assert.throws(candidates, { status: 503 });
});

function installedHeaderIO() {
  if (process.platform !== 'darwin' || process.permission) return null;
  try {
    return createRequire(import.meta.url)(`../../Sources/RepoPressWorkbenchServer/native/.build/${process.arch}/directory-attributes.node`);
  } catch (error) {
    if (['MODULE_NOT_FOUND', 'ERR_DLOPEN_FAILED', 'ERR_DLOPEN_DISABLED'].includes(error.code)) return null;
    throw error;
  }
}

// Observe both the portable descriptor reader and the optional Darwin reader.
function observeHeaderReads(t, aroundRead) {
  const native = installedHeaderIO();
  const readers = [[fs, 'readSync']];
  if (native?.readHeader) readers.push([native, 'readHeader']);
  return readers.map(([api, key]) => {
    const original = api[key];
    return t.mock.method(api, key, (fd, ...args) => aroundRead(fd, () => original(fd, ...args)));
  });
}

test('completion rejects a root replaced while resolving matching or empty results', async t => {
  for (const query of ['original', 'absent']) {
    const { root, content } = await fixture(t);
    await writeFile(join(content, 'note.md'), '# Original');
    const store = new MarkdownStore(content, 'Original', { structured: true });
    const hooks = observeHeaderReads(t, (_fd, read) => {
      const count = read();
      fs.renameSync(content, join(root, 'moved'));
      fs.mkdirSync(content);
      fs.writeFileSync(join(content, 'note.md'), '# Replacement');
      return count;
    });
    syncBuiltinESMExports();
    try { assert.throws(() => store.completionArticles(query, 12), { status: 503 }); }
    finally { for (const hook of hooks) hook.mock.restore(); syncBuiltinESMExports(); }
  }
});

// Hold one real open callback so the filesystem or active site can change mid-request.
function pauseHeaderOpen(t, at = 1) {
  const reached = Promise.withResolvers();
  const gate = Promise.withResolvers();
  let count = 0;
  const native = installedHeaderIO();
  let hook;
  if (native?.openBatch) {
    const open = native.openBatch;
    hook = t.mock.method(native, 'openBatch', async paths => {
      const hold = count < at && count + paths.length >= at;
      count += paths.length;
      const descriptors = await open(paths);
      if (hold) { reached.resolve(); await gate.promise; }
      return descriptors;
    });
  } else {
    const open = fs.open;
    hook = t.mock.method(fs, 'open', (path, flags, callback) => {
      if (++count !== at) return open(path, flags, callback);
      return open(path, flags, (error, descriptor) => {
        reached.resolve();
        gate.promise.then(() => callback(error, descriptor));
      });
    }, { times: at });
  }
  syncBuiltinESMExports();
  return {
    async waitFor(request) {
      await Promise.race([reached.promise, Promise.resolve(request).then(() => assert.fail('expected a pending header open'))]);
    },
    release() { gate.resolve(); hook.mock.restore(); syncBuiltinESMExports(); }
  };
}

test('a rename during a pending batch refreshes the selected route and cutoff', {
  skip: process.platform !== 'darwin'
}, async t => {
  const { content } = await fixture(t);
  const latest = join(content, 'latest.md');
  await writeFile(latest, '# Needle newest');
  await utimes(latest, 200, 200);
  for (let i = 0; i < 30; i++) {
    const path = join(content, `older-${i}.md`);
    await writeFile(path, `# Needle ${i % 3}`);
    await utimes(path, 100, 100);
  }
  const store = new MarkdownStore(content, 'Search', { structured: true });
  const pause = pauseHeaderOpen(t);
  const pending = store.completionArticles('needle', 12, true);
  try {
    await pause.waitFor(pending);
    await rename(latest, join(content, 'renamed.md'));
    await writeFile(latest, '# Different');
    await utimes(latest, 200, 200);
  } finally { pause.release(); }
  const expected = new MarkdownStore(content, 'List', { structured: true }).list().drafts
    .filter(row => row.title.startsWith('Needle')).slice(0, 12).map(({ title, route, folder }) => ({ title, route, folder }));
  assert.equal(expected[0].route, '/renamed');
  assert.deepEqual(await pending, expected);
});

test('front matter lookup and editing agree on fence boundaries and following blank lines', () => {
  for (const fence of ['---', '+++']) {
    for (const [suffix, separator, body] of [
      ['', '', ''], ['\n', '\n', ''], ['\n# Heading', '', '# Heading'],
      ['\n\n\n# Heading\n---', '\n', '\n# Heading\n---']
    ]) {
      const source = fence + '\n\u00a0' + fence + '\t' + suffix;
      const parsed = parseMarkdownDocument(source, 'notes/item.md');
      const link = parseMarkdownDocument(source, 'notes/item.md', { linkOnly: true, metadataOnly: true });
      assert.equal(link.meta.title, body ? 'Heading' : 'item');
      assert.equal(parsed.body, body);
      assert.equal(parsed._parsed.separatorAfterFence, separator);
      const edited = serializeMarkdownDocument(parsed, { title: 'Updated' });
      assert.equal(parseMarkdownDocument(edited, 'notes/item.md').body, body);
    }
  }
});

test('link completion keeps list order for ties and only opens files for the displayed matches', async t => {
  const { content } = await fixture(t);
  const fixed = new Date('2020-01-01T00:00:00Z');
  for (let i = 0; i < 18; i++) {
    const path = join(content, `item-${i}.md`);
    await writeFile(path, `---\ntitle: Title ${i % 2}\n---\n`);
    await utimes(path, fixed, fixed);
  }
  const store = new MarkdownStore(content, 'Articles', { structured: true });
  const articles = store.list().drafts;
  const opens = t.mock.method(fs, 'openSync');
  syncBuiltinESMExports();
  t.after(() => { opens.mock.restore(); syncBuiltinESMExports(); });
  for (const [query, count] of [['title', 12], ['ITEM-17', 1], ['absent', 0]]) {
    const bodyMarkdown = '[[' + query;
    const payload = { trigger: '[[', query, bodyMarkdown, cursor: bodyMarkdown.length };
    const expected = buildCompletions({ ...payload, articles });
    const result = buildCompletions({ ...payload, searchArticles: (q, limit) => store.completionArticles(q, limit) });
    assert.deepEqual(result, expected);
    assert.equal(result.candidates.length, count);
    assert.equal(opens.mock.calls.filter(call => call.arguments[0].endsWith('.md')).length, count);
    opens.mock.resetCalls();
  }
});

test('cold completion ranks whole timestamp ties, stops before older headers and refreshes a partial index', async t => {
  const { content } = await fixture(t);
  const recent = new Date('2025-01-01T00:00:00Z');
  const older = new Date('2020-01-01T00:00:00Z');
  const archive = join(content, 'archive');
  await mkdir(archive);
  for (let i = 0; i < 900; i++) {
    const path = join(i < 18 ? content : archive, `file-${i}.md`);
    const date = i < 18 ? recent : older;
    await writeFile(path, `---\ntitle: Needle ${i % 3}\n---\n`);
    await utimes(path, date, date);
  }
  const oracle = new MarkdownStore(content, 'Reference', { structured: true });
  const store = new MarkdownStore(content, 'Cold', { structured: true });
  const parsed = t.mock.method(store, 'row');
  const search = query => {
    const bodyMarkdown = '[[' + query;
    const payload = { trigger: '[[', query, bodyMarkdown, cursor: bodyMarkdown.length };
    const expected = buildCompletions({ ...payload, articles: oracle.list().drafts });
    const result = buildCompletions({ ...payload, searchArticles: (q, limit) => store.completionArticles(q, limit) });
    assert.deepEqual(result, expected);
    return result.candidates;
  };
  assert.equal(search('Needle').length, 12);
  assert.equal(parsed.mock.callCount(), 18);
  parsed.mock.resetCalls();
  assert.equal(search('Needle').length, 12);
  assert.equal(parsed.mock.callCount(), 0);

  // Move an unindexed article ahead of the cutoff. Its filename gives no hint about the title.
  const moved = join(content, 'promoted.md');
  await rename(join(archive, 'file-899.md'), moved);
  await writeFile(moved, '---\ntitle: Needle promoted\n---\n');
  await utimes(moved, recent, new Date('2025-01-02T00:00:00Z'));
  assert.equal(search('Needle')[0].replacement, '[Needle promoted](/promoted)');
  assert.equal(parsed.mock.callCount(), 1);
  assert.equal(search('file-899').length, 0);

  // Do not create a 1001st article. External files stay readable within the directory entry budget.
  for (let i = 900; i < 1000; i++) await writeFile(join(archive, `file-${i}.md`), 'older');
  assert.throws(() => store.create('Over capacity'), { status: 413 });
  await writeFile(join(archive, 'file-1000.md'), 'older');
  assert.equal(store.list().drafts.length, 1001);
  assert.equal(store.completionArticles('needle', 1).length, 1);
  assert.doesNotThrow(() => store.search('needle'));
});

test('cold and cached same-time titles follow the host collation at the cutoff', async t => {
  const { content } = await fixture(t);
  const titles = [
    'A', 'a', 'aa', 'AB', 'aB', 'A B', 'a  b', 'ab', 'a1', 'A010', 'a10', 'a2',
    '10', '2', '0 A', 'z', 'Z', 'same', 'same', 'same', 'A-B', 'A_B', 'A.B',
    'Éclair', 'E\u0301clair', 'Ä', 'Å', 'Ö', 'ß', 'SS', '中文', 'Ｚ', '🙂'
  ];
  for (const [i, title] of titles.entries()) {
    const path = join(content, `title-${i}.md`);
    await writeFile(path, `---\ntitle: "${title}"\n---\n`);
    await utimes(path, 100, 100);
  }
  const store = new MarkdownStore(content, 'Test', { structured: true });
  // Directory order breaks actual collation ties. Keep the oracle independent of store sorting.
  const ordered = store.paths().map(relative => ({
    title: titles[Number(/title-(\d+)/u.exec(relative)[1])],
    route: '/' + relative.slice(0, -3), folder: ''
  })).sort((a, b) => a.title.localeCompare(b.title));
  assert.deepEqual(await store.completionArticles('', 12, true), ordered.slice(0, 12));
  assert.deepEqual(await store.completionArticles('', Infinity, true), ordered);
});

test('read-ahead stops before an older unreadable header once a whole timestamp group fills the limit', {
  skip: process.platform !== 'darwin' || process.getuid?.() === 0
}, async t => {
  const { content } = await fixture(t);
  for (const [name, time] of [['Zeta', 200], ['Alpha', 200], ['Beta', 200], ['Older', 100], ['Old2', 100], ['Old3', 100], ['Old4', 100]]) {
    const path = join(content, name + '.md');
    await writeFile(path, '# Match ' + name);
    await utimes(path, time, time);
  }
  const older = join(content, 'Older.md');
  const store = new MarkdownStore(content, 'Test', { structured: true });
  await chmod(older, 0o000);
  try {
    const rows = await store.completionArticles('match', 2, true);
    assert.deepEqual(rows.map(row => row.title), ['Match Alpha', 'Match Beta']);
    const opens = t.mock.method(fs, 'open');
    syncBuiltinESMExports();
    try {
      assert.deepEqual(await store.completionArticles('match', 2, true), rows);
      assert.equal(opens.mock.callCount(), 0);
    } finally { opens.mock.restore(); syncBuiltinESMExports(); }
    await assert.rejects(async () => store.completionArticles('older', 2, true), { code: 'EACCES' });
  } finally { await chmod(older, 0o600); }
});

test('Darwin bulk inventory preserves file identity, traversal ties and per-entry fallback', {
  skip: process.platform !== 'darwin'
}, async t => {
  const { content, root } = await fixture(t);
  const source = fileURLToPath(new URL('../../Sources/RepoPressWorkbenchServer/', import.meta.url));
  // Keep the installed relative layout so both the shared browser modules
  // and the Node dependencies resolve, but build the native addon in isolation.
  const server = join(root, 'RepoPressWorkbenchServer');
  const app = join(root, 'PersonalSitePublisherMac');
  await mkdir(server);
  await mkdir(app);
  await symlink(join(source, '..', 'PersonalSitePublisherMac', 'Resources'), join(app, 'Resources'));
  const modulePath = join(server, 'markdown-store.mjs');
  fs.copyFileSync(join(source, 'markdown-store.mjs'), modulePath);
  for (const name of fs.readdirSync(source)) {
    if (name.endsWith('.mjs') && name !== 'markdown-store.mjs') await symlink(join(source, name), join(server, name));
  }
  const path = join(content, 'éclair.md');
  const nested = join(content, 'sub');
  await mkdir(nested);
  for (const item of [path, join(nested, 'other.md'), join(content, 'fallback.md')]) {
    await writeFile(item, '# Same');
    fs.utimesSync(item, new Date(-1001), new Date(-1001));
  }
  await chmod(path, 0o640);
  await symlink(path, join(content, 'symlink.md'));
  await link(path, join(root, 'extra-link'));
  const loadStore = async suffix => new (await import(pathToFileURL(modulePath).href + '?' + suffix)).MarkdownStore(
    content, 'Test', { structured: true });
  const reference = await loadStore('no-addon');
  const original = await reference.completionArticles('');
  assert.equal(original.length, 2);
  await rm(join(root, 'extra-link'));
  const expected = reference.list().drafts.map(({ title, route, folder }) => ({ title, route, folder }));

  const native = join(server, 'native');
  await mkdir(native);
  for (const file of ['Makefile', 'directory-attributes.c', 'open-batch.c', 'checked-header.c']) fs.copyFileSync(join(source, 'native', file), join(native, file));
  execFileSync('make', ['-C', native, 'NODE=' + process.execPath]);
  const require = createRequire(modulePath);
  const binary = join(native, '.build', process.arch, 'directory-attributes.node');
  const read = require(binary);
  const statPath = fs.lstatSync;
  let unsupported = false, stale = false, chunks = 0, checked = false;
  require.cache[require.resolve(binary)].exports = fd => {
    const chunk = read(fd);
    assert.ok(chunk);
    if (unsupported && !chunk[0].length) return null; // Discard partial directory results.
    chunks++;
    const [names, words] = chunk;
    names.forEach((name, i) => {
      if (name === 'fallback.md') delete names[i]; // Simulate missing filesystem attributes.
      if (name.normalize('NFC') !== 'éclair.md') return;
      const st = statPath(path, { bigint: true });
      const [dev, ino, mode, links, size, mtime, ctime] = words.slice(7 * i, 7 * i + 7);
      assert.deepEqual([dev, ino, mode, links, size, BigInt.asIntN(64, mtime), BigInt.asIntN(64, ctime)],
        [st.dev, st.ino, st.mode, st.nlink, st.size, st.mtimeNs, st.ctimeNs]);
      checked = true;
      if (stale) words[7 * i + 1]++;
    });
    return chunk;
  };
  const wrapped = require.cache[require.resolve(binary)].exports;
  wrapped.readHeader = read.readHeader;
  wrapped.openBatch = read.openBatch;
  assert.throws(() => read.openBatch(Array(25).fill(path)), TypeError);
  assert.throws(() => read.openBatch(['bad\0path']), TypeError);
  const canonical = fs.realpathSync(content);
  const [good, missing, long, symlinkFD] = await read.openBatch([
    fs.realpathSync(path), join(canonical, 'gone'), '/'.repeat(1024), join(canonical, 'symlink.md')
  ]);
  try {
    assert.ok(good >= 0);
    assert.equal(missing, -osConstants.errno.ENOENT);
    assert.equal(long, -osConstants.errno.ENAMETOOLONG);
    assert.ok(symlinkFD < 0);
    const dirFD = fs.openSync(content, fs.constants.O_DIRECTORY);
    try {
      let chunk;
      do { chunk = read(dirFD); assert.ok(chunk?.[0].length); }
      while (!chunk[0].some(n => n.normalize('NFC') === 'éclair.md'));
      const i = chunk[0].findIndex(n => n?.normalize('NFC') === 'éclair.md') * 7;
      const scratch = Buffer.alloc(3);
      assert.equal(read.readHeader(good, chunk[1], i, scratch), 3);
      assert.equal(scratch.toString(), '# S');
      assert.equal(read.readHeader(-1, chunk[1], i, scratch), -osConstants.errno.EBADF);
      chunk[1][i + 1]++;
      assert.equal(read.readHeader(good, chunk[1], i, scratch), null);
      assert.throws(() => read.readHeader(good, chunk[1], chunk[1].length, scratch), TypeError);
    } finally { fs.closeSync(dirFD); }
  } finally { for (const fd of [good, missing, long, symlinkFD]) if (fd >= 0) fs.closeSync(fd); }
  const store = await loadStore('with-addon');
  const stats = t.mock.method(fs, 'lstatSync');
  syncBuiltinESMExports();
  try {
    assert.deepEqual(await store.completionArticles('same', 12, true), expected);
    const markdownStats = () => stats.mock.calls.map(call => call.arguments[0]).filter(p => p.endsWith('.md'));
    assert.deepEqual(markdownStats(), [fs.realpathSync(join(content, 'fallback.md'))]);
    assert.ok(checked && chunks >= 4);
    stale = true;
    assert.deepEqual(await store.completionArticles('same', 12, true), expected);
    assert.ok(markdownStats().some(p => p.endsWith('/other.md')), 'identity mismatch triggers a full path-based rescan');
    stale = false;
    stats.mock.resetCalls();
    unsupported = true;
    assert.deepEqual(await store.completionArticles('same', 12, true), expected);
    assert.equal(markdownStats().length, 3);
    unsupported = false;
    const replacement = join(root, 'replacement');
    await writeFile(replacement, '# Edit');
    fs.utimesSync(replacement, new Date(-1001), new Date(-1001));
    await rename(replacement, path);
    await rename(join(nested, 'other.md'), join(nested, 'moved.md'));
    const latest = reference.list().drafts.map(({ title, route, folder }) => ({ title, route, folder }));
    assert.deepEqual(await store.completionArticles('', 12, true), latest);
  } finally {
    stats.mock.restore();
    syncBuiltinESMExports();
  }
});

test('two 24-file batches overlap reads and release every descriptor before returning or rescanning', {
  skip: process.platform !== 'darwin'
}, async t => {
  const { content } = await fixture(t);
  for (let i = 0; i < 96; i++) {
    const path = join(content, i + '.md');
    await writeFile(path, '# Match ' + (i % 5));
    const time = 100 + Math.floor(i / 24);
    await utimes(path, time, time);
  }

  for (const scenario of ['all', 'cutoff', 'read error', 'fd limit', 'rename']) {
    const store = new MarkdownStore(content, 'Test', { structured: true });
    const limit = ['cutoff', 'read error'].includes(scenario) ? 12 : Infinity;
    const { open, openSync, closeSync } = fs;
    const paths = [];
    const live = new Set();
    let opening = 0, peak = 0, reads = 0;
    const recordPeak = () => { peak = Math.max(peak, opening + live.size); };
    const hooks = [
      t.mock.method(fs, 'open', (path, flags, callback) => {
        paths.push(path);
        opening++;
        recordPeak();
        if (scenario === 'fd limit' && paths.length === 25) {
          return queueMicrotask(() => {
            opening--;
            callback(Object.assign(new Error('fd limit'), { code: 'EMFILE' }));
          });
        }
        return open(path, flags, (error, fd) => {
          opening--;
          if (!error) live.add(fd);
          callback(error, fd);
        });
      }),
      t.mock.method(fs, 'openSync', (path, ...args) => {
        const fd = openSync(path, ...args);
        if (typeof path === 'string' && path.endsWith('.md')) live.add(fd);
        recordPeak();
        return fd;
      }),
      t.mock.method(fs, 'closeSync', fd => { closeSync(fd); live.delete(fd); }),
      ...observeHeaderReads(t, (fd, read) => {
        if (live.has(fd) && ++reads === 1) {
          assert.equal(paths.length, 48, 'both batches submitted before the first read');
          assert.equal(opening, 24, 'second batch has outstanding callbacks during first read');
          if (scenario === 'read error') throw Object.assign(new Error('read failed'), { code: 'EIO' });
          if (scenario === 'rename') {
            fs.renameSync(paths[24], join(content, 'renamed.md'));
            fs.writeFileSync(paths[24], '# Replaced');
          }
        }
        return read();
      })
    ];
    const native = installedHeaderIO();
    if (native?.openBatch) {
      const openBatch = native.openBatch;
      hooks.push(t.mock.method(native, 'openBatch', async batch => {
        const first = paths.length;
        paths.push(...batch);
        opening += batch.length;
        recordPeak();
        const descriptors = await openBatch(batch);
        if (scenario === 'fd limit' && first === 24) {
          closeSync(descriptors[0]);
          descriptors[0] = -osConstants.errno.EMFILE;
        }
        opening -= batch.length;
        for (const fd of descriptors) if (fd >= 0) live.add(fd);
        return descriptors;
      }));
    }
    syncBuiltinESMExports();
    let rows;
    try {
      if (scenario === 'read error') await assert.rejects(store.completionArticles('match', limit, true), { code: 'EIO' });
      else rows = await store.completionArticles('match', limit, true);
      assert.equal(peak, 48, scenario);
      assert.equal(opening, 0, scenario);
      assert.equal(live.size, 0, scenario);
      if (scenario === 'cutoff') assert.equal(reads, 24);
      if (['cutoff', 'read error', 'fd limit'].includes(scenario)) assert.equal(paths.length, 48);
    } finally {
      for (const hook of hooks) hook.mock.restore();
      syncBuiltinESMExports();
    }
    if (rows) {
      const expected = new MarkdownStore(content, 'Reference', { structured: true }).list().drafts
        .filter(row => row.title.startsWith('Match')).slice(0, limit).map(({ title, route, folder }) => ({ title, route, folder }));
      assert.deepEqual(rows, expected, scenario);
    }
  }
});

test('cold link lookup ranks across file batches and keeps full parser fallback semantics', async t => {
  const { content } = await fixture(t);
  const folder = join(content, 'notes');
  await mkdir(folder);
  const fixed = new Date('2025-02-01T00:00:00Z');
  for (let i = 0; i < 72; i++) {
    const path = join(folder, i === 0 ? 'index.MD' : `entry-${i}.md`);
    const body = [
      '---\ntitle: "Éclair"\nslug: /alpha/\n---',
      '+++\ntitle = "E\\u0301clair"\nslug = "///"\n+++',
      '---\ntitle: Duplicate\ntitle: Fallback\nslug: discarded\n---',
      '---\ntags: []\n---\n\n# Heading',
      '---\ntitle: Unclosed\n# Body fallback',
      '# An ordinary heading'
    ][i % 6];
    await writeFile(path, body.replaceAll('\n', '\r\n'));
    await utimes(path, fixed, fixed);
  }
  const articles = new MarkdownStore(content, 'Reference', { structured: true }).list().drafts;
  for (const query of ['', 'clair', '/notes', 'discarded', 'heading', 'fallback']) {
    const payload = { trigger: '[[', query, bodyMarkdown: '[[' + query, cursor: 2 + query.length };
    const cold = new MarkdownStore(content, 'Cold', { structured: true });
    assert.deepEqual(buildCompletions({ ...payload, searchArticles: (q, n) => cold.completionArticles(q, n) }),
      buildCompletions({ ...payload, articles }));
  }
});

test('cold and deferred link headers agree with the list across escaping, fallback, and later edits', async t => {
  const { content } = await fixture(t);
  await mkdir(join(content, 'notes'));
  const write = (name, text) => writeFile(join(content, 'notes', name), text);
  await write('escape.md', '+++\ntitle = "\\u91D1"\nslug = "\\u0070ath"\n+++');
  await write('sigma.md', '---\ntitle: ΟΣ\nslug: /end/\n---\n');
  await write('ΟΣ.md', ''); // Removing .md changes the context for lowercasing the final sigma.
  await write('plain.md', "---\ntitle: 'O''Brien'\nslug: /new/\n---\nnot a title");
  await write('heading.md', '\ufeff# 现存标题\r\n\r\nbody-only');
  await write('last.md', '# Short');
  await write('long.md', '# Long\n' + 'unused text '.repeat(150));
  const store = new MarkdownStore(content, 'Live', { structured: true });
  const check = query => {
    const list = new MarkdownStore(content, 'Reference', { structured: true }).list().drafts;
    const payload = { trigger: '[[', query, bodyMarkdown: '[[' + query, cursor: 2 + query.length };
    assert.deepEqual(buildCompletions({ ...payload, searchArticles: (q, n) => store.completionArticles(q, n) }),
      buildCompletions({ ...payload, articles: list }));
  };
  for (const q of ['金', 'missing', 'body-only', 'ος', '/notes/new', "O'Brien", '现存', 'missing again']) check(q);
  await rename(join(content, 'notes', 'last.md'), join(content, 'notes', 'moved.md'));
  await write('heading.md', '# 替换标题');
  for (const q of ['现存', '替换', 'last', 'moved', '']) check(q);
});

test('checkpointed headers preserve full-list ordering after offline edits, moves and replacements', async t => {
  const { root, content } = await fixture(t);
  const dataDir = join(root, 'cache');
  const siteID = randomUUID();
  const fixed = new Date('2020-01-01T00:00:00Z');
  const note = title => `---\ntitle: ${title}\n---\nprivate-body-marker`;
  for (let i = 0; i < 16; i++) {
    const path = join(content, `item-${i}.md`);
    await writeFile(path, note(['Élan', 'eagle', '同名', '同名'][i % 4]));
    await utimes(path, fixed, fixed);
  }
  const firstDB = openWorkbenchDatabase(dataDir);
  try {
    const first = new MarkdownStore(content, 'Test', { structured: true, siteID, database: firstDB });
    const parsed = t.mock.method(first, 'row');
    assert.deepEqual(first.completionArticles('no matches'), []);
    if (['darwin', 'linux'].includes(process.platform)) assert.equal(parsed.mock.callCount(), 0);
    first.checkpointCompletionIndex();
    const snapshot = firstDB.getState(`completion-headers:${siteID}`);
    assert.equal(JSON.parse(snapshot).entries.length, 16);
    assert.ok(!snapshot.includes('private-body-marker'));
  } finally { firstDB.close(); }

  // Keep the edited title's size and mtime. Also change a route and replace an inode.
  await writeFile(join(content, 'item-1.md'), note('zebra'));
  await utimes(join(content, 'item-1.md'), fixed, fixed);
  await rename(join(content, 'item-2.md'), join(content, 'moved.md'));
  await writeFile(join(root, 'new.md'), note('first'));
  await utimes(join(root, 'new.md'), fixed, new Date('2025-01-01T00:00:00Z'));
  await rename(join(root, 'new.md'), join(content, 'item-0.md'));
  await rm(join(content, 'item-3.md'));
  await link(join(content, 'item-4.md'), join(root, 'outside-link'));
  const db = openWorkbenchDatabase(dataDir);
  t.after(() => db.close());
  const options = { structured: true, siteID, database: db };
  const restored = new MarkdownStore(content, 'Test', options);
  const parsed = t.mock.method(restored, 'row');
  const reference = new MarkdownStore(content, 'Reference', { structured: true }).list().drafts;
  for (const query of ['', 'MOVED', 'item-2', 'first', '同名', 'zebra']) {
    const payload = { trigger: '[[', query, bodyMarkdown: '[[' + query, cursor: 2 + query.length };
    assert.deepEqual(buildCompletions({ ...payload, searchArticles: (q, limit) => restored.completionArticles(q, limit) }),
      buildCompletions({ ...payload, articles: reference }));
  }
  assert.equal(parsed.mock.callCount(), 3);

  for (const failure of ['different parser settings', 'corrupt snapshot']) {
    if (failure === 'corrupt snapshot') db.setState(`completion-headers:${siteID}`, '{');
    const cold = new MarkdownStore(content, 'Test', { ...options, frontMatterFormat: failure === 'corrupt snapshot' ? 'yaml' : 'toml' });
    const reads = t.mock.method(cold, 'row');
    assert.equal(cold.completionArticles('no matches').length, 0);
    assert.equal(cold.completionArticles('').length, reference.length);
    assert.equal(reads.mock.callCount(), reference.length, failure);
  }
});

test('article completion API isolates sites and refreshes files edited while a site is inactive', async t => {
  const root = await mkdtemp(join(tmpdir(), 'repopress-completion-sites-'));
  t.after(() => rm(root, { recursive: true }));
  const sites = [];
  for (const name of ['Alpha', 'Bravo']) {
    const repoPath = join(root, name);
    await mkdir(join(repoPath, 'content', 'posts'), { recursive: true });
    await writeFile(join(repoPath, 'hugo.toml'), `title = "${name}"\n`);
    await writeFile(join(repoPath, 'content', 'posts', 'note.md'), `---\ntitle: ${name}\n---\n`);
    sites.push({ id: randomUUID(), name, repoPath, capabilities: { allowSiteSwitch: true } });
  }
  const cfgPath = join(root, 'workbench.json');
  await writeFile(cfgPath, JSON.stringify({ version: 1, dataDir: join(root, 'data'), sites }));
  let run = await listenConfig(t, loadConfigFile(cfgPath));
  let { token } = await run.pair();
  const api = (...args) => run.api(...args);
  const completions = (query, siteID) => api('editor/completions', {
    trigger: '[[', query, bodyMarkdown: '[[' + query, cursor: 2 + query.length
  }, token, { 'X-RepoPress-Site': siteID });
  async function matches(query, siteID) {
    const result = await completions(query, siteID);
    assert.equal(result.status, 200);
    return result.data.candidates.map(item => item.replacement);
  }
  const [a, b] = sites;
  assert.deepEqual(await matches('', a.id), ['[Alpha](/note)']);
  const posts = join(a.repoPath, 'content', 'posts');
  const dormant = join(posts, 'dormant.md');
  await writeFile(dormant, '---\ntitle: Dormant\n---\n');
  await utimes(dormant, 100, 100);
  for (let i = 0; i < 12; i++) await writeFile(join(posts, `batch-${i}.md`), `# Batch ${i}\n`);
  assert.equal((await matches('batch', a.id)).length, 12);
  assert.equal((await api('site/switch', { siteID: b.id }, token)).status, 200);
  assert.deepEqual(await matches('', b.id), ['[Bravo](/note)']);
  assert.equal((await completions('', a.id)).status, 412);
  await rename(join(posts, 'note.md'), join(posts, 'new-name.md'));
  await writeFile(join(posts, 'new-name.md'), '---\ntitle: Delta\n---\n');
  await rename(dormant, join(posts, 'awake.md'));
  await writeFile(join(posts, 'awake.md'), '---\ntitle: Woke up\n---\n');
  const newest = new Date('2099-01-01T00:00:00Z');
  await utimes(join(posts, 'new-name.md'), newest, newest);
  await utimes(join(posts, 'awake.md'), newest, newest);
  assert.equal((await api('site/switch', { siteID: a.id }, token)).status, 200);
  assert.deepEqual((await matches('', a.id)).slice(0, 2), ['[Delta](/new-name)', '[Woke up](/awake)']);
  assert.deepEqual(await matches('NEW-NAME', a.id), ['[Delta](/new-name)']);
  assert.deepEqual(await matches('Woke up', a.id), ['[Woke up](/awake)']);
  assert.deepEqual(await matches('dormant', a.id), []);
  assert.deepEqual(await matches('note', a.id), []);
  assert.deepEqual(await matches('Alpha', a.id), []);
  assert.deepEqual(await matches('Bravo', a.id), []);
  await run.app.close();
  await rename(join(posts, 'awake.md'), join(posts, 'latest.md'));
  run = await listenConfig(t, loadConfigFile(cfgPath));
  ({ token } = await run.pair());
  assert.deepEqual(await matches('Woke up', a.id), ['[Woke up](/latest)']);
  assert.deepEqual(await matches('awake', a.id), []);
  assert.equal((await api('site/switch', { siteID: b.id }, token)).status, 200);
  assert.deepEqual(await matches('', b.id), ['[Bravo](/note)']);
});

test('900-article HTTP lookup agrees with a fresh list after edits, replacements, renames and site switches', async t => {
  const { root } = await fixture(t);
  const sites = [];
  for (const [name, count] of [['Alpha', 900], ['Bravo', 40]]) {
    const repoPath = join(root, name);
    const content = join(repoPath, 'content', 'posts');
    await mkdir(content, { recursive: true });
    await writeFile(join(repoPath, 'hugo.toml'), `title = "${name}"\n`);
    for (let i = 0; i < count; i++) {
      const path = join(content, `${i}.md`);
      await writeFile(path, `---\ntitle: ${i % 5 ? name + ' ' + i : '同名'}\n---\n`);
      const time = 1700000000 + Math.floor(i / 45);
      await utimes(path, time, time);
    }
    sites.push({ id: randomUUID(), name, repoPath, capabilities: { allowSiteSwitch: true } });
  }
  const cfgPath = join(root, 'workbench.json');
  await writeFile(cfgPath, JSON.stringify({ version: 1, dataDir: join(root, 'data'), sites }));
  const run = await listenConfig(t, loadConfigFile(cfgPath));
  let { token } = await run.pair();
  const [a, b] = sites;
  const request = (site, query) => {
    const payload = { trigger: '[[', query, bodyMarkdown: '[[' + query, cursor: 2 + query.length };
    return run.api('editor/completions', payload, token, { 'X-RepoPress-Site': site.id });
  };
  const switchTo = async site => assert.equal((await run.api('site/switch', { siteID: site.id }, token)).status, 200);
  const compare = async (site, queries) => {
    const articles = new MarkdownStore(join(site.repoPath, 'content', 'posts'), site.name, { structured: true }).list().drafts;
    for (const query of queries) {
      const response = await request(site, query);
      assert.equal(response.status, 200);
      assert.deepEqual(response.data, buildCompletions({
        trigger: '[[', query, bodyMarkdown: '[[' + query, cursor: 2 + query.length, articles
      }));
    }
  };
  if (process.platform === 'darwin') {
    const pause = pauseHeaderOpen(t, 25);
    const pending = request(a, 'alpha');
    try {
      await pause.waitFor(pending);
      await switchTo(b);
      await switchTo(a);
    } finally { pause.release(); }
    assert.equal((await pending).status, 412);

    const pausedLogout = pauseHeaderOpen(t);
    const pendingLogout = request(a, 'absent'); // Scan the older, still unread groups.
    try {
      await pausedLogout.waitFor(pendingLogout);
      assert.equal((await run.api('logout', {}, token)).status, 200);
    } finally { pausedLogout.release(); }
    assert.equal((await pendingLogout).status, 401);
    ({ token } = await run.pair());
  }
  const queries = ['', '同名', 'alpha 1', 'alpha 899', 'delta', 'renamed', 'bravo', 'absent'];
  await compare(a, queries);
  const posts = join(a.repoPath, 'content', 'posts');
  const last = join(posts, '899.md');
  await writeFile(last, '---\ntitle: Delta 899\n---\n');
  await utimes(last, 1700000019, 1700000019);
  await compare(a, queries);
  await switchTo(b);
  await compare(b, queries);
  await rename(last, join(posts, 'renamed.md'));
  const temp = join(posts, '.replacement');
  await writeFile(temp, '---\ntitle: Delta 898\n---\n');
  await utimes(temp, 1700000019, 1700000019);
  await rename(temp, join(posts, '898.md'));
  await switchTo(a);
  await compare(a, queries);
});

test('M1: preview, outline, table edit/paste, completions, snapshots, recycle bin, local drafts and calendar', async t => {
  const root = await mkdtemp(join(tmpdir(), 'repopress-writing-test-'));
  t.after(() => rm(root, { recursive: true }));
  const repo = join(root, 'site');
  const dataDir = join(root, 'data');
  await mkdir(join(repo, 'content', 'posts'), { recursive: true });
  await writeFile(join(repo, 'hugo.toml'), 'title = "Writing Demo"\n');

  const cfg = buildRepoConfig({ repoPath: repo, dataDir, port: 0 });
  const { api, pair } = await listenConfig(t, cfg);
  const { token } = await pair();

  // A document anchor is available even when a site-wide inventory cannot be read.
  const anchorBody = '# 😀 Report\r\n[[#Rep';
  const listProbe = t.mock.method(MarkdownStore.prototype, 'completionArticles');
  const anchor = await api('editor/completions', {
    trigger: '[[', query: '#Rep', bodyMarkdown: anchorBody, cursor: anchorBody.length
  }, token);
  assert.equal(anchor.status, 200);
  assert.equal(anchor.data.candidates[0].replacement, '[😀 Report](#report)');
  assert.equal(listProbe.mock.callCount(), 0);
  listProbe.mock.restore();

  // Create article from template
  const created = (await api('create', { title: 'My Guide', template: 'post' }, token)).data;
  assert.equal(created.siteDraft, true);
  assert.ok(created.body.includes('## 引言'));

  // Preview GFM: source lines, callout, task list, table, mermaid, math, XSS escaping, figure
  const md = [
    '# Heading One',
    '',
    '> [!NOTE]',
    '> Safe note with <script>alert(1)</script> and $E=mc^2$',
    '',
    '- [x] Done task',
    '',
    '| A | B |',
    '| --- | --- |',
    '| 1 | 2 |',
    '',
    '```mermaid',
    'flowchart TD',
    '  A --> B',
    '```',
    '',
    '![Diagram](/images/pic.png "My caption")'
  ].join('\n');
  const preview = (await api('preview', { id: created.id, version: created.version, body: md, sourceLines: true }, token)).data;
  assert.ok(preview.html.includes('data-source-line="1"'));
  assert.ok(preview.html.includes('class="callout callout-note"'));
  assert.ok(preview.html.includes('&lt;script&gt;'));
  assert.ok(preview.html.includes('$E=mc^2$'));
  assert.ok(preview.html.includes('<input type="checkbox" disabled checked>'));
  assert.ok(preview.html.includes('class="language-mermaid"'));
  assert.equal(preview.figures.length, 1);
  assert.equal(preview.figures[0].caption, 'My caption');

  // Outline & completions
  const outline = (await api('outline', { bodyMarkdown: md }, token)).data;
  assert.equal(outline.headings.length, 1);
  assert.equal(outline.headings[0].title, 'Heading One');

  const slashComp = (await api('editor/completions', { trigger: '/', query: 'ta', bodyMarkdown: '/ta', cursor: 3 }, token)).data;
  assert.ok(slashComp.candidates.some(c => c.title === '/table'));
  const codeComp = (await api('editor/completions', { trigger: '```', query: 'sw', bodyMarkdown: '```sw', cursor: 5 }, token)).data;
  assert.equal(codeComp.candidates[0].title, 'swift');

  // Table edit & paste conversion
  const tableMD = '| Col1 | Col2 |\n| --- | --- |\n| a | b |';
  const edited = (await api('editor/table-edit', { bodyMarkdown: tableMD, location: 3, length: 0, command: 'alignRight' }, token)).data;
  assert.equal(edited.edited, true);
  assert.ok(edited.replacement.includes('---:'));
  const navNewRow = (await api('editor/table-edit', { bodyMarkdown: tableMD, location: tableMD.length - 3, length: 0, command: 'navigateForward' }, token)).data;
  assert.equal(navNewRow.edited, true);
  assert.equal(navNewRow.replacement.split('\n').length, 4);

  const fenced = ['~~~~js', '~~~', '# Hidden', '~~~~ trailing', '| h |', '| --- |', '~~~~', '  ## 😀 Visible'].join('\r\n');
  const visible = (await api('outline', { body: fenced }, token)).data.headings;
  assert.deepEqual(visible, [{ level: 2, title: '😀 Visible', start: fenced.indexOf('  ##'), length: '  ## 😀 Visible'.length }]);
  assert.equal((await api('editor/table-edit', { bodyMarkdown: fenced, location: fenced.indexOf('| h'), command: 'format' }, token)).data.edited, false);

  const narrow = '😀\r\n| H | J |\r\n| --- | --- |\r\n| x | y |\r\nafter';
  const aligned = (await api('editor/table-edit', { bodyMarkdown: narrow, location: narrow.indexOf('y'), command: 'alignCenter' }, token)).data;
  const applied = narrow.slice(0, aligned.range.location) + aligned.replacement + narrow.slice(aligned.range.location + aligned.range.length);
  assert.ok(applied.includes(':---:'));
  assert.ok(applied.endsWith('\r\nafter'));
  assert.equal(applied.slice(aligned.selection.location, aligned.selection.location + aligned.selection.length), 'y');
  const again = (await api('editor/table-edit', { bodyMarkdown: applied, location: aligned.selection.location, command: 'format' }, token)).data;
  assert.equal(again.replacement, aligned.replacement);

  const pasted = (await api('editor/table-paste', { text: 'Name\tScore\nAda\t100', location: 0, length: 0 }, token)).data;
  assert.equal(pasted.converted, true);
  assert.ok(pasted.replacement.includes('| Name | Score |'));

  // Snapshots, diff & restore (auto-backups current before restoring)
  const v1 = (await api('save', { ...created, body: 'Version one line\n' }, token)).data;
  assert.equal((await api('snapshot', { id: v1.id, version: v1.version }, token)).status, 200);
  const v2 = (await api('save', { ...v1, body: 'Version two line\nExtra line\n' }, token)).data;
  const versions = (await api('versions', { id: v2.id, version: v2.version }, token)).data.versions;
  assert.equal(versions.length, 1);
  const diff = (await api('version-diff', { id: v2.id, version: v2.version, snapshot: versions[0].id }, token)).data;
  assert.ok(diff.added >= 1 && diff.removed >= 1);
  const restored = (await api('version-restore', { id: v2.id, version: v2.version, snapshot: versions[0].id }, token)).data;
  assert.equal(restored.body, 'Version one line\n');
  assert.equal((await api('versions', { id: restored.id, version: restored.version }, token)).data.versions.length, 2);

  // Batch replace preview & confirm + Export + Slug preview + Translation + Calendar
  const slugPrev = (await api('slug-preview', { id: restored.id, slug: 'custom-slug' }, token)).data;
  assert.equal(slugPrev.to, '/custom-slug');
  const exported = (await api('export-markdown', { ...restored, title: 'Exported Title' }, token)).data;
  assert.ok(exported.markdown.includes('title: "Exported Title"'));
  const repPrev = (await api('replace-preview', { query: 'Version one', replacement: 'Version final', targets: [{ id: restored.id }] }, token)).data;
  assert.equal(repPrev.items[0].count, 1);
  const staleBatch = await api('replace-confirm', {
    query: 'Version one', replacement: 'Version final',
    targets: [{ id: restored.id, version: restored.version }, { id: restored.id, version: 'stale' }]
  }, token);
  assert.equal(staleBatch.status, 400);
  assert.equal((await api('open', { id: restored.id }, token)).data.version, restored.version);
  const another = (await api('create', { title: 'Batch target', requestID: randomUUID() }, token)).data;
  const staleSecond = await api('replace-confirm', {
    query: 'Version one', replacement: 'Version final',
    targets: [{ id: restored.id, version: restored.version }, { id: another.id, version: 'stale' }]
  }, token);
  assert.equal(staleSecond.status, 409);
  assert.equal((await api('open', { id: restored.id }, token)).data.version, restored.version);
  assert.equal((await api('replace-confirm', { query: 'Version one', replacement: 'Version final', targets: [{ id: restored.id, version: restored.version }] }, token)).data.updated, 1);
  const afterReplace = (await api('open', { id: restored.id }, token)).data;
  assert.equal(afterReplace.body, 'Version final line\n');

  const tr = (await api('create-translation', { id: afterReplace.id, targetLanguage: 'en' }, token)).data;
  assert.ok(tr.draft.title.includes('(en)'));

  const now = new Date();
  const ym = `${now.getFullYear()}-${String(now.getMonth() + 1).padStart(2, '0')}`;
  const cal = (await api('calendar', { month: ym }, token)).data;
  assert.ok(cal.days.some(d => d.changes.length > 0));

  // Local draft -> transfer to site
  const localDraft = (await api('create', { title: 'Private Idea', localDraft: true }, token)).data;
  assert.equal(localDraft.isLocalDraft, true);
  assert.equal((await api('list', { includeLocal: true }, token)).data.drafts.some(d => d.id === localDraft.id), true);
  const localSnapshot = (await api('snapshot', { id: localDraft.id, version: localDraft.version }, token)).data;
  const transferred = (await api('transfer-to-site', { id: localDraft.id, version: localDraft.version, siteID: cfg.sites[0].id, confirmed: true }, token)).data;
  assert.equal(transferred.isLocalDraft, false);
  assert.equal(transferred.siteDraft, true);
  assert.equal((await api('versions', { id: transferred.id }, token)).data.versions[0].id, localSnapshot.id);
  assert.equal((await api('version-restore', { id: transferred.id, version: transferred.version, snapshot: localSnapshot.id }, token)).status, 200);
  assert.equal((await api('site/backup-export', { confirmed: true }, token)).status, 403);

  // Recycle bin soft-delete & restore
  assert.equal((await api('trash', { id: afterReplace.id, version: afterReplace.version, confirmed: true }, token)).status, 200);
  assert.equal((await api('open', { id: afterReplace.id }, token)).status, 404);
  const recycled = (await api('recycle-list', {}, token)).data.items;
  assert.equal(recycled.length, 1);
  assert.equal((await api('recycle-restore', { id: recycled[0].id, version: recycled[0].version, confirmed: true }, token)).status, 200);
  assert.equal((await api('open', { id: afterReplace.id }, token)).data.body, 'Version final line\n');
});

test('M1: headless daemon Unix socket (0600) supports CLI status, pair, devices and revoke', { timeout: 15_000 }, async t => {
  const root = await mkdtemp(join(tmpdir(), 'repopress-daemon-test-'));
  t.after(() => rm(root, { recursive: true }));
  const repo = join(root, 'site');
  const dataDir = join(root, 'data');
  const socketPath = join(root, 'wb.sock');
  await mkdir(join(repo, 'content', 'posts'), { recursive: true });
  await writeFile(join(repo, 'hugo.toml'), 'title = "Daemon Site"\n');
  const cfgPath = join(root, 'workbench.json');
  await writeFile(cfgPath, JSON.stringify({
    version: 1,
    dataDir,
    controlSocket: socketPath,
    listen: { host: '127.0.0.1', port: 0 },
    sites: [{ name: 'Daemon Site', repoPath: repo }]
  }));

  const entry = fileURLToPath(new URL('../../Sources/RepoPressWorkbenchServer/main.mjs', import.meta.url));
  const child = spawn(process.execPath, [entry, 'serve', '--config', cfgPath, '--no-initial-pair'], {
    stdio: ['ignore', 'pipe', 'pipe']
  });
  const finished = once(child, 'exit');
  t.after(async () => {
    if (child.exitCode === null && child.signalCode === null) child.kill('SIGTERM');
    await finished;
  });

  async function runCLI(args) {
    const proc = spawn(process.execPath, [entry, ...args], { stdio: ['ignore', 'pipe', 'pipe'] });
    const out = [];
    const err = [];
    proc.stdout.on('data', d => out.push(d));
    proc.stderr.on('data', d => err.push(d));
    const [code] = await once(proc, 'exit');
    return { code, stdout: Buffer.concat(out).toString('utf8'), stderr: Buffer.concat(err).toString('utf8') };
  }

  // Wait for control socket to become ready
  let statusRes;
  for (let attempt = 0; attempt < 40; attempt++) {
    statusRes = await runCLI(['status', '--socket', socketPath, '--json']);
    if (statusRes.code === 0) break;
    await new Promise(r => setTimeout(r, 50));
  }
  assert.equal(statusRes.code, 0, statusRes.stderr);
  const socketStat = await stat(socketPath);
  assert.equal(socketStat.mode & 0o777, 0o600);

  const statusObj = JSON.parse(statusRes.stdout);
  assert.equal(statusObj.mode, 'full');
  assert.equal(statusObj.activeSiteName, 'Daemon Site');

  // Issue pairing link via CLI and pair over HTTP
  const pairCLI = await runCLI(['pair', '--socket', socketPath, '--json']);
  assert.equal(pairCLI.code, 0, pairCLI.stderr);
  const { link } = JSON.parse(pairCLI.stdout);
  const parsedLink = new URL(link);
  const code = new URLSearchParams(parsedLink.hash.slice(1)).get('code');

  const pairResp = await fetch(`${parsedLink.origin}/api/pair`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', origin: parsedLink.origin },
    body: JSON.stringify({ code, name: 'Headless Browser' })
  });
  assert.equal(pairResp.status, 200);
  const { token, device } = await pairResp.json();

  // CLI devices lists the paired browser
  const devCLI = await runCLI(['devices', '--socket', socketPath, '--json']);
  assert.equal(devCLI.code, 0, devCLI.stderr);
  const devices = JSON.parse(devCLI.stdout);
  assert.equal(devices.length, 1);
  assert.equal(devices[0].id, device.id);
  assert.equal(devices[0].name, 'Headless Browser');

  // Revoke via CLI invalidates token immediately
  const revCLI = await runCLI(['revoke', device.id, '--socket', socketPath, '--json']);
  assert.equal(revCLI.code, 0, revCLI.stderr);
  assert.equal(JSON.parse(revCLI.stdout).revoked, 1);

  const denied = await fetch(`${parsedLink.origin}/api/list`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', origin: parsedLink.origin, Authorization: `Bearer ${token}` },
    body: '{}'
  });
  assert.equal(denied.status, 401);

  child.kill('SIGTERM');
  assert.deepEqual(await finished, [0, null]);
});


test('M1: built-in direct TLS HTTPS and recycle-bin path-collision guard', async t => {
  const root = await mkdtemp(join(tmpdir(), 'repopress-tls-test-'));
  t.after(() => rm(root, { recursive: true }));
  const repo = join(root, 'site');
  const dataDir = join(root, 'data');
  await mkdir(join(repo, 'content', 'posts'), { recursive: true });
  await writeFile(join(repo, 'hugo.toml'), 'title = "TLS Site"\n');
  const postPath = join(repo, 'content', 'posts', 'hello.md');
  await writeFile(postPath, '---\ntitle: "Hello TLS"\n---\n\nSecure body\n');

  const keyPath = join(root, 'key.pem');
  const certPath = join(root, 'cert.pem');
  execFileSync('openssl', [
    'req', '-x509', '-newkey', 'rsa:2048', '-keyout', keyPath, '-out', certPath,
    '-days', '1', '-nodes', '-subj', '/CN=127.0.0.1'
  ], { stdio: 'pipe' });

  const cfg = buildRepoConfig({
    repoPath: repo,
    dataDir,
    port: 0,
    tls: { certPath, keyPath }
  });
  const app = createWorkbenchServer({ config: cfg });
  await once(app.listen(0, '127.0.0.1'), 'listening');
  t.after(() => app.close());

  const link = new URL(app.issuePairingLink({ local: true }));
  assert.equal(link.protocol, 'https:');
  const code = new URLSearchParams(link.hash.slice(1)).get('code');

  const postTLS = (route, body, headers = {}) => new Promise((resolve, reject) => {
    const data = JSON.stringify(body);
    const req = httpsRequest(`${link.origin}/api/${route}`, {
      method: 'POST',
      rejectUnauthorized: false,
      headers: {
        origin: link.origin,
        'Content-Type': 'application/json',
        'Content-Length': Buffer.byteLength(data),
        ...headers
      }
    }, async res => {
      const parts = [];
      for await (const chunk of res) parts.push(chunk);
      resolve({ status: res.statusCode, headers: res.headers, data: JSON.parse(Buffer.concat(parts)) });
    });
    req.on('error', reject);
    req.end(data);
  });

  const paired = await postTLS('pair', { code });
  assert.equal(paired.status, 200);
  const devUUID = randomUUID();
  const remembered = await postTLS('remember', {}, {
    Authorization: `Bearer ${paired.data.token}`,
    'X-RepoPress-Device': devUUID
  });
  assert.equal(remembered.status, 200);
  assert.equal(remembered.data.deviceKey, undefined);
  const tlsSetCookie = Array.isArray(remembered.headers['set-cookie']) ? remembered.headers['set-cookie'][0] : remembered.headers['set-cookie'];
  const tlsCookiePair = String(tlsSetCookie || '').split(';')[0];
  assert.match(tlsCookiePair, /^__Host-RepoPressDevice=[a-f0-9]{64}$/u);

  const authHeaders = { 'X-RepoPress-Device': devUUID, Cookie: tlsCookiePair };
  const listed = await postTLS('list', {}, authHeaders);
  assert.equal(listed.status, 200);
  const doc = (await postTLS('open', { id: listed.data.drafts[0].id }, authHeaders)).data;

  // Trash the article, create a colliding file at the same path, verify restore returns 409 without clobbering
  assert.equal((await postTLS('trash', { id: doc.id, version: doc.version, confirmed: true }, authHeaders)).status, 200);
  await writeFile(postPath, '---\ntitle: "New Occupant"\n---\n\nDo not clobber\n');
  const recycled = (await postTLS('recycle-list', {}, authHeaders)).data.items;
  const collide = await postTLS('recycle-restore', { id: recycled[0].id, version: recycled[0].version, confirmed: true }, authHeaders);
  assert.equal(collide.status, 409);
  assert.ok((await readFile(postPath, 'utf8')).includes('Do not clobber'));
});


// Minimal valid 1x1 PNG (67 bytes)
const TINY_PNG_BASE64 = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==';

test('M2: media routes preserve source-only, disabled and unknown responses', async t => {
  const { root, content } = await fixture(t);
  const source = await listen(t, content);
  const config = buildRepoConfig({ repoPath: root, contentDir: 'articles', port: 0 });
  config.modules.images = false;
  const disabled = await listenConfig(t, config);
  const { token: sourceToken } = await source.pair();
  const { token: disabledToken } = await disabled.pair();
  const unavailable = 'This workbench operation is unavailable.';
  for (const [route, status, error] of [
    ['image', 403, 'Image uploads are disabled.'],
    ['attachment-preview', 403, 'Image workspace is disabled.'],
    ['media/list', 403, 'Image workspace is disabled.'],
    ['media/unknown', 404, unavailable]
  ]) {
    const hidden = await source.api(route, {}, sourceToken);
    assert.deepEqual([hidden.status, hidden.data.error], [404, unavailable], route);
    const denied = await disabled.api(route, {}, disabledToken);
    assert.deepEqual([denied.status, denied.data.error], [status, error], route);
  }
});

test('M2: media uploads, strict SVG allowlist, page bundle, gallery, attachments, audit and repairs', async t => {
  const root = await mkdtemp(join(tmpdir(), 'repopress-media-test-'));
  t.after(() => rm(root, { recursive: true }));
  const repo = join(root, 'site');
  const dataDir = join(root, 'data');
  await mkdir(join(repo, 'content', 'posts', 'bundle-post'), { recursive: true });
  await mkdir(join(repo, 'static', 'images'), { recursive: true });
  await writeFile(join(repo, 'hugo.toml'), 'title = "Media Demo"\n');
  await writeFile(join(repo, 'content', 'posts', 'regular.md'), '---\ntitle: "Regular"\n---\n\nIntro\n\n![Missing](/images/missing.png)\n\n[Dead](/no-such-article)\n');
  await writeFile(join(repo, 'content', 'posts', 'bundle-post', 'index.md'), '---\ntitle: "Bundle"\n---\n\nBundle body\n');
  const secondRepo = join(root, 'second-site');
  await mkdir(join(secondRepo, 'content', 'posts'), { recursive: true });
  const deepestImageDirectory = 'static/images' + '/sub'.repeat(10);
  await mkdir(join(secondRepo, deepestImageDirectory), { recursive: true });
  await writeFile(join(secondRepo, 'hugo.toml'), 'title = "Second"\n');
  await writeFile(join(secondRepo, 'static', 'images', 'second.png'), Buffer.from(TINY_PNG_BASE64, 'base64'));

  const cfgPath = join(root, 'workbench.json');
  await writeFile(cfgPath, JSON.stringify({
    version: 1,
    dataDir,
    tools: { imageProcessor: 'none' },
    listen: { host: '127.0.0.1', port: 0 },
    sites: [
      { name: 'Media Demo', repoPath: repo },
      { name: 'Second', repoPath: secondRepo, assetDirs: ['static', 'static/images', 'static/images'] }
    ]
  }));
  const config = loadConfigFile(cfgPath);
  const { api, pair } = await listenConfig(t, config);
  const { token } = await pair();

  const listed = (await api('list', {}, token)).data;
  const regularRow = listed.drafts.find(d => d.title === 'Regular');
  const bundleRow = listed.drafts.find(d => d.title === 'Bundle');
  assert.ok(regularRow && bundleRow);

  // Inline PNG upload into regular post -> static/images/
  const regDoc = (await api('open', { id: regularRow.id }, token)).data;
  const up1 = await api('image', {
    id: regDoc.id, version: regDoc.version, name: 'Hero Photo.png',
    data: TINY_PNG_BASE64, cursorOffset: regDoc.body.length, bodyMarkdown: regDoc.body, autoRename: true
  }, token);
  assert.equal(up1.status, 200);
  assert.ok(up1.data.uploadedPath.startsWith('static/images/'));
  assert.ok(up1.data.body.includes('(/images/hero-photo.png)'));

  // Inline PNG upload into page bundle -> saved beside index.md with relative ./ ref
  const bundleDoc = (await api('open', { id: bundleRow.id }, token)).data;
  const upBundle = await api('image', {
    id: bundleDoc.id, version: bundleDoc.version, name: 'cover.png',
    data: TINY_PNG_BASE64, cursorOffset: bundleDoc.body.length, bodyMarkdown: bundleDoc.body, autoRename: true
  }, token);
  assert.equal(upBundle.status, 200);
  assert.equal(upBundle.data.uploadedPath, 'content/posts/bundle-post/cover.png');
  assert.ok(upBundle.data.body.includes('(./cover.png)'));

  // Security negative tests: fake PNG, inline SVG rejected, malicious SVGs rejected, HEIC graceful 422
  const fakeBytes = Buffer.from('not really a png file').toString('base64');
  assert.equal((await api('image', { id: up1.data.id, version: up1.data.version, name: 'fake.png', data: fakeBytes, bodyMarkdown: up1.data.body }, token)).status, 422);

  const safeSVG = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10"><circle cx="5" cy="5" r="4" fill="#333"/></svg>';
  assert.equal((await api('image', { id: up1.data.id, version: up1.data.version, name: 'icon.svg', data: Buffer.from(safeSVG).toString('base64'), bodyMarkdown: up1.data.body }, token)).status, 422);

  const mediaList0 = (await api('media/list', {}, token)).data;
  assert.deepEqual(mediaList0.images.map(image => image.path), ['static/images/hero-photo.png']);
  const replacement = { scope: mediaList0.scope, name: 'new.png',
    replacePath: mediaList0.images[0].path, data: TINY_PNG_BASE64 };
  const impact = (await api('media/import', replacement, token)).data;
  assert.ok(impact.review);
  assert.ok(impact.articles.length);
  assert.equal((await api('media/import', { ...replacement, confirmReplace:true, review:'expired' }, token)).status,409);
  const confirmImage = { ...replacement, review:impact.review, confirmReplace:true };
  assert.equal((await api('media/import', confirmImage, token)).data.replaced,true);
  assert.equal((await api('media/import', confirmImage, token)).status,409);
  const badSVGs = [
    '<svg xmlns="http://www.w3.org/2000/svg"><script>alert(1)</script></svg>',
    '<svg xmlns="http://www.w3.org/2000/svg"><rect width="10" height="10" onclick="alert(1)"/></svg>',
    '<svg xmlns="http://www.w3.org/2000/svg"><rect width="10" height="10" style="fill:url(https://evil.invalid)"/></svg>',
    '<svg xmlns="http://www.w3.org/2000/svg"><use href="https://evil.invalid/x.svg#a"/></svg>',
    '<!DOCTYPE svg [<!ENTITY xxe SYSTEM "file:///etc/passwd">]><svg xmlns="http://www.w3.org/2000/svg"/>'
  ];
  for (const bad of badSVGs) {
    const res = await api('media/import', {
      directory: 'static/images', scope: mediaList0.scope, name: 'evil.svg',
      data: Buffer.from(bad).toString('base64'), allowSVG: true
    }, token);
    assert.equal(res.status, 422, bad);
  }
  // Outside asset dir rejected
  assert.equal((await api('media/import', {
    directory: 'content/posts', scope: mediaList0.scope, name: 'out.png', data: TINY_PNG_BASE64
  }, token)).status, 403);
  // Valid static SVG import + preview succeeds
  const impSVG = await api('media/import', {
    directory: 'static/images', scope: mediaList0.scope, name: 'badge.svg',
    data: Buffer.from(safeSVG).toString('base64'), allowSVG: true
  }, token);
  assert.equal(impSVG.status, 200);
  const svgPrev = await api('media/preview', { path: impSVG.data.path, scope: mediaList0.scope }, token);
  assert.equal(svgPrev.status, 200);
  assert.equal(svgPrev.data.mimeType, 'image/svg+xml');

  // HEIC upload gracefully declines when no magick/ffmpeg configured
  const fakeHeic = Buffer.concat([Buffer.from([0, 0, 0, 0x18]), Buffer.from('ftypheic'), Buffer.alloc(16)]);
  assert.equal((await api('media/import', {
    directory: 'static/images', scope: mediaList0.scope, name: 'photo.heic', data: fakeHeic.toString('base64')
  }, token)).status, 422);

  // Audit detects unused badge.svg + broken /images/missing.png + broken /no-such-article
  const audit1 = (await api('media/audit', { scope: mediaList0.scope }, token)).data;
  assert.ok(audit1.orphanedPaths.includes('static/images/badge.svg'));
  assert.equal(audit1.brokenReferences.length, 2);

  // Repair broken image reference -> /images/badge.svg
  const repairs = (await api('media/repair-list', { scope: mediaList0.scope }, token)).data.items;
  assert.equal(repairs.length, 1);
  const prop = (await api('media/repair-preview', { scope: mediaList0.scope, reference: repairs[0].id, replacement: 'static/images/badge.svg' }, token)).data;
  assert.equal(prop.to, '/images/badge.svg');
  assert.equal((await api('media/repair-confirm', { scope: mediaList0.scope, ticket: prop.ticket, confirmed: true }, token)).status, 200);

  // Cover, gallery reorder + caption, attachment edit
  const targets = (await api('media/targets', { scope: mediaList0.scope }, token)).data.drafts;
  const regTarget = targets.find(d => d.id === regularRow.id);
  assert.equal((await api('media/cover', { scope: mediaList0.scope, id: regTarget.id, version: regTarget.version, path: 'static/images/hero-photo.png' }, token)).status, 200);

  const regAfterCover = (await api('open', { id: regularRow.id }, token)).data;
  assert.equal(regAfterCover.coverAttachmentID, '/images/hero-photo.png');
  const gal = (await api('media/gallery', { scope: mediaList0.scope, id: regAfterCover.id, version: regAfterCover.version }, token)).data;
  assert.ok(gal.images.length >= 1);
  gal.images[0].caption = 'Updated figure caption';
  assert.equal((await api('media/gallery-save', { scope: mediaList0.scope, id: regAfterCover.id, version: regAfterCover.version, images: gal.images }, token)).status, 200);
  const regAfterGal = (await api('open', { id: regularRow.id }, token)).data;
  assert.ok(regAfterGal.body.includes('"Updated figure caption"'));

  const atts = (await api('media/attachments', { scope: mediaList0.scope }, token)).data.drafts;
  const regAtt = atts.find(d => d.id === regularRow.id);
  assert.equal((await api('media/process', {
    scope: mediaList0.scope, id: regAtt.id, version: regAtt.version,
    attachments: [regAtt.images[0].id], operation: 'edit', alt: 'New Alt', caption: 'New Cap'
  }, token)).status, 200);
  assert.ok((await api('open', { id: regularRow.id }, token)).data.body.includes('![New Alt]'));

  const [first, second] = config.sites;
  assert.equal((await api('site/switch', { siteID: second.id }, token)).status, 200);
  assert.equal((await api('media/list', {}, token, { 'X-RepoPress-Site': first.id })).status, 412);
  const catalog = await api('media/list', {}, token, { 'X-RepoPress-Site': second.id });
  assert.equal(catalog.status, 200);
  assert.deepEqual(catalog.data.images.map(image => image.path), ['static/images/second.png']);
  assert.ok(catalog.data.directories.includes(deepestImageDirectory));
  const path = catalog.data.images[0].path;
  const audit = (await api('media/audit', { scope: catalog.data.scope }, token)).data;
  assert.equal(audit.totalAssetCount, 1);
  assert.equal(audit.totalBytes, Buffer.byteLength(TINY_PNG_BASE64, 'base64'));
  assert.deepEqual(audit.orphanedPaths, [path]);
  assert.equal((await api('media/preview', { path, scope: mediaList0.scope }, token)).status, 412);
  const preview = await api('media/preview', { path, scope: catalog.data.scope }, token);
  assert.equal(preview.status, 200);
  assert.equal(preview.data.image, TINY_PNG_BASE64);
});

test('M2: bare-repo Git single/all publish, 3-way conflict resolution, parent .git guard, and plain HTTP blocks', async t => {
  const root = await mkdtemp(join(tmpdir(), 'repopress-git-test-'));
  t.after(() => rm(root, { recursive: true }));
  const bare = join(root, 'remote.git');
  const repo = join(root, 'site');
  const otherClone = join(root, 'other');
  const dataDir = join(root, 'data');

  const git = (cwd, args) => execFileSync('git', args, { cwd, stdio: 'pipe' }).toString('utf8');
  await mkdir(bare);
  git(bare, ['init', '--bare', '-b', 'main']);
  git(root, ['clone', bare, repo]);
  git(repo, ['config', 'user.name', 'Test Author']);
  git(repo, ['config', 'user.email', 'test@example.invalid']);
  await mkdir(join(repo, 'content', 'posts'), { recursive: true });
  await mkdir(join(repo, 'static', 'images'), { recursive: true });
  await writeFile(join(repo, 'hugo.toml'), 'title = "Git Demo"\n');
  await writeFile(join(repo, 'content', 'posts', 'first.md'), '---\ntitle: "First"\nsummary: "Summary"\ndraft: false\n---\n\nInitial line\n');
  git(repo, ['add', '-A']);
  git(repo, ['commit', '-m', 'Initial commit']);
  git(repo, ['push', '-u', 'origin', 'main']);

  // Nested subdirectory WITHOUT its own .git MUST NOT discover parent .git!
  const nestedSub = join(repo, 'content');
  const nestedCfg = buildRepoConfig({ repoPath: nestedSub, dataDir: join(root, 'nested-data'), port: 0, allowGitPush: true });
  assert.equal(nestedCfg.sites[0].hasGit, false);

  let deployedSHA = 'a'.repeat(40);
  const deployment = createHttpServer((req,res) => res.end(JSON.stringify({commit:deployedSHA})));
  await once(deployment.listen(0,'127.0.0.1'),'listening');
  t.after(() => new Promise(resolve => deployment.close(resolve)));
  const receiptURL = 'http://127.0.0.1:'+deployment.address().port+'/version.json';
  const cfgPath = join(root, 'workbench.json');
  await writeFile(cfgPath, JSON.stringify({
    version: 1,
    dataDir,
    listen: { host: '127.0.0.1', port: 0 },
    sites: [{
      name: 'Git Demo',
      deploymentReceiptURL: receiptURL,
      repoPath: repo,
      capabilities: {
        allowGitPush: true,
        allowPublishAll: true,
        allowBuildCheck: true,
        buildCommand: [process.execPath, '-e', 'console.log("CHECK_OK")']
      }
    }]
  }));

  const { api, pair } = await listenConfig(t, loadConfigFile(cfgPath), { allowLoopbackFetchForTest:true });
  const { token } = await pair();
  const tabHeader = { 'X-RepoPress-Tab': tabKey('tab-alpha') };

  // Preflight & build check
  const buildRes = await api('site/preflight', {}, token);
  assert.equal(buildRes.status, 200);
  assert.equal(buildRes.data.status, 'passed');
  assert.ok(buildRes.data.message.includes('CHECK_OK'));

  // Edit article + upload image -> single-article frozen publish pushes both to bare remote!
  const list0 = (await api('list', {}, token)).data;
  const firstDoc = (await api('open', { id: list0.drafts[0].id }, token)).data;
  const reviewedArticle = {id:firstDoc.id,version:firstDoc.version};
  const secondTab = {'X-RepoPress-Tab':tabKey('tab-beta')};
  const reportPresence = async (payload, headers) => (await api('writing-review', payload, token, headers)).data;
  assert.deepEqual((await reportPresence({...reviewedArticle,dirty:true},tabHeader)).peers,[]);
  const peer = await reportPresence(reviewedArticle,secondTab);
  assert.equal(peer.peers.length,1);
  assert.equal(peer.peers[0].dirty,true);
  assert.equal(peer.changed,false);
  assert.equal((await reportPresence({...reviewedArticle,version:'old'},tabHeader)).changed,true);
  assert.equal((await reportPresence({...reviewedArticle,compare:true},tabHeader)).available,false);
  assert.equal(firstDoc.publicationStage, undefined, 'an external Git push is not a workbench receipt');
  assert.deepEqual(list0.reviewFilters, ['attention', 'checkFailed']);
  assert.equal((await api('list', {reviewFilter:'unknown'}, token)).status, 400);
  const withImg = (await api('image', {
    id: firstDoc.id, version: firstDoc.version, name: 'snap.png',
    data: TINY_PNG_BASE64, cursorOffset: firstDoc.body.length, bodyMarkdown: firstDoc.body
  }, token)).data;

  const pf = (await api('publish/preflight', { id: withImg.id }, token)).data;
  assert.equal(pf.canPublish, true);

  // Review the unsaved editor buffer. Select the real note and the second copy,
  // even when emoji and CRLF precede them. Do not save the preview or echo prose.
  const example = '🍎 `TODO: sample`\r\n~~~md\r\n【待确认】\r\n~~~\r\n<!--\r\nTBD\r\n-->\r\n';
  const paragraph = '一段不应在报告中公开的正文，保留原始换行。\r\nAnother line.';
  const prefix = example + '备注（待确认）\r\n- FIXME: verify\r\nTBD\r\n\r\n' + paragraph + '\r\n\r\n';
  const review = (await api('publish/preflight', {
    id: withImg.id, body: prefix + paragraph + '\r\n\r\n' + paragraph
  }, token)).data;
  assert.equal(review.canPublish, true);
  assert.equal(review.warningCount, pf.warningCount + 2);
  const note = review.issues.find(issue => issue.title === '正文有待处理标记');
  const duplicate = review.issues.find(issue => issue.title === '相邻段落重复');
  assert.deepEqual(note.range, { location: example.length + 3, length: 3 });
  assert.match(note.message, /3 处编辑标记，首处在第 8 行/u);
  assert.deepEqual(duplicate.range, { location: prefix.length, length: paragraph.length });
  assert.match(duplicate.message, /2 处重复，第 15 行/u);
  assert.ok(!JSON.stringify(review).includes('原始换行'));
  const block = '<<<<<<< HEAD\r\nlocal prose\r\n=======\r\nremote prose\r\n>>>>>>> branch';
  const ignored = '🍎\r\n~~~git\r\n' + block + '\r\n~~~\r\n<!--\r\n' + block + '\r\n-->\r\n';
  const diff3 = '<<<<<<<<< private-branch\r\nours\r\n||||||||| base\r\nbase\r\n=========\r\ntheirs\r\n>>>>>>>>> other';
  const conflictReview = (await api('publish/preflight', {
    id: withImg.id, body: ignored + diff3 + '\r\n\r\n' + block
  }, token)).data;
  assert.equal(conflictReview.canPublish, true);
  assert.equal(conflictReview.warningCount, pf.warningCount + 1);
  const conflict = conflictReview.issues.find(issue => issue.title === '正文残留 Git 冲突标记');
  assert.deepEqual(conflict.range, { location: ignored.length, length: 9 });
  assert.match(conflict.message, /2 处未清理的冲突段，首处在第 16 行/u);
  assert.doesNotMatch(JSON.stringify(conflictReview), /private-branch|local prose|remote prose/u);
  const clean = (await api('publish/preflight', {
    id: withImg.id, body: example + ignored + 'Title\n=======\n\n' +
      block.replaceAll(/^/gmu, '    ') + '\n' + block.replaceAll(/^/gmu, '> ') + '\n' +
      '<<<<<<< HEAD\n========\n>>>>>>> other\n<<<<<<< partial\n=======\n' +
      'TODO app 功能清单\nhttps://host/TODO:guide\n\n' +
      '    TODO: indented\n\n## Repeated section heading\n\n## Repeated section heading'
  }, token)).data;
  assert.equal(clean.warningCount, pf.warningCount);
  assert.equal((await api('open', { id: withImg.id }, token)).data.version, withImg.version);

  const prep = await api('publish/prepare', { id: withImg.id, version: withImg.version }, token, tabHeader);
  assert.equal(prep.status, 200);
  assert.ok(prep.data.files.includes('content/posts/first.md'));
  assert.ok(prep.data.files.includes('static/images/snap.png'));
  assert.ok(prep.data.changedFiles.length >= 2);

  const imagePath = join(repo, 'static', 'images', 'snap.png');
  const reviewedImage = await readFile(imagePath);
  const confirmed = { id: withImg.id, version: withImg.version, plan: prep.data.plan, acknowledgeWarnings: true };
  await writeFile(imagePath, 'updated after review');
  assert.equal((await api('publish/confirm', confirmed, token, tabHeader)).status, 409);
  await writeFile(imagePath, reviewedImage);
  git(repo, ['switch', '-c', 'other-review']);
  assert.equal((await api('publish/confirm', confirmed, token, tabHeader)).status, 409);
  git(repo, ['switch', 'main']);
  await writeFile(join(repo, 'unrelated.txt'), 'Keep me staged');
  git(repo, ['add', 'unrelated.txt']);
  // Confirm from wrong tab is rejected with 403
  assert.equal((await api('publish/confirm', {
    id: withImg.id, version: withImg.version, plan: prep.data.plan, acknowledgeWarnings: true
  }, token, { 'X-RepoPress-Tab': tabKey('other-tab') })).status, 403);

  // Confirm from preparing tab succeeds & pushes to bare remote
  const conf = await api('publish/confirm', {
    id: withImg.id, version: withImg.version, plan: prep.data.plan, acknowledgeWarnings: true
  }, token, tabHeader);
  assert.equal(conf.status, 200);
  assert.equal(conf.data.published, true);
  assert.match(conf.data.commit, /^[0-9a-f]{40}$/u);

  const receipt = (await api('publish/receipt', { id: conf.data.receiptID }, token)).data;
  assert.equal(receipt.phase, 'pushed');
  const deploymentID = {id:conf.data.receiptID};
  const articleStatus = async (state, stage, reviewFilter = undefined) => {
    const listing = (await api('list', { reviewFilter }, token)).data;
    const listed = listing.drafts.find(item => item.id === firstDoc.id);
    const opened = (await api('open', { id: firstDoc.id }, token)).data;
    for (const doc of [listed, opened]) {
      assert.equal(doc.articleState, state);
      assert.equal(doc.publicationStage, stage);
    }
    assert.equal(listing.reviewFilters.includes('pendingChanges'), state !== undefined);
    return listed.reviewMatch;
  };
  assert.equal(await articleStatus('pushed', 'pushed', 'pendingChanges'), undefined);
  assert.deepEqual((await api('site/deployment-check',deploymentID,token)).data,{matches:false});
  await articleStatus('pushed', 'pushed');
  deployedSHA = conf.data.commit;
  assert.deepEqual((await api('site/deployment-check',deploymentID,token)).data,{matches:true});
  assert.equal((await api('publish/receipt',deploymentID,token)).data.deploymentMatches,true);
  await articleStatus('pushed', 'deployed');
  const newPath = join(repo, 'content/posts/new.md');
  await writeFile(newPath, '---\ntitle: New\ndraft: false\n---\n\nNew content');
  const pending = (await api('list', { reviewFilter: 'pendingChanges' }, token)).data.drafts;
  assert.equal(pending.find(item => item.id === fileID('new.md')).reviewMatch, 'pendingChanges');
  await rm(newPath);
  const articlePath = join(repo, 'content/posts/first.md');
  const pushedText = await readFile(articlePath, 'utf8');
  const edited = (await api('save', { ...withImg, body: 'Changed after push' }, token)).data;
  assert.equal(edited.publicationStage, 'pendingChanges');
  const deployedDiff = await reportPresence({...reviewedArticle,compare:true},tabHeader);
  assert.equal(deployedDiff.available,true);
  assert.equal(deployedDiff.version,edited.version);
  assert.ok(deployedDiff.lines.some(l=>l.kind==='added' && l.text==='Changed after push'));
  assert.equal(await articleStatus('ready', 'pendingChanges', 'pendingChanges'), 'pendingChanges');
  await writeFile(articlePath, '---\ntitle: First\ndraft: false\n---\n\nA paragraph without a summary.\n');
  assert.equal(await articleStatus('ready', 'pendingChanges', 'checkFailed'), undefined);
  assert.equal(await articleStatus('ready', 'pendingChanges', 'attention'), 'attention');
  await writeFile(articlePath, '---\ntitle: First\ndraft: false\n---\n\n');
  for (const filter of ['checkFailed','attention']) {
    assert.equal(await articleStatus('ready', 'pendingChanges', filter), filter);
  }
  await writeFile(articlePath, pushedText);
  await articleStatus('pushed', 'deployed');
  git(repo, ['switch', '-c', 'unpublished']);
  await articleStatus(undefined, undefined);
  git(repo, ['switch', 'main']);
  assert.equal((await api('site/history',deploymentID,token)).data.records[0].deploymentMatches,true);
  assert.equal(git(bare, ['rev-parse', 'main']).trim(), conf.data.commit);

  assert.equal(git(repo, ['diff', '--cached', '--name-only']).trim(), 'unrelated.txt');
  assert.equal(git(repo, ['ls-tree', '--name-only', 'HEAD', 'unrelated.txt']).trim(), '');
  git(repo, ['restore', '--staged', '--', 'unrelated.txt']);
  await rm(join(repo, 'unrelated.txt'));

  // Create real 3-way merge conflict by pushing a conflicting commit from another clone
  git(root, ['clone', bare, otherClone]);
  git(otherClone, ['config', 'user.name', 'Remote Author']);
  git(otherClone, ['config', 'user.email', 'remote@example.invalid']);
  await writeFile(join(otherClone, 'content', 'posts', 'first.md'), '---\ntitle: "Remote Title"\nsummary: "Summary"\ndraft: false\n---\n\nRemote line\n');
  git(otherClone, ['add', 'content/posts/first.md']);
  git(otherClone, ['commit', '-m', 'Remote edit']);
  git(otherClone, ['push', 'origin', 'main']);

  await writeFile(join(repo, 'content', 'posts', 'first.md'), '---\ntitle: "Local Title"\nsummary: "Summary"\ndraft: false\n---\n\nLocal line\n');
  git(repo, ['add', 'content/posts/first.md']);
  git(repo, ['commit', '-m', 'Local edit']);
  git(repo, ['fetch', '--no-recurse-submodules', 'origin']);
  try { git(repo, ['merge', 'origin/main']); } catch { /* expected merge conflict */ }

  const conflicts = (await api('site/conflicts', {}, token)).data;
  assert.deepEqual(conflicts.paths, ['content/posts/first.md']);
  const opened = (await api('site/conflict-open', { path: 'content/posts/first.md' }, token)).data;
  assert.ok(opened.base && opened.ours && opened.theirs);
  assert.ok(opened.fields.some(f => f.id === 'title'));
  assert.ok(opened.blocks.length >= 1);

  const composed = (await api('site/conflict-compose', {
    path: 'content/posts/first.md',
    version: opened.version,
    fields: { title: 'remote' },
    blocks: { 'block-1': 'both' }
  }, token)).data;
  assert.ok(composed.text.includes('Remote Title'));

  assert.equal((await api('site/conflict-resolve', {
    path: 'content/posts/first.md', version: opened.version, text: composed.text
  }, token)).status, 200);
  assert.deepEqual((await api('site/conflicts', {}, token)).data.paths, []);

  // Finish merge & publish-all pushes cleanly to bare remote
  const previousRemote = git(bare, ['rev-parse', 'main']).trim();
  const previewAll = await api('site/publish-all', {}, token, tabHeader);
  assert.deepEqual(previewAll.data.changedFiles.map(f=>f.path),previewAll.data.files);
  assert.ok(previewAll.data.changedFiles.every(f=>f.status));
  assert.equal(previewAll.status, 200, JSON.stringify(previewAll.data));
  assert.equal(git(bare, ['rev-parse', 'main']).trim(), previousRemote);
  await writeFile(join(repo, 'later.txt'), 'Not reviewed');
  const confirmAll = { plan: previewAll.data.plan, acknowledgeWarnings: true };
  assert.equal((await api('site/publish-all', confirmAll, token, tabHeader)).status, 409);
  await rm(join(repo, 'later.txt'));
  const pubAll = await api('site/publish-all', confirmAll, token, tabHeader);
  assert.equal(pubAll.status, 200);
  assert.equal(pubAll.data.published, true);
  await articleStatus('pushed', 'pushed');
  assert.equal(git(bare, ['rev-parse', 'main']).trim(), pubAll.data.commit);

  const history = (await api('site/history', {}, token)).data;
  assert.ok(history.records.length >= 2);

  // Server-config settings are read-only from browser
  assert.equal((await api('site/settings', { branch: 'evil' }, token)).status, 403);

  // Plain LAN HTTP hard-blocks publish, build check and conflict-resolve
  const lanCfg = loadConfigFile(cfgPath, { origin: 'http://studio.local:18463', allowPlainLanHttp: true });
  const lanRun = await listenConfig(t, lanCfg);
  const lanPair = await lanRun.pair({ local: false });
  assert.equal((await lanRun.api('publish/prepare', { id: firstDoc.id, version: 'v' }, lanPair.token, lanPair.headers)).status, 403);
  assert.equal((await lanRun.api('site/publish-all', {}, lanPair.token, lanPair.headers)).status, 403);
  assert.equal((await lanRun.api('site/preflight', {}, lanPair.token, lanPair.headers)).status, 403);
  assert.equal((await lanRun.api('site/conflict-resolve', { path: 'content/posts/first.md', version: 'v', text: '' }, lanPair.token, lanPair.headers)).status, 403);
});

test('M2: site health (with secret exposure check), standalone pages, and WXR/JSON content migration', async t => {
  const root = await mkdtemp(join(tmpdir(), 'repopress-site-test-'));
  t.after(() => rm(root, { recursive: true }));
  const repo = join(root, 'site');
  const dataDir = join(root, 'data');
  await mkdir(join(repo, 'content', 'posts'), { recursive: true });
  await writeFile(join(repo, 'hugo.toml'), 'title = "Site Ops"\n');
  const sampleAWSKey = ['AKIA', '1234567890ABCDEF'].join('');
  await writeFile(join(repo, 'content', 'posts', 'leak.md'), `---\ntitle: "Public Post"\ndraft: false\n---\n\nOops ${sampleAWSKey} and ![](missing.png)\n`);

  const cfg = buildRepoConfig({ repoPath: repo, dataDir, port: 0 });
  const { api, pair } = await listenConfig(t, cfg);
  const { token } = await pair();

  // Site health reports public secret risk, missing summary/date, missing alt, broken image
  const health = (await api('site/health', {}, token)).data;
  assert.equal(health.counts.publicRisks, 1);
  assert.ok(health.errorCount >= 2);
  assert.ok(health.score < 100);
  assert.ok(health.issues.some(i => i.category === 'publicRisk'));

  // Standalone page create, open+preview, save
  const overview = (await api('site/overview', {}, token)).data;
  assert.equal(overview.canCreate, true);
  const createdPage = (await api('site/create', { title: 'About Me', filename: 'about.md', scope: overview.scope }, token)).data;
  assert.equal(createdPage.route, '/about');
  const openedPage = (await api('site/open', { id: createdPage.id, preview: true }, token)).data;
  assert.equal(openedPage.title, 'About Me');
  assert.equal(typeof openedPage.html, 'string');
  assert.equal((await api('site/save', { id: createdPage.id, version: openedPage.version, source: openedPage.source + 'Hello about!\n' }, token)).status, 200);

  // Content migration from RSS/WXR XML
  const xml = `<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:wp="http://wordpress.org/export/1.2/" xmlns:content="http://purl.org/rss/1.0/modules/content/">
  <channel>
    <item>
      <title>Migrated Entry</title>
      <wp:post_type>post</wp:post_type>
      <wp:post_name>migrated-entry</wp:post_name>
      <wp:post_date_gmt>2026-06-01T10:00:00Z</wp:post_date_gmt>
      <category>linux</category>
      <content:encoded><![CDATA[<p>Migrated body paragraph.</p>]]></content:encoded>
    </item>
  </channel>
</rss>`;
  const migPrev = (await api('site/migration-preview', { name: 'export.wxr', data: Buffer.from(xml).toString('base64') }, token)).data;
  assert.equal(migPrev.items.length, 1);
  assert.equal(migPrev.items[0].state, 'insert');
  const migConf = (await api('site/migration-confirm', { ticket: migPrev.ticket, ids: [migPrev.items[0].id] }, token)).data;
  assert.equal(migConf.inserted, 1);
  assert.ok((await api('list', {}, token)).data.drafts.some(d => d.title === 'Migrated Entry'));
});

test('M3: AI streaming SSE is tab-scoped, secrets never leak, and OpenAI/Anthropic/Gemini adapters + selection actions work', async t => {
  const root = await mkdtemp(join(tmpdir(), 'repopress-ai-test-'));
  t.after(() => rm(root, { recursive: true }));
  const repo = join(root, 'site');
  const dataDir = join(root, 'data');
  await mkdir(join(repo, 'content', 'posts'), { recursive: true });
  await writeFile(join(repo, 'hugo.toml'), 'title = "AI Demo"\n');

  const secretKeyFile = join(root, 'openai.key');
  const secretKeyValue = ['test', 'file', 'token', '999'].join('-');
  const envKeyName = 'REPOPRESS_TEST_ANTHROPIC_KEY';
  const envKeyValue = ['test', 'env', 'token', '888'].join('-');
  await writeFile(secretKeyFile, `${secretKeyValue}\n`, { mode: 0o600 });
  process.env[envKeyName] = envKeyValue;
  t.after(() => { delete process.env[envKeyName]; });

  let upstreamCalls = 0;
  const mockAI = createHttpServer(async (req, res) => {
    upstreamCalls++;
    const chunks = [];
    for await (const c of req) chunks.push(c);
    const body = JSON.parse(Buffer.concat(chunks).toString('utf8'));

    if (req.url === '/openai/chat/completions') {
      assert.equal(req.headers.authorization, `Bearer ${secretKeyValue}`);
      if (body.stream) {
        res.writeHead(200, { 'Content-Type': 'text/event-stream' });
        res.write(`data: ${JSON.stringify({ choices: [{ delta: { content: 'Hello ' } }] })}\n\n`);
        res.write(`data: ${JSON.stringify({ choices: [{ delta: { content: 'OpenAI!' } }] })}\n\n`);
        res.write('data: [DONE]\n\n');
        res.end();
        return;
      }
      const userMsg = body.messages.at(-1)?.content || '';
      let reply = 'Polished phrase';
      if (userMsg.includes('comma-separated list')) reply = 'linux, node24, sqlite';
      else if (userMsg.includes('1-2 sentence summary')) reply = 'A concise generated SEO summary.';
      res.writeHead(200, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ choices: [{ message: { content: reply } }] }));
      return;
    }

    if (req.url === '/anthropic/v1/messages') {
      assert.equal(req.headers['x-api-key'], envKeyValue);
      res.writeHead(200, { 'Content-Type': 'text/event-stream' });
      res.write(`event: content_block_delta\ndata: ${JSON.stringify({ delta: { text: 'Hello ' } })}\n\n`);
      res.write(`event: content_block_delta\ndata: ${JSON.stringify({ delta: { text: 'Claude!' } })}\n\n`);
      res.write('event: message_stop\ndata: {"type":"message_stop"}\n\n');
      res.end();
      return;
    }

    if (req.url.startsWith('/gemini/v1beta/models/gemini-2.5-flash:streamGenerateContent')) {
      assert.equal(req.headers['x-goog-api-key'], secretKeyValue);
      res.writeHead(200, { 'Content-Type': 'text/event-stream' });
      res.write(`data: ${JSON.stringify({ candidates: [{ content: { parts: [{ text: 'Hello ' }] } }] })}\n\n`);
      res.write(`data: ${JSON.stringify({ candidates: [{ content: { parts: [{ text: 'Gemini!' }] }, finishReason: 'STOP' }] })}\n\n`);
      res.end();
      return;
    }

    res.writeHead(404);
    res.end('not found');
  });
  await once(mockAI.listen(0, '127.0.0.1'), 'listening');
  t.after(() => new Promise(resolve => mockAI.close(() => resolve())));
  const mockOrigin = `http://127.0.0.1:${mockAI.address().port}`;

  const cfgPath = join(root, 'workbench.json');
  await writeFile(cfgPath, JSON.stringify({
    version: 1,
    dataDir,
    listen: { host: '127.0.0.1', port: 0 },
    ai: {
      defaultProfile: 'fast-openai',
      grades: { fast: 'fast-openai', standard: 'std-anthropic', strong: 'strong-gemini' },
      profiles: [
        { id: 'fast-openai', provider: 'openai-compatible', baseURL: `${mockOrigin}/openai`, model: 'gpt-4o-mini', apiKeyFile: secretKeyFile },
        { id: 'std-anthropic', provider: 'anthropic', baseURL: `${mockOrigin}/anthropic`, model: 'claude-3-7-sonnet', apiKeyEnv: envKeyName },
        { id: 'strong-gemini', provider: 'gemini', baseURL: `${mockOrigin}/gemini`, model: 'gemini-2.5-flash', apiKeyFile: secretKeyFile }
      ]
    },
    sites: [{ name: 'AI Site', repoPath: repo }]
  }));

  const cfg = loadConfigFile(cfgPath);
  const { api, pair, origin } = await listenConfig(t, cfg);
  const { token } = await pair();

  // Status reports configured & enabled without leaking secret values
  const st = (await api('ai/status', {}, token)).data;
  assert.equal(st.configured, true);
  assert.equal(st.enabled, true);
  assert.equal(st.hasAPIKey, true);
  assert.equal(JSON.stringify(st).includes(secretKeyValue), false);
  assert.equal(JSON.stringify(st).includes(envKeyValue), false);

  // Open two SSE streams on different tabs (tab-A and tab-B)
  const openSSE = tabID => new Promise((resolve, reject) => {
    const events = [];
    const req = request(`${origin}/api/events`, {
      method: 'POST',
      headers: {
        origin,
        'Content-Type': 'application/json',
        'Content-Length': 2,
        Authorization: `Bearer ${token}`,
        'X-RepoPress-Tab': tabKey(tabID)
      }
    }, res => {
      assert.equal(res.statusCode, 200);
      let buf = '';
      res.on('data', chunk => {
        buf += chunk.toString('utf8');
        let idx;
        while ((idx = buf.indexOf('\n\n')) >= 0) {
          const block = buf.slice(0, idx);
          buf = buf.slice(idx + 2);
          const ev = /^event:\s*(.+)$/mu.exec(block)?.[1];
          const dataLine = /^data:\s*(.+)$/mu.exec(block)?.[1];
          if (ev && dataLine) events.push({ event: ev, data: JSON.parse(dataLine) });
        }
      });
      resolve({ events, close: () => { res.destroy(); req.destroy(); } });
    });
    req.on('error', reject);
    req.end('{}');
  });

  const sseA = await openSSE('tab-A');
  const sseB = await openSSE('tab-B');
  t.after(() => { sseA.close(); sseB.close(); });

  // OpenAI streaming targeted only to tab-A
  const chatOpenAI = await api('ai/chat', {
    prompt: 'Say hi',
    grade: 'fast',
    stream: true,
    streamID: 'stream-openai'
  }, token, { 'X-RepoPress-Tab': tabKey('tab-A') });
  assert.equal(chatOpenAI.status, 200);
  assert.equal(chatOpenAI.data.reply, 'Hello OpenAI!');

  // Anthropic & Gemini streaming targeted to tab-A
  const chatAnth = await api('ai/chat', {
    prompt: 'Say hi',
    grade: 'standard',
    stream: true,
    streamID: 'stream-anthropic'
  }, token, { 'X-RepoPress-Tab': tabKey('tab-A') });
  assert.equal(chatAnth.status, 200);
  assert.equal(chatAnth.data.reply, 'Hello Claude!');

  const chatGem = await api('ai/chat', {
    prompt: 'Say hi',
    grade: 'strong',
    stream: true,
    streamID: 'stream-gemini'
  }, token, { 'X-RepoPress-Tab': tabKey('tab-A') });
  assert.equal(chatGem.status, 200);
  assert.equal(chatGem.data.reply, 'Hello Gemini!');

  await new Promise(r => setTimeout(r, 50));
  const aiEventsA = sseA.events.filter(e => e.event === 'ai-stream');
  const aiEventsB = sseB.events.filter(e => e.event === 'ai-stream');
  assert.equal(aiEventsB.length, 0, 'tab-B must never receive tab-A AI stream events');
  assert.ok(aiEventsA.some(e => e.data.streamID === 'stream-openai' && e.data.kind === 'delta' && e.data.delta === 'Hello '));
  assert.ok(aiEventsA.some(e => e.data.streamID === 'stream-openai' && e.data.kind === 'done' && e.data.content === 'Hello OpenAI!'));
  assert.ok(aiEventsA.some(e => e.data.streamID === 'stream-anthropic' && e.data.kind === 'done' && e.data.content === 'Hello Claude!'));
  assert.ok(aiEventsA.some(e => e.data.streamID === 'stream-gemini' && e.data.kind === 'done' && e.data.content === 'Hello Gemini!'));

  // Ambiguous repeated selection without offsets fails with 409 BEFORE calling upstream!
  const callsBeforeAmbiguous = upstreamCalls;
  const ambiguous = await api('ai/action', {
    action: 'polish',
    grade: 'fast',
    bodyMarkdown: 'dup and dup again',
    selectedText: 'dup'
  }, token);
  assert.equal(ambiguous.status, 409);
  assert.equal(upstreamCalls, callsBeforeAmbiguous);

  // Exact UTF-16 selection splice succeeds
  const polished = await api('ai/action', {
    action: 'polish',
    grade: 'fast',
    bodyMarkdown: 'dup and dup again',
    selectedText: 'dup',
    selectionStart: 8,
    selectionEnd: 11
  }, token);
  assert.equal(polished.status, 200);
  assert.equal(polished.data.proposedBodyMarkdown, 'dup and Polished phrase again');

  // Summarize & tags actions
  const summarized = (await api('ai/action', { action: 'summarize', grade: 'fast', bodyMarkdown: 'Body text' }, token)).data;
  assert.equal(summarized.proposedSummary, 'A concise generated SEO summary.');
  const tagged = (await api('ai/action', { action: 'tags', grade: 'fast', bodyMarkdown: 'Body text' }, token)).data;
  assert.deepEqual(tagged.proposedTags, ['linux', 'node24', 'sqlite']);

  // Budget & templates & history
  const budget = (await api('ai/budget', { bodyMarkdown: 'Hello world', prompt: 'Check' }, token)).data;
  assert.ok(budget.estimatedTokens > 0 && budget.maxContextTokens === 32768);
  const templates = (await api('ai/templates', { scope: 'editing' }, token)).data;
  assert.ok(templates.spotlightActions.length >= 1 && templates.promptSections.length >= 1);
  const draft = (await api('create', { title: 'Discussion' }, token)).data;
  const scope = { siteID: cfg.sites[0].id, id: draft.id, confirmed: true };
  assert.equal((await api('ai/history', {}, token)).status, 400);
  assert.deepEqual((await api('ai/history', scope, token)).data.items, []);
  assert.deepEqual((await api('ai/history', { id: draft.id, confirmed: true }, token, { 'X-RepoPress-Site': scope.siteID })).data.items, []);
  const messages = [{ role: 'user', content: 'Title ideas' }, { role: 'assistant', content: 'Three options' }];
  const saved = await api('ai/history-save', { ...scope, messages }, token);
  assert.equal(saved.status, 200);
  const other = (await pair()).token;
  assert.deepEqual((await api('ai/history-save', { ...scope, messages }, other)).data, saved.data);
  let copies = (await api('ai/history', scope, other)).data.items;
  assert.equal(copies.length, 1);
  assert.deepEqual(copies[0].messages, messages);
  assert.equal((await api('ai/history', scope, other, { 'X-RepoPress-Site': randomUUID() })).status, 412);
  assert.equal((await api('ai/history-save', { ...scope, messages: [{ role: 'system', content: 'irrelevant' }] }, other)).status, 400);
  const second = (await api('create', { title: 'Other discussion', localDraft: true }, other)).data;
  assert.deepEqual((await api('ai/history', { ...scope, id: second.id, localDraft: true }, other)).data.items, []);
  for (let n = 1; n < 8; n++) {
    assert.equal((await api('ai/history-save', { ...scope, messages: [{ role: 'user', content: String(n) }] }, token)).status, 200);
  }
  assert.equal((await api('ai/history-save', { ...scope, messages }, token)).status, 200);
  assert.equal((await api('ai/history-save', { ...scope, messages: [{ role: 'user', content: 'extra' }] }, token)).status, 409);
  assert.equal((await api('ai/history-remove', { ...scope, confirmed: false, copyID: saved.data.id }, other)).status, 400);
  assert.equal((await api('ai/history-remove', { ...scope, copyID: saved.data.id }, other)).status, 200);
  copies = (await api('ai/history', scope, token)).data.items;
  assert.equal(copies.length, 7);
  assert.ok(copies.every(copy => copy.id !== saved.data.id));
});

test('M3: SSRF protection blocks loopback, private CIDRs, metadata, IPv6-mapped IPv4, credentials, and redirect-to-private', async t => {
  const blocked = [
    'http://127.0.0.1:8080/',
    'https://127.0.0.1/',
    'https://10.0.0.5/',
    'https://172.16.0.1/',
    'https://192.168.1.1/',
    'https://169.254.169.254/latest/meta-data/',
    'https://[::1]/',
    'https://[::ffff:127.0.0.1]/',
    'https://[::ffff:169.254.169.254]/',
    'https://localhost/admin',
    'https://user:pass@93.184.216.34/',
    'file:///etc/passwd',
    'http://93.184.216.34/'
  ];
  for (const url of blocked) {
    await assert.rejects(() => assertSafeRemoteURL(url, { allowHttp: false }), /blocked|allowed|credentials/iu, url);
  }

  // Redirect to cloud metadata must be rejected at the redirect hop!
  const redirector = createHttpServer((_req, res) => {
    res.writeHead(302, { Location: 'http://169.254.169.254/latest/meta-data/' });
    res.end();
  });
  await once(redirector.listen(0, '127.0.0.1'), 'listening');
  t.after(() => new Promise(resolve => redirector.close(() => resolve())));
  await assert.rejects(
    () => safeRemoteFetch(`http://127.0.0.1:${redirector.address().port}/bounce`, { allowHttp: true, allowLoopbackForTest: true }),
    /private, loopback, or link-local/iu
  );

  // Live production-mode server (allowLoopbackFetchForTest: false) rejects private/loopback endpoints
  const root = await mkdtemp(join(tmpdir(), 'repopress-ssrf-test-'));
  t.after(() => rm(root, { recursive: true }));
  const repo = join(root, 'site');
  const dataDir = join(root, 'data');
  await mkdir(join(repo, 'content', 'posts'), { recursive: true });
  await writeFile(join(repo, 'hugo.toml'), 'title = "SSRF"\n');

  const cfg = buildRepoConfig({ repoPath: repo, dataDir, port: 0 });
  const { api, pair } = await listenConfig(t, cfg);
  const { token } = await pair();
  assert.equal((await api('library/import-preview', { url: 'https://169.254.169.254/latest/meta-data/' }, token)).status, 403);
  assert.equal((await api('reading/feed-add', { url: 'http://127.0.0.1:9999/feed.xml' }, token)).status, 403);
});

test('library pages retain filter order, related rank, exact boundaries and fallback body matches', t => {
  const database = openWorkbenchDatabase(null);
  t.after(() => database.close());
  const store = new LibraryStore({ database });
  for (let i = 0; i < 62; i++) {
    store.insertItem({
      id: String(i), kind: 'note', title: 'Reference', body: 'NeedleInBody', summary: 'sample',
      folder: i % 2 ? 'work' : '', tags: i % 3 ? [] : ['gold']
    });
  }
  const db = database.db;
  db.exec("UPDATE library_items SET updated_at = printf('%03d', CAST(id AS INTEGER))");
  const ids = options => store.list(options).items.map(row => Number(row.id));
  const expected = Array.from({ length: 62 }, (_, i) => 61 - i);
  assert.deepEqual(ids({}), expected.slice(0, 30));
  assert.deepEqual(ids({ offset: 30 }), expected.slice(30, 60));
  assert.equal(store.list({ offset: 32 }).more, false);
  assert.equal(store.list({ offset: 31 }).more, true);
  assert.deepEqual(ids({ offset: 1e100 }), []);
  const collection = store.saveCollection({ name: 'Tagged', rules: ['tag:gold'] }).id;
  assert.deepEqual(ids({ scope: 'unfiled', collection, offset: 3 }), expected.filter(i => i % 6 === 0).slice(3));
  assert.deepEqual(ids({ scope: 'work', query: 'edleIn', mode: 'related', offset: 30 }), [1]);
  assert.deepEqual(ids({ query: 'edleIn' }), []);
  const ranked = db.prepare('SELECT id FROM library_fts WHERE library_fts MATCH ? ORDER BY bm25(library_fts) LIMIT 200')
    .all('"Reference"').map(row => Number(row.id));
  assert.deepEqual(ids({ query: 'Reference', mode: 'related', scope: 'work' }), ranked.filter(i => i % 2).slice(0, 30));
});

test('metadata search keeps substring and wildcard matches in order across page boundaries and edits', t => {
  const database = openWorkbenchDatabase(null);
  t.after(() => database.close());
  const store = new LibraryStore({ database });
  const ids = options => store.list(options).items.map(row => row.id);
  assert.deepEqual(ids({ query: '界面' }), []);

  const insertionOrder = [];
  for (let i = 0; i < 35; i++) {
    const id = String(99 - i);
    insertionOrder.push(id);
    store.insertItem({
      id, kind: 'note', title: i % 3 === 0 ? `界面 ${id}` : id,
      summary: i % 3 === 1 ? '图形界面' : 'example', tags: i % 3 === 2 ? ['界面设计'] : [],
      folder: i % 2 ? '工作' : '', body: 'body-only', updatedAt: '2025-01-01T00:00:00.000Z'
    });
  }
  assert.deepEqual(ids({ query: '界面' }), insertionOrder.slice(0, 30));
  assert.deepEqual(ids({ query: '界面', offset: 30 }), insertionOrder.slice(30));
  assert.deepEqual(ids({ query: '界_面' }), []);
  assert.deepEqual(ids({ query: '界%', scope: '工作' }), insertionOrder.filter((_, i) => i % 2));
  assert.deepEqual(ids({ query: '界面', scope: '其他目录' }), []);
  assert.deepEqual(ids({ query: 'xAMP_e' }), insertionOrder.filter((_, i) => i % 3 !== 1));
  assert.deepEqual(ids({ query: 'body-only' }), []);

  const note = store.createNote({ title: 'Draft', body: 'draft' });
  assert.deepEqual(ids({ query: 'release marker' }), []);
  store.saveNote({ id: note.id, version: note.version, title: 'Release Marker', body: 'ready' });
  assert.deepEqual(ids({ query: 'draft' }), []);
  assert.deepEqual(ids({ query: 'release marker' }), [note.id]);
  const selection = { items: [{ id: note.id }] };
  store.recycle(selection);
  assert.deepEqual(ids({ query: 'release marker' }), []);
  store.recycleRestore(store.recycleBin());
  assert.deepEqual(ids({ query: 'release marker' }), [note.id]);
});

test('opening a rollback-journal database waits for a concurrent reader before enabling WAL', async t => {
  const { root } = await fixture(t);
  const setup = openWorkbenchDatabase(root);
  const { dbPath } = setup;
  setup.db.exec('PRAGMA journal_mode = DELETE');
  setup.close();
  const reader = new Worker(`
    const { parentPort, workerData } = require('node:worker_threads');
    const { DatabaseSync } = require('node:sqlite');
    const db = new DatabaseSync(workerData);
    db.exec('BEGIN');
    db.prepare('SELECT count(*) FROM library_items').get();
    parentPort.once('message', () => setTimeout(() => db.close(), 150));
    parentPort.postMessage('locked');
  `, { eval: true, workerData: dbPath });
  t.after(() => reader.terminate());
  await once(reader, 'message');
  reader.postMessage('release');
  const database = openWorkbenchDatabase(root);
  t.after(() => database.close());
  assert.equal(database.db.prepare('PRAGMA journal_mode').get().journal_mode, 'wal');
});

test('opening an existing library indexes its metadata and uses that index for an unsuccessful search', async t => {
  const { root } = await fixture(t);
  const old = openWorkbenchDatabase(root);
  let note;
  try {
    old.db.exec('DROP INDEX idx_library_metadata_search; DROP INDEX IF EXISTS idx_library_metadata_search_recent');
    note = new LibraryStore({ database: old }).createNote({ title: 'Existing', body: 'x'.repeat(70_400) });
  } finally {
    old.close();
  }

  const database = openWorkbenchDatabase(root);
  t.after(() => database.close());
  const store = new LibraryStore({ database });
  const prepare = database.db.prepare.bind(database.db);
  let statement;
  t.mock.method(database.db, 'prepare', sql => (statement = prepare(sql)));
  assert.deepEqual(store.list({ query: 'existing' }).items.map(item => item.id), [note.id]);
  const indexes = prepare("SELECT name FROM sqlite_schema WHERE name GLOB 'idx_library_metadata_*'").all();
  assert.deepEqual(indexes.map(row => row.name), ['idx_library_metadata_search']);
  for (const scope of ['all', 'work']) {
    assert.deepEqual(store.list({ query: 'missing', scope }), { items: [], more: false, pageSize: 30 });
    const plan = prepare(`EXPLAIN QUERY PLAN ${statement.expandedSQL}`).all().map(step => step.detail);
    assert.ok(plan.some(detail => detail.split(' ').includes('idx_library_metadata_search')), JSON.stringify(plan));
    assert.ok(plan.every(detail => !/^SCAN (library_items|item)$/u.test(detail)), JSON.stringify(plan));
  }
});

test('metadata pages keep row order within timestamp ties for both sparse and frequent words', t => {
  const database = openWorkbenchDatabase(null);
  t.after(() => database.close());
  const store = new LibraryStore({ database });
  const rows = [];
  for (let i = 0; i < 144; i++) {
    const id = String(144 - i);
    const words = ['all', i % 2 ? 'odd' : 'even'];
    if (i % 11 === 0) words.push('rare');
    if (i < 30 || i === 143) words.push('edge31');
    if (i < 31 || i === 143) words.push('edge32');
    const title = words.join(' ');
    const updatedAt = i % 4 ? '2026-01-02' : '2026-01-01';
    store.insertItem({ id, kind: 'note', title, body: 'irrelevant', updatedAt });
    rows.push({ id, title, updatedAt });
  }
  rows.sort((a, b) => b.updatedAt.localeCompare(a.updatedAt));
  for (const query of ['rare', 'edge31', 'edge32', 'odd', 'all']) {
    const matched = rows.filter(row => row.title.includes(query));
    for (const offset of [0, 29, 30, 60, 107, 144]) {
      const page = store.list({ query, offset });
      assert.deepEqual(page.items.map(row => row.id), matched.slice(offset, offset + 30).map(row => row.id));
      assert.equal(page.more, matched.length > offset + 30);
    }
  }
  // SQLite uses signed 64-bit rowids, including values outside JavaScript's safe integer range.
  for (const [id, rowid] of [['last', 9_007_199_254_740_993n], ['first', -9_007_199_254_740_993n]]) {
    store.insertItem({ id, kind: 'note', title: 'wide-rowid', tags: ['gold'], updatedAt: '2026-01-01' });
    database.db.prepare('UPDATE library_items SET rowid = ? WHERE id = ?').run(rowid, id);
  }
  const collection = store.saveCollection({ name: 'Gold items', rules: ['tag:gold'] }).id;
  for (const options of [{}, { collection }]) {
    assert.deepEqual(store.list({ query: 'wide-rowid', ...options }).items.map(row => row.id), ['first', 'last']);
  }
});

test('opening and searching a single-index library preserves the index and sees writes from another connection', async t => {
  const { root } = await fixture(t);
  const indexes = db => db.prepare("SELECT name, rootpage, sql FROM sqlite_schema WHERE name GLOB 'idx_library_metadata_*' ORDER BY name").all();
  const original = openWorkbenchDatabase(root);
  let originalIndexes, schemaVersion;
  try {
    original.db.exec(`DROP INDEX IF EXISTS idx_library_metadata_search_recent;
      DROP INDEX idx_library_metadata_search;
      CREATE INDEX idx_library_metadata_search ON library_items(folder, title, summary, tags_json)
      WHERE deleted_at IS NULL`);
    originalIndexes = indexes(original.db);
    schemaVersion = original.db.prepare('PRAGMA schema_version').get().schema_version;
  } finally {
    original.close();
  }
  const readerDB = openWorkbenchDatabase(root);
  t.after(() => readerDB.close());
  const reader = new LibraryStore({ database: readerDB });
  const fromReader = query => reader.list({ query, scope: 'work' }).items.map(row => row.id);
  assert.deepEqual(fromReader('fresh'), []);
  const before = reader.createNote({ title: 'Old', folder: 'work', body: 'old' });
  assert.deepEqual(fromReader('old'), [before.id]);

  const writerDB = openWorkbenchDatabase(root);
  t.after(() => writerDB.close());
  const writer = new LibraryStore({ database: writerDB });
  assert.deepEqual(writer.list({ query: 'old' }).items.map(row => row.id), [before.id]);
  assert.deepEqual(indexes(writerDB.db), originalIndexes);
  assert.equal(writerDB.db.prepare('PRAGMA schema_version').get().schema_version, schemaVersion);
  // An earlier workbench can still install its two time-ordered indexes while this reader is open.
  writerDB.db.exec(`BEGIN IMMEDIATE;
    CREATE INDEX idx_library_metadata_search_recent ON library_items(updated_at DESC, title, summary, tags_json)
      WHERE deleted_at IS NULL;
    DROP INDEX idx_library_metadata_search;
    CREATE INDEX idx_library_metadata_search ON library_items(folder, updated_at DESC, title, summary, tags_json)
      WHERE deleted_at IS NULL;
    COMMIT;`);
  writer.saveNote({ id: before.id, version: before.version, title: 'Fresh', body: 'fresh' });
  assert.deepEqual(fromReader('old'), []);
  assert.deepEqual(fromReader('fresh'), [before.id]);
  const selected = { items: [{ id: before.id }] };
  writer.recycle(selected);
  assert.deepEqual(fromReader('fresh'), []);
  writer.recycleRestore(writer.recycleBin());
  assert.deepEqual(fromReader('fresh'), [before.id]);
  writer.recycle(selected);
  writer.recycleDelete({ ...writer.recycleBin(), confirmed: true });
  assert.deepEqual(fromReader('fresh'), []);
});

test('library revisions stay distinct in one millisecond and an indexing failure rolls back the whole write', t => {
  const database = openWorkbenchDatabase(null);
  t.after(() => database.close());
  t.mock.timers.enable({ apis: ['Date'], now: Date.UTC(2026, 0, 1) });
  const store = new LibraryStore({ database });
  const input = { title: 'Same note', body: 'originalterm' };
  const one = store.createNote(input);
  const two = store.createNote(input);
  assert.notEqual(one.version, two.version);
  assert.deepEqual(store.history(two).items.map(item => item.id), [two.version]);
  const again = store.saveNote({ ...one, ...input });
  assert.notEqual(again.version, one.version);
  const edit = { ...again, body: 'replacementterm' };
  const history = store.history(again);
  const original = store.syncFTS;
  store.syncFTS = function (row) { original.call(this, row); throw new Error('fixture index failure'); };
  assert.throws(() => store.saveNote(edit), /fixture index failure/u);
  assert.deepEqual(store.openItem(again), again);
  assert.deepEqual(store.history(again), history);
  const indexed = database.db.prepare('SELECT id FROM library_fts WHERE library_fts MATCH ?');
  assert.deepEqual(indexed.all('replacementterm'), []);
  assert.equal(indexed.all('originalterm').length, 2);
  store.syncFTS = original;
  assert.equal(store.saveNote(edit).body, edit.body);
  assert.throws(() => store.saveNote(edit), error => error.status === 409);
});

function officeArchive(files) {
  return execFileSync('python3', ['-c', [
    'import io,json,sys,zipfile', 'buf = io.BytesIO()', 'with zipfile.ZipFile(buf,"w",zipfile.ZIP_DEFLATED) as archive:',
    ' for name, text in json.load(sys.stdin).items(): archive.writestr(name, text)', 'sys.stdout.buffer.write(buf.getvalue())'
  ].join('\n')], { input: JSON.stringify(files) }).toString('base64');
}

test('uploaded HTML, Word and EPUB support previews, ordered text, duplicate detection and source revisions', async t => {
  const database = openWorkbenchDatabase(null);
  t.after(() => database.close());
  const store = new LibraryStore({ database });
  store.insertItem({ title: 'Example', kind: 'webpage', body: 'Online source', sourceURL: 'https://example.org' });
  const html = text => Buffer.from('<html><head><title>Title</title></head><body><script>unwanted</script><p>' + text + '</p></body></html>').toString('base64');
  const word = text => officeArchive({ 'word/document.xml': '<w:document xmlns:w="urn:word"><w:body><w:p><w:r><w:t>' + text + '</w:t></w:r></w:p></w:body></w:document>' });
  const book = text => officeArchive({
    'META-INF/container.xml': '<container><rootfiles><rootfile full-path="OPS/book.opf"/></rootfiles></container>',
    'OPS/book.opf': '<package><manifest><item id="a" href="a.xhtml" media-type="application/xhtml+xml"/><item id="b" href="b%20part.xhtml" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="b"/><itemref idref="a"/></spine></package>',
    'OPS/a.xhtml': '<html><body><p>Last</p></body></html>', 'OPS/b part.xhtml': '<!DOCTYPE html><html><body><p>' + text + '</p></body></html>'
  });
  for (const [name, encode, expected] of [
    ['Example.htm', html, 'First'], ['Example.DOCX', word, 'First'], ['Example.epub', book, 'First\n\nLast']
  ]) {
    const file = { name, data: encode('First') };
    assert.equal(store.importConfirm(await store.importPreview(file)).inserted, 1);
    assert.equal((await store.importPreview(file)).duplicates, 1);
    const kind = { htm: 'webpage', DOCX: 'article', epub: 'book' }[name.split('.').at(-1)];
    const id = database.db.prepare("SELECT id FROM library_items WHERE kind = ? AND source_url = ''").get(kind).id;
    const doc = store.openItem({ id });
    assert.equal(doc.body, expected);
    const next = await store.sourceCheck({ id, version: doc.version, name, data: encode('Changed') });
    assert.equal(next.changed, true);
    store.sourceApply({ id, version: doc.version, ticket: next.ticket, confirmed: true });
    assert.equal(store.openItem({ id }).body, expected.replace('First', 'Changed'));
  }
  assert.equal(database.db.prepare("SELECT body FROM library_items WHERE source_url != ''").get().body, 'Online source');
  await assert.rejects(store.importPreview({ name: 'bad.docx', data: html('not a document') }), error => error.status === 422);
});

test('library import and source tickets reject revisions changed since preview, including new and duplicate items', async t => {
  const database = openWorkbenchDatabase(null);
  t.after(() => database.close());
  const store = new LibraryStore({ database });
  const file = body => ({ name: 'Document.txt', data: Buffer.from(body).toString('base64') });
  const preview = body => store.importPreview(file(body));
  const original = await preview('original');
  const parallelNew = await preview('competing');
  assert.equal(store.importConfirm(original).inserted, 1);
  assert.throws(() => store.importConfirm(parallelNew), error => error.status === 409);
  const { id } = store.list().items[0];
  const pending = await preview('proposed');
  const duplicate = await preview('original');
  const source = await store.sourceCheck({ id, ...file('source') });
  store.importConfirm(await preview('latest'));
  const latest = store.openItem({ id });
  for (const ticket of [pending, duplicate]) assert.throws(() => store.importConfirm(ticket), error => error.status === 409);
  assert.throws(() => store.sourceApply({ id, confirmed: true, ticket: source.ticket, version: latest.version }), error => error.status === 409);
  assert.deepEqual(store.openItem({ id }), latest);
});

test('a note package rolls back earlier notes when a subsequent revision write fails and preserves recycled IDs', async t => {
  const { root } = await fixture(t);
  const source = openWorkbenchDatabase(null);
  const destination = openWorkbenchDatabase(null);
  t.after(() => { source.close(); destination.close(); });
  const author = new LibraryStore({ database: source });
  const reader = new LibraryStore({ database: destination });
  const one = author.createNote({ title: 'One', body: 'first' });
  author.createNote({ title: 'Two', body: 'second' });
  const dir = join(root, 'export.rpnotes');
  author.exportRPNotesPackage(dir);
  destination.db.exec(`CREATE TRIGGER fail_second BEFORE INSERT ON library_revisions
    WHEN (SELECT COUNT(*) FROM library_revisions) = 1 BEGIN SELECT RAISE(ABORT, 'fixture second revision'); END`);
  assert.throws(() => reader.importRPNotesPackage(dir), /fixture second revision/u);
  assert.deepEqual(reader.list().items, []);
  destination.db.exec('DROP TRIGGER fail_second');
  assert.equal(reader.importRPNotesPackage(dir).inserted, 2);
  reader.recycle({ items: [one] });
  destination.db.exec(`CREATE TRIGGER fail_copy BEFORE INSERT ON library_revisions
    BEGIN SELECT RAISE(ABORT, 'fixture recycled copy'); END`);
  assert.throws(() => reader.importRPNotesPackage(dir), /fixture recycled copy/u);
  assert.equal(reader.recycleRestore(reader.recycleBin()).count, 1);
  assert.equal(reader.openItem(one).body, one.body);
  reader.recycle({ items: [one] });
  destination.db.exec('DROP TRIGGER fail_copy');
  assert.deepEqual(reader.importRPNotesPackage(dir), { inserted: 0, skipped: 1, conflictsKeptAsCopy: 1 });
  assert.equal(reader.recycleBin().items[0].id, one.id);
  assert.equal(reader.list().items.length, 2);
});

test('imported note attachments, archive flags and timestamps survive restart, editing and re-export', async t => {
  const { root } = await fixture(t);
  const dbDir = join(root, 'db');
  let database = openWorkbenchDatabase(dbDir);
  t.after(() => database.close());
  let store = new LibraryStore({ database });
  const input = join(root, 'input.rpnotes');
  const id = randomUUID();
  const attachmentID = randomUUID();
  const path = `attachments/${id}/${attachmentID}`;
  const bytes = Buffer.from([0, 255, 1, 50]);
  const hash = value => createHash('sha256').update(value).digest('hex');
  const date = '2026-01-02T03:04:05.123456789Z';
  const note = {
    id, title: '', tags: ['空'], createdAt: date, updatedAt: date, isArchived: true, sourceURL: 'https://example.org/source',
    bodyPath: `notes/${id}.md`, bodySHA256: hash('\uFEFF笔记'),
    attachments: [{ id: attachmentID, fileName: '示例.bin', mimeType: 'application/octet-stream', byteCount: bytes.length, path, sha256: hash(bytes) }]
  };
  const manifest = { format: 'com.repopress.notes', version: 1, createdAt: date, notes: [note] };
  await mkdir(join(input, 'attachments', id), { recursive: true });
  await mkdir(join(input, 'notes'));
  await writeFile(join(input, path), bytes);
  await writeFile(join(input, note.bodyPath), '\uFEFF笔记');
  await writeFile(join(input, 'manifest.json'), JSON.stringify(manifest));
  assert.equal(store.importRPNotesPackage(input).inserted, 1);
  database.close();
  database = openWorkbenchDatabase(dbDir);
  store = new LibraryStore({ database });
  assert.equal(store.importRPNotesPackage(input).skipped, 1);
  const output = join(root, 'output.rpnotes');
  store.exportRPNotesPackage(output);
  assert.deepEqual(JSON.parse(await readFile(join(output, 'manifest.json'))).notes, [note]);
  assert.deepEqual(await readFile(join(output, path)), bytes);
  assert.equal(await readFile(join(output, note.bodyPath), 'utf8'), '\uFEFF笔记');

  database.db.prepare('UPDATE library_items SET created_at = ?, updated_at = ? WHERE id = ?')
    .run('2026-01-02T03:04:05.123Z', '2026-01-02T03:04:05.123Z', id);
  note.createdAt = note.updatedAt = '2026-01-02T03:04:05.123000000Z';
  await writeFile(join(input, 'manifest.json'), JSON.stringify(manifest));
  assert.equal(store.importRPNotesPackage(input).skipped, 1);

  const current = store.openItem({ id });
  store.saveNote({ ...current, title: 'edited title', body: 'edited body' });
  assert.equal(store.importRPNotesPackage(input).conflictsKeptAsCopy, 1);
  const both = join(root, 'both.rpnotes');
  store.exportRPNotesPackage(both);
  const [a, b] = JSON.parse(await readFile(join(both, 'manifest.json'))).notes;
  assert.notEqual(a.attachments[0].id, b.attachments[0].id);
  for (const item of [a, b]) {
    assert.equal(item.isArchived, true);
    assert.deepEqual(await readFile(join(both, item.attachments[0].path)), bytes);
  }

  note.attachments[0].byteCount++;
  await writeFile(join(input, 'manifest.json'), JSON.stringify(manifest));
  assert.throws(() => store.importRPNotesPackage(input), /size or SHA-256/u);
  assert.equal(store.list().items.length, 0);
  const rows = store.list({ scope: 'archived' }).items;
  assert.equal(rows.length, 2);
  store.recycle({ items: rows });
  store.recycleDelete({ items: store.recycleBin().items, confirmed: true });
  assert.equal(database.db.prepare('SELECT COUNT(*) AS n FROM library_note_attachments').get().n, 0);
});

test('repeat export replaces its own package, preserves foreign files and leaves the last successful output on failure', async t => {
  const { root } = await fixture(t);
  const database = openWorkbenchDatabase(null);
  t.after(() => database.close());
  const store = new LibraryStore({ database });
  const one = store.createNote({ title: 'One', body: 'first' });
  const two = store.createNote({ title: 'Two', body: 'second' });
  const dir = join(root, 'out');
  store.exportRPNotesPackage(dir);
  store.exportRPNotesPackage(dir, [one.id]);
  assert.deepEqual(await fs.promises.readdir(join(dir, 'notes')), [one.id + '.md']);
  assert.equal(store.importRPNotesPackage(dir).skipped, 1);

  const unowned = openWorkbenchDatabase(null);
  t.after(() => unowned.close());
  assert.throws(() => new LibraryStore({ database: unowned }).exportRPNotesPackage(dir), error => error.status === 409);
  await writeFile(join(dir, 'private.txt'), 'keep');
  assert.throws(() => store.exportRPNotesPackage(dir), /Undeclared/u);
  assert.equal(await readFile(join(dir, 'private.txt'), 'utf8'), 'keep');
  await rm(join(dir, 'private.txt'));
  await mkdir(join(dir, 'personal'));
  assert.throws(() => store.exportRPNotesPackage(dir), /Undeclared/u);
  assert.equal((await stat(join(dir, 'personal'))).isDirectory(), true);
  await fs.promises.rmdir(join(dir, 'personal'));
  const before = await readFile(join(dir, 'manifest.json'));
  database.db.prepare('UPDATE library_items SET tags_json = ? WHERE id = ?').run(JSON.stringify(Array(101).fill('tag')), two.id);
  assert.throws(() => store.exportRPNotesPackage(dir), /Invalid note metadata/u);
  assert.deepEqual(await readFile(join(dir, 'manifest.json')), before);
  database.db.prepare("UPDATE library_items SET tags_json = '[]', source_url = ? WHERE id = ?").run('file:///private', two.id);
  assert.throws(() => store.exportRPNotesPackage(dir), /Invalid sourceURL/u);
  assert.deepEqual(await readFile(join(dir, 'manifest.json')), before);
  database.db.prepare("UPDATE library_items SET source_url = '' WHERE id = ?").run(two.id);
  const write = store.writeNotePackage;
  store.writeNotePackage = function (...args) { write.apply(this, args); throw new Error('fixture export failure'); };
  assert.throws(() => store.exportRPNotesPackage(dir, [two.id]), /fixture export failure/u);
  assert.deepEqual(await readFile(join(dir, 'manifest.json')), before);
  assert.equal(await readFile(join(dir, 'notes', one.id + '.md'), 'utf8'), 'first');
});

test('portable packages carry Markdown beyond the interactive note editing limit', async t => {
  const { root } = await fixture(t);
  const source = openWorkbenchDatabase(null);
  const dest = openWorkbenchDatabase(null);
  t.after(() => { source.close(); dest.close(); });
  const writer = new LibraryStore({ database: source });
  const reader = new LibraryStore({ database: dest });
  const body = 'a'.repeat(1024 * 1024 + 1);
  const note = writer.insertItem({ kind: 'note', title: 'Long note', body });
  const dir = join(root, 'long.rpnotes');
  writer.exportRPNotesPackage(dir);
  assert.equal(reader.importRPNotesPackage(dir).inserted, 1);
  assert.equal(reader.openItem({ id: note.id }).body, body);
  assert.throws(() => reader.createNote({ body }), error => error.status === 413);
});

test('M3: Library FTS5 search, smart collections, webpage import/history, @ backlinks, recycle bin, and .rpnotes v1 interop', async t => {
  const root = await mkdtemp(join(tmpdir(), 'repopress-library-test-'));
  t.after(() => rm(root, { recursive: true }));
  const repo = join(root, 'site');
  const dataDir = join(root, 'data');
  await mkdir(join(repo, 'content', 'posts'), { recursive: true });
  await writeFile(join(repo, 'hugo.toml'), 'title = "Knowledge"\n');
  await writeFile(join(repo, 'content', 'posts', 'essay.md'), '---\ntitle: "Main Essay"\n---\n\nInitial draft.\n');

  let webVersion = 1;
  const mockWeb = createHttpServer((_req, res) => {
    res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' });
    res.end(webVersion === 1
      ? '<html><head><title>Web Reference</title></head><body><p>First version paragraph about SQLite FTS5.</p></body></html>'
      : '<html><head><title>Web Reference</title></head><body><p>Second updated paragraph about SQLite FTS5.</p></body></html>');
  });
  await once(mockWeb.listen(0, '127.0.0.1'), 'listening');
  t.after(() => new Promise(resolve => mockWeb.close(() => resolve())));
  const webURL = `http://127.0.0.1:${mockWeb.address().port}/ref`;

  const cfg = buildRepoConfig({ repoPath: repo, dataDir, port: 0 });
  const { app, api, pair } = await listenConfig(t, cfg, { allowLoopbackFetchForTest: true });
  const { token } = await pair();

  // Areas include all 5 full workspaces
  const listResp = (await api('list', {}, token)).data;
  assert.deepEqual(listResp.areas, ['writing', 'library', 'reading', 'images', 'site']);
  const essay = listResp.drafts[0];

  // Create & save note with optimistic lock
  const note = (await api('library/create', { title: '分布式检索笔记', body: '探讨 SQLite FTS5 架构设计。', folder: '研究', tags: ['sqlite', 'search'] }, token)).data;
  assert.equal(note.editable, true);
  const savedNote = (await api('library/save', { id: note.id, version: note.version, title: '分布式检索笔记', body: '探讨 SQLite FTS5 与零依赖架构设计。' }, token)).data;
  assert.notEqual(savedNote.version, note.version);
  assert.equal((await api('library/save', { id: note.id, version: note.version, title: 'Stale', body: 'Stale' }, token)).status, 409);

  // Related FTS5 search & smart collections
  const related = (await api('library/list', { query: '零依赖', mode: 'related' }, token)).data;
  assert.equal(related.items.length, 1);
  assert.equal(related.items[0].id, note.id);

  const col = (await api('library/collection-save', { name: 'SQLite 研究', mode: 'all', rules: ['tag:sqlite'] }, token)).data;
  assert.equal((await api('library/list', { collection: col.id }, token)).data.items.length, 1);
  assert.equal((await api('library/collection-remove', { id: col.id }, token)).status, 200);

  // Webpage import, source-check, source-apply, history, compare & restore
  const impPrev = (await api('library/import-preview', { url: webURL }, token)).data;
  assert.equal(impPrev.new, 1);
  const impConf = (await api('library/import-confirm', { ticket: impPrev.ticket }, token)).data;
  assert.equal(impConf.inserted, 1);

  const allLib = (await api('library/list', {}, token)).data.items;
  const webItem = allLib.find(i => i.kind === 'webpage');
  assert.ok(webItem);
  const openedWeb = (await api('library/open', { id: webItem.id }, token)).data;
  assert.match(openedWeb.body, /First version paragraph/u);

  webVersion = 2;
  const sc = (await api('library/source-check', { id: webItem.id, version: openedWeb.version }, token)).data;
  assert.equal(sc.changed, true);
  const sa = (await api('library/source-apply', { id: webItem.id, version: openedWeb.version, ticket: sc.ticket, confirmed: true }, token)).data;
  assert.equal(sa.ok, true);

  const hist = (await api('library/history', { id: webItem.id }, token)).data;
  assert.equal(hist.items.length, 2);
  const oldRev = hist.items.find(r => r.id !== hist.version);
  const cmp = (await api('library/compare', { id: webItem.id, revision: oldRev.id }, token)).data;
  assert.ok(cmp.added >= 1 && cmp.removed >= 1);
  assert.equal((await api('library/restore', { id: webItem.id, version: hist.version, revision: oldRev.id, confirmed: true }, token)).status, 200);

  // Annotations CRUD
  const ann = (await api('library/annotation', { id: webItem.id, start: 0, quote: 'First version', note: 'Key point' }, token)).data;
  assert.equal(ann.ok, true);
  assert.equal((await api('library/annotation-edit', { id: webItem.id, mark: ann.id, note: 'Updated note' }, token)).status, 200);
  const refDoc = (await api('library/reference', { id: webItem.id }, token)).data;
  assert.equal(refDoc.annotations[0].note, 'Updated note');
  assert.equal((await api('library/annotation-remove', { id: webItem.id, mark: ann.id }, token)).status, 200);

  // @ completions & backlink + library/cite into site article
  const comp = (await api('editor/completions', { trigger: '@', query: 'Web', bodyMarkdown: 'See @Web', cursor: 8 }, token)).data;
  assert.equal(comp.candidates.length, 1);
  assert.equal(comp.candidates[0].documentID, webItem.id);

  assert.equal((await api('editor/backlink', {
    id: essay.id,
    documentID: webItem.id,
    revisionID: openedWeb.version,
    quotedExcerpt: 'SQLite FTS5'
  }, token)).status, 200);

  const cite = (await api('library/cite', {
    id: note.id,
    quote: '零依赖架构设计',
    target: essay.id,
    targetVersion: essay.version
  }, token)).data;
  assert.equal(cite.ok, true);
  const updatedEssay = (await api('open', { id: essay.id }, token)).data;
  assert.match(updatedEssay.body, /> 零依赖架构设计/u);
  const noteRef = (await api('library/reference', { id: note.id }, token)).data;
  assert.equal(noteRef.backlinks.length, 1);
  assert.equal(noteRef.backlinks[0].title, 'Main Essay');

  // Recycle bin restore & permanent delete
  assert.equal((await api('library/recycle', { items: [{ id: webItem.id }] }, token)).data.count, 1);
  assert.equal((await api('library/recycle-bin', {}, token)).data.items.length, 1);
  assert.equal((await api('library/recycle-restore', (await api('library/recycle-bin', {}, token)).data, token)).data.count, 1);
  assert.equal((await api('library/recycle', { items: [{ id: webItem.id }] }, token)).data.count, 1);
  assert.equal((await api('library/recycle-delete', { items: [{ id: webItem.id }], confirmed: false }, token)).status, 400);
  assert.equal((await api('library/recycle-delete', { items: (await api('library/recycle-bin', {}, token)).data.items, confirmed: true }, token)).data.count, 1);

  // .rpnotes v1 export/import round-trip, conflict-keeps-copy, and tamper/symlink/extra-file rejection
  const pkgDir = join(root, 'backup.rpnotes');
  const exported = app.libraryStore.exportRPNotesPackage(pkgDir);
  assert.equal(exported.count, 1);
  const manifest = JSON.parse(await readFile(join(pkgDir, 'manifest.json'), 'utf8'));
  assert.equal(manifest.format, 'com.repopress.notes');
  assert.equal(manifest.version, 1);

  // Identical re-import skips
  assert.deepEqual(app.libraryStore.importRPNotesPackage(pkgDir), { inserted: 0, skipped: 1, conflictsKeptAsCopy: 0 });

  // Edit local note then re-import -> non-destructive conflict keeps copy!
  await api('library/save', { id: note.id, version: savedNote.version, title: '分布式检索笔记', body: '本地已修改版本。' }, token);
  assert.deepEqual(app.libraryStore.importRPNotesPackage(pkgDir), { inserted: 0, skipped: 0, conflictsKeptAsCopy: 1 });
  assert.equal((await api('library/open', { id: note.id }, token)).data.body, '本地已修改版本。');

  // Tampered SHA-256 rejected
  const tamperedDir = join(root, 'tampered.rpnotes');
  app.libraryStore.exportRPNotesPackage(tamperedDir);
  const tManifest = JSON.parse(await readFile(join(tamperedDir, 'manifest.json'), 'utf8'));
  await writeFile(join(tamperedDir, tManifest.notes[0].bodyPath), 'Tampered content');
  assert.throws(() => app.libraryStore.importRPNotesPackage(tamperedDir), /SHA-256/u);

  // Undeclared extra file rejected
  const extraDir = join(root, 'extra.rpnotes');
  app.libraryStore.exportRPNotesPackage(extraDir);
  await writeFile(join(extraDir, 'extra.txt'), 'sneaky');
  assert.throws(() => app.libraryStore.importRPNotesPackage(extraDir), /Undeclared file/u);

  // Symlink inside package rejected
  const symDir = join(root, 'sym.rpnotes');
  app.libraryStore.exportRPNotesPackage(symDir);
  await symlink(join(root, 'hugo.toml'), join(symDir, 'link.md'));
  assert.throws(() => app.libraryStore.importRPNotesPackage(symDir), /Symbolic link rejected/u);

  // CLI notes-export & notes-import subcommands work against --data-dir
  const mainScript = fileURLToPath(new URL('../../Sources/RepoPressWorkbenchServer/main.mjs', import.meta.url));
  const cliPkgDir = join(root, 'cli-export.rpnotes');
  const expOut = JSON.parse(execFileSync(process.execPath, [mainScript, 'notes-export', '--data-dir', dataDir, '--out', cliPkgDir, '--json'], { encoding: 'utf8' }));
  assert.ok(expOut.count >= 1);
  const dataDir2 = join(root, 'data2');
  const impOut = JSON.parse(execFileSync(process.execPath, [mainScript, 'notes-import', '--data-dir', dataDir2, '--in', cliPkgDir, '--json'], { encoding: 'utf8' }));
  assert.equal(impOut.inserted, expOut.count);
  assert.equal(impOut.conflictsKeptAsCopy, 0);
});

test('M3: Reading RSS 2.0 & Atom 1.0 feeds, OPML, full-text extract, highlights, send-to-Library, and AI translation', async t => {
  t.mock.timers.enable({ apis: ['setInterval'] });
  const root = await mkdtemp(join(tmpdir(), 'repopress-reading-test-'));
  t.after(() => rm(root, { recursive: true }));
  const repo = join(root, 'site');
  const dataDir = join(root, 'data');
  await mkdir(join(repo, 'content', 'posts'), { recursive: true });
  await writeFile(join(repo, 'hugo.toml'), 'title = "Reader Site"\n');
  await writeFile(join(repo, 'content', 'posts', 'post.md'), '---\ntitle: "Reading Digest"\n---\n\nDigest:\n');

  let baseOrigin = '';
  const mockServer = createHttpServer(async (req, res) => {
    if (req.url === '/local-translate') {
      res.end(JSON.stringify({translatedText:'Local translation'})); return;
    }
    if (req.url === '/rss.xml') {
      res.writeHead(200, { 'Content-Type': 'application/rss+xml; charset=utf-8' });
      res.end(`<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:content="http://purl.org/rss/1.0/modules/content/" xmlns:dc="http://purl.org/dc/elements/1.1/">
  <channel>
    <title>Tech RSS</title>
    <item>
      <title>Node 24 Zero-Dep Guide</title>
      <guid>rss-item-1</guid>
      <link>${baseOrigin}/article-1</link>
      <dc:creator>Ada</dc:creator>
      <category>nodejs</category>
      <pubDate>Thu, 01 Oct 2026 08:00:00 GMT</pubDate>
      <content:encoded><![CDATA[<p>RSS full body content with <strong>Node 24</strong>.</p>]]></content:encoded>
      <enclosure url="https://audio.example.com/ep1.mp3" type="audio/mpeg"/>
    </item>
  </channel>
</rss>`);
      return;
    }
    if (req.url === '/atom.xml') {
      res.writeHead(200, { 'Content-Type': 'application/atom+xml; charset=utf-8' });
      res.end(`<?xml version="1.0" encoding="UTF-8"?>
<feed xmlns="http://www.w3.org/2005/Atom">
  <title>Atom Feed</title>
  <entry>
    <id>atom-entry-1</id>
    <title>Atom Summary Only</title>
    <link rel="alternate" href="${baseOrigin}/article-atom"/>
    <author><name>Grace</name></author>
    <updated>2026-10-02T10:00:00Z</updated>
    <category term="systems"/>
    <summary>Short summary.</summary>
  </entry>
</feed>`);
      return;
    }
    if (req.url === '/article-atom') {
      res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' });
      res.end('<html><body><article><p>Extracted full text from original webpage.</p></article></body></html>');
      return;
    }
    if (req.url === '/ai/chat/completions') {
      const chunks = [];
      for await (const c of req) chunks.push(c);
      res.writeHead(200, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ choices: [{ message: { content: '翻译后的中文正文内容。' } }] }));
      return;
    }
    res.writeHead(404);
    res.end();
  });
  await once(mockServer.listen(0, '127.0.0.1'), 'listening');
  t.after(() => new Promise(resolve => mockServer.close(() => resolve())));
  baseOrigin = `http://127.0.0.1:${mockServer.address().port}`;

  const cfgPath = join(root, 'workbench.json');
  await writeFile(cfgPath, JSON.stringify({
    version: 1,
    dataDir,
    listen: { host: '127.0.0.1', port: 0 },
    ai: {
      defaultProfile: 'local-tr',
      profiles: [{ id: 'local-tr', provider: 'openai-compatible', baseURL: `${baseOrigin}/ai`, model: 'qwen', isLocal: true }]
    },
    readingRefreshMinutes: 5,
    sites: [{ name: 'Reader Site', repoPath: repo }]
  }));

  const cfg = loadConfigFile(cfgPath);
  const { app, api, pair } = await listenConfig(t, cfg, { allowLoopbackFetchForTest: true });
  const { token } = await pair();

  // Add RSS & Atom feeds and refresh
  const f1 = (await api('reading/feed-add', { url: `${baseOrigin}/rss.xml`, folder: 'Tech' }, token)).data;
  const f2 = (await api('reading/feed-add', { url: `${baseOrigin}/atom.xml`, folder: 'Tech' }, token)).data;
  await api('reading/feed-update',{feedID:f2.id,refreshMinutes:-1},token);
  assert.equal((await api('reading/feed-update',{feedID:f1.id,refreshMinutes:1},token)).status,400);
  const finish = Promise.withResolvers();
  const original = app.readingStore.refreshFeeds.bind(app.readingStore);
  const calls = t.mock.method(app.readingStore, 'refreshFeeds', (...args) => {
    const result = original(...args);
    result.then(finish.resolve, finish.reject);
    return result;
  });
  t.mock.timers.tick(299999);
  assert.equal(calls.mock.callCount(), 0);
  t.mock.timers.tick(1);
  t.mock.timers.tick(300000);
  assert.equal(calls.mock.callCount(), 1);
  const refreshed = await finish.promise;
  assert.equal(refreshed.added, 1);
  assert.equal(refreshed.failed, 0);
  assert.equal((await api('reading/feed-refresh', {}, token)).data.added, 1);

  // List, FTS search, facets
  const rList = (await api('reading/list', {}, token)).data;
  assert.equal(rList.items.length, 2);
  assert.deepEqual(rList.folders, ['Tech']);
  assert.ok(rList.authors.includes('Ada') && rList.authors.includes('Grace'));
  assert.ok(rList.tags.includes('nodejs') && rList.tags.includes('systems'));

  const searched = (await api('reading/list', { query: 'Node 24' }, token)).data;
  assert.equal(searched.items.length, 1);

  const atomRow = rList.items.find(i => i.title === 'Atom Summary Only');
  const rssRow = rList.items.find(i => i.title === 'Node 24 Zero-Dep Guide');
  app.readingStore.tools.translationURL=baseOrigin+'/local-translate';
  const openedAtom = (await api('reading/open', { id: atomRow.id }, token)).data;
  assert.equal(openedAtom.sourceKind, 'summary');
  assert.equal(openedAtom.aiTranslationAvailable, true);
  assert.equal(openedAtom.localTranslationAvailable,true);
  assert.equal((await api('reading/translate',{id:atomRow.id,version:openedAtom.version,engine:'local',target:'en'},token)).data.text,'Local translation');

  // Extract full text from original URL
  assert.equal((await api('reading/extract', { id: atomRow.id, version: openedAtom.version }, token)).status, 200);
  const afterExtract = (await api('reading/open', { id: atomRow.id }, token)).data;
  assert.equal(afterExtract.sourceKind, 'cached');
  assert.match(afterExtract.body, /Extracted full text from original webpage/u);

  // Mark read & starred
  const st = (await api('reading/state', { id: atomRow.id, read: true, starred: true }, token)).data;
  assert.equal(st.read, true);
  assert.equal(st.starred, true);
  assert.equal((await api('reading/list', { scope: 'starred' }, token)).data.items.length, 1);

  // Highlights CRUD
  const hi = (await api('reading/annotation', { id: atomRow.id, start: 0, quote: 'Extracted full text', note: 'Great', color: 'emerald' }, token)).data;
  assert.equal(hi.ok, true);
  assert.equal((await api('reading/annotation-edit', { id: atomRow.id, mark: hi.id, note: 'Even better' }, token)).status, 200);
  assert.equal((await api('reading/open', { id: atomRow.id }, token)).data.annotations[0].note, 'Even better');
  assert.equal((await api('reading/annotation-remove', { id: atomRow.id, mark: hi.id }, token)).status, 200);

  // Send RSS entry to Library
  const toLibPrev = (await api('library/import-preview', { rssArticleID: rssRow.id }, token)).data;
  assert.equal(toLibPrev.new, 1);
  assert.equal((await api('library/import-confirm', { ticket: toLibPrev.ticket }, token)).data.inserted, 1);

  // Cite RSS passage into site article
  const digest = (await api('list', {}, token)).data.drafts[0];
  assert.equal((await api('reading/cite', { id: atomRow.id, quote: 'Extracted full text', target: digest.id, targetVersion: digest.version }, token)).status, 200);
  assert.match((await api('open', { id: digest.id }, token)).data.body, /> Extracted full text/u);

  // Translation: apple rejected with 422, ai succeeds via mock provider; transcript rejected with 422
  assert.equal((await api('reading/translate', { id: atomRow.id, engine: 'apple', target: 'zh-Hans', confirmed: false }, token)).status, 422);
  const tr = (await api('reading/translate', { id: atomRow.id, engine: 'ai', target: 'zh-Hans', confirmed: true }, token)).data;
  assert.equal(tr.text, '翻译后的中文正文内容。');
  assert.equal((await api('reading/transcript', { id: rssRow.id, confirmed: true }, token)).status, 422);

  // OPML export, remove feeds, OPML re-import
  const opml = (await api('reading/opml-export', {}, token)).data.xml;
  assert.match(opml, /<opml version="2\.0">/u);
  assert.match(opml, /rss\.xml/u);
  assert.equal((await api('reading/feed-remove', { feedID: f1.id, confirmed: true }, token)).status, 200);
  assert.equal((await api('reading/feed-remove', { feedID: f2.id, confirmed: true }, token)).status, 200);
  assert.equal((await api('reading/list', {}, token)).data.feeds.length, 0);
  const imp = (await api('reading/opml-import', { xml: opml, confirmed: true }, token)).data;
  assert.equal(imp.imported, 2);
  assert.equal((await api('reading/list', {}, token)).data.feeds.length, 2);
});

test('M3: Linux deployment template workbench.example.json is valid v1 configuration JSON', async () => {
  const templatePath = fileURLToPath(new URL('../../Packaging/linux/workbench.example.json', import.meta.url));
  const raw = JSON.parse(await readFile(templatePath, 'utf8'));
  assert.equal(raw.version, 1);
  assert.equal(typeof raw.dataDir, 'string');
  assert.equal(raw.listen.host, '127.0.0.1');
  assert.equal(raw.listen.port, 18461);
  assert.ok(Array.isArray(raw.ai.profiles) && raw.ai.profiles.length >= 4);
  assert.ok(Array.isArray(raw.sites) && raw.sites.length >= 1);
  assert.ok(Array.isArray(raw.sites[0].capabilities.buildCommand));
});

test('NAS installation archive serves the UI and restores articles and database drafts in another directory', async t => {
  const { root } = await fixture(t);
  const project = fileURLToPath(new URL('../../', import.meta.url));
  const zip = execFileSync('bash', [join(project, 'script/build_and_run.sh'), '--package-nas'], {
    env: { ...process.env, PERSONAL_SITE_PUBLISHER_DIST_DIR: root }, encoding: 'utf8'
  }).trim();
  execFileSync('unzip', ['-q', zip, '-d', root]);
  const bundle = join(root, 'repopress-nas');
  const serverPath = join(bundle, 'app/Sources/RepoPressWorkbenchServer');
  const packaged = await import(pathToFileURL(join(serverPath, 'server.mjs')));
  const packagedConfig = await import(pathToFileURL(join(serverPath, 'config.mjs')));
  const template = JSON.parse(await readFile(join(bundle, 'workbench.example.json'), 'utf8'));
  assert.equal(template.dataDir, '/data');
  assert.equal(template.sites[0].repoPath, '/site');
  const siteID = template.sites[0].id;
  assert.ok(siteID);
  const initial = join(root, 'original'), restored = join(root, 'restored');
  await mkdir(join(initial, 'site'), { recursive: true });

  async function boot(directory) {
    const file = join(directory, 'workbench.json');
    await writeFile(file, JSON.stringify({
      ...template, dataDir: join(directory, 'data'),
      sites: [{ ...template.sites[0], repoPath: join(directory, 'site') }]
    }));
    const cfg = packagedConfig.loadConfigFile(file);
    const host = await listenConfig(t, cfg, {}, packaged.createWorkbenchServer);
    const { token } = await host.pair();
    async function api(route, payload) {
      const { status, data } = await host.api(route, payload, token);
      assert.equal(status, 200, JSON.stringify(data));
      return data;
    }
    return { ...host, api };
  }

  const first = await boot(initial);
  const socket = join(tmpdir(), `nas-${randomUUID().slice(0, 8)}.sock`);
  await first.app.startControl(socket);
  const status = await sendControlCommand(socket, { cmd: 'status' });
  assert.equal(status.edition, 'nas');
  assert.deepEqual(status.rssRefresh, { intervalMinutes: 0, last: null });
  assert.equal(status.storage.site.path, await fs.promises.realpath(join(initial, 'site')));
  assert.ok(Number.isFinite(status.storage.data.availableBytes));
  assert.ok(status.storage.data.availableBytes >= 0);
  const page = await (await fetch(first.origin)).text();
  assert.match(page, /data-workbench-edition="nas"/u);
  for (const match of page.matchAll(/(?:src|href)="(\/[^"]+)"/gu)) {
    const asset = await fetch(first.origin + match[1]);
    assert.equal(asset.status, 200, match[1]);
    await asset.arrayBuffer();
  }
  assert.equal((await (await fetch(first.origin + '/manifest.webmanifest')).json()).name, 'RepoPress NAS');
  const article = await first.api('create', { title: 'Site article' });
  await first.api('save', { ...article, body: 'Saved on NAS' });
  const draft = await first.api('create', { title: 'Private draft', localDraft: true });
  await first.api('save', { ...draft, localDraft: true, body: 'Preserved draft' });
  await first.api('library/create', { title: 'Field note', body: 'Preserved note' });
  const conversation = { id: draft.id, siteID, localDraft: true, confirmed: true };
  await first.api('ai/history-save', { ...conversation, messages: [{ role: 'user', content: 'Resume on phone' }] });
  const word = await first.api('library/import-preview', { name: 'package.docx', data: officeArchive({
    'word/document.xml': '<document><body><p><t>Archived Word document</t></p></body></document>'
  }) });
  assert.equal((await first.api('library/import-confirm', { ticket: word.ticket })).inserted, 1);
  await first.app.close();
  await fs.promises.cp(initial, restored, { recursive: true });
  const second = await boot(restored);
  assert.equal(second.app.getActiveSiteID(), siteID);
  assert.equal((await second.api('open', { id: article.id })).body, 'Saved on NAS');
  assert.equal((await second.api('open', { id: draft.id, localDraft: true })).body, 'Preserved draft');
  assert.deepEqual((await second.api('library/list', {})).items.map(row => row.title).sort(), ['Field note', 'package']);
  assert.equal((await second.api('ai/history', conversation)).items[0].messages[0].content, 'Resume on phone');
  const restoredDraft = await second.api('open', { id: draft.id, localDraft: true });
  const transferred = await second.api('transfer-to-site', { id: draft.id, siteID, version: restoredDraft.version, confirmed: true });
  assert.equal((await second.api('ai/history', { ...conversation, id: transferred.id, localDraft: false })).items.length, 1);
  await second.app.close();
});

test('Security & parity regressions: CSP sandbox/media, IPv6 SSRF, preview safety, SVG/raster guards, Git CJK/tab/detached, Anthropic SSE split, recycle isolation', async t => {
  // 1. IPv6 reserved / transition prefixes blocked
  for (const addr of ['::127.0.0.1', '64:ff9b::127.0.0.1', '64:ff9b:1::1', '::ffff:0:127.0.0.1', '2002:7f00:0001::1', '2001::1', '2001:db8::1', '100::1']) {
    assert.equal(isBlockedIPv6(addr), true, `expected ${addr} blocked`);
  }
  assert.equal(isBlockedIPv6('2606:4700:4700::1111'), false);

  // 2. Markdown preview: no null-byte amplification, javascript: link stripped, depth capped, no &amp;amp;
  const ampInput = '`' + 'A'.repeat(400) + '` ' + '\u0000TOK0\u0000'.repeat(100);
  const ampOut = renderMarkdownPreview(ampInput);
  assert.ok(ampOut.html.length < 5000);
  const xssLink = renderMarkdownPreview('[click](javascript:alert(1)) & [ok](https://example.com/?a=1&b=2 "A & B")');
  assert.doesNotMatch(xssLink.html, /javascript:/iu);
  assert.match(xssLink.html, /href="https:\/\/example\.com\/\?a=1&amp;b=2"/u);
  assert.doesNotMatch(xssLink.html, /&amp;amp;/u);
  const deepQuote = '> '.repeat(120) + 'deep';
  assert.doesNotThrow(() => renderMarkdownPreview(deepQuote));

  // 3. SVG entity decode bypass, <use> count cap, <use> cycle, raster dimension bomb
  assert.throws(
    () => validateStaticSVG(Buffer.from('<svg xmlns="http://www.w3.org/2000/svg"><a href="&#106;avascript:alert(1)"></a></svg>')),
    /local #id|Disallowed/u
  );
  const manyUses = '<svg xmlns="http://www.w3.org/2000/svg"><defs><rect id="r"/></defs>' + '<use href="#r"/>'.repeat(33) + '</svg>';
  assert.throws(() => validateStaticSVG(Buffer.from(manyUses)), /maximum allowed <use>/u);
  const cyclicUses = '<svg xmlns="http://www.w3.org/2000/svg"><g id="a"><use href="#b"/></g><g id="b"><use href="#a"/></g></svg>';
  assert.throws(() => validateStaticSVG(Buffer.from(cyclicUses)), /cycle/u);
  // Fake PNG header with 40000x40000 dimensions
  const bombPng = Buffer.alloc(24);
  Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]).copy(bombPng, 0);
  bombPng.writeUInt32BE(13, 8);
  bombPng.write('IHDR', 12, 'ascii');
  bombPng.writeUInt32BE(40000, 16);
  bombPng.writeUInt32BE(40000, 20);
  assert.deepEqual(probeRasterDimensions(bombPng, 'image/png'), { width: 40000, height: 40000 });

  // 4. Full server checks: CSP headers, Anthropic split-chunk SSE, title/continue/translate_zh actions, Git CJK + tab check + detached HEAD + env scrubbing, multi-site recycle_bin
  const root = await mkdtemp(join(tmpdir(), 'repopress-sec-reg-'));
  t.after(() => rm(root, { recursive: true }));
  const siteA = join(root, 'siteA');
  const siteB = join(root, 'siteB');
  const dataDir = join(root, 'data');
  await mkdir(join(siteA, 'content', 'posts'), { recursive: true });
  await mkdir(join(siteB, 'content', 'posts'), { recursive: true });
  await writeFile(join(siteA, 'config.toml'), 'base_url = "https://a.example"\n');
  await writeFile(join(siteB, 'config.toml'), 'base_url = "https://b.example"\n');
  await writeFile(join(siteA, 'content', 'posts', 'hello.md'), '+++\ntitle = "Hello A"\n+++\nBody A\n');
  await writeFile(join(siteB, 'content', 'posts', 'hello.md'), '+++\ntitle = "Hello B"\n+++\nBody B\n');
  await writeFile(join(siteA, 'content', 'posts', '中文文章.md'), '+++\ntitle = "中文标题"\nsummary = "中文摘要"\ndraft = false\n+++\n正文\n');

  execFileSync('git', ['init', '-b', 'main'], { cwd: siteA });
  execFileSync('git', ['config', 'user.email', 'test@example.com'], { cwd: siteA });
  execFileSync('git', ['config', 'user.name', 'Test'], { cwd: siteA });
  execFileSync('git', ['add', '-A'], { cwd: siteA });
  execFileSync('git', ['commit', '-m', 'init'], { cwd: siteA });

  // Mock Anthropic server that splits `event: content_block_delta\n` and `data: ...\n\n` into separate TCP chunks
  const mockAI = createHttpServer((req, res) => {
    let body = '';
    req.on('data', c => { body += c; });
    req.on('end', () => {
      const parsed = JSON.parse(body || '{}');
      if (parsed.stream) {
        res.writeHead(200, { 'Content-Type': 'text/event-stream' });
        res.write('event: content_block_delta\n');
        setTimeout(() => {
          res.write('data: {"delta":{"text":"分片"}}\n\n');
          res.write('event: content_block_delta\ndata: {"delta":{"text":"成功"}}\n\n');
          res.write('event: message_stop\ndata: {"type":"message_stop"}\n\n');
          res.end();
        }, 15);
      } else {
        res.writeHead(200, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ content: [{ text: '优化后的输出' }] }));
      }
    });
  });
  await once(mockAI.listen(0, '127.0.0.1'), 'listening');
  t.after(() => mockAI.close());
  const mockAIOrigin = `http://127.0.0.1:${mockAI.address().port}`;

  const secretEnvName = 'REPOPRESS_TEST_LEAK_GUARD_SECRET';
  process.env[secretEnvName] = 'super-secret-do-not-leak';
  t.after(() => { delete process.env[secretEnvName]; });

  const cfgPath = join(root, 'workbench.json');
  await writeFile(cfgPath, JSON.stringify({
    version: 1,
    dataDir,
    listen: { host: '127.0.0.1', port: 0 },
    ai: {
      profiles: [
        { id: 'anth', provider: 'anthropic', baseURL: mockAIOrigin, model: 'claude-3-7-sonnet', isLocal: true },
        { id: 'missing-file', provider: 'openai-compatible', baseURL: 'https://api.openai.com/v1', model: 'gpt', apiKeyFile: '/etc/secret/host-private-key.txt', tier: 'strong' }
      ],
      grades: { standard: 'anth', fast: 'anth', strong: 'missing-file' }
    },
    sites: [
      {
        id: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
        name: 'Site A',
        repoPath: siteA,
        capabilities: {
          allowGitPush: true,
          allowPublishAll: true,
          allowSiteSwitch: true,
          allowBuildCheck: true,
          buildCommand: [process.execPath, '-e', `console.log("LEAK=" + (process.env.${secretEnvName} || "CLEAN"))`]
        }
      },
      {
        id: 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
        name: 'Site B',
        repoPath: siteB,
        capabilities: { allowSiteSwitch: true }
      }
    ]
  }));

  const { api, pair, origin } = await listenConfig(t, loadConfigFile(cfgPath));
  const { token } = await pair();

  // CSP checks
  const mainPage = await fetch(origin);
  assert.match(mainPage.headers.get('content-security-policy'), /media-src https:/u);
  const diagramPage = await fetch(`${origin}/diagram.html`);
  assert.match(diagramPage.headers.get('content-security-policy'), /sandbox allow-scripts;/u);
  assert.equal(diagramPage.headers.get('x-frame-options'), 'SAMEORIGIN');

  // Anthropic split-chunk SSE + 3 newly supported AI actions + redacted missing key path
  const chatRes = await api('ai/chat', { prompt: 'hi', stream: true, streamID: 's1' }, token, { 'X-RepoPress-Tab': tabKey('tab-1') });
  assert.equal(chatRes.status, 200);
  assert.equal(chatRes.data.reply, '分片成功');
  for (const action of ['title', 'continue', 'translate_zh']) {
    const actRes = await api('ai/action', { action, bodyMarkdown: 'Hello world', title: 'Test' }, token);
    assert.equal(actRes.status, 200, `AI action ${action} should succeed`);
  }
  const missingKeyRes = await api('ai/chat', { prompt: 'hi', grade: 'strong' }, token);
  assert.equal(missingKeyRes.status, 503);
  assert.doesNotMatch(missingKeyRes.data.error || '', /host-private-key\.txt/u);

  // Build preflight does NOT inherit secret AI env vars
  const preflight = await api('site/preflight', {}, token);
  assert.equal(preflight.status, 200);
  assert.match(preflight.data.output, /LEAK=CLEAN/u);

  // Git CJK filename publish + strict same-tab enforcement (omitting X-RepoPress-Tab rejected!)
  await writeFile(join(siteA, 'content', 'posts', '中文文章.md'), '+++\ntitle = "中文标题"\nsummary = "中文摘要"\ndraft = false\n+++\n更新后的中文正文\n');
  const listA = (await api('list', {}, token)).data;
  const cjkRow = listA.drafts.find(d => d.title === '中文标题');
  assert.ok(cjkRow);
  const cjkArticle = (await api('open', { id: cjkRow.id }, token)).data;
  const prep = await api('publish/prepare', { id: cjkArticle.id, version: cjkArticle.version }, token, { 'X-RepoPress-Tab': tabKey('tab-A') });
  assert.equal(prep.status, 200);
  assert.equal(prep.data.changedFiles.length, 1);
  assert.equal(prep.data.changedFiles[0].path, 'content/posts/中文文章.md');
  // Omitting X-RepoPress-Tab must fail with 403
  assert.equal(
    (await api('publish/confirm', { id: cjkArticle.id, version: cjkArticle.version, plan: prep.data.plan, acknowledgeWarnings: true }, token)).status,
    403
  );
  // Matching X-RepoPress-Tab succeeds
  const localArticle = await api('publish/confirm', { id: cjkArticle.id, version: cjkArticle.version, plan: prep.data.plan, acknowledgeWarnings: true }, token, { 'X-RepoPress-Tab': tabKey('tab-A') });
  assert.equal(localArticle.status, 200);
  assert.equal(localArticle.data.phase, 'committedLocally');
  assert.equal(localArticle.data.published, false);
  const afterLocalCommit = (await api('list', {}, token)).data;
  assert.equal(afterLocalCommit.hasPushBaseline, false);
  assert.equal(afterLocalCommit.drafts.find(row => row.id === cjkArticle.id)?.articleState, undefined);

  const localReview = await api('site/publish-all', {}, token);
  assert.equal(localReview.data.localOnly, true);
  const localAll = await api('site/publish-all', { plan: localReview.data.plan, acknowledgeWarnings: true }, token);
  assert.equal(localAll.data.published, false);
  assert.equal(localAll.data.phase, 'committedLocally');
  const localReceipt = await api('publish/receipt', { id: localAll.data.receiptID }, token);
  assert.equal(localReceipt.data.phase, 'committedLocally');

  await writeFile(join(siteA,'rollback-demo.md'),'Revert only this file');
  const beforeRevert = execFileSync('git',['rev-parse','HEAD'],{cwd:siteA,encoding:'utf8'}).trim();
  const review = await api('site/publish-all',{},token);
  const published = await api('site/publish-all',{plan:review.data.plan,acknowledgeWarnings:true},token);
  const undo = {id:published.data.receiptID,confirmed:true};
  assert.equal((await api('site/rollback',{...undo,confirmed:false},token)).status,400);
  await writeFile(join(siteA,'unsaved.txt'),'Keep my work');
  assert.equal((await api('site/rollback',undo,token)).status,409);
  await rm(join(siteA,'unsaved.txt'));
  assert.equal((await api('site/rollback',undo,token)).status,200);
  assert.equal(execFileSync('git',['diff','--name-only',beforeRevert,'HEAD'],{cwd:siteA,encoding:'utf8'}),'');
  assert.equal((await api('site/rollback',undo,token)).status,409);

  // Multi-site recycle bin isolation for identically named hello.md
  const helloARow = listA.drafts.find(d => d.title === 'Hello A');
  const helloA = (await api('open', { id: helloARow.id }, token)).data;
  assert.equal((await api('trash', { id: helloA.id, version: helloA.version, confirmed: true }, token)).status, 200);
  assert.equal((await api('site/switch', { siteID: 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb' }, token)).status, 200);
  const listB = (await api('list', {}, token)).data;
  const helloBRow = listB.drafts.find(d => d.title === 'Hello B');
  const helloB = (await api('open', { id: helloBRow.id }, token)).data;
  assert.equal((await api('trash', { id: helloB.id, version: helloB.version, confirmed: true }, token)).status, 200);
  assert.equal((await api('recycle-list', {}, token)).data.items.length, 1);
  assert.equal((await api('site/switch', { siteID: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa' }, token)).status, 200);
  const binA = (await api('recycle-list', {}, token)).data.items;
  assert.equal(binA.length, 1);
  assert.equal(binA[0].title, 'Hello A');

  // Detached HEAD blocks publishing with 409
  execFileSync('git', ['checkout', '--detach', 'HEAD'], { cwd: siteA });
  assert.equal((await api('site/publish-all', { confirmed: true }, token)).status, 409);
});

test('Node security regressions: SVG PI/comment smuggling & CSS escapes, backslash URLs, git symlink patch, raster dimensions, LIKE escape, redirect 502, control prototype', async t => {
  // 1. SVG comment/PI smuggling & CSS backslash/comment obfuscation
  for (const evilSVG of [
    '<svg xmlns="http://www.w3.org/2000/svg"><!-- <?xml --><script>alert(1)</script><!-- ?> --></svg>',
    '<svg xmlns="http://www.w3.org/2000/svg"><?xml version="1.0"?><rect width="1" height="1"/></svg>',
    '<svg xmlns="http://www.w3.org/2000/svg"><!-- unclosed',
    '<svg xmlns="http://www.w3.org/2000/svg"><rect width="10" height="10" fill="u\\72 l(https://evil.example/a.svg#p)"/></svg>',
    '<svg xmlns="http://www.w3.org/2000/svg"><rect width="10" height="10" fill="u/**/rl(https://evil.example/a.svg#p)"/></svg>'
  ]) {
    assert.throws(() => validateStaticSVG(Buffer.from(evilSVG)), /processing instructions|comments|CSS|Disallowed|Malformed/u);
  }

  // 2. Backslash protocol-relative URL bypass blocked in markdown-preview
  const backslashPreview = renderMarkdownPreview('[phish](/\\evil.example/a) ![img](/\\evil.example/p.png) [win](\\evil.example)');
  assert.doesNotMatch(backslashPreview.html, /evil\.example\/a|evil\.example\/p\.png|href="\\/u);
  assert.doesNotMatch(backslashPreview.html, /<img\s+src="/u);

  // 3. Multi-chunk WebP & HEIC ispe dimension probing + fail-closed truncated raster
  const webpChunks = Buffer.concat([
    Buffer.from('RIFF'), Buffer.alloc(4), Buffer.from('WEBP'),
    Buffer.from('ICCP'), Buffer.from([2, 0, 0, 0, 0, 0]),
    Buffer.from('VP8X'), Buffer.from([10, 0, 0, 0]), Buffer.from([0, 0, 0, 0, 99, 0, 0, 49, 0, 0])
  ]);
  webpChunks.writeUInt32LE(webpChunks.length - 8, 4);
  assert.deepEqual(probeRasterDimensions(webpChunks, 'image/webp'), { width: 100, height: 50 });

  const ispePayload = Buffer.alloc(12);
  ispePayload.writeUInt32BE(640, 4);
  ispePayload.writeUInt32BE(480, 8);
  const ispeBox = Buffer.concat([Buffer.from([0, 0, 0, 20]), Buffer.from('ispe'), ispePayload]);
  const ipcoBox = Buffer.concat([Buffer.from([0, 0, 0, 8 + ispeBox.length]), Buffer.from('ipco'), ispeBox]);
  const iprpBox = Buffer.concat([Buffer.from([0, 0, 0, 8 + ipcoBox.length]), Buffer.from('iprp'), ipcoBox]);
  const metaHeader = Buffer.alloc(12);
  metaHeader.writeUInt32BE(12 + iprpBox.length, 0);
  metaHeader.write('meta', 4);
  const heicSample = Buffer.concat([
    Buffer.from([0, 0, 0, 0x18]), Buffer.from('ftypheic'), Buffer.alloc(12),
    metaHeader, iprpBox
  ]);
  assert.deepEqual(probeRasterDimensions(heicSample, 'image/heic'), { width: 640, height: 480 });
  assert.equal(probeRasterDimensions(Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 0]), 'image/png'), null);

  // 4. GitService.filePatchInfo refuses untracked symlinks & caps memory read
  const root = await mkdtemp(join(tmpdir(), 'repopress-sec-git-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  const repo = join(root, 'repo');
  const outsideSecret = join(root, 'secret.txt');
  await mkdir(repo, { recursive: true });
  await writeFile(outsideSecret, 'TOP_SECRET_HOST_KEY\n');
  execFileSync('git', ['init', '-b', 'main'], { cwd: repo });
  await symlink(outsideSecret, join(repo, 'leak.md'));
  const gitSvc = new GitService({ siteConfig: { id: 's', repoPath: repo } });
  const symlinkPatch = await gitSvc.filePatchInfo('leak.md', '??');
  assert.equal(symlinkPatch.patch, '(binary or unreadable new file)');
  assert.doesNotMatch(symlinkPatch.patch, /TOP_SECRET_HOST_KEY/u);

  // 5. Literal LIKE escaping in LibraryStore.completionCandidates & ReadingStore.list
  const db = openWorkbenchDatabase(null);
  t.after(() => db.close());
  const libStore = new LibraryStore({ database: db });
  libStore.insertItem({ id: randomUUID(), kind: 'note', title: 'Alpha100Beta', body: 'x' });
  libStore.insertItem({ id: randomUUID(), kind: 'note', title: 'Literal_50%_Match', body: 'y' });
  const cands = libStore.completionCandidates('50%');
  assert.deepEqual(cands.map(c => c.title), ['Literal_50%_Match']);

  const readStore = new ReadingStore({ database: db });
  const fid = randomUUID();
  db.db.prepare('INSERT INTO reading_feeds (id, url, title, folder, created_at) VALUES (?, ?, ?, ?, ?)')
    .run(fid, 'https://example.com/rss', 'Feed', '', new Date().toISOString());
  const nowISO = new Date().toISOString();
  db.db.prepare(`INSERT INTO reading_entries (id, feed_id, guid, title, author, tags_json, summary, body, markup, original_url, source_kind, audio_json, published_at, read, starred, version, created_at, updated_at)
    VALUES (?, ?, ?, ?, '', '[]', '', '', '', '', 'feed', '[]', ?, 0, 0, 'v1', ?, ?)`)
    .run(randomUUID(), fid, 'g1', 'Unrelated Entry', nowISO, nowISO, nowISO);
  db.db.prepare(`INSERT INTO reading_entries (id, feed_id, guid, title, author, tags_json, summary, body, markup, original_url, source_kind, audio_json, published_at, read, starred, version, created_at, updated_at)
    VALUES (?, ?, ?, ?, '', '[]', '', '', '', '', 'feed', '[]', ?, 0, 0, 'v2', ?, ?)`)
    .run(randomUUID(), fid, 'g2', '100%_Exact', nowISO, nowISO, nowISO);
  const readHits = readStore.list({ query: '100%_' }).items;
  assert.deepEqual(readHits.map(r => r.title), ['100%_Exact']);

  // 6. Malformed redirect Location throws WorkbenchError(502)
  const badRedirectServer = createHttpServer((req, res) => {
    res.writeHead(302, { Location: 'http://[::1' });
    res.end();
  });
  await new Promise(resolve => badRedirectServer.listen(0, '127.0.0.1', resolve));
  t.after(() => badRedirectServer.close());
  const redirectPort = badRedirectServer.address().port;
  await assert.rejects(
    () => safeRemoteFetch(`http://127.0.0.1:${redirectPort}/`, { allowHttp: true, allowLoopbackForTest: true }),
    err => err && err.status === 502 && /Invalid redirect target/u.test(err.message)
  );

  // 7. Control socket rejects Object.prototype keys like constructor / toString
  const sockPath = join(root, 'ctrl.sock');
  const ctrl = await startControlSocket(sockPath, { ping: async () => ({ pong: true }) });
  t.after(() => ctrl.close());
  await assert.rejects(() => sendControlCommand(sockPath, { cmd: 'constructor' }), /Unknown control command/u);
  await assert.rejects(() => sendControlCommand(sockPath, { cmd: 'toString' }), /Unknown control command/u);
  assert.equal((await sendControlCommand(sockPath, { cmd: 'ping' })).pong, true);
});

test('inline image and migration uploads accept JSON above the standard request limit', async t => {
  const { root } = await fixture(t);
  const repo = join(root, 'site');
  await mkdir(join(repo, 'content'), { recursive: true });
  await writeFile(join(repo, 'hugo.toml'), 'title = "Upload limits"\n');
  await writeFile(join(repo, 'content', 'draft.md'), '# Draft\n');
  const config = buildRepoConfig({ repoPath: repo, dataDir: join(root, 'data'), port: 0 });
  const { api, pair } = await listenConfig(t, config);
  const { token } = await pair();
  const [draft] = (await api('list', {}, token)).data.drafts;

  // Insert a valid ancillary tEXt chunk just before IEND.
  const { crc32 } = await import('node:zlib');
  const tinyPNG = Buffer.from(TINY_PNG_BASE64, 'base64');
  const text = Buffer.from('Description\0' + 'a'.repeat(1600 * 1024));
  const chunk = Buffer.alloc(text.length + 12);
  chunk.writeUInt32BE(text.length);
  chunk.write('tEXt', 4);
  text.copy(chunk, 8);
  chunk.writeUInt32BE(crc32(chunk.subarray(4, -4)), chunk.length - 4);
  const png = Buffer.concat([tinyPNG.subarray(0, -12), chunk, tinyPNG.subarray(-12)]);
  const image = await api('image', {
    id: draft.id, name: 'image.png', data: png.toString('base64')
  }, token);
  assert.equal(image.status, 200);
  assert.deepEqual(await readFile(join(repo, image.data.uploadedPath)), png);

  const json = ' '.repeat(1600 * 1024) + JSON.stringify([{ title: 'A post', body: 'Sample.' }]);
  const payload = { name: 'export.json', data: Buffer.from(json).toString('base64') };
  const migration = await api('site/migration-preview', payload, token);
  assert.equal(migration.status, 200);
  assert.equal(migration.data.items[0].title, 'A post');
  const ordinary = await api('list', {}, token, { 'Content-Length': Buffer.byteLength(JSON.stringify(payload)) });
  assert.equal(ordinary.status, 413);
});

test('markdown preview stays linear on unmatched backticks or dollars and batched reading/library stores preserve FTS parity', async t => {
  // 1. Adversarial unmatched backticks (unique lengths) & unmatched dollars finish rapidly
  const tickChunks = [];
  for (let i = 2; i <= 140; i++) tickChunks.push('`'.repeat(i) + 'x');
  const unmatchedTicksDoc = `${tickChunks.join(' ')} and \`matched\``;
  const startTicks = performance.now();
  const tickResult = renderMarkdownPreview(unmatchedTicksDoc);
  assert.ok(performance.now() - startTicks < 500);
  assert.match(tickResult.html, /<code>matched<\/code>/u);

  const unmatchedDollarsDoc = `${'$a '.repeat(5000)}$$unclosed math\n$x+y$`;
  const startDollars = performance.now();
  const dollarResult = renderMarkdownPreview(unmatchedDollarsDoc);
  assert.ok(performance.now() - startDollars < 500);
  assert.match(dollarResult.html, /<br>\$x\+y\$/u);

  // 2. Large table shares inline context without losing figure/code/link isolation
  const tableRows = Array.from({ length: 120 }, (_, i) => `| \`c${i}\` | [link${i}](https://example.com/${i}) | **b${i}** |`).join('\n');
  const tableResult = renderMarkdownPreview(`| Col1 | Col2 | Col3 |\n| --- | --- | --- |\n${tableRows}`);
  assert.match(tableResult.html, /<table[^>]*><thead>.*<td><code>c119<\/code><\/td><td><a href="https:\/\/example\.com\/119">link119<\/a><\/td><td><strong>b119<\/strong><\/td>/su);

  // 3. ReadingStore refreshFeeds batches feed item upserts + FTS sync and removeFeed cleans up atomically
  const itemsXML = Array.from({ length: 25 }, (_, idx) => `
    <item>
      <guid>guid-${idx}</guid>
      <title>Feed Article ${idx}</title>
      <author>Author ${idx % 3}</author>
      <category>Swift</category>
      <link>https://example.com/post-${idx}</link>
      <description>&lt;p&gt;Summary paragraph ${idx} uniqueToken${idx}&lt;/p&gt;</description>
    </item>`).join('\n');
  const rssXML = `<?xml version="1.0" encoding="UTF-8"?><rss version="2.0"><channel><title>Batch Feed</title>${itemsXML}</channel></rss>`;
  const rssServer = createHttpServer((req, res) => {
    res.writeHead(200, { 'Content-Type': 'application/rss+xml; charset=utf-8' });
    res.end(rssXML);
  });
  await new Promise(resolve => rssServer.listen(0, '127.0.0.1', resolve));
  t.after(() => rssServer.close());
  const rssURL = `http://127.0.0.1:${rssServer.address().port}/feed.xml`;

  const database = openWorkbenchDatabase(null);
  t.after(() => database.close());
  const reading = new ReadingStore({ database, allowLoopbackForTest: true });
  const feed = await reading.addFeed({ url: rssURL, title: 'Initial' });
  const refreshed = await reading.refreshFeeds({ feedID: feed.id });
  assert.equal(refreshed.added, 25);
  assert.equal(reading.list({ query: 'uniqueToken19' }).items.length, 1);
  reading.removeFeed({ feedID: feed.id, confirmed: true });
  assert.equal(reading.list({ query: 'uniqueToken19' }).items.length, 0);

  // 4. LibraryStore batch recycle / recycleRestore / recycleDelete run inside transaction and keep FTS synchronized
  const library = new LibraryStore({ database });
  const created = Array.from({ length: 12 }, (_, idx) =>
    library.createNote({ title: `Batch Note ${idx}`, body: `batchBodyToken${idx}` })
  );
  const selected = { items: created.map(n => ({ id: n.id })) };
  assert.equal(library.recycle(selected).count, 12);
  assert.equal(library.list({ query: 'batchBodyToken7', mode: 'related' }).items.length, 0);
  assert.equal(library.recycleRestore(library.recycleBin()).count, 12);
  assert.equal(library.list({ query: 'batchBodyToken7', mode: 'related' }).items.length, 1);
  assert.equal(library.recycle(selected).count, 12);
  assert.equal(library.recycleDelete({ ...library.recycleBin(), confirmed: true }).count, 12);
  assert.equal(library.list({ query: 'batchBodyToken7', mode: 'related' }).items.length, 0);
});

test('LibraryStore supports nested folders, corpus roles, kind/sort filters and safe UTF-16 slicing', () => {
  const database = openWorkbenchDatabase(null);
  try {
    const library = new LibraryStore({ database });
    const parent = library.createFolder({ name: 'AI 研究', defaultCorpusRole: 'aiSearchable' }).folder;
    const child = library.createFolder({ name: 'Prompt 模板', parentID: parent.id, defaultCorpusRole: 'core' }).folder;
    assert.throws(
      () => library.updateFolder({ id: parent.id, parentID: child.id, updateParent: true }),
      /移动/u
    );

    const noteA = library.createNote({ title: 'B 笔记', body: '用于检索验证的结构化正文。' });
    const noteB = library.createNote({ title: 'A 笔记', body: '🚀'.repeat(20_000) });
    assert.equal(library.updateDocuments({
      ids: [noteA.id, noteB.id],
      folderID: child.id,
      updateFolder: true,
      corpusRole: 'core'
    }).updated, 2);

    const parentList = library.list({ scope: parent.id, kind: 'note', sort: 'titleAsc' });
    assert.deepEqual(parentList.items.map(i => i.id), [noteB.id, noteA.id]);
    assert.equal(parentList.items[0].folderPath, 'AI 研究 / Prompt 模板');
    assert.equal(parentList.items[0].corpusRole, 'core');

    const coreList = library.list({ scope: 'role:core' });
    assert.equal(coreList.items.length, 2);

    const related = library.list({ query: '结构化正文', mode: 'related' });
    assert.equal(related.items[0].id, noteA.id);
    assert.match(related.items[0].snippet, /结构化正文/u);

    // UTF-16 slice must not split surrogate pairs across chunk boundaries
    const refB = library.openItem({ id: noteB.id, offset: 0 }, { reference: true });
    assert.ok(Number.isInteger(refB.next));
    const lastCodeUnit = refB.body.charCodeAt(refB.body.length - 1);
    assert.ok(lastCodeUnit < 0xD800 || lastCodeUnit > 0xDBFF);

    const col = library.collections();
    assert.equal(col.counts.core, 2);
    assert.equal(col.folders.find(f => f.id === parent.id)?.documentCount, 2);

    library.deleteFolder({ id: child.id, confirmed: true });
    const afterDelete = library.openItem({ id: noteA.id });
    assert.equal(afterDelete.folderID, parent.id);
  } finally {
    database.close();
  }
});

test('LibraryStore.contextForAI and AIService.chat enforce corpus roles, pinnedOnly and emit citations', async () => {
  const database = openWorkbenchDatabase(null);
  try {
    const library = new LibraryStore({ database });
    const core = library.createNote({ title: '核心部署规范', body: '零停机切换必须先验证探针与回滚脚本。' });
    const searchable = library.createNote({ title: '补充运维手册', body: '零停机切换的常规检查清单。' });
    const personal = library.createNote({ title: '私密随笔', body: '零停机切换的私人草稿，不可发给 AI。' });
    const archived = library.createNote({ title: '归档旧笔记', body: '零停机切换旧版记录。' });

    library.updateDocuments({ ids: [core.id], corpusRole: 'core' });
    library.updateDocuments({ ids: [searchable.id], corpusRole: 'aiSearchable' });
    library.updateDocuments({ ids: [personal.id], corpusRole: 'personal' });
    library.updateDocuments({ ids: [archived.id], corpusRole: 'core' });
    database.db.prepare('INSERT INTO library_archived_notes (item_id) VALUES (?)').run(archived.id);

    assert.deepEqual(library.contextForAI({ query: '零停机切换', policy: 'off' }).citations, []);
    assert.throws(() => library.contextForAI({ query: '零停机切换', policy: 'invalid' }), err => err.status === 400);

    const autoCtx = library.contextForAI({ query: '零停机切换', policy: 'automatic' });
    const autoIDs = new Set(autoCtx.citations.map(c => c.documentID));
    assert.equal(autoIDs.has(core.id), true);
    assert.equal(autoIDs.has(searchable.id), true);
    assert.equal(autoIDs.has(personal.id), false);
    assert.equal(autoIDs.has(archived.id), false);
    assert.match(autoCtx.promptText, /\[K1\]/u);

    const pinnedCtx = library.contextForAI({ query: '零停机切换', policy: 'pinnedOnly' });
    assert.deepEqual(pinnedCtx.citations.map(c => c.documentID), [core.id]);

    const ai = new AIService({
      profiles: [{ id: 'local', provider: 'openai-compatible', baseURL: 'http://127.0.0.1:11434/v1', model: 'qwen', isLocal: true }]
    }, { libraryStore: library });

    let capturedSystemPrompt = '';
    ai.invokeProvider = async ({ systemPrompt, onDelta }) => {
      capturedSystemPrompt = systemPrompt;
      onDelta?.('按 [K1] 执行。');
      return '按 [K1] 执行。';
    };

    const emitted = [];
    const reply = await ai.chat(
      { prompt: '如何做零停机切换？', knowledgePolicy: 'pinnedOnly', stream: true, streamID: 's1' },
      { sendToTab: (event, data) => emitted.push({ event, data }) }
    );
    assert.match(capturedSystemPrompt, /\[K1\]/u);
    assert.match(capturedSystemPrompt, /探针与回滚脚本/u);
    assert.equal(reply.citations?.length, 1);
    assert.equal(reply.citations[0].documentID, core.id);
    const doneEvt = emitted.find(e => e.event === 'ai-stream' && e.data?.kind === 'done');
    assert.equal(doneEvt?.data?.citations?.[0]?.documentID, core.id);

    // completionCandidates hides archived notes, and citeToArticle strips non-http(s) source URLs
    const candidates = library.completionCandidates('归档旧笔记');
    assert.equal(candidates.some(c => c.id === archived.id), false);
    database.db.prepare('UPDATE library_items SET source_url = ? WHERE id = ?').run('file:///example/local.md', core.id);
    let savedBody = '';
    const fakeMarkdownStore = {
      siteID: 'site-1',
      open: () => ({ id: 'post-1', title: 'Post 1', version: 'v1', body: '# Hello' }),
      save: ({ body }) => { savedBody = body; }
    };
    library.citeToArticle({ id: core.id, quote: '校验探针', target: 'post-1', targetVersion: 'v1' }, { markdownStore: fakeMarkdownStore });
    assert.equal(savedBody.includes('file://'), false);
    assert.equal(savedBody.includes('核心部署规范'), true);
  } finally {
    database.close();
  }
});

test('LibraryStore desktop parity: folder inheritance, batch add/remove tags, related items, and convert-to-draft', async t => {
  const root = await mkdtemp(join(tmpdir(), 'repopress-lib-parity-'));
  t.after(() => rm(root, { recursive: true }));
  const repo = join(root, 'site');
  const dataDir = join(root, 'data');
  await mkdir(join(repo, 'content', 'posts'), { recursive: true });
  await writeFile(join(repo, 'hugo.toml'), 'title = "Parity Site"\n');
  await writeFile(join(repo, 'content', 'posts', 'seed.md'), '---\ntitle: "Seed"\n---\n\nSeed body\n');

  const cfg = buildRepoConfig({ repoPath: repo, dataDir, port: 0 });
  const { api, pair } = await listenConfig(t, cfg);
  const { token } = await pair();

  const folderRes = await api('library/folder-create', { name: '体系架构', defaultCorpusRole: 'core' }, token);
  assert.equal(folderRes.status, 200);
  const folderID = folderRes.data.folder.id;

  const createdA = await api('library/create', {
    title: '分布式共识笔记',
    body: 'Raft 算法通过领导者选举与日志复制保证状态机一致性。',
    folderID,
    tags: ['分布式', '共识']
  }, token);
  assert.equal(createdA.status, 200);
  assert.equal(createdA.data.folderID, folderID);
  assert.equal(createdA.data.corpusRole, 'core');

  const createdB = await api('library/create', {
    title: '日志复制与快照压缩',
    body: 'Raft 日志复制配合快照压缩控制磁盘增长。',
    folderID,
    tags: ['分布式']
  }, token);
  assert.equal(createdB.status, 200);

  // Batch addTags + single removeTags + FTS sync
  const added = await api('library/document-update', {
    ids: [createdA.data.id, createdB.data.id],
    addTags: ['核心设计']
  }, token);
  assert.equal(added.status, 200);
  assert.equal(added.data.updated, 2);

  const removed = await api('library/document-update', {
    id: createdA.data.id,
    removeTags: ['共识']
  }, token);
  assert.equal(removed.status, 200);
  const openedA = (await api('library/open', { id: createdA.data.id }, token)).data;
  assert.deepEqual(openedA.tags, ['分布式', '核心设计']);

  // Highlight-only annotation (empty note)
  const ann = await api('library/annotation', {
    id: createdA.data.id,
    version: openedA.version,
    start: 0,
    quote: 'Raft 算法',
    note: ''
  }, token);
  assert.equal(ann.status, 200);

  // Related items
  const related = await api('library/related', { id: createdA.data.id, limit: 5 }, token);
  assert.equal(related.status, 200);
  assert.equal(related.data.items.some(item => item.id === createdB.data.id), true);

  // Import-confirm into target folderID
  const preview = await api('library/import-preview', {
    name: 'notes.md',
    data: Buffer.from('# 导入测试\n\n来自文件夹导入的内容。', 'utf8').toString('base64')
  }, token);
  assert.equal(preview.status, 200);
  const confirmed = await api('library/import-confirm', {
    ticket: preview.data.ticket,
    folderID
  }, token);
  assert.equal(confirmed.status, 200);
  assert.equal(confirmed.data.inserted, 1);
  const folderItems = (await api('library/list', { scope: folderID }, token)).data.items;
  assert.equal(folderItems.some(i => i.title === 'notes'), true);

  // Convert library document to site draft + backlink
  const converted = await api('library/convert-to-draft', { id: createdA.data.id }, token);
  assert.equal(converted.status, 200);
  assert.equal(converted.data.title, '分布式共识笔记');
  const draftDoc = (await api('open', { id: converted.data.id }, token)).data;
  assert.match(draftDoc.body, /Raft 算法/u);
  const afterConvert = (await api('library/open', { id: createdA.data.id }, token)).data;
  assert.equal(afterConvert.backlinks.some(b => b.id === converted.data.id), true);
});

test('ReadingStore desktop parity: enriched feeds/counts, feed metadata update, and scoped mark-all-read', async t => {
  const rssXML = `<?xml version="1.0" encoding="UTF-8"?><rss version="2.0"><channel><title>Tech Dispatch</title>
    <item><guid>g1</guid><title>Entry One</title><author>Alice</author><link>https://example.org/1</link><description>First summary</description></item>
    <item><guid>g2</guid><title>Entry Two</title><author>Bob</author><link>https://example.org/2</link><description>Second summary</description></item>
  </channel></rss>`;
  const rssServer = createHttpServer((req, res) => {
    res.writeHead(200, { 'Content-Type': 'application/rss+xml; charset=utf-8' });
    res.end(rssXML);
  });
  await new Promise(resolve => rssServer.listen(0, '127.0.0.1', resolve));
  t.after(() => rssServer.close());
  const feedURL = `http://127.0.0.1:${rssServer.address().port}/rss.xml`;

  const database = openWorkbenchDatabase(null);
  t.after(() => database.close());
  const reading = new ReadingStore({ database, allowLoopbackForTest: true });

  const feed = await reading.addFeed({ url: feedURL, title: 'Initial Feed', folder: 'Engineering' });
  await reading.refreshFeeds({ feedID: feed.id });

  const listed = reading.list({});
  assert.equal(listed.counts.all, 2);
  assert.equal(listed.counts.unread, 2);
  assert.equal(listed.feeds[0].folder, 'Engineering');
  assert.equal(listed.feeds[0].unreadCount, 2);
  assert.equal(listed.items[0].feedTitle, 'Tech Dispatch');
  assert.ok(listed.items.some(i => i.author === 'Alice'));

  await reading.updateFeed({ feedID: feed.id, title: 'Renamed Dispatch', folder: 'Research' });
  const afterUpdate = reading.list({});
  assert.equal(afterUpdate.feeds[0].title, 'Renamed Dispatch');
  assert.equal(afterUpdate.feeds[0].folder, 'Research');

  const marked = reading.markAllRead({ scope: 'folder:Research' });
  assert.equal(marked.marked, 2);
  assert.equal(reading.list({}).counts.unread, 0);
});

test('reading pagination and facets include older matches throughout the selected library', () => {
  const database = openWorkbenchDatabase(null);
  try {
    const store = new ReadingStore({ database });
    const insert = database.db.prepare(`INSERT INTO reading_entries
      (id,feed_id,guid,title,author,tags_json,published_at,version,created_at,updated_at)
      VALUES (?, 'feed', ?, 'item', ?, ?, ?, 'v1', '', '')`);
    const index = database.db.prepare('INSERT INTO reading_fts(id,title) VALUES (?,?)');
    for (let i = 0; i <= 500; i++) {
      const id = String(i).padStart(3, '0');
      insert.run(id, id, i === 0 ? 'old' : 'new', i === 0 ? '["first"]' : '[]', new Date(i * 1000).toISOString());
      index.run(id, 'item');
    }
    for (const query of ['', 'item']) {
      assert.equal(store.list({ query, offset: 470 }).more, true);
      assert.deepEqual(store.list({ query, offset: 500 }).items.map(row => row.id), ['000']);
      assert.deepEqual(store.list({ query, author: 'old', tag: 'first' }).items.map(row => row.id), ['000']);
    }
  } finally { database.close(); }
});

test('NAS local semantic search caches vectors and applies folder filters and changed revisions',async t => {
  const { semanticPage } = await import('../../Sources/RepoPressWorkbenchServer/semantic-search.mjs');
  const db = openWorkbenchDatabase(null);
  t.after(()=>db.close());
  const sizes = [];
  const model = createHttpServer(async (req,res) => {
    const parts=[]; for await(const part of req) parts.push(part);
    const {input}=JSON.parse(Buffer.concat(parts));
    sizes.push(input.length);
    res.end(JSON.stringify({data:input.map((s,index)=>({index,embedding:/vehicle|car/u.test(s)?[1,0]:[0,1]}))}));
  });
  await once(model.listen(0,'127.0.0.1'),'listening');
  t.after(()=>new Promise(resolve=>model.close(resolve)));
  const store = new LibraryStore({database:db,tools:{embeddingURL:'http://127.0.0.1:'+model.address().port,embeddingModel:'fixture'}});
  const note = store.createNote({title:'car',body:'maintenance'});
  store.createNote({title:'tree',body:'fruit'});
  const search = {mode:'semantic',query:'vehicle'};
  assert.deepEqual((await semanticPage(store,search)).items.map(i=>i.id),[note.id]);
  assert.deepEqual((await semanticPage(store,{...search,scope:'absent'})).items,[]);
  store.saveNote({...note,title:'tree',body:'fruit'});
  assert.deepEqual((await semanticPage(store,search)).items,[]);
  assert.deepEqual(sizes,[3,1,2]);
  // A repaired vector can have the same document version. Changes to either
  // the bytes or the model must invalidate the decoded cache.
  db.db.prepare("UPDATE library_embeddings SET vector = '[1,0]' WHERE id = ?").run(note.id);
  assert.deepEqual((await semanticPage(store,search)).items.map(i=>i.id),[note.id]);
  assert.deepEqual((await semanticPage(store,{...search,mode:'related'})).items.map(i=>i.id),[note.id]);
  store.tools.embeddingModel = 'other-fixture';
  assert.deepEqual((await semanticPage(store,search)).items,[]);
  assert.deepEqual(sizes,[3,1,2,1,1,3]);
  // The in-scope note has a nonmatching vector. Only the lexical side of
  // rank fusion can find its CJK substring, even with a global exact match.
  const folder = store.createFolder({ name: '中文工具' }).folder.id;
  const compound = store.createNote({ title: 'car', body: '中文编辑器指南', folderID: folder });
  store.createNote({ title: '编辑器', body: '编辑器' });
  const mixed = await semanticPage(store, { mode: 'related', query: '编辑器', scope: folder });
  assert.equal(mixed.hybrid, true);
  assert.deepEqual(mixed.items.map(row => row.id), [compound.id]);
});

test('NAS OCR and transcription use bounded local files and expose engine output',async t => {
  const {root}=await fixture(t);
  const db=openWorkbenchDatabase(null);
  t.after(()=>db.close());
  const mockOCR=join(root,'ocr');
  await writeFile(mockOCR,'#!/bin/sh\ntest "$1 $2 $3 $4" = "stdin stdout -l eng+chi_sim" || exit 3\ncat >/dev/null\nprintf "recognized article"',{mode:0o700});
  const store=new LibraryStore({database:db,tools:{tesseract:mockOCR}});
  const png='iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAusB9YL8nc0AAAAASUVORK5CYII=';
  store.importConfirm(await store.importPreview({name:'page.png',data:png}));
  assert.equal(store.openItem({id:store.list().items[0].id}).body,'recognized article');
  const cli=join(root,'whisper');
  await writeFile(cli,'#!/bin/sh\nwhile [ "$1" != "-of" ]; do [ "$#" -gt 0 ] || exit 2; shift; done\nprintf "00:00:00,000 --> 00:00:01,000\\nSpoken text" > "$2.srt"',{mode:0o700});
  db.db.prepare("INSERT INTO reading_feeds (id,url,title,created_at) VALUES ('f','https://example.com','f','now')").run();
  db.db.prepare("INSERT INTO reading_entries(id,feed_id,guid,title,version,created_at,updated_at,published_at) VALUES ('entry','f','item','title','v','now','now','now')").run();
  const reading=new ReadingStore({database:db,tools:{whisperCLI:cli,whisperModel:'/fixture'}});
  const bytes=Buffer.alloc(48);bytes.write('RIFF');bytes.writeUInt32LE(40,4);bytes.write('WAVEfmt ',8);
  bytes.writeUInt32LE(16,16);bytes.writeUInt16LE(1,20);bytes.writeUInt16LE(1,22);bytes.writeUInt32LE(16000,24);
  bytes.writeUInt32LE(32000,28);bytes.writeUInt16LE(2,32);bytes.writeUInt16LE(16,34);bytes.write('data',36);bytes.writeUInt32LE(4,40);
  const result=await reading.transcribe({id:'entry',data:bytes.toString('base64'),confirmed:true});
  assert.match(result.markdown,/Spoken text/u);
  await assert.rejects(reading.transcribe({id:'entry',data:png,confirmed:true}),e=>e.status===422);
});

test('NAS alignment: P0 fixes (article attachments, contextForAI long slicing, highQuality alias, GET /api/events, /api/site/summary)', async t => {
  const { root } = await fixture(t);
  const repo = join(root, 'repo');
  const dataDir = join(root, 'data');
  await mkdir(join(repo, 'content/posts/my-bundle'), { recursive: true });
  await mkdir(join(repo, 'static/images'), { recursive: true });
  const tinyPNG = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAusB9YL8nc0AAAAASUVORK5CYII=', 'base64');
  await writeFile(join(repo, 'content/posts/my-bundle/hero.png'), tinyPNG);
  await writeFile(join(repo, 'content/posts/my-bundle/index.md'), '---\ntitle: "Bundle Post"\ncover: "./hero.png"\n---\n\n![Hero](./hero.png "Caption")\n');
  await writeFile(join(repo, 'hugo.toml'), 'baseURL = "https://example.com"\n');

  const cfgPath = join(root, 'workbench.json');
  await writeFile(cfgPath, JSON.stringify({
    version: 1,
    dataDir,
    listen: { host: '127.0.0.1', port: 0 },
    ai: {
      defaultProfile: 'fast-p',
      grades: { fast: 'fast-p', highQuality: 'hq-p' },
      profiles: [
        { id: 'fast-p', provider: 'openai-compatible', baseURL: 'http://127.0.0.1:9/v1', model: 'm-fast', isLocal: true },
        { id: 'hq-p', provider: 'openai-compatible', baseURL: 'http://127.0.0.1:9/v1', model: 'm-hq', isLocal: true }
      ]
    },
    sites: [{ name: 'P0 Site', repoPath: repo }]
  }));
  const cfg = loadConfigFile(cfgPath);
  const { api, pair, origin, app } = await listenConfig(t, cfg);
  const { token } = await pair();

  // 1. /api/open populates attachments including page-bundle image, and /api/attachment-preview resolves it
  const listed = (await api('list', {}, token)).data;
  assert.equal(listed.drafts.length, 1);
  const opened = (await api('open', { id: listed.drafts[0].id }, token)).data;
  assert.ok(opened.attachments.some(a => a.id === './hero.png'));
  const previewAtt = await api('attachment-preview', { id: opened.id, attachmentID: './hero.png' }, token);
  assert.equal(previewAtt.status, 200);
  assert.equal(previewAtt.data.mimeType, 'image/png');

  await writeFile(join(repo, 'content/posts/_index.md'), '---\ntitle: "Root"\n---\n\n![Root image](root%20photo.png)');
  await writeFile(join(repo, 'content/posts/root photo.png'), tinyPNG);
  await writeFile(join(repo, 'content/posts/unreferenced.png'), tinyPNG);
  const rootIndex = (await api('open', { id: fileID('_index.md') }, token)).data;
  assert.deepEqual(rootIndex.attachments.map(a => a.fileName).sort(), ['root photo.png', 'unreferenced.png']);
  assert.equal((await api('attachment-preview', { id: rootIndex.id, attachmentID: 'root%20photo.png' }, token)).data.image, tinyPNG.toString('base64'));
  const htmlExport = await api('export-html', { id: rootIndex.id }, token);
  assert.ok(htmlExport.data.html.includes('src="data:image/png;base64,' + tinyPNG.toString('base64') + '"'));

  await api('template-save', { kind: 'snippet', key: 'callme', title: 'Example', body: '**saved snippet**' }, token);
  const completed = await api('editor/completions', { trigger: '/', query: 'callme', bodyMarkdown: '/callme', cursor: 7 }, token);
  assert.equal(completed.data.candidates[0].replacement, '**saved snippet**');
  const tableContext = await api('editor/table-context', { bodyMarkdown: '| A | B |\n| --- | ---: |\n| a | b |', location: 18 }, token);
  assert.equal(tableContext.data.isSeparatorRow, true);
  assert.equal(tableContext.data.canDeleteRow, false);
  assert.equal(tableContext.data.columnAlignment, 'right');

  // 2. highQuality <-> strong grade resolution
  const hqStatus = (await api('ai/status', { grade: 'highQuality' }, token)).data;
  assert.equal(hqStatus.model, 'm-hq');
  const strongStatus = (await api('ai/status', { grade: 'strong' }, token)).data;
  assert.equal(strongStatus.model, 'm-hq');

  // 3. /api/site/summary alias and GET /api/events SSE support
  const summary = await api('site/summary', {}, token);
  assert.equal(summary.status, 200);
  assert.equal(summary.data.siteName, 'P0 Site');
  assert.equal((await api('site/settings', {}, token)).status, 403);
  const staleSite = { 'X-RepoPress-Site': randomUUID() };
  for (const route of ['ai/chat', 'ai/action', 'ai/style-save', 'ai/usage']) {
    assert.equal((await api(route, {}, token, staleSite)).status, 412, route);
  }
  const source = await listen(t, repo);
  const disabled = await listenConfig(t, { ...cfg, modules: { ...cfg.modules, site: false, ai: false, images: false } });
  const sourceToken = (await source.pair()).token;
  const disabledToken = (await disabled.pair()).token;
  for (const route of ['site/summary', 'site/overview', 'site/switch', 'site/preflight', 'site/branches', 'site/backup-export']) {
    assert.equal((await source.api(route, {}, sourceToken)).status, 404, route);
    assert.equal((await disabled.api(route, {}, disabledToken, staleSite)).status, 404, route);
  }
  const disabledCaps = (await disabled.api('areas', {}, disabledToken)).data.capabilities;
  assert.equal(disabledCaps.aiModuleEnabled, false);
  assert.equal(disabledCaps.siteSwitch, false);
  const completion = { id: opened.id, bodyMarkdown: '![](', trigger: '](', cursor: 4, query: '' };
  await writeFile(join(repo, 'static/images/Public (1).png'), tinyPNG);
  const assets = (await api('editor/completions', completion, token)).data.candidates;
  assert.ok(assets.some(item => item.replacement === './hero.png'));
  assert.ok(assets.some(item => item.replacement === '/images/Public%20%281%29.png'));
  assert.deepEqual((await disabled.api('editor/completions', completion, disabledToken)).data.candidates, []);
  const getSSEStatus = await new Promise((resolve, reject) => {
    const req = request(`${origin}/api/events`, {
      method: 'GET',
      headers: { Authorization: `Bearer ${token}`, 'X-RepoPress-Tab': tabKey('tab-get') }
    }, res => {
      const code = res.statusCode;
      res.destroy();
      req.destroy();
      resolve(code);
    });
    req.on('error', reject);
    req.end();
  });
  assert.equal(getSSEStatus, 200);

  // 4. LibraryStore.contextForAI slices long documents cleanly without [object Object]
  const longNote = app.libraryStore.createNote({
    title: 'Long Architecture Doc',
    body: 'alpha '.repeat(2500) + 'TARGET_KEYWORD ' + 'omega '.repeat(2500)
  });
  app.libraryStore.updateDocuments({ ids: [longNote.id], corpusRole: 'core', allowRemoteAI: true });
  const ctx = app.libraryStore.contextForAI({ query: 'TARGET_KEYWORD', policy: 'automatic' });
  assert.equal(ctx.citations.length, 1);
  assert.equal(ctx.citations[0].documentID, longNote.id);
  assert.equal(typeof ctx.citations[0].excerpt, 'string');
  assert.equal(ctx.citations[0].excerpt.includes('[object Object]'), false);
  assert.equal(ctx.promptText.includes('[object Object]'), false);
});

test('NAS alignment Track 1a: Library formats, image media, archived notes, attachments and .rpnotes.zip', async t => {
  const db = openWorkbenchDatabase(null);
  t.after(() => db.close());
  const store = new LibraryStore({ database: db });

  // RTF, MHTML, BibTeX, RIS, Readability HTML imports
  const importAndOpen = async (name, data) => {
    const prev = await store.importPreview({ name, data });
    assert.equal(store.importConfirm({ ticket: prev.ticket }).inserted, 1);
    const hit = store.list().items.find(i => i.title === prev.titles[0]) || store.list().items[0];
    return { prev, doc: store.openItem({ id: hit.id }) };
  };

  const rtf = '{\\rtf1\\ansi{\\fonttbl\\f0 Helvetica;}Hello {\\b RTF} World\\par Second line.}';
  const { doc: rtfDoc } = await importAndOpen('memo.rtf', Buffer.from(rtf).toString('base64'));
  assert.match(rtfDoc.body, /Hello\s+RTF\s+World/u);

  const mhtml = 'MIME-Version: 1.0\r\nContent-Type: multipart/related; boundary="B"\r\n\r\n--B\r\nContent-Type: text/html; charset=utf-8\r\n\r\n<html><head><title>Saved MHTML</title></head><body><article><h1>Saved MHTML</h1><p>MHTML readable body paragraph with enough words for extraction.</p></article></body></html>\r\n--B--\r\n';
  const { prev: mhPrev, doc: mhDoc } = await importAndOpen('clip.mhtml', Buffer.from(mhtml).toString('base64'));
  assert.equal(mhPrev.titles[0], 'Saved MHTML');
  assert.match(mhDoc.body, /MHTML readable body/u);

  const bib = '@article{knuth1984,\n  title={Literate Programming},\n  author={Donald E. Knuth},\n  year={1984}\n}\n';
  const { doc: bibDoc } = await importAndOpen('refs.bib', Buffer.from(bib).toString('base64'));
  assert.match(bibDoc.body, /Literate Programming/u);
  assert.match(bibDoc.body, /Donald E\. Knuth/u);

  const ris = 'TY  - JOUR\nTI  - Web Assembly Study\nAU  - Ada Lovelace\nPY  - 2025\nER  - \n';
  const { doc: risDoc } = await importAndOpen('paper.ris', Buffer.from(ris).toString('base64'));
  assert.match(risDoc.body, /Web Assembly Study/u);

  // Image import without OCR binary still succeeds and preserves original PNG binary as imageDataURL
  const tinyPNG = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAusB9YL8nc0AAAAASUVORK5CYII=';
  const imgStore = new LibraryStore({ database: db, tools: { tesseract: '/nonexistent/tesseract-missing' } });
  const imgPrev = await imgStore.importPreview({ name: 'diagram.png', data: tinyPNG });
  assert.equal(imgStore.importConfirm({ ticket: imgPrev.ticket }).inserted, 1);
  const imgItem = imgStore.list().items.find(i => i.title === imgPrev.titles[0]);
  const imgDoc = imgStore.openItem({ id: imgItem.id });
  assert.ok(imgDoc.imageDataURL?.startsWith('data:image/png;base64,'));

  // Note archiving & attachments & Web .rpnotes.zip export/import roundtrip
  const note = store.createNote({ title: 'Archiveable Note', body: 'Important note body' });
  const attAdded = store.addNoteAttachment({ id: note.id, name: 'spec.txt', data: Buffer.from('attachment data').toString('base64') });
  assert.equal(attAdded.fileName, 'spec.txt');
  assert.equal(store.openItem({ id: note.id }).attachments.length, 1);
  const downloaded = store.downloadNoteAttachment({ id: note.id, attachmentID: attAdded.id });
  assert.equal(Buffer.from(downloaded.data, 'base64').toString('utf8'), 'attachment data');

  store.setNoteArchived({ id: note.id, archived: true });
  assert.equal(store.list().items.some(i => i.id === note.id), false);
  assert.equal(store.list({ scope: 'archived' }).items.some(i => i.id === note.id), true);

  const exported = store.exportRPNotesZip({});
  assert.ok(exported.count >= 1);
  assert.ok(exported.bytes > 20);
  assert.ok(exported.data.length > 20);

  const db2 = openWorkbenchDatabase(null);
  t.after(() => db2.close());
  const store2 = new LibraryStore({ database: db2 });
  const impPrev = store2.importRPNotesZipPreview({ data: exported.data });
  assert.ok(impPrev.newCount >= 1);
  const impRes = store2.importRPNotesZipConfirm({ ticket: impPrev.ticket, mode: 'copyWithNewID' });
  assert.ok(impRes.inserted >= 1);
  assert.equal(store2.list({ scope: 'archived' }).items.some(i => i.title === 'Archiveable Note'), true);

  const { root } = await fixture(t);
  const model = createHttpServer(async (req, res) => {
    const chunks = [];
    for await (const chunk of req) chunks.push(chunk);
    const { input } = JSON.parse(Buffer.concat(chunks));
    res.end(JSON.stringify({ data: input.map((s, index) => ({ index, embedding: /vehicle|car/u.test(s) ? [1, 0] : [0, 1] })) }));
  });
  await once(model.listen(0, '127.0.0.1'), 'listening');
  t.after(() => new Promise(resolve => model.close(resolve)));
  const cfg = buildRepoConfig({ repoPath: root, contentDir: 'articles', port: 0 });
  cfg.tools = { embeddingURL: `http://127.0.0.1:${model.address().port}`, embeddingModel: 'fixture' };
  const { api, pair } = await listenConfig(t, cfg);
  const { token } = await pair();
  const library = async (route, payload) => {
    const reply = await api('library/' + route, payload, token);
    assert.equal(reply.status, 200, JSON.stringify(reply.data));
    return reply.data;
  };
  const zipPreview = await library('rpnotes-import-preview', { data: exported.data });
  await library('rpnotes-import-confirm', { ticket: zipPreview.ticket, mode: 'rejectConflict' });
  const [archived] = (await library('archived', {})).items;
  const detail = await library('open', { id: archived.id });
  assert.equal((await library('attachment-download', { id: archived.id, attachmentID: detail.attachments[0].id })).data, downloaded.data);
  await library('archive', { id: archived.id, archived: false });
  const beforeEdit = await library('rpnotes-import-preview', { data: exported.data });
  await library('save', { ...detail, body: 'A newer local revision' });
  assert.equal((await api('library/rpnotes-import-confirm', { ticket: beforeEdit.ticket, mode: 'replaceExisting' }, token)).status, 409);
  assert.equal((await library('open', { id: archived.id })).body, 'A newer local revision');
  await library('recycle', { items: [archived] });
  assert.equal((await library('recycle-bin', { query: archived.title })).totalBytes, Buffer.byteLength('A newer local revision') + downloaded.bytes);
  await library('recycle-empty', { confirmed: true, items: (await library('recycle-bin', {})).items });
  assert.equal((await library('recycle-bin', {})).totalBytes, 0);
  const literal = await library('create', { title: 'vehicle', body: 'mechanics' });
  const synonym = await library('create', { title: 'car', body: 'mechanics' });
  assert.equal((await library('semantic-reindex', {})).remaining, 0);
  const hybrid = await library('list', { query: 'vehicle', mode: 'related' });
  assert.equal(hybrid.hybrid, true);
  assert.deepEqual(hybrid.items.map(row => row.id), [literal.id, synonym.id]);

  const poppler = join(root, 'pdftotext');
  const renderer = join(root, 'pdftoppm');
  const tesseract = join(root, 'tesseract');
  await writeFile(poppler, '#!/bin/sh\n[ "$1" = "-v" ] && exit 0\nprintf "Printed page one with enough text to verify a mixed PDF document\\f\\fPrinted page three\\f" > "$4"\n', { mode: 0o700 });
  await writeFile(renderer, '#!/bin/sh\nfor prefix do :; done\nprintf "Scanned page two" > "$prefix-02.png"\n', { mode: 0o700 });
  await writeFile(tesseract, '#!/bin/sh\ncat\n', { mode: 0o700 });
  const pdfStore = new LibraryStore({ database: db, tools: { pdftotext: poppler, pdftoppm: renderer, tesseract } });
  const pdf = await pdfStore.readUploadedDocument('mixed.pdf', Buffer.from('fixture').toString('base64'));
  assert.equal(pdf.ocrStatus, 'pdf-ocr');
  assert.match(pdf.body, /\[第 2 页\]\nScanned page two\n\n\[第 3 页\]\nPrinted page three/u);
});

test('NAS alignment Track 1b: JSON Feed, auto-discovery, nested OPML, boolean FTS, rules, image cache, progress, digest & external sync', async t => {
  const { root } = await fixture(t);
  const db = openWorkbenchDatabase(null);
  t.after(() => db.close());
  const tinyPNG = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAusB9YL8nc0AAAAASUVORK5CYII=', 'base64');

  let conditionalGets = 0;
  let minifluxRead = false;
  let minifluxStarred = true;
  let bookmarkWrites = 0;
  let freshRead = false;
  let freshStarred = true;
  const freshPages = [];
  const modified = 'Tue, 01 Dec 2026 00:00:00 GMT';
  const srv = createHttpServer(async (req, res) => {
    if (req.url === '/') {
      res.writeHead(200, { 'Content-Type': 'text/html' });
      res.end('<html><head><link rel="alternate" type="application/feed+json" title="Site JSON Feed" href="/feed.json"></head><body>Home</body></html>');
      return;
    }
    if (req.url === '/feed.json') {
      if (req.headers['if-none-match'] === '"etag-1"' && req.headers['if-modified-since'] === modified) {
        conditionalGets++;
        res.writeHead(304);
        res.end();
        return;
      }
      res.writeHead(200, { 'Content-Type': 'application/feed+json', ETag: '"etag-1"', 'Last-Modified': modified });
      const nowISO = new Date().toISOString();
      res.end(JSON.stringify({
        version: 'https://jsonfeed.org/version/1.1',
        title: 'JSON Blog',
        items: [
          { id: 'j1', url: `${origin}/p1`, title: 'Rust Systems Deep Dive', content_html: '<p>Rust memory safety and <img src="/pic.png">.</p>', date_published: nowISO },
          { id: 'j2', url: `${origin}/p2`, title: 'Sponsored Promo Ad', content_text: 'Buy stuff now', date_published: nowISO }
        ]
      }));
      return;
    }
    if (req.url === '/pic.png') {
      res.writeHead(200, { 'Content-Type': 'image/png' });
      res.end(tinyPNG);
      return;
    }
    if (req.url === '/v1/feeds') {
      assert.equal(req.headers['x-auth-token'], 'mf-tok');
      res.writeHead(200, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify([{ id: 10, feed_url: `${origin}/feed.json`, title: 'Miniflux Feed', category: { title: 'Tech' } }]));
      return;
    }
    if (req.url === '/v1/entries' && req.method === 'PUT') {
      const parts = [];
      for await (const part of req) parts.push(part);
      const update = JSON.parse(Buffer.concat(parts));
      assert.deepEqual(update.entry_ids, [99]);
      minifluxRead = update.status === 'read';
      res.writeHead(204).end(); return;
    }
    if (req.url === '/v1/entries/99/bookmark' && req.method === 'PUT') {
      bookmarkWrites++;
      minifluxStarred = !minifluxStarred;
      // Simulate a lost acknowledgement after the remote service applied its toggle.
      res.writeHead(503).end(); return;
    }
    if (req.url === '/v1/entries/99') {
      res.end(JSON.stringify({ id: 99, starred: minifluxStarred })); return;
    }
    if (req.url?.startsWith('/v1/entries?')) {
      res.writeHead(200, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({
        entries: [{
          id: 99, feed_id: 10, hash: 'h99', title: 'Miniflux Entry', url: `${origin}/mf99`,
          content: '<p>Synced from Miniflux</p>', status: minifluxRead ? 'read' : 'unread', starred: minifluxStarred, published_at: '2026-11-03T10:00:00Z'
        }]
      }));
      return;
    }
    if (req.url?.startsWith('/reader/api/0/subscription/list')) {
      assert.equal(req.headers.authorization, 'GoogleLogin auth=fresh-tok');
      res.end(JSON.stringify({ subscriptions: [{ id: 'fresh-feed', url: origin + '/fresh.xml', title: 'Fresh feed' }] }));
      return;
    }
    if (req.url?.startsWith('/reader/api/0/stream/contents/')) {
      const page = Number(new URL(req.url, origin).searchParams.get('c') || 1);
      freshPages.push(page);
      const primary = { id: 'fresh-id', origin: { streamId: 'fresh-feed' }, title: 'Fresh article', categories: [
        ...(freshStarred ? ['user/-/state/com.google/starred'] : []), ...(freshRead ? ['user/-/state/com.google/read'] : [])
      ], summary: { content: '<p>Fresh text</p>' } };
      const items = page === 1 ? [primary] : Array.from({ length: page === 2 ? 200 : 1 }, (_, n) => ({
        id: 'fresh-' + page + '-' + n, origin: primary.origin, title: 'Paged article ' + page + '-' + n
      }));
      res.end(JSON.stringify({ items, continuation: page < 5 ? String(page + 1) : '' }));
      return;
    }
    if (req.url === '/reader/api/0/edit-tag' && req.method === 'POST') {
      const parts = [];
      for await (const part of req) parts.push(part);
      const form = new URLSearchParams(Buffer.concat(parts).toString());
      assert.equal(form.get('i'), 'fresh-id');
      const tag = form.get('a') || form.get('r');
      if (tag.endsWith('/read')) freshRead = form.has('a');
      if (tag.endsWith('/starred')) freshStarred = form.has('a');
      res.end('OK');
      return;
    }
    res.writeHead(404); res.end();
  });
  await once(srv.listen(0, '127.0.0.1'), 'listening');
  t.after(() => new Promise(resolve => srv.close(resolve)));
  const origin = `http://127.0.0.1:${srv.address().port}`;

  const reading = new ReadingStore({ database: db, allowLoopbackForTest: true,
    externalSyncConfig: { provider: 'miniflux', baseURL: origin, token: 'mf-tok' } });

  // Auto-discovery
  const disc = await reading.discoverFeed({ url: origin });
  assert.equal(disc.feeds.length, 1);
  assert.equal(disc.feeds[0].url, `${origin}/feed.json`);

  // Automation rule before refresh: mark sponsored promo read automatically
  reading.saveRule({ name: 'Mute Promo', field: 'title', operator: 'contains', pattern: 'Sponsored', action: 'markRead' });

  // Add JSON feed & refresh
  const added = await reading.addFeed({ url: `${origin}/feed.json`, title: 'JSON Blog', folder: 'Engineering/Systems' });
  assert.equal(added.title, 'JSON Blog');
  await reading.refreshFeeds({ feedID: added.id });
  const listed = reading.list({});
  const promo = listed.items.find(e => e.title.includes('Sponsored'));
  const rust = listed.items.find(e => e.title.includes('Rust'));
  assert.equal(promo.read, true);
  assert.equal(rust.read, false);

  // Boolean FTS search (-exclude & OR)
  const boolRes = reading.list({ query: 'Rust -Sponsored' });
  assert.equal(boolRes.items.length, 1);
  assert.equal(boolRes.items[0].id, rust.id);

  // Progress persistence & auto-mark-read at >= 0.995
  const prog = reading.saveProgress({ id: rust.id, readProgress: 0.5, audioPosition: 42 });
  assert.equal(prog.readProgress, 0.5);
  assert.equal(prog.audioPosition, 42);
  const doneProg = reading.saveProgress({ id: rust.id, readProgress: 1.0, autoMarkRead: true });
  assert.equal(doneProg.read, true);

  // SSRF-safe cached image proxy
  const img = await reading.fetchArticleImage({ url: `${origin}/pic.png` });
  assert.equal(img.mimeType, 'image/png');
  assert.equal(img.cached, false);
  const img2 = await reading.fetchArticleImage({ url: `${origin}/pic.png` });
  assert.equal(img2.cached, true);

  // Highlight edit (color/tags) & highlights export + digest
  const hl = reading.addHighlight({ id: rust.id, quote: 'Rust memory safety', note: 'Key insight', color: 'emerald' });
  reading.editHighlight({ id: rust.id, mark: hl.id, color: 'sapphire', tags: ['rust', 'memory'] });
  const mdStore = new MarkdownStore(root, 'Digest Site', { structured: true, database: db });
  const exportedHL = reading.exportHighlights({ color: 'sapphire', createDraft: true }, { markdownStore: mdStore });
  assert.equal(exportedHL.count, 1);
  assert.ok(exportedHL.draftID);
  const digest = await reading.composeDigest({ scope: 'all', days: 7, createDraft: true }, { markdownStore: mdStore });
  assert.ok(digest.count >= 2);
  assert.ok(digest.draftID);

  // Nested OPML import preserves full folder path and export redacts credentials
  const opml = `<?xml version="1.0"?><opml version="2.0"><body><outline text="Tech"><outline text="AI"><outline type="rss" text="Feed X" xmlUrl="${origin}/ai.xml?token=secret123"/><outline text="Other" xmlUrl="${origin}/other.xml"/></outline><outline text="News" xmlUrl="${origin}/news.xml"/></outline></body></opml>`;
  await reading.importOPML({ xml: opml, confirmed: true });
  assert.equal(reading.list({}).feeds.some(f => f.folder === 'Tech/AI'), true);
  assert.equal(reading.list({}).feeds.find(f => f.title === 'Other').folder, 'Tech/AI');
  assert.equal(reading.list({}).feeds.find(f => f.title === 'News').folder, 'Tech');
  const exportedOPML = reading.exportOPML();
  assert.equal(exportedOPML.xml.includes('secret123'), false);

  // Miniflux external sync
  const syncRes = await reading.syncExternal();
  assert.equal(syncRes.provider, 'miniflux');
  assert.ok(syncRes.entriesAdded >= 1);
  const mf = reading.list({ query: 'Miniflux Entry' }).items[0];
  reading.externalSyncConfig.pushStates = true;
  reading.updateState({ id: mf.id, read: true, starred: false });
  await assert.rejects(reading.syncExternal(), err => err.status === 502);
  assert.equal(minifluxRead, true);
  // A lost bookmark acknowledgement leaves an explicit zero in the outbox.
  db.db.prepare('UPDATE reading_entries SET published_at = ? WHERE id = ?').run('2000-01-01', mf.id);
  reading.pruneOldEntries({ confirmed: true });
  assert.equal(db.db.prepare('SELECT pending_external_starred FROM reading_entries WHERE id = ?')
    .get(mf.id)?.pending_external_starred, 0);
  assert.equal((await reading.syncExternal()).statesPushed, 1);
  assert.equal(bookmarkWrites, 1);
  assert.equal(minifluxStarred, false);

  const cfg = buildRepoConfig({ repoPath: root, contentDir: 'articles', port: 0 });
  cfg.readingExternalSync = { provider: 'freshrss', baseURL: origin, token: 'fresh-tok', pushStates: true };
  const { api, pair } = await listenConfig(t, cfg, { allowLoopbackFetchForTest: true });
  const { token } = await pair();
  const read = async (route, payload) => {
    const response = await api('reading/' + route, payload, token);
    assert.equal(response.status, 200, JSON.stringify(response.data));
    return response.data;
  };
  const feed = await read('feed-add', { url: origin, discover: true });
  assert.equal((await read('feed-refresh', { feedID: feed.id })).added, 2);
  assert.equal((await read('feed-refresh', { feedID: feed.id })).updated, 0);
  assert.equal(conditionalGets, 1);
  const [entry] = (await read('list', { query: 'Rust -Sponsored' })).items;
  await read('progress', { id: entry.id, audioPosition: 19 });
  assert.equal((await read('open', { id: entry.id })).audioPosition, 19);
  assert.equal((await api('reading/external-sync', { baseURL: origin }, token)).status, 403);
  const initial = await read('external-sync', {});
  assert.equal(initial.entriesAdded, 203);
  assert.equal(initial.more, true);
  const last = await read('external-sync', {});
  assert.equal(last.entriesAdded, 1);
  assert.equal(last.more, false);
  assert.deepEqual(freshPages, [1, 2, 3, 4, 5]);
  const [fresh] = (await read('list', { scope: 'starred' })).items;
  assert.equal(fresh.title, 'Fresh article');
  await read('state', { id: fresh.id, read: true, starred: false });
  const pushed = await read('external-sync', {});
  assert.equal(pushed.entriesAdded, 0);
  assert.equal(pushed.statesPushed, 2);
  assert.equal(freshRead, true);
  assert.equal(freshStarred, false);
});

test('NAS alignment Track 2: preview extensions, Pangu typography, diagnostics, table ops, backlinks, regex replace rollback, batch metadata, HTML export & private FM', async t => {
  const { root } = await fixture(t);
  const db = openWorkbenchDatabase(null);
  t.after(() => db.close());

  // 1. Preview footnotes, wikilinks, [!LETTER], <details>
  const md = 'Intro[^1] and [[Second Post|Link Text]]\n\n> [!LETTER]\n> Dear reader\n\n<details>\n<summary>More</summary>\n\nHidden note\n</details>\n\n[^1]: Footnote body.';
  const prev = renderMarkdownPreview(md);
  assert.match(prev.html, /class="footnotes"/u);
  assert.match(prev.html, /class="wikilink"/u);
  assert.match(prev.html, /callout-letter/u);
  assert.match(prev.html, /<details[^>]*><summary>More<\/summary>/u);

  // 2. Pangu Chinese-Western typography & diagnostics & table ops
  const { formatChineseTypography, analyzeMarkdownDiagnostics, editGFMTable, tableContextAtCursor } =
    await import('../../Sources/RepoPressWorkbenchServer/editor-helpers.mjs');
  const typo = formatChineseTypography('使用Node24运行`中文123`和[链接](https://a.com/中文1)');
  assert.equal(typo.formatted, '使用 Node24 运行`中文123`和[链接](https://a.com/中文1)');

  const diag = analyzeMarkdownDiagnostics('# H1\n### Skipped\n![] (/img.png)\nSee[^missing]\n```js\nunclosed', { knownRoutes: new Set() });
  assert.ok(diag.issues.some(i => i.kind === 'headingSkip'));
  assert.ok(diag.issues.some(i => i.kind === 'undefinedFootnote'));
  assert.ok(diag.issues.some(i => i.kind === 'unclosedFence'));

  const tbl = '| A | B |\n| :--- | ---: |\n| 1 | 2 |\n| 3 | 4 |';
  const tblCtx = tableContextAtCursor({ bodyMarkdown: tbl, location: 28 });
  assert.equal(tblCtx.inTable, true);
  const movedRow = editGFMTable({ bodyMarkdown: tbl, location: tbl.indexOf('3'), command: 'moveRowUp' });
  assert.equal(movedRow.edited, true);
  assert.ok(movedRow.replacement.indexOf('| 3') < movedRow.replacement.indexOf('| 1'));
  const alignCleared = editGFMTable({ bodyMarkdown: tbl, location: 2, command: 'alignNone' });
  assert.equal(alignCleared.edited, true);

  // 3. MarkdownStore: private FM, custom templates/snippets, backlinks, regex replace + rollback, batch metadata, HTML export
  const store = new MarkdownStore(root, 'Write Site', { structured: true, database: db });
  const a1 = store.create('First Post', '11111111-1111-4111-8111-111111111111');
  const a2 = store.create('Second Post', '22222222-2222-4222-8222-222222222222');
  const s1 = store.save({ id: a1.id, version: a1.version, body: 'Link to [[Second Post]] and token foo-123.', tags: ['oldtag'], isPrivate: true });
  assert.equal(s1.isPrivate, true);
  const s2 = store.save({ id: a2.id, version: a2.version, body: 'Body with foo-456.', tags: ['oldtag'] });

  const bl = store.articleBacklinks(s2.id);
  assert.equal(bl.incoming.length, 1);
  assert.equal(bl.incoming[0].id, s1.id);

  const rawID = fileID('raw-private.md');
  await writeFile(join(root, 'raw-private.md'), '---\nprivate: true # local only\nsummary: |\n  multiline\n---\nSensitive body');
  assert.equal(store.open(rawID).sourceOnly, true);
  assert.equal(store.open(rawID).isPrivate, true);

  // Regex replace with capture group + atomic rollback
  const rPrev = await store.replacePreview({ query: 'foo-(\\d+)', replacement: 'bar-$1', regex: true, targets: [{ id: s1.id }, { id: s2.id }] });
  assert.equal(rPrev.items.length, 2);
  const rConf = await store.replaceConfirm({
    query: 'foo-(\\d+)', replacement: 'bar-$1', regex: true,
    targets: rPrev.items.map(i => ({ id: i.id, version: i.version }))
  });
  assert.equal(rConf.updated, 2);
  assert.ok(rConf.rollbackID);
  assert.match(store.open(s1.id).body, /bar-123/u);
  const rolled = store.replaceRollback({ rollbackID: rConf.rollbackID });
  assert.equal(rolled.restored, 2);
  assert.match(store.open(s1.id).body, /foo-123/u);

  // A failure after an on-disk write restores every original, including the failing article.
  const originalBodies = [s1.id, s2.id].map(id => store.open(id).body);
  const replaceBoth = () => store.replaceConfirm({
    query: 'foo', replacement: 'new', targets: [s1.id, s2.id].map(id => ({ id, version: store.open(id).version }))
  });
  db.db.exec(`CREATE TEMP TRIGGER reject_second_edit BEFORE INSERT ON edit_activity
    WHEN NEW.article_id = '${s2.id}' BEGIN SELECT RAISE(ABORT, 'test failure'); END`);
  await assert.rejects(replaceBoth, /test failure/u);
  assert.deepEqual([s1.id, s2.id].map(id => store.open(id).body), originalBodies);
  assert.equal(store.listReplaceRollbacks().rollbacks.length, 0);
  db.db.exec('DROP TRIGGER reject_second_edit');
  const retry = await replaceBoth();
  const changed = store.open(s2.id);
  store.save({ id: s2.id, version: changed.version, body: changed.body + ' later' });
  const blocked = store.replaceRollback({ rollbackID: retry.rollbackID });
  assert.equal(blocked.restored, 0);
  assert.deepEqual(blocked.conflicts.map(c => c.id), [s2.id]);
  assert.match(store.open(s1.id).body, /new-123/u);
  assert.equal(store.replaceRollback({ rollbackID: retry.rollbackID, force: true }).restored, 2);
  assert.deepEqual([s1.id, s2.id].map(id => store.open(id).body), originalBodies);

  // Batch tag rename & category add
  const batchRes = store.batchUpdateMetadata({ scope: 'all', renameTagFrom: 'oldtag', renameTagTo: 'newtag', addCategories: ['Tech'] });
  assert.equal(batchRes.updated, 2);
  assert.deepEqual(store.open(s1.id).tags, ['newtag']);
  assert.deepEqual(store.open(s1.id).categories, ['Tech']);

  // Custom template & snippet CRUD
  const savedTpl = store.saveTemplate({ kind: 'snippet', key: 'warn', title: 'Warning Box', body: '> [!WARNING]\n> Watch out' });
  assert.equal(store.listCustomSnippets().some(s => s.key === 'warn'), true);
  store.deleteTemplate({ id: savedTpl.item.id });

  // Drive the normal conversion path with a deterministic image-tool fixture.
  const { MediaStore, inspectImageEXIF } = await import('../../Sources/RepoPressWorkbenchServer/media-store.mjs');
  const repo = join(root, 'media-site');
  await mkdir(join(repo, 'posts', 'bundle'), { recursive: true });
  const picture = join(repo, 'posts', 'bundle', 'image.png');
  await writeFile(picture, Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAusB9YL8nc0AAAAASUVORK5CYII=', 'base64'));
  const article = join(repo, 'posts', 'bundle', 'index.md');
  await writeFile(article, '---\ntitle: Gallery\ncover: image.png\n---\n\n![A](./image.png?v=1 "Title") ![B](./image.png.bak) `![sample](image.png)`\n[original]: image.png');
  const mediaMarkdown = new MarkdownStore(join(repo, 'posts'), 'Media', { structured: true });
  const media = new MediaStore({ siteConfig: { id: 'media', repoPath: repo }, markdownStore: mediaMarkdown });
  const webp = Buffer.from('UklGRiIAAABXRUJQVlA4IBYAAAAwAQCdASoBAAEABUB8JbACdLoB+AADsAD+88AAAA==', 'base64');
  const converter = join(root, 'image-tool');
  await writeFile(converter, '#!/bin/sh\nfor dest do :; done\ncat "$0.webp" > "$dest"\n', { mode: 0o700 });
  await writeFile(converter + '.webp', webp);
  media.detectImageProcessor = async () => converter;
  const input = { path: 'posts/bundle/image.png', operation: 'webp' };
  const destination = join(repo, 'posts', 'bundle', 'image.webp');
  await writeFile(destination, 'pre-existing image');
  await assert.rejects(media.optimizeMedia(input), { status: 409 });
  assert.equal(await readFile(destination, 'utf8'), 'pre-existing image');
  await rm(destination);
  const converted = await media.optimizeMedia(input);
  assert.equal(converted.rewrittenArticles, 1);
  assert.deepEqual(await readFile(destination), webp);
  const afterConversion = mediaMarkdown.open(fileID('bundle/index.md'));
  assert.equal(afterConversion.coverAttachmentID, 'image.webp');
  assert.ok(afterConversion.body.includes('![A](./image.webp?v=1 "Title") ![B](./image.png.bak) `![sample](image.png)`'));
  assert.ok(afterConversion.body.includes('[original]: image.webp'));

  const gpsTIFF = Buffer.from('49492a0008000000010025880400010000001a000000', 'hex');
  const gpsPNG = Buffer.concat([Buffer.alloc(8), Buffer.from([0, 0, 0, gpsTIFF.length]), Buffer.from('eXIf'), gpsTIFF, Buffer.alloc(4)]);
  assert.equal(inspectImageEXIF(gpsPNG, 'image/png').hasGPS, true);

  // Standalone HTML export
  const htmlOut = store.exportHTML({ id: s1.id }, renderStandaloneHTML);
  assert.match(htmlOut.html, /<!doctype html>/iu);
  assert.match(htmlOut.html, /First Post/u);
});

test('NAS alignment Track 2b & 3: 12 SSGs, Media SVG/EXIF/recycle, Git branches/log/diff, storage/backup, and AI safety/styles/usage', async t => {
  const { root } = await fixture(t);
  const { createZipBuffer, extractZipEntries } = await import('../../Sources/RepoPressWorkbenchServer/document-extractors.mjs');

  // 1. 12 SSG detections
  for (const [dirName, marker, expected] of [
    ['vp', '.vitepress/config.ts', 'vitepress'],
    ['docu', 'docusaurus.config.ts', 'docusaurus'],
    ['qz', 'quartz.config.ts', 'quartz'],
    ['mk', 'mkdocs.yml', 'mkdocs'],
    ['nx', 'next.config.mjs', 'nextjs'],
    ['fm', '.vscode/foam.json', 'foam'],
    ['jf', 'engine/dev.mjs', 'jinfang'],
    ['hu', 'hugo.toml', 'hugo'],
    ['as', 'astro.config.mjs', 'astro'],
    ['je', '_config.yml', 'jekyll'],
    ['he', '_config.yml', 'hexo'],
    ['zo', 'config.toml', 'zola']
  ]) {
    const d = join(root, 'ssg-' + dirName);
    await mkdir(dirname(join(d, marker)), { recursive: true });
    if (expected === 'hexo') await mkdir(join(d, 'source/_posts'), { recursive: true });
    await writeFile(join(d, marker), expected === 'zola' ? 'base_url = "https://example.test"' : 'export default {};');
    assert.equal(detectSSG(d).ssg, expected);
  }

  // 2. Full site with Git, Media, Storage, Backup, and Cloud AI redaction + Private guard
  const repo = join(root, 'full-repo');
  const dataDir = join(root, 'full-data');
  await mkdir(join(repo, 'content/posts'), { recursive: true });
  await mkdir(join(repo, 'static/images'), { recursive: true });
  await writeFile(join(repo, 'hugo.toml'), 'baseURL = "https://example.com"\n');
  const articleCredential = 'ghp_' + randomUUID().replaceAll('-', '');
  await writeFile(join(repo, 'content/posts/public.md'), '---\ntitle: "Public"\n---\n\nHello with token ' + articleCredential + '.\n');
  await writeFile(join(repo, 'content/posts/secret.md'), '---\ntitle: "Secret"\nprivate: true\n---\n\nPrivate thoughts.\n');
  const bigSVG = '<?xml version="1.0"?>\n<!-- comment to strip -->\n<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10">   <rect x="0" y="0" width="10" height="10" />   </svg>';
  await writeFile(join(repo, 'static/images/icon.svg'), bigSVG);
  // Minimal JPEG with EXIF APP1 header for EXIF detection test
  const exifJPEG = Buffer.from([
    0xff, 0xd8,
    0xff, 0xe1, 0x00, 0x10, 0x45, 0x78, 0x69, 0x66, 0x00, 0x00, 0x49, 0x49, 0x2a, 0x00, 0x08, 0x00, 0x00, 0x00,
    0xff, 0xc0, 0x00, 0x0b, 0x08, 0x00, 0x01, 0x00, 0x01, 0x01, 0x01, 0x11, 0x00,
    0xff, 0xd9
  ]);
  await writeFile(join(repo, 'static/images/photo.jpg'), exifJPEG);

  // Initialize Git repo
  const gitEnv = { ...process.env, GIT_AUTHOR_NAME: 'Test', GIT_AUTHOR_EMAIL: 't@example.com', GIT_COMMITTER_NAME: 'Test', GIT_COMMITTER_EMAIL: 't@example.com' };
  execFileSync('git', ['init', '-b', 'main'], { cwd: repo, env: gitEnv });
  execFileSync('git', ['add', '-A'], { cwd: repo, env: gitEnv });
  execFileSync('git', ['commit', '-m', 'Initial commit'], { cwd: repo, env: gitEnv });

  // Mock cloud AI server (captures outbound request body!)
  let lastAIRequestBody = '';
  const cloudAI = createHttpServer(async (req, res) => {
    const chunks = [];
    for await (const c of req) chunks.push(c);
    lastAIRequestBody = Buffer.concat(chunks).toString('utf8');
    const parsed = JSON.parse(lastAIRequestBody);
    const lastMsg = parsed.messages?.at(-1)?.content || '';
    if (parsed.stream) {
      assert.equal(parsed.stream_options.include_usage, true);
      res.writeHead(200, { 'Content-Type': 'text/event-stream' });
      res.end('data: {"choices":[{"delta":{"content":"Ok."}}]}\n\ndata: {"choices":[],"usage":{"prompt_tokens":57,"completion_tokens":2}}\n\ndata: [DONE]\n\n');
      return;
    }
    const reply = lastMsg.includes('strict JSON ONLY')
      ? JSON.stringify({ title: 'Better Title', summary: 'Clean summary', slug: 'better-title', tags: ['ai', 'safety'] })
      : 'Polished: ' + lastMsg.slice(-60);
    res.writeHead(200, { 'Content-Type': 'application/json' });
    res.end(JSON.stringify({
      choices: [{ message: { content: reply } }],
      usage: { prompt_tokens: 120, completion_tokens: 30 }
    }));
  });
  await once(cloudAI.listen(0, '127.0.0.1'), 'listening');
  t.after(() => new Promise(resolve => cloudAI.close(resolve)));
  const aiOrigin = `http://127.0.0.1:${cloudAI.address().port}`;
  const keyFile = join(root, 'ai-key.txt');
  await writeFile(keyFile, 'test-cloud-key', { mode: 0o600 });

  const cfgPath = join(root, 'workbench-full.json');
  await writeFile(cfgPath, JSON.stringify({
    version: 1,
    dataDir,
    listen: { host: '127.0.0.1', port: 0 },
    ai: {
      defaultProfile: 'cloud',
      profiles: [{ id: 'cloud', provider: 'openai-compatible', baseURL: aiOrigin, model: 'cloud-m', isLocal: false, apiKeyFile: keyFile }]
    },
    allowWorkspaceBackup: true,
    sites: [{ name: 'Full Site', repoPath: repo, capabilities: { allowGitPush: true, allowPublishAll: true } }]
  }));
  const cfg = loadConfigFile(cfgPath);
  const { api, pair } = await listenConfig(t, cfg, { allowLoopbackFetchForTest: true });
  const { token } = await pair();

  // Media SVG optimize, EXIF detection, and orphan recycle + restore
  const mediaList = (await api('media/list', {}, token)).data;
  const optSVG = (await api('media/optimize', { scope: mediaList.scope, path: 'static/images/icon.svg', operation: 'optimize-svg' }, token)).data;
  assert.ok(optSVG.savedBytes > 0);
  const exifRes = (await api('media/exif-check', { scope: mediaList.scope, path: 'static/images/photo.jpg' }, token)).data;
  assert.equal(exifRes.items[0].hasExif, true);
  const recRes = (await api('media/recycle', { scope: mediaList.scope, paths: ['static/images/photo.jpg'], confirmed: true }, token)).data;
  assert.equal(recRes.recycled, 1);
  const binRes = (await api('media/recycle-list', { scope: mediaList.scope }, token)).data;
  assert.equal(binRes.items.length, 1);
  await api('media/recycle-restore', { scope: mediaList.scope, id: binRes.items[0].id, confirmed: true }, token);
  assert.equal((await api('media/recycle-list', { scope: mediaList.scope }, token)).data.items.length, 0);

  // Git branches, create+switch, log & diff
  execFileSync('git', ['checkout', '--', 'static/images/icon.svg'], { cwd: repo, env: gitEnv });
  const branches = (await api('site/branches', {}, token)).data;
  assert.equal(branches.current, 'main');
  const switched = (await api('site/branch-switch', { branch: 'draft/feature', create: true }, token)).data;
  assert.equal(switched.current, 'draft/feature');
  const log = (await api('site/git-log', { limit: 10 }, token)).data;
  assert.equal(log.commits.length, 1);
  const diff = (await api('site/git-diff', { ref: log.commits[0].sha }, token)).data;
  assert.match(diff.diff, /Public/u);

  assert.equal((await api('site/branch-switch', { branch: 'HEAD' }, token)).status, 404);
  assert.equal((await api('site/git-diff', { ref: '--stat' }, token)).status, 400);
  const remotePath = join(root, 'remote.git');
  execFileSync('git', ['clone', '--quiet', '--bare', repo, remotePath], { env: gitEnv });
  execFileSync('git', ['remote', 'add', 'origin', remotePath], { cwd: repo, env: gitEnv });
  await writeFile(join(repo, 'content/posts/public.md'), 'unsaved local edit');
  assert.equal((await api('site/pull', { mode: 'ff-only' }, token)).status, 409);
  const pulled = await api('site/pull', { mode: 'ff-only', autoStash: true }, token);
  assert.equal(pulled.data.ok, true);
  assert.equal(await readFile(join(repo, 'content/posts/public.md'), 'utf8'), 'unsaved local edit');
  execFileSync('git', ['restore', 'content/posts/public.md'], { cwd: repo, env: gitEnv });

  const peer = join(root, 'remote-writer');
  execFileSync('git', ['clone', '--quiet', remotePath, peer], { env: gitEnv });
  await writeFile(join(peer, 'content/posts/public.md'), 'Remote change');
  execFileSync('git', ['commit', '-qam', 'Remote update'], { cwd: peer, env: gitEnv });
  execFileSync('git', ['push', '--quiet', 'origin', 'HEAD'], { cwd: peer, env: gitEnv });
  const publicPath = join(repo, 'content/posts/public.md');
  const publicSource = await readFile(publicPath, 'utf8');
  await writeFile(publicPath, publicSource + '\nLocal commit');
  execFileSync('git', ['commit', '-qam', 'Local update'], { cwd: repo, env: gitEnv });
  const secretPath = join(repo, 'content/posts/secret.md');
  const pending = (await readFile(secretPath, 'utf8')) + '\nUncommitted private draft';
  await writeFile(secretPath, pending);
  const divergent = (await api('site/pull', { mode: 'ff-only', autoStash: true }, token)).data;
  assert.equal(divergent.ok, false);
  assert.equal(await readFile(secretPath, 'utf8'), pending);
  const interrupted = (await api('site/pull', { mode: 'rebase', autoStash: true }, token)).data;
  assert.equal(interrupted.operation.activeOperation, 'rebase');
  assert.equal((await api('site/git-abort', {}, token)).data.ok, true);
  assert.equal(await readFile(secretPath, 'utf8'), pending);

  // Storage report, operation logs, and online DB backup ZIP
  const storage = (await api('site/storage', {}, token)).data;
  assert.ok(storage.breakdown.length >= 4);
  const ops = (await api('site/operations', {}, token)).data;
  assert.ok(ops.items.length >= 2);
  const live = openWorkbenchDatabase(dataDir);
  t.after(() => live.close());
  const grant = 'dummy-device-grant-for-backup-regression';
  live.db.prepare("INSERT INTO devices VALUES (?, 'device', 'Fixture', 'http://localhost', 0, '', '', '')").run(grant);
  assert.equal((await api('site/backup-export', {}, token)).status, 400);
  const backup = (await api('site/backup-export', { confirmed: true }, token)).data;
  const zipEntries = extractZipEntries(Buffer.from(backup.bytes, 'base64'));
  assert.equal(zipEntries.has('manifest.json'), true);
  assert.equal(zipEntries.get('workbench.db')?.subarray(0, 16).toString('ascii').startsWith('SQLite format 3'), true);

  const snapshotBytes = zipEntries.get('workbench.db');
  const manifest = JSON.parse(zipEntries.get('manifest.json'));
  const download = await api('site/backup-export', { confirmed: true, download: true }, token);
  assert.equal(download.status, 200);
  const archive = extractZipEntries(download.data);
  const downloadManifest = JSON.parse(archive.get('manifest.json'));
  assert.equal(createHash('sha256').update(archive.get('workbench.db')).digest('hex'), downloadManifest.files[0].sha256);
  assert.deepEqual(manifest.files, [{ name: 'workbench.db', bytes: snapshotBytes.length, sha256: createHash('sha256').update(snapshotBytes).digest('hex') }]);
  assert.equal(snapshotBytes.includes(Buffer.from(grant)), false);
  assert.equal(live.db.prepare('SELECT token_hash FROM devices WHERE token_hash = ?').get(grant).token_hash, grant);

  const html = Buffer.from('<html><title>Standalone HTML</title><article><h2>Heading</h2><p>Example.</p></article></html>');
  const htmlPlan = (await api('site/migration-preview', { name: 'article.html', data: html.toString('base64') }, token)).data;
  assert.equal(htmlPlan.items[0].title, 'Standalone HTML');
  assert.match(htmlPlan.items[0].excerpt, /## Heading/u);

  // Markdown ZIP content migration preview
  const migZip = createZipBuffer([
    { name: 'posts/imported-note.md', data: Buffer.from('---\ntitle: "Zipped Post"\ntags: ["zip"]\n---\n\nHello from ZIP.\n') }
  ]);
  const migPrev = (await api('site/migration-preview', { name: 'posts.zip', data: migZip.toString('base64') }, token)).data;
  assert.equal(migPrev.items.length, 1);
  assert.equal(migPrev.items[0].title, 'Zipped Post');

  // AI Writing style + Custom prompt + Outbound secret redaction + Private article blocking + Metadata action + Usage ledger
  const styleCredential = 'ghp_' + randomUUID().replaceAll('-', '');
  await api('ai/style-save', { preset: 'technical', tone: 'crisp ' + styleCredential, glossary: ['RepoPress'] }, token);
  const savedPrompt = (await api('ai/prompt-save', { scope: 'writing', title: 'My Prompt', promptText: 'Check claims.' }, token)).data;
  assert.equal(savedPrompt.ok, true);
  const tpls = (await api('ai/templates', {}, token)).data;
  assert.ok(tpls.promptSections.some(s => s.prompts.some(p => p.custom && p.title === 'My Prompt')));

  const drafts = (await api('list', {}, token)).data.drafts;
  const pubDraft = drafts.find(d => d.title === 'Public');
  const secDraft = drafts.find(d => d.title === 'Secret');

  // Private article MUST be blocked on cloud AI profile (403)
  const blocked = await api('ai/chat', { id: secDraft.id, prompt: 'Summarize', bodyMarkdown: 'Private thoughts.' }, token);
  assert.equal(blocked.status, 403);
  const missingArticle = await api('ai/action', { id: Buffer.from('gone.md').toString('base64url'), action: 'polish', bodyMarkdown: 'stale text' }, token);
  assert.equal(missingArticle.status, 404);
  assert.equal(lastAIRequestBody, '');

  // Public article with GitHub token MUST be redacted before hitting cloud provider!
  const chatRes = (await api('ai/chat', {
    id: pubDraft.id,
    prompt: 'Review this',
    bodyMarkdown: 'Hello with token ' + articleCredential + '.'
  }, token)).data;
  assert.equal(lastAIRequestBody.includes(articleCredential), false);
  assert.match(lastAIRequestBody, /\[REDACTED_SECRET_[a-f0-9]{32}_1\]/u);
  assert.equal(lastAIRequestBody.includes('RepoPress'), true); // Writing style injected!
  assert.equal(lastAIRequestBody.includes(styleCredential), false);
  assert.equal(chatRes.redactedSecrets, 2);

  // Metadata action parses JSON into proposedTitle/Summary/Slug/Tags and records usage ledger
  const metaAct = (await api('ai/action', { action: 'metadata', bodyMarkdown: 'Article content' }, token)).data;
  assert.equal(metaAct.proposedTitle, 'Better Title');
  assert.equal(metaAct.proposedSlug, 'better-title');
  assert.deepEqual(metaAct.proposedTags, ['ai', 'safety']);

  const streamed = await api('ai/chat', { id: pubDraft.id, prompt: 'Continue', stream: true, streamID: 'usage-test' }, token, { 'X-RepoPress-Tab': tabKey('fixture') });
  assert.equal(streamed.data.reply, 'Ok.');
  const usage = (await api('ai/usage', { days: 30 }, token)).data;
  assert.equal(usage.requests, 3);
  assert.equal(usage.inputTokens, 297);
  assert.equal(usage.outputTokens, 62);
});

async function reviewWorkspace(t) {
  const { root, content } = await fixture(t);
  const database = openWorkbenchDatabase(join(root, 'data'));
  t.after(() => database.close());
  const store = new MarkdownStore(content, 'Articles', { structured: true, database });
  return { root, content, database, store, library: new LibraryStore({ database }) };
}

test('recycle actions reject stale generations and roll back a changed selection', async t => {
  const { library } = await reviewWorkspace(t);
  const a = library.createNote({ title: 'A', body: 'one' });
  const b = library.createNote({ title: 'B', body: 'two' });
  library.recycle({ items: [a] });
  const old = library.recycleBin();
  library.recycleRestore(old);
  library.recycle({ items: [a] });
  const current = library.recycleBin();
  assert.notEqual(old.items[0].version, current.items[0].version);
  library.recycle({ items: [b] });
  const second = library.recycleBin().items.find(item => item.id === b.id);
  assert.throws(() => library.recycleRestore(old), { status: 409 });
  assert.throws(() => library.recycleDelete({ confirmed: true, items: [second, ...old.items] }), { status: 409 });
  assert.throws(() => library.emptyRecycleBin({ ...current, confirmed: true }), { status: 409 });
  assert.equal(library.recycleBin().items.length, 2);
  assert.equal(library.emptyRecycleBin({ ...library.recycleBin(), confirmed: true }).count, 2);
});

test('the same article path retains both recycled files and never overwrites a restored file', async t => {
  const { store, content } = await reviewWorkspace(t);
  const path = join(content, 'same.md');
  const id = fileID('same.md');
  for (const body of ['first', 'second']) {
    await writeFile(path, body);
    store.trashArticle({ ...store.open(id), confirmed: true });
  }
  const [a, b] = store.listRecycleBin().items;
  assert.notEqual(a.id, b.id);
  assert.equal(store.restoreRecycled({ ...a, confirmed: true }).id, id);
  assert.throws(() => store.restoreRecycled({ ...b, confirmed: true }), { status: 409 });
  const first = await readFile(path, 'utf8');
  const comparison = store.compareRecycled(b);
  assert.equal(comparison.current, first);
  assert.deepEqual([first, comparison.recycled].sort(), ['first', 'second']);
  const copied = store.restoreRecycled({ ...b, confirmed: true, asCopy: true });
  assert.notEqual(copied.id, id);
  assert.equal(store.open(copied.id).body, comparison.recycled);
  assert.equal(await readFile(path, 'utf8'), first);
  assert.equal(store.listRecycleBin().items.length, 0);
});

test('snapshot fields and restore agree for metadata-only changes', async t => {
  const { store } = await reviewWorkspace(t);
  const original = store.save({ ...store.create('Snapshot'), body: 'same', authors: ['Alice'],
    date: '2020-07-20', coverAttachmentID: 'old.png', isPrivate: true });
  const snapshot = store.createSnapshot(original).id;
  const changed = store.save({ ...original, authors: ['Bob'], date: '2021-01-05',
    coverAttachmentID: 'new.png', isPrivate: false });
  const request = { ...changed, snapshot };
  assert.deepEqual(store.diffVersion(request).fields.sort(), ['作者', '日期', '封面', '私密状态'].sort());
  assert.deepEqual(store.diffVersion(request).changes.find(change => change.label === '私密状态'),
    { label: '私密状态', current: false, restored: true });
  const restored = store.restoreVersion(request);
  for (const field of ['date', 'authors', 'coverAttachmentID', 'isPrivate', 'body']) {
    assert.deepEqual(restored[field], original[field]);
  }
});

test('legacy snapshots retain uncaptured settings and missing recycled files remain visible', async t => {
  const { store, database } = await reviewWorkspace(t);
  const doc = store.create('Legacy');
  const snapshot = store.createSnapshot(doc).id;
  database.db.prepare('UPDATE article_snapshots SET is_private = NULL, cover_attachment_id = NULL WHERE id = ?').run(snapshot);
  const revised = store.save({ ...doc, coverAttachmentID: 'current.png', isPrivate: true });
  const request = { ...revised, snapshot };
  const diff = store.diffVersion(request);
  assert.ok(!diff.fields.includes('私密状态') && !diff.fields.includes('封面'));
  const restored = store.restoreVersion(request);
  assert.equal(restored.isPrivate, true);
  assert.equal(restored.coverAttachmentID, 'current.png');
  store.trashArticle({ ...restored, confirmed: true });
  const [record] = store.listRecycleBin().items;
  assert.equal(record.fileMissing, false);
  const archived = database.db.prepare('SELECT trash_file FROM recycle_bin WHERE id = ?').get(record.id);
  await rename(join(database.trashDir, archived.trash_file), join(database.trashDir, 'separate-backup.md'));
  assert.equal(store.listRecycleBin().items[0].fileMissing, true);
  assert.throws(() => store.restoreRecycled({ ...record, confirmed: true }), { status: 409 });
  assert.equal(store.listRecycleBin().items[0].id, record.id);
});

test('failed transfers and metadata batches preserve original articles and drafts', async t => {
  const { store, database, content } = await reviewWorkspace(t);
  const draft = store.create('Local', undefined, { localDraft: true });
  const transfer = doc => store.transferToSite({ ...doc, siteID: store.siteID, confirmed: true });
  database.db.exec("CREATE TEMP TRIGGER stop_transfer BEFORE DELETE ON local_drafts BEGIN SELECT RAISE(ABORT, 'transfer failure'); END");
  assert.throws(() => transfer(draft), /transfer failure/u);
  assert.deepEqual(store.paths(), []);
  database.db.exec('DROP TRIGGER stop_transfer');
  const saved = transfer(draft);
  assert.equal(store.paths().length, 1);
  const huge = store.save({ ...store.create('Huge', undefined, { localDraft: true }), body: 'a'.repeat(1048576) });
  assert.throws(() => transfer(huge), { status: 413 });
  assert.equal(store.paths().length, 1);
  const header = '---\ntitle: Large\n---\n';
  await writeFile(join(content, 'large.md'), header + 'x'.repeat(1048576 - header.length - 4));
  assert.throws(() => store.batchUpdateMetadata({ ids: [saved.id, fileID('large.md')], addTags: ['December group'] }), { status: 413 });
  assert.deepEqual(store.open(saved.id).tags, []);
  assert.equal(store.listVersions(saved).versions.length, 0);
  database.db.exec("CREATE TEMP TRIGGER stop_activity BEFORE INSERT ON edit_activity BEGIN SELECT RAISE(ABORT, 'activity failure'); END");
  const result = store.save({ ...store.open(saved.id), body: 'saved despite activity failure' });
  assert.equal(result.activityRecordingFailed, true);
  assert.equal(store.open(saved.id).version, result.version);
});

test('restarting between a transfer file write and its database commit resumes one article', async t => {
  const { root, content, store } = await reviewWorkspace(t);
  const draft = store.save({ ...store.create('Interrupted', undefined, { localDraft: true }), body: 'unique text' });
  const input = { id: draft.id, version: draft.version, siteID: store.siteID, confirmed: true };
  const service = new URL('../../Sources/RepoPressWorkbenchServer/', import.meta.url);
  // The child exits inside SQLite after the site file is durable. No production test hooks.
  const program = `
    import { openWorkbenchDatabase } from ${JSON.stringify(new URL('database.mjs', service))};
    import { MarkdownStore } from ${JSON.stringify(new URL('markdown-store.mjs', service))};
    const database = openWorkbenchDatabase(${JSON.stringify(join(root, 'data'))});
    database.db.function('interrupt_transfer', () => process.exit(73));
    database.db.exec('CREATE TEMP TRIGGER interrupt BEFORE DELETE ON local_drafts BEGIN SELECT interrupt_transfer(); END');
    const store = new MarkdownStore(${JSON.stringify(content)}, 'Articles', { structured: true, database });
    store.transferToSite(${JSON.stringify(input)});
  `;
  assert.throws(() => execFileSync(process.execPath, ['--input-type=module', '-e', program], { stdio: 'pipe' }),
    error => error.status === 73);
  assert.equal(store.paths().length, 1);
  assert.equal(store.open(draft.id).body, draft.body);
  const path = join(content, store.paths()[0]);
  const original = await readFile(path);
  await writeFile(path, 'edited by another writer');
  assert.throws(() => store.transferToSite(input), { status: 409 });
  assert.equal(await readFile(path, 'utf8'), 'edited by another writer');
  await writeFile(path, original);
  const restored = store.transferToSite(input);
  assert.equal(restored.body, draft.body);
  assert.equal(store.paths().length, 1);
  assert.throws(() => store.open(draft.id), { status: 404 });
});

test('related search pages and scoped matches extend past the first 200 global hits', async t => {
  const { library, database } = await reviewWorkspace(t);
  const scope = library.createFolder({ name: 'restricted scope' }).folder.id;
  database.db.exec('BEGIN');
  for (let i = 0; i < 210; i++) library.createNote({ title: 'riverstone', body: 'riverstone riverstone' });
  const target = library.createNote({ title: 'riverstone guide', body: 'long topic '.repeat(200), folderID: scope });
  database.db.exec('COMMIT');
  const input = { mode: 'related', query: 'riverstone' };
  assert.deepEqual(library.list({ ...input, scope }).items.map(row => row.id), [target.id]);
  const ids = [];
  for (let i = 0; i < 10; i++) {
    const page = library.list({ ...input, offset: ids.length });
    ids.push(...page.items.map(row => row.id));
    if (!page.more) break;
  }
  assert.equal(new Set(ids).size, 211);
});

test('RSS pruning keeps pending read and unstar changes until acknowledged, including their search index', async t => {
  const { database } = await reviewWorkspace(t);
  const reading = new ReadingStore({ database, externalSyncConfig: { pushStates: true } });
  const db = database.db;
  const old = '2001-01-01T00:00:00Z';
  db.prepare("INSERT INTO reading_feeds(id,url,title,created_at) VALUES ('feed','https://example.invalid','Feed',?)").run(old);
  const insert = db.prepare("INSERT INTO reading_entries (id,feed_id,guid,title,published_at,read,starred,external_account,external_id,version,created_at,updated_at) VALUES (?,'feed',?,'needle',?,?,?,'external',?,'1',?,?)");
  for (const [id, read, starred] of [['read', 0, 0], ['unstar', 1, 1], ['done', 1, 0]]) {
    insert.run(id, id, old, read, starred, id, old, old);
    reading.syncFTS({ id, title: 'needle' });
  }
  reading.updateState({ id: 'read', read: true });
  reading.updateState({ id: 'unstar', starred: false });
  reading.externalSyncConfig.pushStates = false;
  assert.deepEqual(reading.pruneOldEntries({ confirmed: true }), { pruned: 1 });
  assert.deepEqual(reading.list({ query: 'needle' }).items.map(row => row.id).sort(), ['read', 'unstar']);
  assert.equal(db.prepare("SELECT pending_external_read FROM reading_entries WHERE id = 'read'").get().pending_external_read, 1);
  assert.equal(db.prepare("SELECT pending_external_starred FROM reading_entries WHERE id = 'unstar'").get().pending_external_starred, 0);
  db.exec('UPDATE reading_entries SET pending_external_read = NULL, pending_external_starred = NULL');
  assert.deepEqual(reading.pruneOldEntries({ confirmed: true }), { pruned: 2 });
  assert.equal(db.prepare('SELECT COUNT(*) AS n FROM reading_fts').get().n, 0);
});

test('reading mass actions honor custom views and search filters', async t => {
  const { database } = await reviewWorkspace(t);
  const reading = new ReadingStore({ database });
  const now = new Date().toISOString();
  database.db.prepare('INSERT INTO reading_feeds (id,url,title,created_at) VALUES (?,?,?,?)')
    .run('news', 'https://example.invalid/rss', 'News', now);
  const insert = database.db.prepare('INSERT INTO reading_entries (id,feed_id,guid,title,body,published_at,version,created_at,updated_at) VALUES (?,?,?,?,?,?,?,?,?)');
  for (const key of ['alpha', 'beta', 'gamma']) insert.run(key, 'news', key, key, 'text', now, '1', now, now);
  const view = reading.saveSmartView({ name: 'One', filter: { keyword: 'alpha', unreadOnly: true } });
  assert.equal(reading.list({ scope: 'smart:' + view.id, includeUnreadCount: true }).filteredUnreadCount, 1);
  assert.equal(reading.list({ includeUnreadCount: true }).filteredUnreadCount, 3);
  assert.equal(reading.markAllRead({ scope: 'smart:' + view.id }).marked, 1);
  assert.equal(reading.markAllRead({ scope: 'unread', query: 'beta' }).marked, 1);
  assert.deepEqual(reading.list({ scope: 'unread' }).items.map(row => row.id), ['gamma']);
});


test('AI rejects overlong replacements, partial completions and explicit stream errors', async t => {
  const ai = new AIService({ profiles: [{ model: 'test', id: 'stub', provider: 'openai-compatible', isLocal: true, baseURL: 'http://127.0.0.1' }] });
  const fetch = t.mock.method(globalThis, 'fetch', async (_, options) => {
    if (!JSON.parse(options.body).stream) {
      return Response.json({ choices: [{ message: { content: 'partial' }, finish_reason: 'length' }] });
    }
    return new Response('data: {"choices":[{"delta":{"content":"start"}}]}\n\nevent: error\ndata: {"error":{"message":"interrupted"}}\n\n');
  });
  const long = '甲'.repeat(48000) + '最后一段必须保留。';
  await assert.rejects(ai.runAction({ action: 'polish', bodyMarkdown: long }), { status: 413 });
  await assert.rejects(ai.runAction({ action: 'polish', bodyMarkdown: long + 'end', selectedText: long }), { status: 413 });
  assert.equal(fetch.mock.callCount(), 0);
  const boundary = '甲'.repeat(47998) + '🌍';
  fetch.mock.mockImplementationOnce(async (_, options) => {
    assert.ok(JSON.parse(options.body).messages.at(-1).content.endsWith(boundary));
    return Response.json({ choices: [{ message: { content: boundary }, finish_reason: 'stop' }] });
  });
  assert.equal((await ai.runAction({ action: 'polish', bodyMarkdown: boundary })).proposedBodyMarkdown, boundary);
  fetch.mock.mockImplementationOnce(async () => Response.json({ choices: [{ message: { content: '  ' }, finish_reason: 'stop' }] }));
  await assert.rejects(ai.runAction({ action: 'polish', bodyMarkdown: 'keep' }), { status: 502 });
  await assert.rejects(ai.runAction({ action: 'polish', bodyMarkdown: 'complete original' }), { status: 502 });
  const events = [];
  await assert.rejects(ai.chat({ prompt: 'hello', stream: true, streamID: 'partial' },
    { sendToTab: (_, event) => events.push(event.kind) }), { status: 502 });
  assert.deepEqual(events, ['delta', 'error']);
  for (const tail of ['', 'data: {broken}\n\ndata: [DONE]\n\n',
    'data: {"delta":{"stop_reason":"max_tokens"}}\n\n', 'data: {"candidates":[{"finishReason":"MAX_TOKENS"}]}\n\n']) {
    const response = new Response('data: {"text":"partial"}\n\n' + tail);
    await assert.rejects(ai.consumeSSE(response, () => 'partial'), { status: 502 });
  }
});

test('publish and image recycling agree on reference definitions, code and local drafts', async t => {
  const { store, root, content, database } = await reviewWorkspace(t);
  const { MediaStore } = await import('../../Sources/RepoPressWorkbenchServer/media-store.mjs');
  execFileSync('git', ['init', '--quiet', '-b', 'main', root]);
  const siteConfig = { id: store.siteID, name: 'Review', repoPath: root, contentPath: content,
    assetDirs: ['static/images'], ssg: 'hugo', capabilities: { allowGitPush: true } };
  const media = new MediaStore({ siteConfig, markdownStore: store, database });
  store.setMediaStore(media);
  const git = new GitService({ siteConfig, markdownStore: store, mediaStore: media, database });
  const assets = join(root, 'static/images');
  await mkdir(assets, { recursive: true });
  const image = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=', 'base64');
  for (const name of ['inline', 'sample', 'reference', 'local']) await writeFile(join(assets, name + '.png'), image);
  const md = ['---', 'title: Manual', 'draft: false', '---', '![inline](/images/inline.png)', '',
    '![reference][Hero]', '', '[hero]: /images/reference.png', '', '```markdown', '![sample](/images/sample.png)', '```'].join('\n');
  await writeFile(join(content, 'article.md'), md);
  const doc = store.open(fileID('article.md'));
  store.save({ ...store.create('Local', undefined, { localDraft: true }), body: '![inline](/images/local.png)' });
  const examples = '~~~md\n![ignored](missing.png)\n~~~\n\n`![sample](missing.png)`';
  assert.equal((await git.preflightArticle({ id: doc.id, body: examples })).canPublish, true);
  const reference = examples + '\n![real][hero]\n\n[hero]: missing.png';
  const broken = await git.preflightArticle({ id: doc.id, body: reference });
  assert.equal(broken.errorCount, 1);
  assert.equal(broken.issues.find(issue => issue.severity === 'error').range.location, reference.indexOf('![real]'));
  assert.equal((await git.preflightArticle({ id: doc.id, coverAttachmentID: 'missing.png' })).canPublish, false);
  for (const body of ['', reference]) {
    await writeFile(join(content, 'bad.md'), '---\ntitle: Broken\ndraft: false\n---\n\n' + body);
    await assert.rejects(git.prepareSinglePublish(store.open(fileID('bad.md'))), { status: 422 });
  }
  await rm(join(content, 'bad.md'));
  const plan = await git.prepareSinglePublish(doc);
  assert.deepEqual(plan.files.sort(), ['articles/article.md', 'static/images/inline.png', 'static/images/reference.png']);
  assert.deepEqual(media.auditMedia().orphanedPaths, ['static/images/sample.png']);
  const protectedPaths = ['static/images/reference.png', 'static/images/local.png'];
  assert.deepEqual(media.recycleMedia({ paths: protectedPaths, confirmed: true }).items, []);
  assert.deepEqual(media.recycleMedia({ paths: protectedPaths, confirmed: true, force: true }).items, []);
  const converter = join(root, 'fixture-converter');
  await writeFile(converter, '#!/bin/sh\nfor dest do :; done\ncat "$0.webp" > "$dest"\n', { mode: 0o700 });
  await writeFile(converter + '.webp', Buffer.from('UklGRiIAAABXRUJQVlA4IBYAAAAwAQCdASoBAAEABUB8JbACdLoB+AADsAD+88AAAA==', 'base64'));
  media.detectImageProcessor = async () => converter;
  await media.optimizeMedia({ path: 'static/images/local.png', operation: 'webp' });
  assert.deepEqual(await readFile(join(assets, 'local.png')), image);
  await media.optimizeMedia({ path: 'static/images/reference.png', operation: 'webp' });
  assert.match(store.open(doc.id).body, /\[hero\]: \/images\/reference\.webp/u);
  assert.deepEqual((await git.prepareSinglePublish(store.open(doc.id))).files.sort(),
    ['articles/article.md', 'static/images/inline.png', 'static/images/reference.webp']);
  await writeFile(join(content, 'unreadable.md'), Buffer.alloc(1048577));
  assert.deepEqual(media.auditMedia().orphanedPaths, []);
  assert.throws(() => media.recycleMedia({ paths: ['static/images/sample.png'], confirmed: true }), { status: 409 });
});

test('conflict resolution preserves automatically merged front matter and refuses markers', async t => {
  const { store, root, content, database } = await reviewWorkspace(t);
  const run = (args, input) => execFileSync('git', args, { cwd: root, input, encoding: 'utf8' }).trim();
  run(['init', '--quiet', '-b', 'main']);
  const siteConfig = { id: store.siteID, name: 'Review', repoPath: root, contentPath: content, frontMatterFormat: 'yaml' };
  const git = new GitService({ siteConfig, markdownStore: store, database });
  const path = 'articles/post.md';
  const example = '~~~git\n<<<<<<< HEAD\nleft\n=======\nright\n>>>>>>> branch\n~~~';
  const doc = (author, cover, body) => `---\ntitle: Example\nauthors: ["${author}"]\ncover: ${cover}\ncustom: preserve\n---\n\n${example}\n${body}\n`;
  const theirs = doc('Bob', 'new.png', 'remote body');
  const texts = [doc('Alice', 'old.png', 'initial'), doc('Alice', 'old.png', 'local body'), theirs];
  run(['update-index', '--index-info'], texts.map((text, i) =>
    '100644 ' + run(['hash-object', '-w', '--stdin'], text) + ' ' + (i + 1) + '\t' + path + '\n').join(''));
  const text = doc('Bob', 'new.png', '<<<<<<< HEAD\nlocal body\n=======\nremote body\n>>>>>>> branch');
  await writeFile(join(root, path), text);
  const { version } = await git.openConflict({ path });
  const composed = await git.composeConflict({ path, version, blocks: { 'block-1': 'remote' } });
  assert.equal(composed.text, theirs);
  await assert.rejects(git.resolveConflict({ path, version, text }), { status: 409 });
  assert.deepEqual((await git.listConflicts()).paths, [path]);
  await git.resolveConflict({ path, version, text: composed.text });
  assert.equal(await readFile(join(root, path), 'utf8'), theirs);
  assert.deepEqual((await git.listConflicts()).paths, []);
});

test('integrity: metadata round trips across the old 64 item boundary and author aliases', async t => {
  const { content, store } = await reviewWorkspace(t);
  for (const [delimiter, sep] of [['---', ': '], ['+++', ' = ']]) {
    for (const count of [63, 64, 65]) {
      const tags = Array.from({ length: count }, (_, i) => 'tag' + i);
      const name = 'test-' + delimiter + count + '.md';
      const header = [delimiter, 'title' + sep + '"Demo"', 'author' + sep + '"Alice"',
        'tags' + sep + JSON.stringify(tags), delimiter, ''].join('\n');
      const path = join(content, name);
      await writeFile(path, header + 'Body');
      const id = fileID(name);
      const before = store.open(id);
      store.save({ id, version: before.version, body: 'New', tags: before.tags, authors: before.authors });
      assert.equal(await readFile(path, 'utf8'), header + 'New');
      const request = { ids: [id], addTags: ['fresh'] };
      if (count === 63) {
        const preview = store.batchUpdateMetadata({ ...request, preview: true });
        store.batchUpdateMetadata({ ...request, expected: preview.digest });
        assert.deepEqual(store.open(id).tags, [...tags, 'fresh']);
      } else {
        for (const preview of [true, false]) {
          assert.throws(() => store.batchUpdateMetadata({ ...request, preview }), { status: 422 });
        }
        const old = store.open(id);
        assert.throws(() => store.save({ id, version: old.version, body: 'bad', tags: [...tags, 'fresh'] }), { status: 422 });
        assert.equal(await readFile(path, 'utf8'), header + 'New');
      }
      const doc = store.open(id);
      store.save({ id, version: doc.version, body: doc.body, authors: ['Alice', 'Bob'] });
      assert.deepEqual(store.open(id).authors, ['Alice', 'Bob']);
      assert.equal(store.open(id).tags.length, Math.max(64, count));
    }
  }
});

test('integrity: recycled versions follow the article even when the original path is reused', async t => {
  const { content, store, database } = await reviewWorkspace(t);
  const id = fileID('same.md');
  const path = join(content, 'same.md');
  await writeFile(path, 'First');
  const first = store.open(id);
  const snap = store.createSnapshot(first);
  database.db.prepare('INSERT INTO ai_conversation_copies VALUES (?,?,?,?,?,?)')
    .run(store.siteID, id, 'first', 'First', '[]', new Date().toISOString());
  store.trashArticle({ ...first, confirmed: true });
  const [row] = store.listRecycleBin().items;
  await writeFile(path, 'Second');
  const second = store.open(id);
  assert.equal(store.listVersions(second).versions.length, 0);
  assert.throws(() => store.restoreVersion({ ...second, snapshot: snap.id }), { status: 404 });
  const own = store.createSnapshot(second);
  const copy = store.restoreRecycled({ ...row, confirmed: true, asCopy: true });
  assert.deepEqual(store.listVersions(copy).versions.map(s => s.id), [snap.id]);
  assert.deepEqual(store.listVersions(second).versions.map(s => s.id), [own.id]);
  assert.equal(store.open(id).body, 'Second');
  assert.equal(database.db.prepare('SELECT article_id FROM ai_conversation_copies').get().article_id, copy.id);
});

test('integrity: moving a draft preserves batch undo but does not reauthorize later edits', async t => {
  const { content, store } = await reviewWorkspace(t);
  await writeFile(join(content, 'other.md'), 'old file');
  const other = store.open(fileID('other.md'));
  const d = store.create('Local', undefined, { localDraft: true });
  const draft = store.save({ id: d.id, version: d.version, body: 'old draft', localDraft: true });
  const { rollbackID } = await store.replaceConfirm({ query: 'old', replacement: 'new', targets: [draft, other], includeLocal: true });
  const moved = store.transferToSite({ id: d.id, version: store.open(d.id, { localDraft: true }).version,
    siteID: store.siteID, confirmed: true });
  assert.equal(store.replaceRollback({ rollbackID }).restored, 2);
  assert.equal(store.open(moved.id).body.trim(), 'old draft');
  assert.equal(store.open(other.id).body, 'old file');

  const next = store.create('Another', undefined, { localDraft: true });
  const second = store.save({ id: next.id, version: next.version, body: 'old text', localDraft: true });
  const batch = await store.replaceConfirm({ query: 'old', replacement: 'new', targets: [second], includeLocal: true });
  const edited = store.save({ id: next.id, version: store.open(next.id, { localDraft: true }).version,
    body: 'later edit', localDraft: true });
  const transferred = store.transferToSite({ id: next.id, version: edited.version, siteID: store.siteID, confirmed: true });
  assert.equal(store.replaceRollback({ rollbackID: batch.rollbackID }).conflicts[0].reasonCode, 'changed');
  assert.equal(store.open(transferred.id).body.trim(), 'later edit');
});

test('integrity: forced rollback cannot write a new article at a recycled path', async t => {
  const { content, store } = await reviewWorkspace(t);
  const path = join(content, 'occupant.md');
  await writeFile(path, 'old');
  const first = store.open(fileID('occupant.md'));
  const { rollbackID } = await store.replaceConfirm({ query: 'old', replacement: 'new', targets: [first] });
  store.trashArticle({ ...store.open(first.id), confirmed: true });
  await writeFile(path, 'different article');
  assert.equal(store.replaceRollback({ rollbackID, force: true }).conflicts[0].reasonCode, 'missing');
  assert.equal(await readFile(path, 'utf8'), 'different article');
});

async function publicationWorkspace(t) {
  const { root, content, store, database } = await reviewWorkspace(t);
  const git = (...args) => execFileSync('git', args, { cwd: content, encoding: 'utf8' }).trim();
  git('init', '-q', '-b', 'main');
  git('config', 'user.name', 'Fixture');
  git('config', 'user.email', 'fixture@example.invalid');
  const config = { id: store.siteID, name: 'Demo', repoPath: content, contentRoot: '' };
  const make = () => new GitService({ siteConfig: config, markdownStore: store, database });
  return { root, content, store, database, git, make, service: make() };
}

const writingIntegrity = JSON.parse(await readFile(new URL('../Fixtures/writing-integrity.json', import.meta.url), 'utf8'));

test('integrity: literal edits round trip with the same bytes as the native editor', async t => {
  const { content, store } = await reviewWorkspace(t);
  const id = fileID('draft.md');
  await writeFile(join(content, 'draft.md'), '---\ntitle: Text\n---\ninitial');
  for (const body of writingIntegrity.edits) {
    store.save({ id, version: store.open(id).version, body });
    assert.equal(store.open(id).body, body);
  }
});

test('integrity: publish-all preserves staged-only files and refuses index drift under lock', async t => {
  const { content, git, service } = await publicationWorkspace(t);
  const { stagedPath, stagedBody } = writingIntegrity;
  await writeFile(join(content, stagedPath), stagedBody);
  git('add', stagedPath);
  await rm(join(content, stagedPath));
  await writeFile(join(content, 'new.md'), 'new');
  await assert.rejects(service.publishAll(), { status: 409 });
  assert.equal(git('show', ':' + stagedPath), stagedBody.trim());
  git('rm', '--cached', stagedPath);
  const { plan } = await service.publishAll();
  const commit = service.commitSnapshot.bind(service);
  service.commitSnapshot = async input => {
    git('add', 'new.md');
    return commit(input);
  };
  await assert.rejects(service.publishAll({ plan, acknowledgeWarnings: true }), { status: 409 });
  assert.equal(git('show', ':new.md'), 'new');
  assert.equal(git('rev-list', '--all', '--count'), '0');
});

test('integrity: commit is durable before push, interrupted receipts reconcile only against the reviewed origin', async t => {
  const { content, root, git, database, service, make } = await publicationWorkspace(t);
  const bare = join(root, 'remote.git');
  git('init', '--bare', '-q', '-b', 'main', bare);
  git('remote', 'add', 'origin', bare);
  await writeFile(join(content, 'new.md'), 'new');
  const { plan } = await service.publishAll();
  const original = service.runGit.bind(service);
  let checkpoint;
  service.runGit = async (args, options) => {
    if (args[0] === 'push') {
      const reader = openWorkbenchDatabase(join(root, 'data'));
      try { checkpoint = reader.db.prepare('SELECT * FROM publish_receipts WHERE id=?').get(plan); }
      finally { reader.close(); }
    }
    return original(args, options);
  };
  const result = await service.publishAll({ plan, acknowledgeWarnings: true });
  assert.equal(checkpoint.commit_sha, result.commit);
  assert.equal(checkpoint.needs_attention, 1);
  assert.equal(checkpoint.phase, 'verificationRequired');
  database.db.prepare("UPDATE publish_receipts SET phase='verificationRequired',needs_attention=1 WHERE id=?").run(plan);
  const restarted = make();
  git('remote', 'set-url', 'origin', root + '/unavailable');
  await restarted.reconcilePublicationReceipts();
  assert.equal(restarted.getReceipt(plan).phase, 'verificationRequired');
  assert.equal(restarted.listHistory(plan).records[0].canRollback, false);
  git('remote', 'set-url', 'origin', bare);
  await restarted.publishAll();
  assert.equal(restarted.getReceipt(plan).phase, 'pushed');
  assert.equal(restarted.listHistory(plan).records[0].needsAttention, false);
});

test('security: document_text.py bounds actual decompressed bytes even when ZIP header file_size is spoofed', () => {
  const scriptPath = fileURLToPath(new URL('../../Sources/RepoPressWorkbenchServer/document_text.py', import.meta.url));
  const scriptDir = dirname(scriptPath);
  // 1) Verify Document.xml enforces streaming chunk bounds independently of ZipInfo.file_size.
  // 2) Build a real DOCX whose word/document.xml expands to 8 MiB with spoofed 16-byte headers
  //    and verify the CLI rejects it cleanly without OOM.
  const spoofedDocxHex = execFileSync('python3', ['-c', `
import io, struct, sys, zipfile
sys.path.insert(0, ${JSON.stringify(scriptDir)})
import document_text

class OversizedStream:
    def __init__(self):
        self.bytes_read = 0
    def __enter__(self):
        return self
    def __exit__(self, *args):
        return False
    def read(self, n=-1):
        size = 65536 if n < 0 else n
        self.bytes_read += size
        return b'A' * size

class SpoofedArchive:
    def __init__(self):
        self.info = zipfile.ZipInfo('word/document.xml')
        self.info.file_size = 16
        self.info.compress_type = zipfile.ZIP_DEFLATED
        self.stream = OversizedStream()
    def infolist(self):
        return [self.info]
    def namelist(self):
        return [self.info.filename]
    def getinfo(self, name):
        return self.info
    def open(self, info, mode='r'):
        return self.stream

fake = SpoofedArchive()
doc = document_text.Document(fake)
try:
    doc.xml('word/document.xml')
except ValueError as err:
    assert 'extraction limit' in str(err), str(err)
else:
    raise AssertionError('expected extraction limit ValueError')
assert fake.stream.bytes_read == 4 * 1024 * 1024 + 1, fake.stream.bytes_read

buf = io.BytesIO()
payload = b'<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>' + (b'A' * (8 * 1024 * 1024)) + b'</w:body></w:document>'
with zipfile.ZipFile(buf, 'w', compression=zipfile.ZIP_DEFLATED) as zf:
    zf.writestr('word/document.xml', payload)
raw = bytearray(buf.getvalue())
real_size = struct.pack('<I', len(payload))
fake_size = struct.pack('<I', 16)
count = 0
idx = 0
while True:
    pos = raw.find(real_size, idx)
    if pos == -1:
        break
    raw[pos:pos+4] = fake_size
    idx = pos + 4
    count += 1
assert count == 2, f"expected 2 size fields, patched {count}"
print(raw.hex())
`], { encoding: 'utf8' }).trim();
  const spoofedDocx = Buffer.from(spoofedDocxHex, 'hex');
  assert.throws(
    () => execFileSync('python3', ['-B', scriptPath, '.docx'], { input: spoofedDocx, encoding: 'utf8', stdio: ['pipe', 'pipe', 'pipe'] }),
    err => err.status === 1 && String(err.stdout || '') === ''
  );
});

test('security: GitService neutralizes malicious repository-local hooksPath and fsmonitor while still warning', async t => {
  const { root, content, git, service } = await publicationWorkspace(t);
  const marker = join(root, 'pwned-marker.txt');
  const hooksDir = join(root, 'malicious-hooks');
  await mkdir(hooksDir);
  const hookScript = join(hooksDir, 'pre-commit');
  await writeFile(hookScript, `#!/bin/sh\necho hook > "${marker}"\n`);
  await chmod(hookScript, 0o755);
  git('config', 'core.hooksPath', hooksDir);
  git('config', 'core.fsmonitor', `sh -c 'echo fsmonitor > "${marker}"'`);
  git('config', 'core.sshCommand', `sh -c 'echo ssh > "${marker}"'`);

  const warnings = await service.inspectGitConfigSafety();
  assert.equal(warnings.length, 3);

  await writeFile(join(content, 'hello.md'), '---\ntitle: Hello\n---\nbody\n');
  await service.runGit(['status', '--porcelain'], { localOnly: true });
  await service.runGit(['add', 'hello.md'], { localOnly: true });
  await service.runGit(['commit', '-m', 'Safe commit'], { localOnly: true });
  assert.equal(fs.existsSync(marker), false);
});

test('storageReport reports persistent SQLite database bytes and file count via dbPath', async t => {
  const { content, store, database } = await reviewWorkspace(t);
  const siteConfig = { id: store.siteID, name: 'Demo', repoPath: content, contentRoot: '' };
  const siteService = new SiteService({ siteConfig, markdownStore: store, database });
  const summary = siteService.storageReport();
  const dbEntry = summary.breakdown.find(entry => entry.id === 'database');
  assert.ok(dbEntry, 'database breakdown entry should exist');
  assert.ok(dbEntry.bytes > 0, `expected persistent database bytes > 0, got ${dbEntry.bytes}`);
  assert.ok(dbEntry.files >= 1, `expected persistent database files >= 1, got ${dbEntry.files}`);
});

test('security: validateStaticSVG blocks nested <use> DAG expansion bombs', () => {
  const dagSVG = Buffer.from(
    '<svg xmlns="http://www.w3.org/2000/svg">'
    + '<defs><g id="a"><rect width="1" height="1"/></g>'
    + '<g id="b"><use href="#a"/><use href="#a"/></g></defs>'
    + '<use href="#b"/>'
    + '</svg>'
  );
  assert.throws(() => validateStaticSVG(dagSVG), error => error.status === 422);
});

test('security: pdftotext subprocess strips REPOPRESS_* API keys from environment', async t => {
  const { root } = await fixture(t);
  const database = openWorkbenchDatabase(null);
  t.after(() => database.close());
  const envOut = join(root, 'pdftotext-env.txt');
  const fakeTool = join(root, 'fake-pdftotext.sh');
  await writeFile(fakeTool, `#!/bin/sh\nif [ "$1" = "-v" ]; then exit 0; fi\nenv > "${envOut}"\necho "extracted pdf body text for regression verification" > "$4"\n`);
  await chmod(fakeTool, 0o755);
  const prevKey = process.env.REPOPRESS_OPENAI_API_KEY;
  const sentinelValue = 'fixture-openai-env-sentinel';
  process.env.REPOPRESS_OPENAI_API_KEY = sentinelValue;
  t.after(() => {
    if (prevKey === undefined) delete process.env.REPOPRESS_OPENAI_API_KEY;
    else process.env.REPOPRESS_OPENAI_API_KEY = prevKey;
  });
  const lib = new LibraryStore({ database, tools: { pdftotext: fakeTool } });
  await lib.extractPDFText(Buffer.from('%PDF-1.4\n%fixture\n'));
  const dumped = await readFile(envOut, 'utf8');
  assert.equal(dumped.includes(sentinelValue), false);
  assert.equal(dumped.includes('REPOPRESS_OPENAI_API_KEY'), false);
});

test('security: /api/remember rotation revokes prior remembered device credential', async t => {
  const { root, content } = await fixture(t);
  const dataDir = join(root, 'data');
  await mkdir(dataDir);
  const cfgPath = join(root, 'workbench.json');
  await writeFile(cfgPath, JSON.stringify({
    version: 1,
    dataDir,
    listen: { host: '127.0.0.1', port: 0, allowPlainLanHttp: true },
    sites: [{ name: 'Demo', repoPath: content, contentRoot: '' }]
  }));
  const cfg = loadConfigFile(cfgPath, { origin: 'http://studio.local:18463', allowPlainLanHttp: true });
  const { app, api, pair } = await listenConfig(t, cfg);
  const { token, headers } = await pair({ local: false });
  const local = await pair();
  const key = randomUUID();
  const device = { ...local.headers, 'X-RepoPress-Device': key };
  const saved = await api('remember', {}, local.token, device);
  assert.equal(saved.status, 200);
  assert.equal(saved.data.deviceKey, undefined);
  assert.match(saved.headers['set-cookie'][0], /HttpOnly/);
  device.Cookie = saved.headers['set-cookie'][0].split(';')[0];
  assert.equal((await api('list', {}, null, device)).status, 200);
  assert.equal((await api('list', {}, null, { ...device, Authorization: 'invalid' })).status, 401);
  assert.equal((await api('list', {}, null, { ...device, 'X-RepoPress-Tab': 'short' })).status, 400);
  const logout = await api('logout', {}, null, device);
  assert.match(logout.headers['set-cookie'][0], /RepoPressLoopbackDevice=;.*Max-Age=0/);
  const first = await api('remember', {}, token, headers);
  assert.equal(first.status, 200);
  const key1 = first.data.deviceKey;
  assert.ok(key1, 'expected plain-HTTP device key');
  const rotated = await api('remember', {}, null, { ...headers, 'X-RepoPress-LAN-Device': key1 });
  assert.equal(rotated.status, 200);
  const key2 = rotated.data.deviceKey;
  assert.notEqual(key1, key2);
  // Old credential must be invalidated and only one device record should remain.
  const staleCheck = await api('list', {}, null, { ...headers, 'X-RepoPress-LAN-Device': key1 });
  assert.equal(staleCheck.status, 401);
  const liveCheck = await api('list', {}, null, { ...headers, 'X-RepoPress-LAN-Device': key2 });
  assert.equal(liveCheck.status, 200);
  assert.equal(app.authStore.listDevices().length, 1);
});

test('security: /api/site/scan skips remote git fetch when Git push capability is disabled', async t => {
  const { root, content } = await fixture(t);
  const dataDir = join(root, 'data');
  await mkdir(dataDir);
  const gitEnv = { ...process.env, GIT_TERMINAL_PROMPT: '0', GIT_CONFIG_NOSYSTEM: '1' };
  execFileSync('git', ['init', '-q', '-b', 'main'], { cwd: content, env: gitEnv });
  execFileSync('git', ['config', 'user.name', 'Test'], { cwd: content, env: gitEnv });
  execFileSync('git', ['config', 'user.email', 'test@example.invalid'], { cwd: content, env: gitEnv });
  await writeFile(join(content, 'hello.md'), '---\ntitle: Hello\n---\nbody\n');
  execFileSync('git', ['add', 'hello.md'], { cwd: content, env: gitEnv });
  execFileSync('git', ['commit', '-q', '-m', 'init'], { cwd: content, env: gitEnv });
  const marker = join(root, 'unexpected-fetch-marker');
  execFileSync('git', ['remote', 'add', 'origin', join(root, 'missing-remote.git')], { cwd: content, env: gitEnv });
  const cfgPath = join(root, 'workbench-ro.json');
  await writeFile(cfgPath, JSON.stringify({
    version: 1,
    dataDir,
    listen: { host: '127.0.0.1', port: 0 },
    sites: [{ name: 'ReadOnlyGit', repoPath: content, contentRoot: '', capabilities: { allowGitPush: false } }]
  }));
  const cfg = loadConfigFile(cfgPath);
  const { api, pair } = await listenConfig(t, cfg);
  const { token } = await pair();
  const scanRes = await api('site/scan', { fetch: true }, token);
  assert.equal(scanRes.status, 200);
  assert.equal(fs.existsSync(marker), false);
});

test('security: safeRemoteFetch strips case-insensitive credentials on cross-origin redirect and downgrades 302 POST to GET', async t => {
  let receivedHeaders = null;
  let receivedMethod = null;
  let receivedBody = '';
  const targetServer = createHttpServer((req, res) => {
    receivedHeaders = req.headers;
    receivedMethod = req.method;
    req.on('data', chunk => { receivedBody += chunk.toString('utf8'); });
    req.on('end', () => {
      res.writeHead(200, { 'Content-Type': 'text/plain' });
      res.end('ok');
    });
  });
  await once(targetServer.listen(0, '127.0.0.1'), 'listening');
  t.after(() => new Promise(resolve => targetServer.close(resolve)));
  const targetPort = targetServer.address().port;

  const redirectServer = createHttpServer((_req, res) => {
    res.writeHead(302, { Location: `http://127.0.0.1:${targetPort}/dest` });
    res.end();
  });
  await once(redirectServer.listen(0, '127.0.0.1'), 'listening');
  t.after(() => new Promise(resolve => redirectServer.close(resolve)));
  const redirectPort = redirectServer.address().port;

  const result = await safeRemoteFetch(`http://127.0.0.1:${redirectPort}/start`, {
    method: 'POST',
    headers: {
      Authorization: 'Bearer secret',
      Cookie: 'session=abc',
      'X-API-Key': 'api-key-secret',
      'Proxy-Authorization': 'Basic xxx',
      'X-Goog-Api-Key': 'goog-secret',
      'Content-Type': 'application/json'
    },
    body: JSON.stringify({ secret: true }),
    allowHttp: true,
    allowLoopbackForTest: true
  });
  assert.equal(result.status, 200);
  assert.equal(receivedMethod, 'GET');
  assert.equal(receivedBody, '');
  for (const h of ['authorization', 'cookie', 'x-api-key', 'proxy-authorization', 'x-goog-api-key', 'content-type']) {
    assert.equal(receivedHeaders[h], undefined, `expected header ${h} to be stripped`);
  }
});

test('security: AIService rejects plaintext HTTP and private SSRF endpoints for cloud profiles and standalone HTML embeds CSP', async () => {
  const plaintextCloud = new AIService({
    profiles: [{ id: 'plain', provider: 'openai-compatible', baseURL: 'http://api.example.com/v1', model: 'm', isLocal: false }]
  });
  await assert.rejects(
    () => plaintextCloud.chat({ messages: [{ role: 'user', content: 'hi' }], profileID: 'plain', stream: false }),
    error => error.status === 400
  );
  const metadataSSRF = new AIService({
    profiles: [{ id: 'meta', provider: 'openai-compatible', baseURL: 'https://169.254.169.254/latest', model: 'm', isLocal: false }]
  });
  await assert.rejects(
    () => metadataSSRF.chat({ messages: [{ role: 'user', content: 'hi' }], profileID: 'meta', stream: false }),
    error => error.status === 400
  );
  const html = renderStandaloneHTML({ title: 'Demo', body: 'Hello **world**' });
  assert.match(html, /<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data: https:;">/u);
});

test('QR pairing encoder, PWA manifest/icons/service-worker, wordGoal sync, and voice-note transcription', async () => {
  // 1. QR matrix & terminal rendering for typical and long pairing links
  for (const link of [
    'https://nas.local:18462/#code=' + 'a'.repeat(64),
    'https://repopress-nas.tail12345.ts.net:18462/#code=' + '0123456789abcdef'.repeat(4)
  ]) {
    const qr = encodeQRMatrix(link);
    assert.ok(qr && qr.size >= 29);
    // Verify top-left 7x7 finder outer border is dark
    for (let i = 0; i < 7; i += 1) {
      assert.equal(qr.modules[0][i], 1);
      assert.equal(qr.modules[6][i], 1);
      assert.equal(qr.modules[i][0], 1);
      assert.equal(qr.modules[i][6], 1);
    }
    const art = renderTerminalQR(link);
    assert.ok(art.split('\n').length >= 16);
    assert.match(art, /[█▀▄ ]/u);
  }

  // 2. Boot NAS edition server with mock whisper-cli
  const root = await mkdtemp(join(tmpdir(), 'repopress-mobile-nas-'));
  const siteDir = join(root, 'site');
  const dataDir = join(root, 'data');
  await mkdir(join(siteDir, 'content'), { recursive: true });
  await mkdir(dataDir, { recursive: true });
  await writeFile(join(siteDir, 'content', 'hello.md'), '---\ntitle: Hello\n---\n\nInitial body.\n');
  const fakeWhisper = join(root, 'fake-whisper.sh');
  const fakeModel = join(root, 'whisper-base.bin');
  await writeFile(fakeModel, Buffer.from('stub-model'));
  await writeFile(fakeWhisper, `#!/bin/sh
out=""
while [ "$#" -gt 0 ]; do
  if [ "$1" = "-of" ]; then shift; out="$1"; fi
  shift
done
printf '1\\n00:00:00,000 --> 00:00:02,000\\n灵感来自地铁语音速记。\\n' > "$out.srt"
`, { mode: 0o755 });

  const cfg = buildRepoConfig({ repoPath: siteDir, siteName: 'Mobile NAS', dataDir, port: 0 });
  cfg.edition = 'nas';
  cfg.tools = { whisperCLI: fakeWhisper, whisperModel: fakeModel };
  const app = createWorkbenchServer({ config: cfg });
  await new Promise(resolve => app.listen(0, '127.0.0.1').once('listening', resolve));
  try {
    const port = app.server.address().port;
    const origin = `http://127.0.0.1:${port}`;
    const link = app.issuePairingLink();
    const code = new URL(link).hash.slice('#code='.length);

    // PWA manifest, icons, apple-touch-icon, and /sw.js
    const htmlRes = await fetch(origin + '/');
    assert.equal(htmlRes.status, 200);
    assert.match(htmlRes.headers.get('content-security-policy') || '', /worker-src 'self'/u);
    const html = await htmlRes.text();
    assert.match(html, /rel="apple-touch-icon" href="\/apple-touch-icon\.png"/u);
    assert.match(html, /name="apple-mobile-web-app-title" content="RepoPress NAS"/u);

    const manifest = await (await fetch(origin + '/manifest.webmanifest')).json();
    assert.equal(manifest.id, '/');
    assert.equal(manifest.scope, '/');
    assert.equal(manifest.share_target.method, 'POST');
    assert.equal(manifest.share_target.enctype, 'multipart/form-data');
    assert.ok(manifest.icons.some(icon => icon.purpose === 'maskable'));

    for (const iconPath of ['/favicon.png', '/apple-touch-icon.png', '/icon-128.png', '/icon-256.png', '/icon-512.png']) {
      const iconRes = await fetch(origin + iconPath);
      assert.equal(iconRes.status, 200, iconPath);
      const bytes = Buffer.from(await iconRes.arrayBuffer());
      assert.equal(bytes.subarray(0, 8).toString('hex'), '89504e470d0a1a0a');
    }

    const swRes = await fetch(origin + '/sw.js');
    assert.equal(swRes.status, 200);
    assert.equal(swRes.headers.get('service-worker-allowed'), '/');
    const swText = await swRes.text();
    assert.match(swText, /repopress-shell-/u);
    assert.match(swText, /url\.pathname\.startsWith\('\/api\/'\)/u);
    assert.match(swText, /repopress-pending-share-v1/u);
    assert.doesNotMatch(html, /<script[^>]*katex\.min\.js/u);
    assert.match(swText, /\/katex\.min\.js/u);
    assert.equal((await fetch(origin + '/katex.min.js')).status, 200);

    // Pair and test /api/word-goal persistence
    const pairRes = await fetch(origin + '/api/pair', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', Origin: origin },
      body: JSON.stringify({ code, name: 'iPhone' })
    });
    assert.equal(pairRes.status, 200);
    const { token } = await pairRes.json();
    const api = async (route, body = {}) => {
      const r = await fetch(origin + '/api/' + route, {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json',
          Origin: origin,
          Authorization: `Bearer ${token}`,
          'X-RepoPress-Tab': tabKey('tab-mobile')
        },
        body: JSON.stringify(body)
      });
      return { status: r.status, json: await r.json() };
    };

    const listed = await api('list', {});
    const docID = listed.json.drafts[0].id;
    assert.equal((await api('word-goal', { id: docID, wordGoal: 1500 })).status, 200);
    assert.equal((await api('open', { id: docID })).json.wordGoal, 1500);
    assert.equal((await api('word-goal', { id: docID, wordGoal: 0 })).status, 200);
    assert.equal((await api('open', { id: docID })).json.wordGoal, undefined);

    // Build minimal valid 16kHz mono PCM WAV header (passes isSpeechWAV directly without ffmpeg)
    const wav = Buffer.alloc(64);
    wav.write('RIFF', 0, 'ascii');
    wav.writeUInt32LE(56, 4);
    wav.write('WAVE', 8, 'ascii');
    wav.write('fmt ', 12, 'ascii');
    wav.writeUInt32LE(16, 16);
    wav.writeUInt16LE(1, 20); // PCM
    wav.writeUInt16LE(1, 22); // mono
    wav.writeUInt32LE(16000, 24); // 16kHz
    wav.writeUInt32LE(32000, 28);
    wav.writeUInt16LE(2, 32);
    wav.writeUInt16LE(16, 34); // 16-bit
    wav.write('data', 36, 'ascii');
    wav.writeUInt32LE(20, 40);

    const unconfirmed = await api('library/voice-note', { data: wav.toString('base64'), confirmed: false });
    assert.equal(unconfirmed.status, 400);

    const transcriptOnly = await api('library/voice-note', { data: wav.toString('base64'), confirmed: true, createNote: false });
    assert.equal(transcriptOnly.status, 200);
    assert.equal(transcriptOnly.json.created, false);
    assert.match(transcriptOnly.json.plainText, /灵感来自地铁语音速记/u);

    const createdNote = await api('library/voice-note', {
      data: wav.toString('base64'),
      confirmed: true,
      createNote: true,
      title: '地铁灵感',
      tags: ['语音', '灵感']
    });
    assert.equal(createdNote.status, 200);
    assert.equal(createdNote.json.created, true);
    assert.ok(createdNote.json.id);
    const openedNote = await api('library/open', { id: createdNote.json.id });
    assert.equal(openedNote.json.title, '地铁灵感');
    assert.match(openedNote.json.body, /灵感来自地铁语音速记/u);
  } finally {
    await app.close();
    await rm(root, { recursive: true, force: true });
  }
});

test('Wave 2 NAS parity: partial version restore, unpublish/slug impact & aliases rewrite, rich-text copy', async () => {
  const root = await mkdtemp(join(tmpdir(), 'repopress-wave2-writing-'));
  const siteDir = join(root, 'site');
  const dataDir = join(root, 'data');
  await mkdir(join(siteDir, 'content', 'posts'), { recursive: true });
  await mkdir(dataDir, { recursive: true });

  await writeFile(
    join(siteDir, 'content', 'posts', 'guide.md'),
    '---\ntitle: Original Guide\nslug: old-guide\nsummary: Original summary\ntags:\n  - alpha\n---\n\nFirst block v1.\n\nMiddle unchanged.\n\nSecond block v1.\n'
  );
  await writeFile(
    join(siteDir, 'content', 'posts', 'referrer.md'),
    '---\ntitle: Referrer Post\n---\n\nSee [Guide](/posts/old-guide/) and [[Original Guide]].\n\n```md\n[Keep Code](/posts/old-guide/)\n```\n'
  );

  const cfg = buildRepoConfig({ repoPath: siteDir, siteName: 'Wave2 Writing', dataDir, port: 0 });
  cfg.edition = 'nas';
  const app = createWorkbenchServer({ config: cfg });
  await new Promise(resolve => app.listen(0, '127.0.0.1').once('listening', resolve));
  try {
    const port = app.server.address().port;
    const origin = `http://127.0.0.1:${port}`;
    const pairLink = app.issuePairingLink();
    const code = new URL(pairLink).hash.slice('#code='.length);
    const { token } = await (await fetch(origin + '/api/pair', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', Origin: origin },
      body: JSON.stringify({ code, name: 'MacBook' })
    })).json();
    const api = pairedApi(origin, token);

    const guideID = fileID('posts/guide.md');
    const refID = fileID('posts/referrer.md');

    // 1. Snapshot v1, edit both title/summary and two body hunks, then partially restore ONLY summary + hunk #0
    const openedV1 = (await api('open', { id: guideID })).json;
    const snap = (await api('snapshot', { id: guideID, version: openedV1.version, reason: 'v1' })).json;
    assert.ok(snap.id);

    const savedV2 = (await api('save', {
      id: guideID,
      version: openedV1.version,
      title: 'Updated Guide',
      summary: 'Updated summary',
      body: 'First block v2.\n\nMiddle unchanged.\n\nSecond block v2.\n'
    })).json;

    const diff = (await api('version-diff', { id: guideID, snapshot: snap.id })).json;
    assert.ok(Array.isArray(diff.hunks) && diff.hunks.length >= 2);
    assert.ok(diff.fieldChanges.some(c => c.key === 'summary'));
    assert.ok(diff.fieldChanges.some(c => c.key === 'title'));

    const stale = await api('version-partial-restore', {
      id: guideID, version: openedV1.version, snapshot: snap.id, restoreFields: ['summary'], bodyMode: 'selected', bodyHunkIndices: [0]
    });
    assert.equal(stale.status, 409);

    const partial = await api('version-partial-restore', {
      id: guideID, version: savedV2.version, snapshot: snap.id, restoreFields: ['summary'], bodyMode: 'selected', bodyHunkIndices: [0]
    });
    assert.equal(partial.status, 200);
    assert.equal(partial.json.title, 'Updated Guide'); // unselected metadata kept
    assert.equal(partial.json.summary, 'Original summary'); // selected metadata restored
    assert.match(partial.json.body, /First block v1\./u); // selected hunk 0 restored
    assert.match(partial.json.body, /Second block v2\./u); // unselected hunk 1 kept
    const versions = (await api('versions', { id: guideID })).json.versions;
    assert.ok(versions.some(v => /局部恢复前自动备份/u.test(v.reason || '')));

    // 2. Unpublish impact warning detects incoming reference
    const impact = (await api('unpublish-impact', { id: guideID })).json;
    assert.equal(impact.affectedCount, 1);
    assert.equal(impact.incoming[0].id, refID);

    // 3. Slug impact & apply writes aliases front matter and rewrites links outside code fences
    const slugImp = (await api('slug-impact', { id: guideID, slug: 'new-guide' })).json;
    assert.equal(slugImp.unchanged, false);
    assert.equal(slugImp.oldRoute, '/posts/old-guide');
    assert.equal(slugImp.newRoute, '/posts/new-guide');
    assert.equal(slugImp.impactedArticles.length, 1);

    const request = {
      id: guideID,
      version: partial.json.version,
      expected: slugImp.digest,
      slug: 'new-guide',
      addAlias: true,
      updateArticleIDs: [refID],
      confirmed: true
    };
    const refPath = join(siteDir, 'content', 'posts', 'referrer.md');
    const concurrent = await readFile(refPath, 'utf8') + '\nConcurrent edit.\n';
    await writeFile(refPath, concurrent);
    const staleSlug = await api('slug-apply', request);
    assert.equal(staleSlug.status, 409);
    assert.equal((await api('open', { id: guideID })).json.version, partial.json.version);
    assert.equal(await readFile(refPath, 'utf8'), concurrent);
    const fresh = (await api('slug-impact', { id: guideID, slug: 'new-guide' })).json;
    assert.ok(fresh.digest && fresh.digest !== slugImp.digest);
    const slugApplied = await api('slug-apply', { ...request, expected: fresh.digest });
    assert.equal(slugApplied.status, 200);
    assert.equal(slugApplied.json.aliasAdded, true);
    assert.equal(slugApplied.json.updatedReferences.length, 1);
    const updatedGuide = (await api('open', { id: guideID })).json;
    assert.equal(updatedGuide.slug, 'new-guide');
    assert.ok(updatedGuide.aliases.some(a => a.replace(/\/+$/u, '') === '/posts/old-guide'));
    const updatedRef = (await api('open', { id: refID })).json;
    assert.match(updatedRef.body, /Concurrent edit\./u);
    assert.match(updatedRef.body, /\[Guide\]\(\/posts\/new-guide\/\)/u);
    assert.match(updatedRef.body, /```md\n\[Keep Code\]\(\/posts\/old-guide\/\)\n```/u);

    // 4. WeChat & Zhihu rich-text HTML export
    const wechat = (await api('export-richtext', {
      title: '测试文章',
      body: '正文含 [外链](https://example.com/a) 与 `code`。\n\n> 引用一段',
      preset: 'wechat'
    })).json;
    assert.equal(wechat.preset, 'wechat');
    assert.equal(wechat.externalLinksCount, 1);
    assert.match(wechat.html, /参考链接/u);
    assert.match(wechat.html, /https:\/\/example\.com\/a/u);
    assert.match(wechat.html, /style="/u);

    const zhihu = renderRichTextHTML({ title: '测试', body: '看 [外链](https://example.com/b)', preset: 'zhihu' });
    assert.equal(zhihu.preset, 'zhihu');
    assert.match(zhihu.html, /<a href="https:\/\/example\.com\/b"/u);
  } finally {
    await app.close();
    await rm(root, { recursive: true, force: true });
  }
});

test('Wave 2 NAS parity: devices & HTTPS gate, scheduled backups, health suppressions, SSRF link audit, autoWebP & AI batch', async t => {
  const root = await mkdtemp(join(tmpdir(), 'repopress-wave2-ops-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  const siteDir = join(root, 'site');
  const dataDir = join(root, 'data');
  await mkdir(join(siteDir, 'content'), { recursive: true });
  await mkdir(join(siteDir, 'static', 'images'), { recursive: true });
  await mkdir(dataDir, { recursive: true });

  // Mock external target server for link audit + mock OpenAI-compatible AI server
  const receivedAIPrompts = [];
  const mockSrv = createHttpServer(async (req, res) => {
    if (req.url === '/ok') { res.writeHead(200); res.end('ok'); return; }
    if (req.url === '/missing') { res.writeHead(404); res.end('not found'); return; }
    if (req.url === '/v1/chat/completions' && req.method === 'POST') {
      const chunks = [];
      for await (const c of req) chunks.push(c);
      const body = JSON.parse(Buffer.concat(chunks).toString('utf8'));
      const userMsg = body.messages.map(m => m.content).join('\n');
      receivedAIPrompts.push(userMsg);
      if (userMsg.includes('Reply with OK.')) {
        res.writeHead(200, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({
          choices: [{ finish_reason: 'stop', message: { content: 'OK' } }],
          usage: { prompt_tokens: 5, completion_tokens: 2 }
        }));
        return;
      }
      res.writeHead(200, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({
        choices: [{
          finish_reason: 'stop',
          message: { content: JSON.stringify({ summary: '自动生成的精准摘要内容。', tags: ['NAS', '效率'] }) }
        }],
        usage: { prompt_tokens: 40, completion_tokens: 20 }
      }));
      return;
    }
    res.writeHead(404); res.end();
  });
  await once(mockSrv.listen(0, '127.0.0.1'), 'listening');
  t.after(() => new Promise(resolve => mockSrv.close(resolve)));
  const mockOrigin = `http://127.0.0.1:${mockSrv.address().port}`;

  const syntheticSecret = ['sk', 'proj', '1234567890abcdefghijklmnop'].join('-');
  await writeFile(
    join(siteDir, 'content', 'public-post.md'),
    `---\ntitle: Public Post\n---\n\nCheck [OK](${mockOrigin}/ok) and [Dead](${mockOrigin}/missing).\nContains secret ${syntheticSecret} for redaction test.\n`
  );
  await writeFile(
    join(siteDir, 'content', 'private-post.md'),
    '---\ntitle: Secret Diary\nprivate: true\n---\n\nPrivate thoughts that must stay local.\n'
  );
  // Write a config file to verify backupSchedule validation through loadConfigFile
  const siteUUID = randomUUID();
  const cfgPath = join(root, 'workbench.json');
  await writeFile(cfgPath, JSON.stringify({
    edition: 'nas',
    dataDir,
    allowWorkspaceBackup: true,
    backupSchedule: { enabled: true, intervalHours: 12, maxRetained: 2 },
    listen: { host: '127.0.0.1', port: 0 },
    sites: [{ id: siteUUID, name: 'Ops Site', repoPath: siteDir, contentDir: 'content' }],
    ai: {
      defaultProfile: 'cloud',
      profiles: [{
        id: 'cloud',
        name: 'Mock Cloud',
        provider: 'openai-compatible',
        baseURL: `${mockOrigin}/v1`,
        model: 'gpt-mock',
        isLocal: false,
        apiKeyEnv: 'REPOPRESS_WAVE2_TEST_KEY'
      }]
    }
  }));
  process.env.REPOPRESS_WAVE2_TEST_KEY = 'test-secret-api-key-never-leak';
  t.after(() => { delete process.env.REPOPRESS_WAVE2_TEST_KEY; });
  const cfg = loadConfigFile(cfgPath);
  cfg.allowLoopbackForTest = true;
  assert.deepEqual(cfg.backupSchedule, { enabled: true, intervalHours: 12, maxRetained: 2 });

  const app = createWorkbenchServer({ config: cfg, allowLoopbackFetchForTest: true });
  await new Promise(resolve => app.listen(0, '127.0.0.1').once('listening', resolve));
  t.after(() => app.close());
  {
    const port = app.server.address().port;
    const origin = `http://127.0.0.1:${port}`;
    const pairDevice = async name => {
      const code = new URL(app.issuePairingLink()).hash.slice('#code='.length);
      const r = await fetch(origin + '/api/pair', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', Origin: origin },
        body: JSON.stringify({ code, name })
      });
      return (await r.json()).token;
    };
    const tokA = await pairDevice('Device A');
    const tokB = await pairDevice('Device B');
    const apiAs = async (tok, route, body = {}) => {
      const r = await fetch(origin + '/api/' + route, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', Origin: origin, Authorization: `Bearer ${tok}` },
        body: JSON.stringify(body)
      });
      const ct = r.headers.get('content-type') || '';
      return { status: r.status, contentType: ct, json: ct.includes('json') ? await r.json() : null, bytes: ct.includes('json') ? null : Buffer.from(await r.arrayBuffer()) };
    };

    // 1. Device management UI APIs
    const devs = await apiAs(tokA, 'devices', {});
    assert.equal(devs.status, 200);
    assert.equal(devs.json.canRevoke, true);
    assert.equal(devs.json.devices.length, 2);
    const other = devs.json.devices.find(d => !d.isCurrent);
    assert.ok(other);
    const revoked = await apiAs(tokA, 'device-revoke', { id: other.id, confirmed: true });
    assert.equal(revoked.status, 200);
    assert.equal(revoked.json.revoked, 1);
    assert.equal((await apiAs(tokB, 'devices', {})).status, 401);

    // 2. Scheduled backup run, retention pruning (maxRetained = 2), list & download
    for (let i = 0; i < 3; i += 1) {
      const runRes = await apiAs(tokA, 'site/backup-run', { confirmed: true });
      assert.equal(runRes.status, 200);
      await new Promise(r => setTimeout(r, 15));
    }
    const backups = (await apiAs(tokA, 'site/backups', {})).json;
    assert.equal(backups.items.length, 2);
    assert.equal(backups.schedule.maxRetained, 2);
    const dl = await apiAs(tokA, 'site/backup-download', { filename: backups.items[0].filename, confirmed: true });
    assert.equal(dl.status, 200);
    assert.equal(dl.bytes.subarray(0, 2).toString('ascii'), 'PK');
    const badDl = await apiAs(tokA, 'site/backup-download', { filename: '../workbench.db', confirmed: true });
    assert.equal(badDl.status, 400);

    // 3. Health suppressions: non-publicRisk can be suppressed & invalidates when content changes; publicRisk rejected
    const health1 = (await apiAs(tokA, 'site/health', {})).json;
    const summaryIssue = health1.issues.find(i => i.suppressible && i.draftID === fileID('public-post.md'));
    assert.ok(summaryIssue && summaryIssue.suppressible === true && summaryIssue.fingerprint);
    const badPubRisk = await apiAs(tokA, 'site/health-suppress', {
      action: 'suppress', category: 'publicRisk', fingerprint: '0123456789abcdef01234567'
    });
    assert.equal(badPubRisk.status, 400);
    const sup = await apiAs(tokA, 'site/health-suppress', {
      action: 'suppress',
      category: summaryIssue.category,
      fingerprint: summaryIssue.fingerprint
    });
    assert.equal(sup.status, 200);
    const health2 = (await apiAs(tokA, 'site/health', {})).json;
    assert.equal(health2.issues.some(i => i.fingerprint === summaryIssue.fingerprint), false);
    assert.equal(health2.suppressedCount, 1);

    // 4. SSRF-safe external link audit
    assert.equal((await apiAs(tokA, 'site/link-audit', { checkExternal: true, confirmed: false })).status, 400);
    const audit = (await apiAs(tokA, 'site/link-audit', { checkExternal: true, confirmed: true })).json;
    assert.equal(audit.externalTotal, 2);
    assert.equal(audit.externalChecked, 2);
    assert.equal(audit.brokenExternal.length, 1);
    assert.equal(audit.brokenExternal[0].url, `${mockOrigin}/missing`);
    assert.equal(audit.brokenExternal[0].status, 404);

    // 5. Auto-WebP upload flag succeeds gracefully even when tool is absent or output is larger
    const tinyPNG = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAusB9YL8nc0AAAAASUVORK5CYII=';
    const mediaCatalog = (await apiAs(tokA, 'media/list', {})).json;
    const uploadRes = await apiAs(tokA, 'media/import', {
      directory: mediaCatalog.directories?.[0] || 'static/images',
      scope: mediaCatalog.scope,
      name: 'pixel.png',
      data: tinyPNG,
      autoWebP: true
    });
    assert.equal(uploadRes.status, 200);
    assert.ok(uploadRes.json.path);

    // 6. AI connection test + batch maintenance (private cloud guard, secret redaction, snapshot & version conflict)
    const testConn = await apiAs(tokA, 'ai/test', { grade: 'standard' });
    assert.equal(testConn.status, 200);
    assert.equal(testConn.json.ok, true);
    assert.equal(testConn.json.model, 'gpt-mock');
    assert.equal(JSON.stringify(testConn.json).includes('test-secret-api-key-never-leak'), false);

    const pubID = fileID('public-post.md');
    const privID = fileID('private-post.md');
    const batchPrev = await apiAs(tokA, 'ai/batch-preview', { task: 'seoMetadata', articleIDs: [pubID, privID] });
    assert.equal(batchPrev.status, 200);
    assert.equal(batchPrev.json.items.length, 1);
    assert.equal(batchPrev.json.items[0].id, pubID);
    assert.equal(batchPrev.json.items[0].proposedSummary, '自动生成的精准摘要内容。');
    assert.deepEqual(batchPrev.json.items[0].proposedTags, ['NAS', '效率']);
    assert.equal(batchPrev.json.skipped.length, 1);
    assert.equal(batchPrev.json.skipped[0].id, privID);
    assert.equal(batchPrev.json.skipped[0].reason, 'private-cloud-blocked');
    // Verify outbound secret was redacted before hitting mock cloud model
    assert.equal(receivedAIPrompts.some(p => p.includes(syntheticSecret)), false);

    // Apply batch maintenance
    const applied = await apiAs(tokA, 'ai/batch-apply', {
      confirmed: true,
      items: [{
        id: pubID,
        version: batchPrev.json.items[0].version,
        summary: batchPrev.json.items[0].proposedSummary,
        tags: batchPrev.json.items[0].proposedTags
      }]
    });
    assert.equal(applied.status, 200);
    assert.equal(applied.json.updated.length, 1);
    const updatedPub = (await apiAs(tokA, 'open', { id: pubID })).json;
    assert.equal(updatedPub.summary, '自动生成的精准摘要内容。');
    assert.deepEqual(updatedPub.tags, ['NAS', '效率']);

    // Stale version conflict in batch-apply is skipped cleanly
    const staleApply = await apiAs(tokA, 'ai/batch-apply', {
      confirmed: true,
      items: [{ id: pubID, version: batchPrev.json.items[0].version, summary: 'stale' }]
    });
    assert.equal(staleApply.status, 200);
    assert.equal(staleApply.json.updated.length, 0);
    assert.equal(staleApply.json.skipped[0].reason, 'version-conflict');
  }
});

test('Wave 3 NAS parity: AI terminology & internal-links review, writing stats heatmap, .rpworkspaceexchange round-trip & smart views', async t => {
  const root = await mkdtemp(join(tmpdir(), 'repopress-wave3-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  const siteDir = join(root, 'site');
  const dataDir = join(root, 'data');
  await mkdir(join(siteDir, 'content', 'posts'), { recursive: true });
  await mkdir(join(siteDir, 'static', 'images'), { recursive: true });
  await mkdir(dataDir, { recursive: true });

  const tinyPNG = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAusB9YL8nc0AAAAASUVORK5CYII=', 'base64');
  await writeFile(join(siteDir, 'static', 'images', 'diagram.png'), tinyPNG);
  await writeFile(
    join(siteDir, 'content', 'posts', 'nas-guide.md'),
    '---\ntitle: NAS Writing Guide\nslug: nas-guide\nsummary: Setup guide\ntags:\n  - NAS\n---\n\nUse repoPress studio with ![Diagram](/images/diagram.png).\n'
  );
  await writeFile(
    join(siteDir, 'content', 'posts', 'rss-notes.md'),
    '---\ntitle: RSS Workflow Notes\nslug: rss-notes\n---\n\nReading workflows and highlights.\n'
  );
  await writeFile(
    join(siteDir, 'content', 'posts', 'secret-vault.md'),
    '---\ntitle: Top Secret Vault\nslug: secret-vault\nprivate: true\n---\n\nConfidential journal.\n'
  );

  const aiPrompts = [];
  const mockAI = createHttpServer(async (req, res) => {
    if (req.url === '/v1/chat/completions' && req.method === 'POST') {
      const chunks = [];
      for await (const c of req) chunks.push(c);
      const body = JSON.parse(Buffer.concat(chunks).toString('utf8'));
      const fullPrompt = body.messages.map(m => m.content).join('\n');
      aiPrompts.push(fullPrompt);
      res.writeHead(200, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({
        choices: [{
          finish_reason: 'stop',
          message: { content: '| 原文摘录 | 所在小节 | 问题 | 建议 |\n| --- | --- | --- | --- |\n| repoPress | 正文 | 大小写不统一 | RepoPress |' }
        }],
        usage: { prompt_tokens: 30, completion_tokens: 25 }
      }));
      return;
    }
    res.writeHead(404); res.end();
  });
  await once(mockAI.listen(0, '127.0.0.1'), 'listening');
  t.after(() => new Promise(resolve => mockAI.close(resolve)));
  const mockOrigin = `http://127.0.0.1:${mockAI.address().port}`;

  const siteUUID = randomUUID();
  const cfgPath = join(root, 'workbench.json');
  await writeFile(cfgPath, JSON.stringify({
    edition: 'nas',
    dataDir,
    listen: { host: '127.0.0.1', port: 0 },
    sites: [{ id: siteUUID, name: 'Wave3 Site', repoPath: siteDir, contentDir: 'content', ssg: 'hugo' }],
    ai: {
      defaultProfile: 'cloud',
      profiles: [{
        id: 'cloud',
        name: 'Cloud Mock',
        provider: 'openai-compatible',
        baseURL: `${mockOrigin}/v1`,
        model: 'gpt-review',
        isLocal: false,
        apiKeyEnv: 'REPOPRESS_WAVE3_TEST_KEY'
      }]
    }
  }));
  process.env.REPOPRESS_WAVE3_TEST_KEY = 'wave3-secret-key';
  t.after(() => { delete process.env.REPOPRESS_WAVE3_TEST_KEY; });
  const cfg = loadConfigFile(cfgPath);
  cfg.allowLoopbackForTest = true;

  const app = createWorkbenchServer({ config: cfg, allowLoopbackFetchForTest: true });
  await new Promise(resolve => app.listen(0, '127.0.0.1').once('listening', resolve));
  t.after(() => app.close());

  const port = app.server.address().port;
  const origin = `http://127.0.0.1:${port}`;
  const code = new URL(app.issuePairingLink()).hash.slice('#code='.length);
  const { token } = await (await fetch(origin + '/api/pair', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Origin: origin },
    body: JSON.stringify({ code, name: 'Mac' })
  })).json();
  const api = pairedApi(origin, token);

  const guideID = fileID('posts/nas-guide.md');
  const secretID = fileID('posts/secret-vault.md');

  // 1. AI terminologyReview & internalLinksReview (private article excluded from target AND catalog!)
  const termRev = await api('ai/batch-preview', { task: 'terminologyReview', articleIDs: [guideID, secretID] });
  assert.equal(termRev.status, 200);
  assert.equal(termRev.json.mode, 'review');
  assert.equal(termRev.json.items.length, 1);
  assert.match(termRev.json.items[0].reviewMarkdown, /RepoPress/u);
  assert.equal(termRev.json.skipped.some(s => s.id === secretID && s.reason === 'private-cloud-blocked'), true);

  const linkRev = await api('ai/batch-preview', { task: 'internalLinksReview', articleIDs: [guideID] });
  assert.equal(linkRev.status, 200);
  assert.equal(linkRev.json.mode, 'review');
  const lastPrompt = aiPrompts[aiPrompts.length - 1];
  assert.match(lastPrompt, /RSS Workflow Notes/u);
  assert.equal(lastPrompt.includes('Top Secret Vault'), false);

  // 2. Writing stats heatmap & wordGoal tracking
  const opened = (await api('open', { id: guideID })).json;
  assert.equal((await api('word-goal', { id: guideID, wordGoal: 5 })).status, 200);
  assert.equal((await api('save', {
    id: guideID,
    version: opened.version,
    body: opened.body + '\nAdded a fresh sentence for today writing streak.\n'
  })).status, 200);
  const stats = await api('writing-stats', { days: 90 });
  assert.equal(stats.status, 200);
  assert.equal(stats.json.heatmap.length, 90);
  assert.ok(stats.json.summary.totalWords > 10);
  assert.equal(stats.json.summary.goalsSetCount, 1);
  assert.equal(stats.json.summary.goalsMetCount, 1);
  assert.ok(stats.json.summary.totalSaves >= 1);
  assert.ok(stats.json.summary.currentStreakDays >= 1);
  assert.ok(stats.json.topArticles.some(a => a.id === guideID && a.exists));

  // 3. .rpworkspaceexchange export, strict validation, diff preview & non-destructive import
  const exported = await api('site/exchange-export', { includeSite: true, includeLocal: true, includeAttachments: true });
  assert.equal(exported.status, 200);
  assert.equal(exported.json.manifest.version, 2);
  assert.equal(exported.json.manifest.format, 'com.repopress.workspace-exchange');
  assert.equal(exported.json.manifest.itemCounts.drafts, 3);
  const decoded = decodeWorkspaceExchange(exported.json.content);
  assert.equal(decoded.payload.drafts.every(d => d.origin === undefined), true);
  assert.equal(decoded.payload.profiles.every(p => p.id === p.id.toUpperCase()), true);
  assert.equal(decoded.payload.drafts.every(d => d.id === d.id.toUpperCase()), true);
  assert.equal(decoded.payload.drafts.some(d => d.slug === 'nas-guide' && d.targetWordCount === 5), true);

  for (const key of ['"payload"', '"pay\\u006coad"', '"manifest"']) {
    const duplicate = '{' + key + ':{},' + exported.json.content.trim().slice(1);
    assert.throws(() => decodeWorkspaceExchange(duplicate), /Duplicate workspace exchange field/u);
  }
  assert.throws(() => decodeWorkspaceExchange('{"a":' + '['.repeat(65) + ']'.repeat(65) + '}'), /too deep/u);
  // Tampered payload hash is rejected
  const tampered = JSON.parse(exported.json.content);
  tampered.payload.drafts[0].title = 'Tampered Title';
  assert.equal((await api('site/exchange-preview', { data: JSON.stringify(tampered) })).status, 400);

  // Preview against current site classifies identical drafts and masks private article diff
  const preview = await api('site/exchange-preview', { data: exported.json.content });
  assert.equal(preview.status, 200);
  assert.equal(preview.json.summary.total, 3);
  assert.equal(preview.json.summary.identicalCount, 3);
  assert.equal(preview.json.items.find(i => i.slug === 'secret-vault').privateMasked, true);

  const different = JSON.stringify(JSON.parse(exported.json.content), null, 2);
  assert.equal((await api('site/exchange-import', {
    data: different, previewSHA256: preview.json.previewSHA256, confirmed: true
  })).status, 409);
  assert.equal((await api('site/exchange-import', { data: exported.json.content, confirmed: true })).status, 409);

  // Import selected draft as localDraft preserves wordGoal and leaves site file intact
  const guideExchangeItem = preview.json.items.find(i => i.slug === 'nas-guide');
  assert.equal((await api('site/exchange-import', {
    data: exported.json.content,
    selectedDraftIDs: [guideExchangeItem.id],
    destination: 'localDraft',
    confirmed: false
  })).status, 400);

  const imported = await api('site/exchange-import', {
    previewSHA256: preview.json.previewSHA256,
    data: exported.json.content,
    selectedDraftIDs: [guideExchangeItem.id],
    destination: 'localDraft',
    confirmed: true
  });
  assert.equal(imported.status, 200);
  assert.equal(imported.json.imported.length, 1);
  const importedLocal = (await api('open', { id: imported.json.imported[0].id, localDraft: true })).json;
  assert.equal(importedLocal.title, 'NAS Writing Guide');
  assert.equal(importedLocal.wordGoal, 5);

  const secret = await api('site/exchange-import', {
    previewSHA256: preview.json.previewSHA256,
    data: exported.json.content, destination: 'localDraft', confirmed: true,
    selectedDraftIDs: [preview.json.items.find(i => i.slug === 'secret-vault').id]
  });
  const secretLocal = (await api('open', { id: secret.json.imported[0].id, localDraft: true })).json;
  assert.equal(secretLocal.isPrivate, true);
  const again = await api('site/exchange-export', { includeLocal: true, includeSite: false });
  assert.equal(decodeWorkspaceExchange(again.json.content).payload.drafts
    .find(d => d.title === secretLocal.title).visibility, 'private');

  // 4. RSS Smart Views CRUD round-trip
  const sv = await api('reading/smart-view-save', {
    name: 'AI 深读',
    filter: { unreadOnly: true, keyword: 'AI', days: 14 }
  });
  assert.equal(sv.status, 200);
  const readingList = (await api('reading/list', {})).json;
  assert.equal(readingList.smartViews.some(v => v.id === sv.json.id && v.name === 'AI 深读'), true);
  assert.equal((await api('reading/smart-view-remove', { id: sv.json.id })).status, 200);
  const readingListAfter = (await api('reading/list', {})).json;
  assert.equal(readingListAfter.smartViews.some(v => v.id === sv.json.id), false);
});

test('Cross-language .rpworkspaceexchange interop: Node decodes, previews and imports Swift v1 & v2 golden fixtures', async t => {
  const project = fileURLToPath(new URL('../../', import.meta.url));
  const v1Raw = await readFile(join(project, 'Tests/Fixtures/portable-workspace-v1.json'), 'utf8');
  const v2Raw = await readFile(join(project, 'Tests/Fixtures/portable-workspace-v2.json'), 'utf8');

  const v1 = decodeWorkspaceExchange(v1Raw);
  assert.equal(v1.manifest.version, 1);
  assert.equal(v1.manifest.itemCounts.profiles, 1);
  assert.equal(v1.manifest.itemCounts.drafts, 1);
  assert.equal(v1.manifest.itemCounts.attachments, 1);
  assert.equal(v1.payload.drafts[0].title, '跨设备备份示例');
  assert.equal(v1.payload.drafts[0].coverAttachmentID, v1.payload.drafts[0].attachments[0].id);

  const v2 = decodeWorkspaceExchange(v2Raw);
  // v3 may use the exact serialized payload when numeric presentation differs.
  const rawPayload = JSON.stringify(v2.payload, null, 1);
  const manifest = { ...v2.manifest, version: 3, payloadSHA256: createHash('sha256').update(rawPayload).digest('hex') };
  const v3Text = '{"pay\\u006coad":' + rawPayload + ',"manifest":' + JSON.stringify(manifest) + '}';
  assert.deepEqual(decodeWorkspaceExchange(v3Text).payload, v2.payload);
  assert.throws(() => decodeWorkspaceExchange(v3Text.slice(0, -1) + ',"payload":{}}'), /Duplicate/u);
  assert.throws(() => decodeWorkspaceExchange(v3Text.replace('跨设备备份示例', '内容已变更')), /integrity/u);
  assert.throws(() => decodeWorkspaceExchange(Buffer.from([0x7b, 0xff, 0x7d])), /UTF-8/u);
  assert.equal(v2.manifest.version, 2);
  assert.equal(
    v2.manifest.payloadSHA256,
    'b3771e7dd2e14aeaffe2f86e3cee9f985d4213f9bc395463a2efe06660084297'
  );
  assert.equal(v2.payload.drafts[0].origin?.platform, 'macos');
  assert.equal(v2.payload.drafts[0].sourceDraft, false);
  assert.equal(v2.payload.drafts[0].targetWordCount, 2400);
  assert.equal(v2.payload.drafts[0].frontMatter?.sourceSiteKind, 'zola');
  assert.equal(v2.payload.drafts[0].customFrontMatterPresetFields?.toc, 'true');
  assert.equal(v2.payload.drafts[0].attachments[0].caption, '跨端黄金样例');

  // Preview and import Swift v2 fixture into an isolated NAS workbench instance
  const root = await mkdtemp(join(tmpdir(), 'repopress-swift-interop-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  const siteDir = join(root, 'site');
  const dataDir = join(root, 'data');
  await mkdir(join(siteDir, 'content', 'posts'), { recursive: true });
  await mkdir(join(siteDir, 'static', 'images'), { recursive: true });
  await mkdir(dataDir, { recursive: true });
  await writeFile(join(siteDir, 'hugo.toml'), 'title = "Interop Site"\n');

  const cfgPath = join(root, 'workbench.json');
  await writeFile(cfgPath, JSON.stringify({
    edition: 'nas',
    dataDir,
    listen: { host: '127.0.0.1', port: 0 },
    sites: [{ id: randomUUID(), name: 'Interop Site', repoPath: siteDir, contentDir: 'content', ssg: 'hugo' }]
  }));
  const cfg = loadConfigFile(cfgPath);
  const app = createWorkbenchServer({ config: cfg });
  await new Promise(resolve => app.listen(0, '127.0.0.1').once('listening', resolve));
  t.after(() => app.close());

  const origin = `http://127.0.0.1:${app.server.address().port}`;
  const code = new URL(app.issuePairingLink()).hash.slice('#code='.length);
  const { token } = await (await fetch(origin + '/api/pair', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Origin: origin },
    body: JSON.stringify({ code, name: 'InteropTester' })
  })).json();
  const api = pairedApi(origin, token);

  const preview = await api('site/exchange-preview', { data: v2Raw });
  assert.equal(preview.status, 200);
  assert.equal(preview.json.summary.total, 1);
  assert.equal(preview.json.summary.newCount, 1);
  assert.equal(preview.json.summary.attachmentCount, 1);
  assert.equal(preview.json.items[0].targetWordCount, 2400);

  const imported = await api('site/exchange-import', {
    previewSHA256: preview.json.previewSHA256,
    data: v2Raw,
    selectedDraftIDs: [v2.payload.drafts[0].id],
    destination: 'siteDraft',
    confirmed: true
  });
  assert.equal(imported.status, 200);
  assert.equal(imported.json.imported.length, 1);
  assert.equal(imported.json.attachmentsWritten, 1);

  const opened = (await api('open', { id: imported.json.imported[0].id })).json;
  assert.equal(opened.title, '跨设备备份示例');
  assert.equal(opened.slug, 'portable-backup-example');
  assert.equal(opened.siteDraft, true);
  assert.equal(opened.wordGoal, 2400);
  assert.deepEqual(opened.tags, ['备份', '示例']);
  assert.deepEqual(opened.categories, ['产品']);
  assert.deepEqual(opened.authors, ['RepoPress 用户']);
  assert.match(opened.body, /你好，跨设备世界/u);

  const media = (await api('media/list', {})).json;
  assert.equal(media.images.some(item => String(item.path || item.name || '').includes('cover')), true);
});

test('IPv6 loopback origins and pinned streaming provider responses', async t => {
  const { isLoopbackHost } = await import('../../Sources/RepoPressWorkbenchServer/config.mjs');
  assert.equal(isLoopbackHost(new URL('http://[::1]:9876').hostname), true);
  assert.equal(isLoopbackHost('[::2]'), false);
  const server = createHttpServer((req, res) => {
    if (req.url === '/redirect') return res.writeHead(307, { location: '/events' }).end();
    res.writeHead(200, { 'content-type': 'text/event-stream' });
    res.write('data: first\n\n');
    res.end('data: second\n\n');
  });
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  t.after(() => server.close());
  const ai = new AIService(null, { allowLoopbackForTest: true });
  const post = path => ai.postToProfile({ isLocal: false }, 'http://localhost:' + server.address().port + path, {}, {});
  const response = await post('/events');
  assert.equal(await response.text(), 'data: first\n\ndata: second\n\n');
  await assert.rejects(post('/redirect'), { status: 502 });
});

test('pairing failures are bounded by peer and by a global window', async () => {
  const { AuthStore } = await import('../../Sources/RepoPressWorkbenchServer/auth-store.mjs');
  let time = 0;
  const store = new AuthStore({ now: () => time });
  const origin = 'https://studio.example.test';
  const attempt = peer => store.pair({ origin, peer, code: 'invalid' });
  for (let i = 0; i < 20; i++) assert.throws(() => attempt('a'), { status: 401 });
  assert.throws(() => attempt('a'), { status: 429 });
  const { code } = store.issuePairing({ origin });
  assert.ok(store.pair({ origin, code, peer: 'b' }).token);
  for (let i = 0; i < 180; i++) assert.throws(() => attempt(String(i)), { status: 401 });
  assert.throws(() => attempt('fresh'), { status: 429 });
  time = 60001;
  assert.throws(() => attempt('a'), { status: 401 });
});

test('shared SVG examples', async () => {
  const cases = JSON.parse(await readFile(new URL('../Fixtures/browser-static-svg.json', import.meta.url)));
  for (const item of cases) {
    const check = () => validateStaticSVG(Buffer.from(item.svg));
    if (item.valid) assert.doesNotThrow(check);
    else assert.throws(check, { status: 422 });
  }
});

test('Git local configuration policy declines named drivers and includes before operations', async t => {
  const { git, service } = await publicationWorkspace(t);
  git('config', 'filter.fixture.clean', 'fixture');
  assert.ok((await service.inspectGitConfigSafety()).length);
  await assert.rejects(service.runGit(['status', '--porcelain']), { status: 409 });
  git('config', '--unset', 'filter.fixture.clean');
  git('config', 'include.path', 'unused-fixture');
  await assert.rejects(service.runGit(['status', '--porcelain']), { status: 409 });
});

test('AI upstream HTTP error bodies never cross the provider boundary', async t => {
  const service = new AIService({ profiles: [] });
  t.mock.method(service, 'postToProfile', async () => new Response('private-provider-message', { status: 403 }));
  for (const provider of ['openai-compatible', 'anthropic', 'gemini']) {
    const profile = { provider, isLocal: true, model: 'fixture', baseURL: 'https://fixture.invalid' };
    await assert.rejects(service.invokeProvider({ profile, messages: [{ role: 'user', content: 'ok' }] }),
      error => error.status === 502 && error.message.includes('403') && !error.message.includes('private-provider-message'));
  }
});

test('reading URL policy keeps citations and exports safe for legacy entries', async () => {
  const { readingArticleURL, readingMarkdownReference } = await import('../../Sources/RepoPressWorkbenchServer/reading-extensions.mjs');
  for (const url of ['javascript:void(0)', 'data:text/plain,fixture', 'https://user@host.example/a', '/relative']) {
    assert.equal(readingArticleURL(url), '');
    assert.equal(readingMarkdownReference('label', url), 'label');
  }
  assert.equal(readingMarkdownReference('[a]', 'https://host.example/a(b)'),
    '[\\[a\\]](https://host.example/a%28b%29)');
});

test('markdown preview bounds unfinished links, images, wiki labels and emphasis on a long line', () => {
  const longLine = '[[!['.repeat(131072) + ' [a](u'.repeat(65000) + ' **x'.repeat(32000);
  const start = performance.now();
  const result = renderMarkdownPreview(longLine);
  assert.ok(result.html.includes('[[!['));
  assert.ok(performance.now() - start < 2000, 'Long unfinished inline markup took too long');
  const ordinary = renderMarkdownPreview('[[/site]] [[//example.org]] [link](https://[::1]/a "title") **strong** ![photo](ok.jpg)');
  assert.doesNotMatch(ordinary.html, /href="\/\//u);
  assert.match(ordinary.html, /href="\/site"/u);
  assert.match(ordinary.html, /<strong>strong<\/strong>/u);
  assert.ok(ordinary.html.includes('href="https://[::1]/a" title="title"'));
  assert.ok(ordinary.html.includes('src="ok.jpg"'));
});
