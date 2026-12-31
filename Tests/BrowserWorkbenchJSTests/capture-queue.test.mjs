import assert from 'node:assert/strict';
import { webcrypto } from 'node:crypto';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import { runInNewContext } from 'node:vm';

const script = readFileSync(new URL('../../Sources/PersonalSitePublisherMac/Resources/workbench-flow.js', import.meta.url), 'utf8');
const offline = readFileSync(new URL('../../Sources/PersonalSitePublisherMac/Resources/workbench-offline.js', import.meta.url), 'utf8');
const prefix = 'repopress.offlineCaptureQueue.';
const workspace = 'a'.repeat(64);
const scope = JSON.stringify(['site', workspace, 'CCCCCCCC']);
const oldScope = JSON.stringify(['site', workspace, 'BBBBBBBB']);
function environment() {
  const storage = new Map();
  let revision = 0, active = true, readOnly = false;
  const fence = { active: () => active, capture() { const start = revision; return () => start === revision && active; } };
  const localStorage = {
    getItem: key => storage.get(key),
    setItem(key, value) { if (readOnly) throw new Error('Quota'); storage.set(key, value); },
    removeItem(key) { if (readOnly) throw new Error('Quota'); storage.delete(key); }
  };
  function tab(api) {
    const host = { module: {}, window: { RepoPressPairingFence: fence }, localStorage,
      navigator: { onLine: true }, crypto: webcrypto };
    runInNewContext(offline, host);
    runInNewContext(script, host);
    return host.module.exports.captureQueue({ api, scope: () => scope, session: () => 'session',
      state: () => ({ site: 'site' }), recoveryScope: () => workspace,
      nas: true, ui: key => key, notice() {} });
  }
  return { tab, storage, revoke() { active = false; revision++; }, pair() { active = true; revision++; },
    readOnly(value) { readOnly = value; } };
}

test('first send, lost response, quota failure and concurrent capture flushes share one operation', async () => {
  const e = environment(), requests = [];
  let release;
  const wait = new Promise(resolve => { release = resolve; });
  const api = async (path, payload) => {
    assert.equal(path, 'library/create');
    requests.push(JSON.stringify(payload));
    if (requests.length === 1) throw new Error('Lost response');
    if (requests.length > 2) await wait;
    return { id: 'note' };
  };
  const a = e.tab(api), b = e.tab(api);
  const data = { title: 'Field', body: 'Sample', folderID: null, tags: ['t'], mode: 'note', url: '' };
  const request = a.prepare(data);
  assert.ok(request.operationID);
  assert.equal(a.prepare(data, request).operationID, request.operationID);
  assert.notEqual(a.prepare({ ...data, body: 'Changed' }, request).operationID, request.operationID);
  await assert.rejects(a.create(request), /Lost response/);
  assert.equal(a.enqueue(request), true);
  e.readOnly(true);
  await a.flush();
  assert.equal(b.list().length, 1);
  e.readOnly(false);
  const both = Promise.all([a.flush(), b.flush()]);
  assert.equal(requests.length, 4);
  assert.equal(new Set(requests).size, 1);
  assert.equal(JSON.parse(requests[0]).operationID, request.operationID);
  assert.ok(a.enqueue({ title: 'Added in flight' }));
  release();
  await both;
  assert.deepEqual(Array.from(a.list(), row => row.title), ['Added in flight']);
});

test('legacy capture migration persists before sending and re-pair recovery preserves identity', async () => {
  const e = environment(), requests = [];
  const row = { uid: '0.13579', title: 'Legacy', body: 'Contents', savedAt: 7 };
  const key = prefix + scope, old = prefix + oldScope;
  e.storage.set(key, JSON.stringify([row, { title: 'No uid', savedAt: 6 }]));
  const queue = e.tab(async (_, payload) => {
    requests.push(payload.operationID);
    throw Object.assign(new Error('Rejected'), { status: 409 });
  });
  e.readOnly(true);
  await queue.flush();
  assert.equal(requests.length, 0);
  e.readOnly(false);
  await queue.flush();
  await queue.flush();
  assert.equal(requests.length, 4);
  assert.deepEqual(requests.slice(0, 2), requests.slice(2));
  assert.ok(requests.every(Boolean));
  assert.notEqual(requests[0], requests[1]);
  assert.equal(queue.list()[0].uid, row.uid);
  e.storage.set(old, JSON.stringify([row]));
  assert.equal(queue.recover(old, row), true);
  assert.equal(queue.list().length, 2);
  assert.equal(e.storage.has(old), false);
  e.storage.set(old, JSON.stringify([{ ...row, body: 'different' }]));
  assert.equal(queue.recover(old, { ...row, body: 'different' }), false);
  assert.equal(e.storage.has(old), true);
  assert.equal(requests.length, 4);
});

test('pairing revocation invalidates an in-flight flush even after another session starts', async () => {
  const e = environment();
  let complete;
  const queue = e.tab(() => new Promise(resolve => { complete = resolve; }));
  assert.ok(queue.enqueue({ title: 'Private' }));
  const pending = queue.flush();
  e.revoke();
  assert.equal(queue.enqueue({ title: 'Later' }), false);
  e.pair();
  complete({ id: 'note' });
  await pending;
  assert.equal(queue.list().length, 1);
});

test('capture recovery checks device ownership and keeps identical legacy entries separate', () => {
  const e = environment(), old = prefix + oldScope;
  const queue = e.tab(() => assert.fail('migration must not submit'));
  const row = { title: 'Two intentional copies', body: 'Text', savedAt: 12 };
  for (const key of [prefix + scope, prefix + 'invalid', prefix + JSON.stringify(['other', workspace, 'BBBBBBBB']),
    prefix + JSON.stringify(['site', 'b'.repeat(64), 'BBBBBBBB'])]) {
    e.storage.set(key, JSON.stringify([row]));
    assert.equal(queue.recover(key, row), false);
    assert.equal(e.storage.get(key), JSON.stringify([row]));
    e.storage.delete(key);
  }
  e.storage.set(old, JSON.stringify([row, row]));
  e.storage.set(prefix + scope, 'unreadable queue');
  assert.equal(queue.recover(old, row), false);
  assert.equal(e.storage.get(prefix + scope), 'unreadable queue');
  e.storage.delete(prefix + scope);
  assert.ok(queue.recover(old, row));
  const [second] = JSON.parse(e.storage.get(old));
  assert.ok(queue.recover(old, second));
  assert.equal(queue.list().length, 2);
  assert.notEqual(queue.list()[0].operationID, queue.list()[1].operationID);
  assert.equal(e.storage.has(old), false);
});

const app = readFileSync(new URL('../../Sources/PersonalSitePublisherMac/Resources/workbench.js', import.meta.url), 'utf8');
const captureUI = app.slice(app.indexOf('  async function readPendingSharedCapture('),
  app.indexOf('  async function loadInitialWorkspace('));
function captureDialog(api, options = {}) {
  const e = environment(), queue = e.tab(api), nodes = [], listeners = new Map();
  let current = true;
  const host = {
    window: {
      addEventListener(name, fn) { listeners.set(name, fn); }, removeEventListener(name) { listeners.delete(name); },
      RepoPressPairingFence: { capture: () => () => current }
    },
    document: { body: { append() {} }, createElement(tag) {
      const element = { tag, value: '', setAttribute() {}, append() {}, focus() {},
        showModal() { this.open = true; }, close() { this.open = false; this.onclose(); }, remove() { this.removed = true; } };
      nodes.push(element);
      return element;
    } },
    token: 'session', workbenchIsNAS: true, online: true, navigator: { onLine: true },
    URLSearchParams, Option: class {}, history: { replaceState() {} }, clearInterval,
    location: { pathname: '/capture', search: '?title=Title&text=Body' },
    flow: { capture: queue }, ui: key => key, $: () => null, notice() {}, localVisibilityScope: () => scope,
    areas: { select: async () => { throw new Error('Navigation failed'); } },
    api, ...options
  };
  runInNewContext(captureUI, host);
  return {
    queue, nodes, open: () => host.openCapture(), save: () => nodes.find(node => node.textContent === '保存笔记').onclick(),
    disconnect() { current = false; e.revoke(); listeners.get('workbench-disconnect')?.({ detail: { explicit: true } }); }
  };
}

test('capture dialog freezes one request before the first POST and never retries a navigation failure', async () => {
  const posts = [];
  const api = async (path, payload) => {
    if (path === 'library/collections') return {};
    assert.equal(path, 'library/create');
    posts.push(JSON.stringify(payload));
    if (posts.length === 1) throw new Error('Reply lost');
    return { id: 'note' };
  };
  const first = captureDialog(api);
  await first.open();
  await first.save();
  assert.equal(JSON.parse(posts[0]).operationID, first.queue.list()[0].operationID);
  assert.ok(first.queue.list()[0].operationID);
  await first.queue.flush();
  assert.equal(posts[0], posts[1]);
  const next = captureDialog(api);
  await next.open();
  await next.save();
  assert.notEqual(JSON.parse(posts[2]).operationID, JSON.parse(posts[0]).operationID);
  assert.equal(next.queue.list().length, 0);
});

test('capture dialog does not reopen or enqueue a late response following explicit logout', async () => {
  let reject;
  const dialog = captureDialog(async path => path === 'library/collections' ? {} :
    new Promise((_, fail) => { reject = fail; }));
  await dialog.open();
  const saving = dialog.save();
  dialog.disconnect();
  reject(new Error('Reply lost'));
  await saving;
  assert.ok(dialog.nodes.find(node => node.tag === 'dialog').removed);
  assert.equal(dialog.queue.list().length, 0);

  let release, deleted = false;
  const payload = new Promise(resolve => { release = resolve; });
  const share = captureDialog(async () => ({}), {
    location: { pathname: '/capture', search: '?shared=1' },
    caches: { open: async () => ({ match: async () => ({ json: () => payload }), delete() { deleted = true; } }) }
  });
  const opening = share.open();
  await new Promise(resolve => setImmediate(resolve));
  share.disconnect();
  release({ title: 'Old private share' });
  await opening;
  assert.equal(deleted, false);
  assert.equal(share.nodes.length, 0);
});
