import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { createRequire } from 'node:module';
import { runInNewContext } from 'node:vm';

const require = createRequire(import.meta.url);
const ROOT = path.resolve(import.meta.dirname, '..', '..');
const RESOURCES_DIR = path.join(ROOT, 'Sources', 'PersonalSitePublisherMac', 'Resources');
const SERVER_SWIFT = path.join(ROOT, 'Sources', 'PersonalSitePublisherMac', 'Support', 'BrowserWorkbenchServer.swift');

const Core = require(path.join(RESOURCES_DIR, 'workbench-core.js'));
const UI = require(path.join(RESOURCES_DIR, 'workbench-ui.js'));
const Transport = require(path.join(RESOURCES_DIR, 'workbench-transport.js'));
const Recovery = require(path.join(RESOURCES_DIR, 'workbench-recovery.js'));
const Publish = require(path.join(RESOURCES_DIR, 'workbench-publish.js'));
const Search = require(path.join(RESOURCES_DIR, 'workbench-search.js'));

test('NAS pairing and save messages identify the host in both languages', () => {
  const source = fs.readFileSync(path.join(RESOURCES_DIR, 'workbench-areas.js'), 'utf8');
  const translations = require(path.join(RESOURCES_DIR, 'workbench-en.json'));
  for (const language of ['zh-Hans', 'en']) {
    const context = vm.createContext({
      navigator: { language }, window: { RepoPressEnglish: translations },
      NodeFilter: { SHOW_TEXT: 4 },
      document: {
        documentElement: { dataset: { workbenchHost: 'linux', workbenchMode: 'full', workbenchEdition: 'nas' } },
        getElementById: () => ({}), createTreeWalker: () => ({ nextNode: () => null }), querySelectorAll: () => []
      }
    });
    vm.runInContext(source, context);
    assert.match(context.ui('当前为 Mac 已保存版本'), /NAS/u);
    assert.match(context.ui('从 Mac 菜单栏打开设备配对链接，或在这里输入配对码。'),
      language === 'en' ? /NAS container terminal/u : /NAS 容器终端/u);
    assert.equal(context.ui('工作台 · RepoPress Studio'), 'RepoPress NAS');
  }
});

test('the paired editor leaves event binding to its configured writing instance', () => {
  const html = fs.readFileSync(path.join(RESOURCES_DIR, 'workbench.html'), 'utf8');
  const mode = html.match(/<body\b[^>]*data-writing-connect="([^"]+)"/)?.[1];
  const source = fs.readFileSync(path.join(RESOURCES_DIR, 'workbench-writing.js'), 'utf8');

  function startBeforeWorkbench(connect) {
    const lookups = [];
    const document = {
      readyState: 'interactive',
      body: {dataset: {writingConnect: connect}},
      querySelector() { return null; },
      getElementById(id) { lookups.push(id); return null; }
    };
    vm.runInNewContext(source, {window: {}, document, setTimeout: callback => callback()});
    return lookups;
  }
  assert.deepEqual(startBeforeWorkbench(mode), []);
  assert.deepEqual(startBeforeWorkbench(undefined), ['body']);
});

// Lightweight DOM test double for unit-testing pure UI rendering functions without a browser.
function createFakeDocument() {
  class FakeClassList {
    constructor(el) { this.el = el; this.set = new Set(); }
    toggle(name, force) {
      const add = force === undefined ? !this.set.has(name) : Boolean(force);
      if (add) this.set.add(name); else this.set.delete(name);
      this.el.className = Array.from(this.set).join(' ');
    }
    contains(name) { return this.set.has(name); }
  }
  class FakeElement {
    constructor(tag) {
      this.tagName = tag.toUpperCase();
      this.localName = tag.toLowerCase();
      this.children = [];
      this.textContent = '';
      this.hidden = false;
      this.className = '';
      this.classList = new FakeClassList(this);
    }
    append(...nodes) { this.children.push(...nodes); }
    replaceChildren(...nodes) { this.children = [...nodes]; }
    flattenText() {
      if (this.children.length === 0) return this.textContent;
      return this.children.map(c => (typeof c === 'string' ? c : c.flattenText())).join('');
    }
  }
  return {
    documentElement: { lang: 'zh-Hans' },
    createElement: tag => new FakeElement(tag)
  };
}

function createFakeStorage(shouldThrow = false) {
  const data = Object.create(null);
  return new Proxy(data, {
    get(target, prop) {
      if (prop === 'getItem') return key => {
        if (shouldThrow) throw new Error('storage blocked');
        return Object.prototype.hasOwnProperty.call(target, key) ? target[key] : null;
      };
      if (prop === 'setItem') return (key, value) => {
        if (shouldThrow) throw new Error('quota exceeded');
        target[key] = String(value);
      };
      if (prop === 'removeItem') return key => {
        if (shouldThrow) throw new Error('storage blocked');
        delete target[key];
      };
      return target[prop];
    }
  });
}

test('Static checks: all workbench*.js files pass node --check and avoid unsafe sinks', () => {
  const jsFiles = fs.readdirSync(RESOURCES_DIR)
    .filter(name => /^workbench.*\.js$/.test(name))
    .sort();
  assert.ok(jsFiles.length >= 8, 'expected workbench JS files');
  const forbidden = [
    { name: 'eval', pattern: /\beval\s*\(/ },
    { name: 'new Function', pattern: /\bnew\s+Function\s*\(/ },
    { name: 'document.write', pattern: /\bdocument\.write\s*\(/ },
  ];
  for (const name of jsFiles) {
    const fullPath = path.join(RESOURCES_DIR, name);
    execFileSync(process.execPath, ['--check', fullPath], { stdio: 'pipe' });
    const source = fs.readFileSync(fullPath, 'utf8');
    for (const rule of forbidden) {
      assert.equal(rule.pattern.test(source), false, `${name} contains forbidden ${rule.name}`);
    }
  }
});

test('Static checks: workbench.html scripts match disk files, server registration, and unique IDs', () => {
  const html = fs.readFileSync(path.join(RESOURCES_DIR, 'workbench.html'), 'utf8');
  const serverSwift = fs.readFileSync(SERVER_SWIFT, 'utf8');
  const scriptSrcs = [...html.matchAll(/<script\s+defer\s+src="\/([^"]+)"/g)].map(m => m[1]);
  for (const dep of [
    'workbench-core.js', 'workbench-ui.js', 'workbench-transport.js',
    'workbench-recovery.js', 'workbench-publish.js', 'workbench-search.js'
  ]) {
    assert.ok(scriptSrcs.includes(dep), `missing ${dep} in workbench.html`);
    assert.ok(
      scriptSrcs.indexOf(dep) < scriptSrcs.indexOf('workbench.js'),
      `${dep} must load before workbench.js`
    );
  }
  assert.ok(scriptSrcs.includes('workbench.js'));

  const findResource = filename => {
    const stack = [RESOURCES_DIR];
    while (stack.length) {
      const dir = stack.pop();
      for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
        const full = path.join(dir, entry.name);
        if (entry.isDirectory()) stack.push(full);
        else if (entry.name === filename) return full;
      }
    }
    return null;
  };

  for (const src of scriptSrcs) {
    if (src === 'workbench-locale.js') {
      assert.ok(serverSwift.includes('"/workbench-locale.js"'));
      continue;
    }
    assert.ok(findResource(src), `missing asset ${src}`);
    if (src.startsWith('workbench')) {
      const stem = src.replace(/\.js$/, '');
      assert.ok(serverSwift.includes(`"${stem}"`), `BrowserWorkbenchServer.swift missing ${stem}`);
    }
  }

  const ids = [...html.matchAll(/\bid="([^"]+)"/g)].map(m => m[1]);
  const seen = new Set();
  for (const id of ids) {
    assert.equal(seen.has(id), false, `duplicate HTML id="${id}" in workbench.html`);
    seen.add(id);
  }
});

test('Static checks: all ui("...") keys in workbench*.js exist in workbench-en.json', () => {
  const dict = JSON.parse(fs.readFileSync(path.join(RESOURCES_DIR, 'workbench-en.json'), 'utf8'));
  const jsFiles = fs.readdirSync(RESOURCES_DIR).filter(name => /^workbench.*\.js$/.test(name));
  const missing = [];
  for (const name of jsFiles) {
    const source = fs.readFileSync(path.join(RESOURCES_DIR, name), 'utf8');
    for (const match of source.matchAll(/\bui\(\s*(["'])((?:\\.|(?!\1).)*)\1\s*\)/g)) {
      const raw = match[2].replace(/\\'/g, "'").replace(/(?<!\\)"/g, '\\"');
      const key = JSON.parse('"' + raw + '"');
      if (!Object.prototype.hasOwnProperty.call(dict, key)) {
        missing.push(`${name}: ${key}`);
      }
    }
  }
  assert.deepEqual(missing, []);
});

test('Writing module uses the embed bridge or delayed workbench owner for outline clicks', async () => {
  const source = fs.readFileSync(path.join(RESOURCES_DIR, 'workbench-writing.js'), 'utf8');
  for (const fullWorkbench of [false, true]) {
    const element = () => Object.assign(new EventTarget(), { dataset: {} });
    const nodes = {
      body: Object.assign(element(), { value: 'Unsubmitted text' }),
      formatBar: element(), tableToolbar: element(), 'show-outline': element(),
      'outline-list': { replaceChildren() {} },
      'outline-dialog': { showModal() { this.open = true; } }
    };
    const document = Object.assign(new EventTarget(), {
      readyState: 'interactive', documentElement: { dataset: {} },
      getElementById: id => nodes[id] ?? null,
      querySelector: selector => fullWorkbench && selector === 'script[src="/workbench.js"]' ? {} : null,
      querySelectorAll: () => []
    });
    const calls = [];
    const record = (route, payload) => {
      calls.push([route, payload.id, payload.body]);
      return { headings: [] };
    };
    const window = Object.assign(new EventTarget(), {
      workbenchBridge: { getCurrentDraft: () => ({ id: 'embed' }), api: record }
    });
    runInNewContext(source, { window, document, workbenchSourceOnly: true, TextEncoder, setTimeout });
    await new Promise(resolve => setTimeout(resolve, 0));
    if (fullWorkbench) {
      window.RepoPressWriting.connect({
        getDocument: () => ({ id: 'owner', body: nodes.body.value }),
        api: (route, payload) => record('owner/' + route, payload)
      });
    }
    nodes['show-outline'].dispatchEvent(new Event('click'));
    assert.deepEqual(calls, [[fullWorkbench ? 'owner/outline' : 'outline', fullWorkbench ? 'owner' : 'embed', 'Unsubmitted text']]);
  }
});

test('Core: createSessionStore caches in memory and tracks failed writes', () => {
  const okStorage = createFakeStorage(false);
  const store = Core.createSessionStore(okStorage);
  assert.equal(store.stored('k'), null);
  store.remember('k', 'v1');
  assert.equal(store.stored('k'), 'v1');
  assert.equal(okStorage.getItem('k'), 'v1');
  store.remember('k', null);
  assert.equal(store.stored('k'), null);
  assert.equal(okStorage.getItem('k'), null);

  const failingStorage = createFakeStorage(true);
  const failStore = Core.createSessionStore(failingStorage);
  failStore.remember('k2', 'val');
  assert.equal(failStore.stored('k2'), 'val');
  assert.equal(failStore.failedWrites.has('k2'), true);
});

test('Core: stashDiffersFromServer and createStash manage multi-window offline copies', async () => {
  const serverDoc = {
    body: 'Hello', title: 'T', summary: 'S', slug: 's', date: '', coverAttachmentID: '',
    siteDraft: false, tags: ['swift'], categories: ['dev'], authors: ['Ada']
  };
  assert.equal(Core.stashDiffersFromServer(null, serverDoc), false);
  assert.equal(Core.stashDiffersFromServer({ body: 'Hello', title: 'T', tags: ['swift'] }, serverDoc), false);
  assert.equal(Core.stashDiffersFromServer({ bodyMarkdown: 'Changed' }, serverDoc), true);
  assert.equal(Core.stashDiffersFromServer({ body: 'Hello', tags: ['swift', 'mac'] }, serverDoc), true);
  assert.equal(Core.stashDiffersFromServer({ body: 'Hello', slug: 'ignored' }, { ...serverDoc, slug: null }), false);

  const fakeLocal = createFakeStorage(false);
  const stash = Core.createStash({ localStorage: fakeLocal, indexedDB: undefined });
  await stash.put({ draftId: 'doc-1:winA', body: 'Older', savedAt: 100 });
  await stash.put({ draftId: 'doc-1:winB', body: 'Newer', savedAt: 200 });
  await stash.put({ draftId: 'doc-2:winA', body: 'Other', savedAt: 300 });

  const all = await stash.copies('doc-1');
  assert.equal(all.length, 2);
  assert.equal(all[0].body, 'Newer');
  const latest = await stash.get('doc-1');
  assert.equal(latest.draftId, 'doc-1');
  assert.equal(latest.bodyMarkdown, 'Newer');

  // Remove only succeeds if savedAt matches and content matches savedCopy.
  await stash.remove({ key: 'doc-1:winB', savedAt: 200 }, { body: 'Different' });
  assert.equal((await stash.copies('doc-1')).length, 2);
  await stash.remove({ key: 'doc-1:winB', savedAt: 200 }, { body: 'Newer' });
  assert.equal((await stash.copies('doc-1')).length, 1);
  assert.equal((await stash.get('doc-1')).bodyMarkdown, 'Older');
});

test('Core: parsing, search, grouping, writing metrics, and delimited table detection', () => {
  assert.deepEqual(Core.parseAuthorsInput('Alice, Bob，Charlie\n  Dana  '), ['Alice', 'Bob', 'Charlie', 'Dana']);
  assert.deepEqual(Core.parseAuthorsInput(''), []);
  assert.equal(Core.localMonth(new Date(2026, 2, 15)), '2026-03');

  const pat = Core.literalPattern('a+b (test)');
  assert.equal(pat.test('prefix A+B (TEST) suffix'), true);
  const hit = Core.hitForCopy(null, { title: 'Guide to A+B (Test)', body: '' }, Core.literalPattern('a+b (test)'));
  assert.equal(hit.field, 'title');
  assert.equal(hit.start, 9);

  assert.equal(Core.groupKeyForArticle({ localDraft: true }, 'folder'), '本地草稿');
  assert.equal(Core.groupKeyForArticle({ folder: 'posts/swift' }, 'folder'), 'posts/swift');
  assert.equal(Core.groupKeyForArticle({ route: '/blog/2026/hello' }, 'folder'), 'blog/2026');
  assert.equal(Core.groupKeyForArticle({ date: '2026-11-28T10:00:00Z' }, 'date'), '2026-11');
  assert.equal(Core.groupKeyForArticle({ route: '/2025/08/post' }, 'date'), '2025-08');
  assert.equal(Core.groupKeyForArticle({}, 'date'), '未知日期');
  assert.equal(Core.groupKeyForArticle({}, 'none'), '');

  assert.equal(Core.countWritingUnits('你好 Swift 6 world!'), 5);
  const starts = Core.computeLineStarts('line1\nline2\nline3');
  assert.deepEqual(starts, [0, 6, 12]);
  assert.deepEqual(Core.findLineColumn(starts, 8), { line: 2, column: 3 });

  assert.equal(Core.looksLikeDelimitedTable('a\tb\n1\t2'), true);
  assert.equal(Core.looksLikeDelimitedTable('a,b,c\n1,2,3'), true);
  assert.equal(Core.looksLikeDelimitedTable('a,b\n1,2,3'), false);
  assert.equal(Core.looksLikeDelimitedTable('only one line, here'), false);
});

test('Core: formattedRange wraps/unwraps inline styles, code backticks, links, and blocks', () => {
  const bold = Core.formattedRange('bold', 'hello world', 6, 11);
  assert.equal(bold.replacement, '**world**');
  const unbold = Core.formattedRange('bold', 'hello **world**', 8, 13);
  assert.equal(unbold.from, 6);
  assert.equal(unbold.to, 15);
  assert.equal(unbold.replacement, 'world');

  // Italic inside bold does not mistakenly unwrap bold markers.
  const italicInsideBold = Core.formattedRange('italic', '**world**', 2, 7);
  assert.equal(italicInsideBold.replacement, '*world*');

  const code = Core.formattedRange('code', 'use `x` now', 4, 7);
  assert.equal(code.replacement, '`` `x` ``');

  const link = Core.formattedRange('link', 'see docs', 4, 8);
  assert.equal(link.replacement, '[docs](https://)');

  const table = Core.formattedRange('table', 'intro', 5, 5);
  assert.ok(table.replacement.includes('| 列 1 | 列 2 |'));

  const callout = Core.formattedRange('callout', 'hi', 2, 2);
  assert.ok(callout.replacement.startsWith('\n> [!NOTE]\n> '));

  const diffSame = Core.diffLineWindow(['a', 'b'], ['a', 'b']);
  assert.equal(diffSame.identical, true);
  const diffMid = Core.diffLineWindow(['a', 'old', 'c'], ['a', 'new1', 'new2', 'c']);
  assert.deepEqual(diffMid, { identical: false, start: 1, tail: 1 });
});

test('UI: renderTaskCenter, renderSEOCards, renderPublishDetails, renderCopyComparison', () => {
  const prevDocument = globalThis.document;
  globalThis.document = createFakeDocument();
  try {
    const badge = document.createElement('span');
    const list = document.createElement('ul');
    UI.renderTaskCenter(badge, list, []);
    assert.equal(badge.textContent, '0');
    assert.equal(badge.classList.contains('hidden'), true);
    assert.equal(list.children.length, 1);

    UI.renderTaskCenter(badge, list, [{ title: '保存', status: '完成', isError: false, at: new Date(2026, 0, 1, 9, 30) }]);
    assert.equal(badge.textContent, '1');
    assert.equal(badge.classList.contains('hidden'), false);
    assert.equal(list.children[0].className, 'task-center-item');

    const seoBox = document.createElement('div');
    UI.renderSEOCards(seoBox, { cards: [{ kind: 'og', title: 'Hi', titleBudget: '2/60', titleWithinBudget: false }] });
    assert.equal(seoBox.children.length, 1);
    assert.ok(seoBox.flattenText().includes('标题 2/60'));

    const diffList = document.createElement('div');
    const commitsList = document.createElement('ul');
    UI.renderPublishDetails(diffList, commitsList, {
      changedFiles: [{ status: 'M', path: 'posts/a.md', patch: '+hi', truncated: true }],
      outgoingCommits: [{ commitSHA: 'abcdef123456', files: [{ path: 'posts/a.md' }] }]
    });
    assert.equal(diffList.hidden, false);
    assert.ok(diffList.flattenText().includes('posts/a.md'));
    assert.ok(diffList.flattenText().includes('…'));
    assert.equal(commitsList.children[0].textContent, 'abcdef1 · posts/a.md');

    const left = document.createElement('div');
    const right = document.createElement('div');
    UI.renderCopyComparison(
      left,
      right,
      { body: 'line1\nold\nline3', title: 'Old' },
      { body: 'line1\nnew\nline3', title: 'New' },
      [['title', '标题']],
      k => k,
      Core.diffLineWindow
    );
    assert.ok(left.flattenText().includes('old'));
    assert.ok(right.flattenText().includes('new'));
    assert.ok(right.flattenText().includes('标题 · New'));
  } finally {
    globalThis.document = prevDocument;
  }
});

test('Transport: headers, timeouts, SSE parser, and api/SSE lifecycle behavior', { timeout: 2000 }, async () => {
  assert.equal(Transport.timeoutForRequest('list'), 45000);
  assert.equal(Transport.timeoutForRequest('list', true), 120000);
  assert.equal(Transport.timeoutForRequest('site/preflight', true), 900000);
  assert.equal(Transport.timeoutForRequest('ai/chat'), 180000);
  assert.equal(Transport.timeoutForRequest('publish/prepare'), 180000);
  assert.equal(Transport.timeoutForRequest('publish/receipt'), 45000);
  assert.equal(Transport.timeoutForRequest('site/preflight'), 900000);

  const siteID = '11111111-2222-3333-4444-555555555555';
  const bearerHeaders = Transport.buildRequestHeaders({
    path: 'save', session: 'tok123', tabID: 'tab1', deviceKey: 'dev1',
    plainHTTP: false, currentSiteID: siteID
  });
  assert.equal(bearerHeaders.Authorization, 'Bearer tok123');
  assert.equal(bearerHeaders['X-RepoPress-Site'], siteID);
  assert.equal(bearerHeaders['X-RepoPress-Device'], undefined);

  const lanHTTPHeaders = Transport.buildRequestHeaders({
    path: 'list', session: 'remembered-device', tabID: 'tab1', deviceKey: 'hexkey',
    plainHTTP: true, currentSiteID: siteID
  });
  assert.equal(lanHTTPHeaders.Authorization, undefined);
  assert.equal(lanHTTPHeaders['X-RepoPress-LAN-Device'], 'hexkey');
  assert.equal(lanHTTPHeaders['X-RepoPress-Site'], undefined);

  const parsedEvents = [];
  const parser = Transport.createSSEParser((name, payload) => parsedEvents.push({ name, payload }));
  parser.feed(': ping\r\nevent: drafts-cha');
  parser.feed('nged\r\ndata: {"count":2}\r\n\r\ndata: plain\ndata: text\n\n');
  assert.deepEqual(parsedEvents, [
    { name: 'drafts-changed', payload: { count: 2 } },
    { name: 'message', payload: 'plain\ntext' }
  ]);

  let token = 'session-1';
  let online = false;
  let currentSite = siteID;
  let expiredCount = 0;
  let offlineCount = 0;
  let refreshCount = 0;
  const notices = [];
  const sseReceived = [];
  const connections = [];
  let sseOpened = 0;
  let receivedAgain;
  const reconnected = new Promise(resolve => { receivedAgain = resolve; });

  const transport = Transport.createTransport({
    getToken: () => token,
    getSiteID: () => currentSite,
    getTabID: () => 'tab-abc',
    getDeviceKey: () => null,
    plainHTTP: false,
    isOnline: () => online,
    setOnline: v => { online = v; },
    onExpired: () => { expiredCount++; token = null; },
    onOffline: () => { offlineCount++; online = false; },
    onSiteRefresh: () => { refreshCount++; },
    onRenderControls: () => {},
    onSSEConnected: retry => { connections.push(retry); },
    onNotice: m => notices.push(m),
    onSSEEvent: (event, data) => {
      sseReceived.push({ event, data });
      if (sseReceived.length === 2) receivedAgain();
    },
    initialBackoffMs: 5,
    maxBackoffMs: 20,
    fetchImpl: async (url, { signal }) => {
      if (url === '/api/site/switch') {
        return { ok: true, status: 200, json: async () => ({ switched: true }) };
      }
      if (url === '/api/precondition') {
        return { ok: false, status: 412, json: async () => ({ error: 'stale site' }) };
      }
      if (url === '/api/unauthorized') {
        return { ok: false, status: 401, json: async () => ({ error: 'expired' }) };
      }
      if (url === '/api/network-fail') {
        throw new Error('ECONNRESET');
      }
      if (url === '/api/events') {
        const firstStream = ++sseOpened === 1;
        let sent = false;
        return {
          ok: true,
          status: 200,
          body: {
            getReader: () => ({
              read: async () => {
                if (!sent) {
                  sent = true;
                  return { value: new TextEncoder().encode('event: publish-status\ndata: {"running":true}\n\n') };
                }
                if (firstStream || signal.aborted) return { done: true };
                return new Promise(resolve => {
                  signal.addEventListener('abort', () => resolve({ done: true }), { once: true });
                });
              }
            })
          }
        };
      }
      return { ok: true, status: 200, json: async () => ({ ok: true }) };
    }
  });

  const switched = await transport.api('site/switch', {});
  assert.equal(switched.switched, true);
  assert.equal(online, true);
  assert.equal(refreshCount, 1);

  await assert.rejects(() => transport.api('precondition', {}), err => err.status === 412);
  assert.equal(refreshCount, 2);

  await assert.rejects(() => transport.api('network-fail', {}));
  assert.equal(offlineCount, 1);
  assert.equal(online, false);

  transport.startSSE();
  await reconnected;
  transport.stopSSE();
  await Promise.resolve();
  assert.equal(transport.isSSEActive(), false);
  assert.equal(sseReceived.length, 2);
  assert.deepEqual(connections, [false, true]);
  assert.equal(offlineCount, 2, 'SSE EOF marks offline, deliberate cancellation does not');
  assert.deepEqual(sseReceived[0], { event: 'publish-status', data: { running: true } });

  await assert.rejects(() => transport.api('unauthorized', {}));
  assert.equal(expiredCount, 1);
  assert.equal(notices.length, 1);
});

test('Transport: a silent stream is replaced and an old response cannot reconnect it', { timeout: 2000 }, async () => {
  const events = [];
  let requests = 0;
  let online = false;
  let settleStaleResponse;
  let resolveRecovered;
  const recovered = new Promise(resolve => { resolveRecovered = resolve; });
  const transport = Transport.createTransport({
    getToken: () => 'session',
    getSiteID: () => '',
    getTabID: () => 'tab',
    getDeviceKey: () => null,
    isOnline: () => online,
    setOnline: value => { online = value; events.push('online'); },
    onOffline: () => { online = false; events.push('disconnected'); },
    onRenderControls: () => {},
    onSSEConnected: retry => { if (retry) resolveRecovered(); },
    initialBackoffMs: 1,
    streamIdleMs: 10,
    fetchImpl: async (_url, { signal }) => {
      if (++requests === 1) {
        return new Promise(resolve => { settleStaleResponse = resolve; });
      }
      return {
        ok: true,
        body: {
          getReader: () => ({
            read: () => new Promise(resolve => {
              signal.addEventListener('abort', () => resolve({ done: true }), { once: true });
            })
          })
        }
      };
    }
  });
  transport.startSSE();
  transport.stopSSE();
  transport.startSSE();
  settleStaleResponse({ ok: true, body: { getReader: () => assert.fail('stale stream was used') } });
  await recovered;
  transport.stopSSE();
  assert.equal(requests, 3);
  assert.deepEqual(events, ['online', 'disconnected', 'online']);
});

test('Recovery: offline candidate collection, resume decision, ordering, and writer rotation', () => {
  const serverDoc = { body: 'Server', title: 'T', summary: '', slug: 's', date: '', coverAttachmentID: '', siteDraft: false, tags: [], categories: [], authors: [] };
  const candidates = Recovery.collectOfflineCandidates({
    copy: { body: 'TabA', siteId: 'site-1', checkpoint: { key: 'doc:site-1:wA', savedAt: 100 } },
    records: [
      { bodyMarkdown: 'Server', siteId: 'site-1', checkpoint: { key: 'doc:site-1:same', savedAt: 300 } },
      { bodyMarkdown: 'OtherSite', siteId: 'site-2', checkpoint: { key: 'doc:site-2:wB', savedAt: 400 } },
      { bodyMarkdown: 'TabB', siteId: 'site-1', checkpoint: { key: 'doc:site-1:wB', savedAt: 250 } },
      { bodyMarkdown: 'DupTabA', siteId: 'site-1', checkpoint: { key: 'doc:site-1:wA', savedAt: 50 } }
    ],
    id: 'doc',
    site: 'site-1',
    serverDoc,
    stashDiffersFromServer: Core.stashDiffersFromServer
  });
  assert.equal(candidates.size, 2);
  const sorted = Recovery.sortRecoveryOptions(candidates);
  assert.equal(sorted[0].body, 'TabB');
  assert.equal(sorted[1].body, 'TabA');

  assert.equal(
    Recovery.shouldResumeOwnTab({
      hasOpenArticle: true, forceReview: false,
      copy: { checkpoint: { key: 'doc:site-1:wA' }, reviewBeforeSave: false },
      candidates: new Map([['doc:site-1:wA', { body: 'TabA' }]]),
      ownKey: 'doc:site-1:wA'
    }),
    true
  );
  assert.equal(
    Recovery.shouldResumeOwnTab({
      hasOpenArticle: true, forceReview: true,
      copy: { checkpoint: { key: 'doc:site-1:wA' }, reviewBeforeSave: false },
      candidates: new Map([['doc:site-1:wA', { body: 'TabA' }]]),
      ownKey: 'doc:site-1:wA'
    }),
    false
  );
  assert.equal(
    Recovery.shouldRotateWriterID({
      candidates,
      ownKey: 'doc:site-1:wA',
      chosenCopy: sorted[0]
    }),
    true
  );
  assert.equal(
    Recovery.shouldRotateWriterID({
      candidates,
      ownKey: 'doc:site-1:wA',
      chosenCopy: sorted[1]
    }),
    false
  );
});

test('Publish: plan validation, receipt formatting, status banner, and preflight summary', () => {
  const validPlan = {
    plan: 'p1', version: 'v2', previousVersion: 'v1', siteID: 's1',
    title: 'Post', branch: 'main', siteName: 'Blog', path: 'posts/a.md',
    warnings: ['warn1'], files: ['posts/a.md']
  };
  assert.equal(Publish.validatePublishPlan(validPlan, { version: 'v1' }, 's1'), true);
  assert.equal(Publish.validatePublishPlan({ ...validPlan, siteID: 'other' }, { version: 'v1' }, 's1'), false);
  assert.equal(Publish.validatePublishPlan({ ...validPlan, files: [] }, { version: 'v1' }, 's1'), false);

  assert.equal(
    Publish.formatPublishReceiptStatus({ phase: 'pushed', commit: '12345678', status: '等待部署检查' }),
    'Git 推送已确认 · 12345678 · 等待部署检查'
  );
  assert.equal(Publish.formatPublishReceiptStatus(null), '');

  assert.equal(
    Publish.formatPublishStatusBanner({ running: true, message: '推送中', deployChecking: true }),
    '正在执行：推送中 · 正在检查部署状态…'
  );
  assert.equal(Publish.formatPublishStatusBanner({}), '当前没有正在进行的发布任务。');

  assert.equal(Publish.formatPreflightSummary({ canPublish: true, warningCount: 0, errorCount: 0 }), '检查通过，可准备发布');
  assert.equal(Publish.formatPreflightSummary({ canPublish: true, warningCount: 2, errorCount: 0 }), '可发布（含 2 项提醒）');
  assert.equal(Publish.formatPreflightSummary({ canPublish: false, warningCount: 1, errorCount: 3 }), '3 项错误，1 项警告');

  assert.equal(Publish.isSiteLevelPreflightIssue({ field: 'repositoryPath' }), true);
  assert.equal(Publish.isSiteLevelPreflightIssue({ source: 'site', field: 'custom' }), true);
  assert.equal(Publish.isSiteLevelPreflightIssue({ field: 'title' }), false);
});

test('Search: command palette matching and saved query deduplication', () => {
  const commands = [
    { label: '新建站点文章', available: () => true },
    { label: '站点体检', available: () => true },
    { label: '隐藏命令', available: () => false }
  ];
  const emptyMode = Search.matchCommands(commands, '', false);
  assert.equal(emptyMode.isCommandMode, true);
  assert.equal(emptyMode.matched.length, 2);

  const filtered = Search.matchCommands(commands, '> 体检', false);
  assert.equal(filtered.isCommandMode, true);
  assert.deepEqual(filtered.matched.map(c => c.label), ['站点体检']);

  const writingOnly = Search.matchCommands(commands, '体检', true);
  assert.equal(writingOnly.isCommandMode, false);
  assert.deepEqual(writingOnly.matched, []);

  assert.deepEqual(
    Search.mergeSavedQueries(['a', 'b', 'c'], 'b', 3),
    ['b', 'a', 'c']
  );
  assert.deepEqual(
    Search.mergeSavedQueries(['a', 'b', 'c'], 'd', 3),
    ['d', 'a', 'b']
  );
  assert.deepEqual(
    Search.mergeSavedQueries(['a'], '   ', 3),
    ['a']
  );
});

test('Transport: caller AbortSignal cancels in-flight api() without marking session offline', async () => {
  let offlineCount = 0;
  let receivedSignal = null;
  const transport = Transport.createTransport({
    getToken: () => 'tok-1',
    getSiteID: () => '11111111-1111-4111-8111-111111111111',
    getTabID: () => 'tab-1',
    getDeviceKey: () => null,
    isOnline: () => true,
    setOnline: () => {},
    onOffline: () => { offlineCount++; },
    onExpired: () => {},
    onSiteRefresh: () => {},
    onNotice: () => {},
    onRenderControls: () => {},
    onSSEEvent: () => {},
    fetchImpl: (_url, opts) => new Promise((_resolve, reject) => {
      receivedSignal = opts.signal;
      opts.signal.addEventListener('abort', () => {
        const err = new Error('aborted');
        err.name = 'AbortError';
        reject(err);
      });
    })
  });
  const controller = new AbortController();
  const pending = transport.api('ai/chat', { prompt: 'hello' }, controller.signal);
  controller.abort();
  await assert.rejects(pending, err => err.name === 'AbortError');
  assert.equal(receivedSignal?.aborted, true);
  assert.equal(offlineCount, 0);
});

test('Publish: transferDraftToSite accepts Linux ID transition when previousID matches', async () => {
  const originalWindow = globalThis.window;
  globalThis.window = { confirm: () => true };
  try {
    let shown = null;
    const elements = {
      'site-name': { textContent: 'Linux Site' },
      publish: {},
      publishPlan: {},
      publishDiffList: { replaceChildren() {} },
      publishCommitsList: { replaceChildren() {} }
    };
    const before = { id: 'local:abc', version: 'v1', title: 'Draft', body: 'Hello', isLocalDraft: true };
    const returned = { id: 'ZmlsZS5tZA', previousID: 'local:abc', version: 'v2', title: 'Draft', body: 'Hello', isLocalDraft: false, siteDraft: true };
    const controller = Publish.connect({
      $: id => elements[id] || { hidden: false, replaceChildren() {} },
      api: async route => {
        assert.equal(route, 'transfer-to-site');
        return returned;
      },
      ui: s => s,
      UI,
      getArticle: () => before,
      getArticleSiteID: () => 'site-1',
      getCurrentSiteID: () => 'site-1',
      getToken: () => 'tok-1',
      isLocalDraft: () => true,
      changed: () => false,
      hasConflict: () => false,
      snapshot: () => ({ ...before }),
      editorStillMatches: () => true,
      getReviewBeforeSave: () => false,
      watchVersion: fn => fn(),
      validateDoc: (doc, expectedID) => {
        if (expectedID && doc.id !== expectedID) throw new Error('id mismatch');
        return doc;
      },
      showArticle: doc => { shown = doc; },
      notice: () => {}
    });
    await controller.transferDraftToSite();
    assert.equal(shown?.id, 'ZmlsZS5tZA');
  } finally {
    if (originalWindow === undefined) delete globalThis.window;
    else globalThis.window = originalWindow;
  }
});

test('Core: markdownToHTML renders blocks/inline Markdown safely and strips unsafe URLs', () => {
  const html = Core.markdownToHTML([
    '# Heading 1',
    '',
    'Hello **bold** _italic_ `code` [safe](https://example.org) [bad](javascript:alert(1)) <script>x</script>',
    '',
    '- item one',
    '- item two',
    '',
    '```js',
    'const x = 1 < 2;',
    '```'
  ].join('\n'));
  assert.ok(html.includes('<h1>Heading 1</h1>'));
  assert.ok(html.includes('<strong>bold</strong>'));
  assert.ok(html.includes('<em>italic</em>'));
  assert.ok(html.includes('<code>code</code>'));
  assert.ok(html.includes('<a href="https://example.org/">safe</a>'));
  assert.ok(!html.includes('javascript:'));
  assert.ok(!html.includes('<script>'));
  assert.ok(html.includes('<ul><li>item one</li><li>item two</li></ul>'));
  assert.ok(html.includes('<pre><code>const x = 1 &lt; 2;</code></pre>'));
});

test('Search: matchCommands supports English and Chinese keyword aliases', () => {
  const commands = [
    { label: '页内查找与替换', keywords: ['find', 'replace'], available: () => true },
    { label: '键盘快捷键一览', keywords: ['shortcuts', 'keys'], available: () => true },
    { label: '隐藏命令', keywords: ['find'], available: () => false }
  ];
  const byAlias = Search.matchCommands(commands, '>find', false);
  assert.equal(byAlias.isCommandMode, true);
  assert.deepEqual(byAlias.matched.map(c => c.label), ['页内查找与替换']);
  const byShortcut = Search.matchCommands(commands, '>shortcuts', false);
  assert.deepEqual(byShortcut.matched.map(c => c.label), ['键盘快捷键一览']);
});
