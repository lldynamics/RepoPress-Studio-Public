import test from 'node:test';
import './layout.test.mjs';
import './input.test.mjs';
import './pairing.test.mjs';
import './offline-recovery.test.mjs';
import './capture-queue.test.mjs';
import './session.test.mjs';
import './events.test.mjs';
import './blocks.test.mjs';
import './versions.test.mjs';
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
const Flow = require(path.join(RESOURCES_DIR, 'workbench-flow.js'));
const Publish = require(path.join(RESOURCES_DIR, 'workbench-publish.js'));
const Search = require(path.join(RESOURCES_DIR, 'workbench-search.js'));

function workbenchLabels(language, edition) {
  const source = fs.readFileSync(path.join(RESOURCES_DIR, 'workbench-areas.js'), 'utf8');
  const translations = require(path.join(RESOURCES_DIR, 'workbench-en.json'));
  const context = vm.createContext({
    navigator: { language }, window: { RepoPressEnglish: translations },
    NodeFilter: { SHOW_TEXT: 4 },
    document: {
      documentElement: { dataset: { workbenchHost: 'linux', workbenchMode: 'full', workbenchEdition: edition } },
      getElementById: () => ({}), createTreeWalker: () => ({ nextNode: () => null }), querySelectorAll: () => []
    }
  });
  vm.runInContext(fs.readFileSync(path.join(RESOURCES_DIR, 'workbench-pairing.js'), 'utf8'), context);
  vm.runInContext(source, context);
  return context;
}

test('desktop pairing and recovery point to the launcher while standalone Linux still uses the terminal', () => {
  for (const language of ['zh-Hans', 'en']) {
    const {ui} = workbenchLabels(language, 'desktop');
    const help = '从 Mac 菜单栏打开设备配对链接，或在这里输入配对码。';
    assert.match(ui('已连接 Mac'), language === 'en' ? /local workbench/iu : /本机工作台/u);
    assert.match(ui('The pairing link is invalid or expired.'), language === 'en' ? /launcher/iu : /启动器/u);
    assert.match(ui('连接 Mac 工作台'), language === 'en' ? /local workbench/iu : /本机工作台/u);
    assert.match(ui(help), language === 'en' ? /launcher/iu : /启动器/u);
    assert.match(ui(help), /手动连接/u);
    assert.doesNotMatch(ui(help), /terminal|终端|Mac/iu);
    assert.match(ui('此设备的会话已失效，请从 Mac 菜单栏重新配对。未提交的修改保留在本标签页。'),
      language === 'en' ? /this tab/iu : /本标签页/u);
    assert.match(ui('未收到 Mac 的完整响应。请检查服务与网络，刷新后核对操作结果。'),
      language === 'en' ? /launcher/iu : /启动器/u);
    assert.match(workbenchLabels(language, undefined).ui(help),
      language === 'en' ? /Linux server terminal/u : /Linux 服务终端/u);
  }
});

test('NAS pairing and save messages identify the host in both languages', () => {
  for (const language of ['zh-Hans', 'en']) {
    const context = workbenchLabels(language, 'nas');
    assert.match(context.ui('当前为 Mac 已保存版本'), /NAS/u);
    assert.match(context.ui('从 Mac 菜单栏打开设备配对链接，或在这里输入配对码。'),
      language === 'en' ? /NAS container terminal/u : /NAS 容器终端/u);
    assert.equal(context.ui('工作台 · RepoPress Studio'), 'RepoPress NAS');
  }
});

test('format controls track undo/redo across edits without repeated DOM writes', () => {
  const editor = require(path.join(RESOURCES_DIR, 'workbench-editor.js'));
  let queries = 0, writes = 0;
  const controls = [{format: 'bold'}, {fmt: 'undo'}, {format: 'redo'}, {}].map(dataset => ({
    dataset, set disabled(value) { this.off = value; writes++; }
  }));
  const render = editor.connectFormatControls({querySelectorAll() { queries++; return controls; }});
  const states = () => controls.map(item => item.off);
  render(true);
  assert.deepEqual(states(), [true, true, true, true]);
  const history = {undo: [{}], redo: []};
  render(false, history);
  assert.deepEqual(states(), [false, false, true, false]);
  history.undo.push({});
  render(false, history);
  assert.equal(writes, 8);
  history.redo.push(...history.undo.splice(0));
  render(false, history);
  assert.deepEqual(states(), [false, true, false, false]);
  render(true, history);
  assert.deepEqual(states(), [true, true, true, true]);
  assert.equal(queries, 1);
});

test('math preview shares a lazy request and retries without replacing a later preview', async () => {
  const scripts = [], expressions = [], replacements = [];
  const context = vm.createContext({
    window: {}, NodeFilter:{SHOW_TEXT:4}, Node:{ELEMENT_NODE:1, TEXT_NODE:3},
    document:{
      body:{dataset:{writingConnect:'manual'}},
      head:{append(script) { scripts.push(script); }},
      createElement:tag=>({tag, remove() {}, content:{childNodes:[]}}),
      createDocumentFragment:()=>({append() {}}),
      createTreeWalker:root=>({
        currentNode:null, nextNode() { if (this.currentNode) return false; this.currentNode=root.child; return true; }
      })
    }
  });
  vm.runInContext(fs.readFileSync(path.join(RESOURCES_DIR,'workbench-writing.js'),'utf8'),context);
  const render = context.window.RepoPressWriting.renderMathInFragment;
  const root = textContent => ({
    textContent, child:{textContent,parentNode:{replaceChild(_,old) { replacements.push(old.textContent); }}}
  });
  render(root('plain text $2'));
  assert.equal(scripts.length,0);
  const failed = render(root('$x$'));
  assert.equal(scripts[0].src,'/katex.min.js');
  scripts[0].onerror();
  await failed;
  assert.deepEqual(replacements,[]);
  const old = root('$old$');
  const requests = [render(old), render(root('$y$'))];
  assert.equal(scripts.length,2);
  old.child.parentNode = null;
  context.katex = {renderToString(expr) { expressions.push(expr); return '<math></math>'; }};
  scripts[1].onload();
  await Promise.all(requests);
  render(root('$z$'));
  assert.equal(scripts.length,2);
  assert.deepEqual(expressions,['y','z']);
  assert.deepEqual(replacements,['$y$','$z$']);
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
  const serverDir = path.join(ROOT, 'Sources', 'RepoPressWorkbenchServer');
  const modules = fs.readdirSync(serverDir, { recursive: true }).filter(name => name.endsWith('.mjs'));
  assert.ok(modules.includes('markdown-store.mjs'));
  for (const name of [...jsFiles, ...modules]) {
    const fullPath = path.join(name.endsWith('.mjs') ? serverDir : RESOURCES_DIR, name);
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
    'workbench-pairing.js', 'workbench-offline.js', 'workbench-input.js',
    'workbench-session.js', 'workbench-events.js', 'workbench-blocks.js', 'workbench-versions.js',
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

test('Writing tabs keep pins first, deduplicate open articles and omit inaccessible rows', () => {
  const rows = [{ id: 'one' }, { id: 'two' }, { id: 'three' }];
  assert.deepEqual(Core.writingTabs(rows, ['two', 'hidden'], ['one', 'two', 'three', 'one'], 'one'),
    ['two', 'one', 'three']);
  assert.deepEqual(Core.writingTabs([], ['hidden'], ['hidden'], undefined), []);
  assert.deepEqual(Core.writingTabs(rows, [], ['one'], 'new'), ['one', 'new']);
});

test('Writing tabs and filters share stash reads only during the current render', () => {
  const source = fs.readFileSync(path.join(RESOURCES_DIR, 'workbench.js'), 'utf8');
  const functions = source.slice(source.indexOf('  function renderPins('), source.indexOf('  function comparisonEntry('))
    + source.slice(source.indexOf('  function renderList('), source.indexOf('  function validateDoc('));
  const reads = [], filtered = [];
  const element = {
    value: '', textContent: 'Current', children: [], querySelector: () => ({}), querySelectorAll: () => [],
    setAttribute() {}, replaceChildren() {}
  };
  let tabs;
  const context = {
    window: { RepoPressFlow: Flow },
    articles: ['active', 'saved', 'empty', 'closed'].map(id => ({ id, title: id })),
    article: { id: 'active' }, pins: ['saved'], openTabs: ['active', 'empty'], closedTabs: [],
    currentSiteID: 'first', searchPending: false, searchError: '', changed: () => false,
    $: () => element, ui: x => x, syncWritingFilterPills() {},
    selectTab() {}, closeTabs() {}, togglePinID() {}, moveTab() {},
    readStash(id) {
      reads.push(id);
      return id === 'saved' ? {title: context.currentSiteID, body: 'local'} : null;
    },
    UI: {...UI, renderWritingTabs(_, items) { tabs = items; }},
    Core: {...Core, matchesWritingFilter(_, item, local, pinned) {
      filtered.push([item.id, local?.title, pinned]);
      return false;
    }}
  };
  runInNewContext(functions, context);
  for (const site of ['first', 'second']) {
    context.currentSiteID = site;
    reads.length = filtered.length = 0;
    context.renderList();
    assert.deepEqual(reads.sort(), ['closed', 'empty', 'saved']);
    assert.equal(tabs.find(row => row.id === 'saved').title, site);
    assert.equal(tabs.find(row => row.id === 'empty').dirty, false);
    assert.deepEqual(filtered.find(row => row[0] === 'saved'), ['saved', site, true]);
  }
});

test('Writing filters respect saved state, visible draft types and pending edits', () => {
  const matches = Core.matchesWritingFilter;
  const post = { siteDraft: false, articleState: 'published', isPrivate: false };
  assert.equal(matches('published', post), true);
  const pushed = { siteDraft: false, articleState: 'pushed', publicationStage: 'deployed' };
  assert.equal(matches('pushed', pushed), true);
  assert.equal(matches('published', pushed), false);
  assert.equal(matches('pushed', post), false);
  assert.equal(matches('pushed', pushed, { siteDraft: true }), false);
  assert.equal(matches('published', { siteDraft: false }), false);
  assert.equal(matches('published', post, { siteDraft: true }), false);
  assert.equal(matches('ready', { ...post, articleState: 'ready' }), true);
  assert.equal(matches('ready', post), false);
  for (const scope of ['attention', 'pendingChanges', 'checkFailed']) {
    assert.equal(matches(scope, post), false);
    assert.equal(matches(scope, { ...post, reviewMatch: scope }), true);
    assert.equal(matches(scope, { ...post, localDraft: true, reviewMatch: scope }), false);
  }
  assert.equal(matches('siteDraft', post, { siteDraft: true }), true);
  const draft = { localDraft: true, siteDraft: true };
  assert.equal(matches('siteDraft', draft), false);
  assert.equal(matches('localOnly', draft), true);
  assert.equal(matches('article', { ...post, localDraft: true }), false);
  assert.equal(matches('private', post, { isPrivate: true }), true);
  assert.equal(matches('unsaved', post, { title: 'new' }), true);
  assert.equal(matches('unsaved', post, null), false);
  assert.equal(matches('pinned', post, null, true), true);
});

test('Writing sort uses publication dates independently of modification dates and honors edits', () => {
  const a = { item: { title: 'Alpha', updatedAt: '2026-03-15', date: '2026-03-01' }, local: { title: 'Zulu' } };
  const b = { item: { title: 'Beta', updatedAt: '2026-03-04', date: '2026-03-03' } };
  for (const [key, first] of Object.entries({
    updatedDesc: a, updatedAsc: b, dateAsc: a, dateDesc: b, titleAsc: b, titleDesc: a
  })) assert.equal([b, a].sort((x, y) => Core.compareWritingRows(x, y, key))[0], first, key);
  a.local.date = '2026-04-01';
  assert.ok(Core.compareWritingRows(a, b, 'dateAsc') > 0);
});

test('Heading navigation follows textarea offsets, excludes fences and resets at siblings', () => {
  const text = '前言 🌿\n# Notes\n### A\n~~~md\n# Example\n~~~\n正文\n## B\n# End';
  const index = Core.headingIndex(text);
  const titles = cursor => Core.headingPath(index, cursor).map(item => item.title);
  assert.deepEqual(titles(0), []);
  assert.deepEqual(titles(text.indexOf('# Notes')), ['Notes']);
  assert.deepEqual(titles(text.indexOf('正文')), ['Notes', 'A']);
  assert.deepEqual(titles(text.indexOf('## B')), ['Notes', 'B']);
  assert.deepEqual(titles(text.length), ['End']);
});

test('Writing tabs reorder without duplicates and comparison aligns repeated headings in order', () => {
  const tabs = ['one','two','three'];
  assert.deepEqual(Core.moveWritingTab(tabs, 'one', 'three'), ['two','three','one']);
  assert.deepEqual(Core.moveWritingTab(tabs, 'three', 'one'), ['three','one','two']);
  assert.deepEqual(Core.moveWritingTab(tabs, 'other', 'one'), tabs);
  const a = '# A\n## B\n~~~\n## B\n~~~\n## B';
  const b = '# A\n\n\n## B\n\n## B\n# A';
  assert.deepEqual(Core.chapterAnchors(a, b), [[0,0], [a.indexOf('## B'),b.indexOf('## B')], [a.lastIndexOf('## B'),b.lastIndexOf('## B')]]);
  const points = [[0,0],[100,300],[500,700]];
  assert.equal(Core.chapterPosition(points, 50), 150);
  assert.equal(Core.chapterPosition(points, 450, true), 250);
  const change = Core.comparisonChanges('a\nold\nb\nc', 'a\nnew\nb\nextra\nc');
  assert.deepEqual(change.rows.map(row => [row.kind,row.line,row.text]),
    [['removed',2,'old'], ['added',2,'new'], ['added',4,'extra']]);
  assert.deepEqual(Core.comparisonChanges('same','same').rows, []);
  assert.equal(Core.comparisonChanges('a\nb\nc', '1\n2\n3', 2).truncated, true);
});

test('Draft notifications coalesce while saving or composing, including an update during refresh', async () => {
  const source = fs.readFileSync(path.join(RESOURCES_DIR, 'workbench.js'), 'utf8');
  const queue = source.slice(source.indexOf('  function queueDraftRefresh()'), source.indexOf('  function handleSSEEvent('));
  const timers = [];
  let loads = 0;
  const ctx = { areas:{writing:true}, token:'paired', currentSiteID:'site', busy:false, saveBusy:true,
    composing:true, checkingForeground:false, needsWritingSiteRefresh:false, refreshingWritingSite:false,
    draftRefreshTimer:null, draftRefreshRunning:false, draftRefreshPending:false,
    setTimeout:fn=>timers.push(fn), list:async()=>{if (++loads===1) ctx.queueDraftRefresh();}, refreshOnReturn:async()=>{} };
  runInNewContext(queue, ctx);
  ctx.queueDraftRefresh();ctx.queueDraftRefresh();
  assert.equal(timers.length,0);
  ctx.saveBusy=false;ctx.scheduleDraftRefresh();
  assert.equal(timers.length,0);
  ctx.composing=false;ctx.scheduleDraftRefresh();ctx.scheduleDraftRefresh();
  assert.equal(timers.length,1);
  await timers.shift()();
  assert.equal(timers.length,1);
  await timers.shift()();
  assert.equal(loads,2);
  assert.equal(timers.length,0);
});

test('Two-document comparison scrolls proportionally both ways only while visible and linked', () => {
  const nodes = new Map();
  function $(id) {
    if (!nodes.has(id)) nodes.set(id, Object.assign(new EventTarget(), {
      close() {}, replaceChildren() {}, getAttribute(name) { return this[name]; },
      setAttribute(name, value) { this[name] = value; }, scrollTop: 0, clientHeight: 100
    }));
    return nodes.get(id);
  }
  const view = UI.connectComparison({ $, ui: value => value });
  const left = $('body'), right = $('compare-body');
  left.scrollHeight = 900;
  right.scrollHeight = 500;
  left.scrollTop = 200;
  view.show({ title: 'Notes', body: 'saved' });
  assert.equal(right.scrollTop, 0);
  $('compare-sync').onclick();
  assert.equal(right.scrollTop, 100);
  left.scrollTop = 600;
  right.dispatchEvent(new Event('scroll'));
  assert.equal(left.scrollTop, 600, 'an old scroll echo must not reset a new position');
  left.dispatchEvent(new Event('scroll'));
  assert.equal(right.scrollTop, 300);
  right.scrollTop = 200;
  right.dispatchEvent(new Event('scroll'));
  assert.equal(left.scrollTop, 400);
  view.reset();
  assert.equal(right.value, '');
  assert.equal($('comparison-title').textContent, '');
  right.scrollTop = 0;
  right.dispatchEvent(new Event('scroll'));
  assert.equal(left.scrollTop, 400);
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

test('Transport: recover an interrupted loopback pairing once without replaying other operations', async () => {
  const code = 'a'.repeat(64);
  const source = fs.readFileSync(path.join(RESOURCES_DIR, 'workbench-transport.js'), 'utf8');
  function attempt({ path = 'pair', host = '127.0.0.1', protocol = 'http:', standalone = true,
                     token = null, edition = '', pairingCode = code,
                     fail = () => { throw new TypeError('interrupted'); }, retry, onPause } = {}) {
    const calls = [], waits = [];
    const abort = new AbortController();
    const browser = {
      window: {}, location: new URL(protocol + '//' + host + ':30888/'), AbortController,
      document: { documentElement: { dataset: { workbenchEdition: edition } } },
      clearTimeout,
      setTimeout(callback, ms) {
        if (ms > 5000) return setTimeout(callback, ms);
        waits.push(ms);
        onPause?.(abort, value => { token = value; });
        return setTimeout(callback, 0);
      }
    };
    vm.runInNewContext(source, browser);
    let offline = 0;
    const transport = browser.window.RepoPressTransport.createTransport({
      standalone, getToken: () => token, getSiteID: () => '', getTabID: () => 'b'.repeat(64),
      getDeviceKey: () => null, isOnline: () => true, onOffline: () => { offline++; },
      fetchImpl: async (url, request) => {
        calls.push([url, request.body]);
        if (calls.length === 1) return fail();
        if (retry) return retry();
        return { ok: true, json: async () => ({ token: 'paired' }) };
      }
    });
    return { result: transport.api(path, { code: pairingCode }, abort.signal), calls, waits, offline: () => offline };
  }
  const cold = attempt();
  assert.equal((await cold.result).token, 'paired');
  assert.deepEqual(cold.calls, Array(2).fill(['/api/pair', JSON.stringify({ code })]));
  assert.equal(cold.waits.length, 1);
  assert.ok(cold.waits[0] > 0 && cold.waits[0] < 1000);
  assert.equal(cold.offline(), 0);
  const twice = attempt({ retry: () => { throw new TypeError('still offline'); } });
  await assert.rejects(twice.result);
  assert.equal(twice.calls.length, 2);
  assert.equal(twice.offline(), 1);
  for (const options of [
    { path: 'save', token: 'active' }, { path: 'site/publish-all', token: 'active' },
    { token: 'active' }, { standalone: false }, { host: 'example.test' },
    { protocol: 'https:' }, { edition: 'nas' }, { pairingCode: 'invalid' },
    { fail: () => ({ ok: false, status: 503, json: async () => ({ error: 'unavailable' }) }) },
    { fail: () => ({ ok: false, status: 429, json: async () => ({ error: 'too many' }) }) },
    { fail: () => ({ ok: false, status: 401, json: async () => ({ error: 'expired' }) }) },
    { fail: () => ({ ok: true, json: async () => { throw new TypeError('incomplete body'); } }) },
    { fail: () => { throw new DOMException('cancelled', 'AbortError'); } },
    { onPause: abort => abort.abort() }, { onPause: (_, setToken) => setToken('replacement') }
  ]) {
    const rejected = attempt(options);
    await assert.rejects(rejected.result);
    assert.equal(rejected.calls.length, 1);
    if (options.onPause) assert.equal(rejected.offline(), 0);
    else assert.equal(rejected.waits.length, 0);
  }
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

test('Recovery: merge preserves independent changes, untouched metadata and the latest revision', () => {
  const original = Object.freeze({
    id:'article', version:'v1', body:'🍎\r\nA\r\nB\r\nC\r\nD\r\nE\r\n',
    title:'Original', tags:['A'], authors:['Owner'], summary:'', siteDraft:false, isPrivate:false
  });
  const local = Object.freeze({
    ...original, body:'🍎\nLocal A\nB\nC\nD\nE\nExtra\n',
    summary:'Local summary', authors:['New author'], isPrivate:true
  });
  const remote = Object.freeze({
    ...original, version:'v2', body:'🍎\nA\nB\nRemote C\nE\n', title:'Saved', tags:['B']
  });
  const result = Recovery.combineArticleEdits(original, local, remote);
  assert.deepEqual(result, {
    ...remote, body:'🍎\nLocal A\nB\nRemote C\nE\nExtra\n',
    summary:'Local summary', authors:['New author'], isPrivate:true
  });
  assert.equal(local.version, 'v1');
  assert.equal(remote.body, '🍎\nA\nB\nRemote C\nE\n');
  const quiet = Recovery.combineArticleEdits(original, {...original, title:'Local'},
    {...original, version:'v2', body:'Entirely new'});
  assert.equal(quiet.title, 'Local');
  assert.equal(quiet.body, 'Entirely new');
});

test('Recovery: ambiguous, overlapping or unverified edits require a manual decision', () => {
  const base = {id:'a', version:'v1', title:'Title', body:'A\nB\nC', tags:['first']};
  const mine = {...base, body:'A\nleft\nC'};
  const latest = {...base, version:'v2', body:'A\nB\nright'};
  for (const [original, local, saved] of [
    [null, mine, latest], [base, {...mine, version:'stale'}, latest],
    [base, mine, {...latest, id:'other'}], [base, mine, {...latest, isLocalDraft:true}],
    [base, mine, {...latest, version:'v1'}], [base, mine, {...latest, sourceOnly:true}],
    [base, {...mine, tags:['mine']}, {...latest, tags:['latest']}],
    [base, {...mine, title:'mine'}, {...latest, title:'latest'}],
    [base, {...mine, coverAttachmentID:'gone'}, {...latest, attachments:[]}],
    [base, mine, {...latest, body:'A\nright\nC'}], [base, mine, {...latest, body:'A\nC'}],
    [base, {...mine, body:'A\nleft\nB\nC'}, {...latest, body:'A\nright\nB\nC'}],
    [base, {...mine, body:'B\nA\nC'}, latest],
    [{...base, body:'A\nB\nB\nC'}, {...mine, body:'A\nB\nC'}, {...latest, body:'A\nright\nB\nC'}],
    [base, {...mine, body:'A\n<<<<<<< HEAD\nB\nC'}, latest],
    [base, {...mine, body:'A\n'.repeat(20001)}, latest],
    [base, {...mine, body:'🍎'.repeat(262145)}, {...latest, body:base.body}],
  ]) assert.equal(Recovery.combineArticleEdits(original, local, saved), null);
  const same = Recovery.combineArticleEdits(base, {...mine, body:'A\nB\nsame\nC'},
    {...latest, body:'A\nB\nsame\nC', tags:['new']});
  assert.equal(same.body, 'A\nB\nsame\nC');
  assert.deepEqual(same.tags, ['new']);
});

test('Recovery: merge is symmetric for separate first, adjacent, last and multiline edits', () => {
  const lines = Array.from({length: 9}, (_, i) => 'line ' + i);
  for (let a = 0; a < lines.length; a++) for (let b = 0; b < lines.length; b++) {
    if (a === b) continue;
    const base = {id:'doc', version:'1', body:lines.join('\n')};
    const first = lines.with(a, 'A 🍎\nextra');
    const second = lines.with(b, 'B e\u0301');
    const merged = Recovery.combineArticleEdits(base, {...base, body:first.join('\n')},
      {...base, version:'2', body:second.join('\n')});
    assert.equal(merged?.body, first.with(b, second[b]).join('\n'));
  }
});

test('Recovery: paragraph and field choices are explicit, reversible and keep clean changes', () => {
  const base = {id:'a', version:'v1', body:'One\r\n\r\nTwo\r\n\r\nThree\r\n', title:'Title', tags:['old']};
  const mine = {...base, body:'本地一\n\n本地二\n\nThree\n', title:'Local', tags:[], summary:'Note'};
  const saved = {...base, body:'远端一\n\n远端二\n\n更新三\n', version:'v2', title:'Saved', tags:['new']};
  const plan = Recovery.planArticleMerge(base, mine, saved);
  assert.deepEqual(plan.conflicts.map(c => c.key), ['body','body','title','tags']);
  assert.deepEqual(plan.conflicts.slice(0,2).map(c => c.start), [0,2]);
  for (const incomplete of [[], ['mine'], ['mine',,'mine','mine'], ['mine','latest','other','latest']]) {
    assert.equal(plan.resolve(incomplete), null);
  }
  const picked = plan.resolve(['latest','mine','latest','mine']);
  assert.deepEqual(picked, {
    id:'a', version:'v2', body:'远端一\n\n本地二\n\n更新三\n', title:'Saved', tags:[], summary:'Note'
  });
  assert.deepEqual(plan.resolve(['mine','latest','mine','latest']), {
    ...picked, body:'本地一\n\n远端二\n\n更新三\n', title:'Local', tags:['new']
  });
  assert.equal(picked.body, '远端一\n\n本地二\n\n更新三\n');
});

test('Recovery: custom passages preserve clean edits, replace whole ranges and never replace fields', () => {
  const base = {id:'a', version:'v1', title:'Base', body:'A\nB\nC\nD\nE\nF\nG\n'};
  const mine = {...base, title:'Here', body:'A\nHere\nC\nD\nMine\nF\nG\n', tags:['local']};
  const saved = {...base, version:'v2', title:'There', body:'A\nThere\nC\nD\nTheirs\nF\nRemote\n'};
  const plan = Recovery.planArticleMerge(base, mine, saved);
  const mixed = [{text:'手写 🍎\r\nSecond\rThird '}, {text:''}, 'latest'];
  assert.deepEqual(plan.resolve(mixed), {
    id:'a', version:'v2', title:'There', tags:['local'], body:'A\n手写 🍎\nSecond\nThird \nC\nD\nF\nRemote\n'
  });
  assert.equal(mixed[0].text, '手写 🍎\r\nSecond\rThird ');
  assert.equal(plan.resolve([{text:''}, 'mine', 'mine']).body, 'A\nC\nD\nMine\nF\nRemote\n');
  for (const choices of [
    ['mine', 'latest', {text:'not a title'}], [null, 'latest', 'mine'],
    [{text:false}, 'latest', 'mine'], [{text:'mixed\n<<<<<<< HEAD\n'}, 'mine', 'latest'],
    [{text:'mine'}, {text:''}]
  ]) assert.equal(plan.resolve(choices), null);
  assert.equal(plan.resolve(['mine', 'latest', 'mine']).body, 'A\nHere\nC\nD\nTheirs\nF\nRemote\n');
});

test('Recovery: source-only custom text checks the whole result in UTF-8 without truncation', () => {
  const base = {id:'article', version:'a', sourceOnly:true, body:'A\noriginal\nB'};
  const mine = {...base, body:'A\nlocal\nB'};
  const saved = {...base, version:'b', body:'A\nremote\nB'};
  const plan = Recovery.planArticleMerge(base, mine, saved);
  const text = '🍎'.repeat((1024 * 1024 - 4) / 4);
  const result = plan.resolve([{text}]);
  assert.equal(result.version, 'b');
  assert.equal(Buffer.byteLength(result.body), 1024 * 1024);
  assert.equal(plan.resolve([{text:text+'!'}]), null);
  assert.equal(plan.preview([{text:text+'!'}]).tooLarge, true);
  assert.equal(plan.resolve([{text:''}]).body, 'A\nB');
  const full = Recovery.planArticleMerge({...base, body:'One'}, {...mine, body:'Two'},
    {...saved, body:'Three'});
  assert.equal(full.resolve([{text:''}]).body, '');
  assert.equal(full.resolve([{text:'<b>literal</b>\r\n'}]).body, '<b>literal</b>\n');
});

test('Recovery: a broad deletion and overlapping edits form one complete choice', () => {
  const base = {id:'a', version:'v1', body:'A\nB\nC\nD\nE\nF'};
  const mine = {...base, body:'A\nE\nFinal'};
  const saved = {...base, version:'v2', body:'A\nNew B\nC\nNew D\nE\nF'};
  const plan = Recovery.planArticleMerge(base, mine, saved);
  assert.equal(plan.conflicts.length, 1);
  assert.deepEqual(plan.conflicts[0].base, ['B','C','D']);
  assert.deepEqual(plan.conflicts[0].mine, []);
  assert.deepEqual(plan.conflicts[0].latest, ['New B','C','New D']);
  assert.equal(plan.resolve(['mine']).body, mine.body);
  assert.equal(plan.resolve(['latest']).body, 'A\nNew B\nC\nNew D\nE\nFinal');
});

test('Recovery: all pairs of single ranges preserve both edits or offer both exact variants', () => {
  const lines = ['甲', 'B', '🍎', 'D', '末', 'e\u0301'];
  const base = {id:'article', version:'v1', body:lines.join('\n')};
  function edits(side) {
    const ranges = [];
    for (let start = 0; start <= lines.length; start++) {
      for (let end = start; end <= lines.length; end++) {
        for (const replacement of [[], [side], [side, side + '2']]) {
          if (end !== start || replacement.length) ranges.push({start, end, replacement});
        }
      }
    }
    return ranges;
  }
  function apply(...changes) {
    const result = lines.slice();
    for (const edit of changes.sort((a,b) => b.start - a.start)) {
      result.splice(edit.start, edit.end - edit.start, ...edit.replacement);
    }
    return result.join('\n');
  }
  for (const a of edits('local')) for (const b of edits('remote')) {
    const mine = {...base, body:apply(a)}, latest = {...base, version:'v2', body:apply(b)};
    const plan = Recovery.planArticleMerge(base, mine, latest);
    const overlap = a.start === b.start || (a.start < b.end && b.start < a.end);
    if (!overlap) {
      // Includes an empty body on one side and an append on the other.
      assert.equal(plan.resolve()?.body, apply(a, b));
    } else if (mine.body === latest.body) {
      assert.equal(plan.resolve()?.body, mine.body);
    } else {
      assert.equal(plan.resolve(), null);
      assert.equal(plan.conflicts.length, 1);
      assert.equal(plan.resolve(['mine']).body, mine.body);
      assert.equal(plan.resolve(['latest']).body, latest.body);
    }
  }
});

test('Recovery: source-only insertions, missing ancestors and stale or too-large choices', () => {
  const base = {id:'a', version:'one', sourceOnly:true, body:'A\nB\n'};
  const mine = {id:'a', version:'one', body:'A\nMine\nB\n'};
  const saved = {...base, version:'two', body:'A\nSaved\nB\n', title:'File title'};
  const plan = Recovery.planArticleMerge(base, mine, saved);
  assert.deepEqual(plan.conflicts[0].base, []);
  assert.deepEqual(plan.resolve(['mine']), {...mine, version:'two'});
  assert.equal(plan.resolve(['latest']).body, saved.body);
  for (const original of [null, {...base, version:'old'}, {...base, id:'other'}]) {
    assert.equal(Recovery.combineArticleEdits(original, mine, saved, ['mine']), null);
  }
  const large = Recovery.planArticleMerge(base, {...mine, body:'A\n' + '文'.repeat(350000) + '\nB\n'}, saved);
  assert.equal(large.resolve(['mine']), null);
  assert.equal(large.resolve(['latest']).body, saved.body);
  const cover = Recovery.planArticleMerge({...base, sourceOnly:false},
    {...mine, coverAttachmentID:'missing'}, {...saved, sourceOnly:false, coverAttachmentID:'kept'});
  assert.equal(cover.resolve(['mine','mine']), null);
  assert.equal(cover.resolve(['latest','latest']).coverAttachmentID, 'kept');
});

test('Recovery: confirmed logout removes only workbench copies and waits for IndexedDB', async () => {
  const storage = createFakeStorage();
  const local = createFakeStorage();
  const session = Core.createSessionStore(storage);
  session.remember('repopress.recovery.d1', 'draft');
  session.remember('repopress.standalone.recovery.d2', 'draft');
  session.remember('layout', 'keep');
  for (const key of ['repopress.idbStash.d1', 'repopress.offlineCaptureQueue.site', 'repopress.studio.offline.site',
    'repopress.offlineCaptureQueue', 'repopress.offline.readingActions', 'unrelated']) local.setItem(key, '1');
  const deleted = [];
  const tx = { objectStore: () => ({ clear() { queueMicrotask(() => tx.oncomplete()); } }) };
  const stash = { openDB: async () => ({ transaction: (name, mode) => {
    assert.equal(name, 'drafts'); assert.equal(mode, 'readwrite'); return tx;
  } }) };
  const host = { sessionStorage: storage, localStorage: local, caches: { delete: async key => deleted.push(key) } };
  assert.equal(await Recovery.clearPairedContent({ stash, session, host }), true);
  assert.deepEqual(deleted, ['repopress-pending-share-v1']);
  assert.deepEqual(Object.keys(local), ['unrelated']);
  assert.deepEqual(Object.keys(storage), ['layout']);
  assert.equal(session.stored('repopress.recovery.d1'), null);
  host.caches.delete = async () => { throw new Error('denied'); };
  assert.equal(await Recovery.clearPairedContent({ stash, session, host }), false);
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
  const explicit = Search.matchCommands(commands, '体检', false, true);
  assert.deepEqual(explicit, filtered);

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

test('writing handoff checks the device, visible row and freshly opened revision before seeking', () => {
  const mark = {id:'abc', version:'rev1', deviceID:'FEEDCAFE', deviceName:'Tablet',
    savedAt:'2026-12-03T12:00:00Z', caret:0};
  const row = {id:'abc', title:'Post'};
  assert.equal(Core.writingHandoffRow(mark, [row], 'FEEDCAFE'), null);
  assert.equal(Core.writingHandoffRow(mark, [row], 'OTHER'), row);
  assert.equal(Core.writingHandoffRow(mark, [{...row, version:'rev2'}], 'OTHER'), null);
  assert.equal(Core.writingHandoffRow(mark, [{...row, isPrivate:true}], 'OTHER'), null);
  assert.equal(Core.writingHandoffRow(mark, [], 'OTHER'), null);
  assert.equal(Core.writingHandoffRow({...mark, savedAt:'bad'}, [row], 'OTHER'), null);
  const body = '# 章节\n~~~\n# ignored\n~~~\n哈哈😀 end\n## Later';
  const doc = { ...row, version:mark.version, body:body.replaceAll('\n','\r\n') };
  assert.deepEqual(Core.writingHandoffTarget(mark, doc, body), {caret:0, heading:'章节'});
  mark.caret = body.indexOf(' end');
  assert.deepEqual(Core.writingHandoffTarget(mark, doc, body), {caret:mark.caret, heading:'章节'});
  for (const caret of [-1, 2.1, body.length + 1, mark.caret - 1]) {
    assert.equal(Core.writingHandoffTarget({...mark, caret}, doc, body), null);
  }
  assert.equal(Core.writingHandoffTarget(mark, doc, body + ' local edit'), null);
  for (const change of [{isPrivate:true}, {version:'rev2'}, {id:'other'}]) {
    assert.equal(Core.writingHandoffTarget(mark, {...doc, ...change}, body), null);
  }
});

test('Writing: local checkpoint, workspace, file, Git and deployment have distinct evidence', () => {
  const saved = (stage, next = {}) => Publish.savePresentation({ article: { publicationStage:stage }, ...next });
  for (const stage of ['verifiedOnline', 'deployed']) {
    assert.equal(saved(stage).status, '线上版本与此提交一致');
    assert.equal(saved(stage, {dirty:true, checkpointFailed:true}).dot, 'conflict');
    assert.equal(saved(stage, {dirty:true, pendingCheckpoint:true}).status, '有修改，尚未保存到 Mac');
    assert.equal(saved(stage, {dirty:true}).status, '修改已暂存于浏览器，尚未保存到 Mac');
    assert.equal(saved(stage, {composing:true}).status, '正在输入，尚未确认');
  }
  for (const stage of ['pushed','waitingForDeployment','verifyingArticle']) {
    assert.equal(saved(stage).status, '已推送，尚未确认上线');
  }
  assert.equal(saved('committedLocally').status, '仅保存在本地仓库');
  assert.equal(saved('draft', {linux:true}).status, '已写入站点文件。');
  assert.equal(saved('draft', {local:true}).status, '已保存到本地草稿。');
  assert.equal(saved('', {article:{filePending:true}}).status, '工作区已保存，项目文件待写入');
  const session = Core.createSessionStore(null);
  session.remember('checkpoint', 'text');
  assert.equal(session.failedWrites.has('checkpoint'), true);
  session.remember('checkpoint', null);
  assert.equal(session.failedWrites.has('checkpoint'), false);
});

test('Recovery preview shows the direction of restoration for body and fields', () => {
  const preview = Recovery.restorePreview({ added:1, removed:2,
    changes:[{label:'标题',current:'当前',restored:'存档'}],
    lines:[{kind:'added',text:'current'}, {kind:'removed',text:'old'}] });
  assert.match(preview, /标题 · 当前 → 存档/);
  assert.match(preview, /− current/);
  assert.match(preview, /\+ old/);
});

test('Areas lifecycle invokes all onLeave callbacks on reset and area deactivation without overwriting', async () => {
  const source = fs.readFileSync(path.join(RESOURCES_DIR, 'workbench-areas.js'), 'utf8');
  const makeNode = (tag = 'div', attrs = {}) => {
    const el = {
      tagName: tag.toUpperCase(),
      dataset: { ...(attrs.dataset || {}) },
      attributes: new Map(),
      children: [],
      hidden: false,
      scrollTop: 0,
      textContent: attrs.textContent || '',
      value: '',
      className: '',
      classList: { add() {}, remove() {} },
      setAttribute(k, v) { this.attributes.set(k, String(v)); },
      removeAttribute(k) { this.attributes.delete(k); },
      hasAttribute(k) { return this.attributes.has(k); },
      getAttribute(k) { return this.attributes.get(k); },
      addEventListener() {},
      querySelector() { return makeNode('button'); },
      querySelectorAll() { return []; },
      append(...nodes) { this.children.push(...nodes); },
      replaceChildren(...nodes) { this.children = [...nodes]; }
    };
    return el;
  };
  const buttons = ['writing', 'images', 'site'].map(area => makeNode('button', { dataset: { area }, textContent: area }));
  const workspace = makeNode('div');
  workspace.querySelectorAll = () => buttons;
  const panel = makeNode('div');
  const recovery = makeNode('details');
  const langSelect = makeNode('select');
  const windowObj = {
    RepoPressEnglish: {},
    scrollY: 0,
    scrollTo() {},
    matchMedia: () => ({ matches: false }),
    addEventListener() {}
  };
  const context = vm.createContext({
    navigator: { language: 'en' },
    window: windowObj,
    NodeFilter: { SHOW_TEXT: 4 },
    sessionStorage: {},
    document: {
      documentElement: { dataset: { workbenchHost: 'mac' } },
      body: { dataset: {}, append() {} },
      visibilityState: 'visible',
      getElementById(id) {
        if (id === 'workbench-language') return langSelect;
        if (id === 'workspace') return workspace;
        if (id === 'area-panel') return panel;
        if (id === 'area-recovery') return recovery;
        return makeNode();
      },
      createElement: tag => makeNode(tag),
      createTreeWalker: () => ({ nextNode: () => null }),
      querySelectorAll: () => [],
      addEventListener() {}
    }
  });
  vm.runInContext(source, context);
  const events = [];
  windowObj.RepoPressAreas.register('images', ctx => {
    ctx.onLeave(() => events.push('cleanup-1'));
    ctx.onLeave(() => events.push('cleanup-2'));
  });
  const controller = windowObj.RepoPressAreas.connect({
    api: async () => ({}),
    notice() {},
    canNavigate: () => true,
    onWriting() {},
    onLeaveWriting() {},
    onSessionStatus() {},
    readState: () => null,
    saveState() {},
    openWriting() {},
    hasEdits: () => false
  });

  controller.setAvailable(['images', 'site']);
  await controller.select('images');
  controller.reset();
  assert.deepEqual(events, ['cleanup-1', 'cleanup-2']);
  // Calling reset again must not re-fire already cleared callbacks.
  controller.reset();
  assert.deepEqual(events, ['cleanup-1', 'cleanup-2']);

  controller.setAvailable(['images']);
  await controller.select('images');
  controller.setAvailable(['writing']);
  assert.deepEqual(events, ['cleanup-1', 'cleanup-2', 'cleanup-1', 'cleanup-2']);
});

test('workbench-areas ui() replaces standalone Mac host references without corrupting Machine or Macro', () => {
  const source = fs.readFileSync(path.join(RESOURCES_DIR, 'workbench-areas.js'), 'utf8');
  const langSelect = { value: '', onchange: null };
  const context = vm.createContext({
    window: { RepoPressEnglish: {} },
    navigator: { language: 'en-US' },
    localStorage: { getItem: () => 'en', setItem() {} },
    location: { reload() {} },
    NodeFilter: { SHOW_TEXT: 4 },
    document: {
      documentElement: { dataset: { workbenchHost: 'linux', workbenchEdition: 'nas' } },
      body: { dataset: {} },
      getElementById: id => (id === 'workbench-language' ? langSelect : null),
      createTreeWalker: () => ({ nextNode: () => null }),
      querySelectorAll: () => [],
      addEventListener() {}
    }
  });
  vm.runInContext(source, context);
  assert.equal(context.ui('Saved to Mac.'), 'Saved to NAS.');
  assert.equal(context.ui('从 Mac 端同步'), '从 NAS 端同步');
  assert.equal(context.ui('Machine learning and Macro expansion'), 'Machine learning and Macro expansion');
});

test('Core: extractPairingCode parses raw codes, URLs with #code/?code, and terminal lines', () => {
  const hex = 'a'.repeat(64);
  assert.equal(Core.extractPairingCode(hex), hex);
  assert.equal(Core.extractPairingCode(`  https://nas.local:18462/#code=${hex}  `), hex);
  assert.equal(Core.extractPairingCode(`http://192.168.1.10:18462/?foo=1&code=${hex}`), hex);
  assert.equal(Core.extractPairingCode(`Pair within two minutes: https://nas.example/#code=${hex}`), hex);
  assert.equal(Core.extractPairingCode('   '), '');
});

test('Core: formattedRange supports touch indent, outdent, moveUp, and moveDown', () => {
  const indented = Core.formattedRange('indent', 'alpha\nbeta\ngamma', 2, 8);
  assert.equal(indented.replacement, '  alpha\n  beta');
  assert.equal(indented.from, 0);
  assert.equal(indented.to, 10);
  assert.equal(indented.selectFrom, 4);
  assert.equal(indented.selectTo, 12);

  const outdented = Core.formattedRange('outdent', '  alpha\n\tbeta', 4, 11);
  assert.equal(outdented.replacement, 'alpha\nbeta');
  assert.equal(outdented.selectFrom, 2);
  assert.equal(outdented.selectTo, 8);

  const movedUp = Core.formattedRange('moveUp', 'first\nsecond\nthird', 8, 8);
  assert.equal(movedUp.from, 0);
  assert.equal(movedUp.to, 12);
  assert.equal(movedUp.replacement, 'second\nfirst');
  assert.equal(Core.formattedRange('moveUp', 'first\nsecond', 1, 1), null);

  const movedDown = Core.formattedRange('moveDown', 'first\nsecond\nthird', 2, 2);
  assert.equal(movedDown.from, 0);
  assert.equal(movedDown.to, 12);
  assert.equal(movedDown.replacement, 'second\nfirst');
  assert.equal(Core.formattedRange('moveDown', 'first\nsecond', 8, 8), null);
});

test('Transport: isSSEStale and reconnectSSEIfStale replace stale streams on mobile wake', async () => {
  let opens = 0;
  let aborts = 0;
  let releases = 0;
  const fetchImpl = (_url, init) => {
    opens += 1;
    init.signal?.addEventListener('abort', () => { aborts += 1; });
    const stream = new ReadableStream({
      cancel() { releases++; },
      start(controller) {
        controller.enqueue(new TextEncoder().encode(': ping\n\n'));
      }
    });
    return Promise.resolve({ ok: true, status: 200, body: stream });
  };
  const transport = Transport.createTransport({
    fetchImpl,
    getToken: () => 'tok',
    getTabID: () => 'tab1',
    getDeviceKey: () => null,
    getSiteID: () => 's1',
    isOnline: () => true,
    setOnline() {},
    onOffline() {},
    onExpired() {},
    onNotice() {},
    onRenderControls() {},
    onSiteRefresh() {},
    onSSEConnected() {},
    onSSEEvent() {},
    streamIdleMs: 60000
  });
  transport.startSSE();
  await new Promise(r => setTimeout(r, 20));
  assert.equal(opens, 1);
  assert.equal(transport.isSSEActive(), true);
  assert.equal(transport.isSSEStale(60000), false);
  // Stale threshold of 0ms forces an immediate abort & fresh reconnect
  assert.equal(transport.reconnectSSEIfStale(0), true);
  await new Promise(r => setTimeout(r, 20));
  assert.equal(aborts, 1);
  assert.equal(opens, 2);
  transport.stopSSE();
  assert.equal(aborts, 2);
  assert.equal(releases, 2);
});

test('Mobile UX contracts: P0/P1/P2 markup, CSS safety, and helper exports are present', () => {
  const html = fs.readFileSync(path.join(RESOURCES_DIR, 'workbench.html'), 'utf8');
  const css = fs.readFileSync(path.join(RESOURCES_DIR, 'workbench.css'), 'utf8');
  const libraryJS = fs.readFileSync(path.join(RESOURCES_DIR, 'workbench-library.js'), 'utf8');
  const siteJS = fs.readFileSync(path.join(RESOURCES_DIR, 'workbench-site.js'), 'utf8');
  const aiJS = fs.readFileSync(path.join(RESOURCES_DIR, 'workbench-ai.js'), 'utf8');
  const areasJS = fs.readFileSync(path.join(RESOURCES_DIR, 'workbench-areas.js'), 'utf8');

  assert.match(html, /apple-mobile-web-app-capable/u);
  assert.match(html, /id="image-file"[^>]*multiple/u);
  assert.match(html, /id="mobile-remember-banner"/u);
  assert.match(html, /id="pair-standalone-hint"/u);
  assert.match(html, /id="inspector-sheet-toggle"/u);
  assert.match(html, /data-format="indent"/u);
  assert.match(html, /data-action="quick-ai"/u);

  assert.match(css, /-webkit-text-size-adjust:\s*100%/u);
  assert.match(css, /\.site-workspace:not\(\.showing-detail\)\s+\.site-sidebar/u);
  assert.match(css, /\.library-workspace\.showing-detail\.inspector-open\s+\.library-inspector/u);
  assert.match(css, /body\.mobile-body-keyboard\s+#format-toolbar/u);
  assert.match(css, /\.library-selection-bar\.at-selection\.is-touch-docked/u);
  assert.match(css, /\.podcast-player\.is-collapsed/u);

  assert.match(libraryJS, /library-doc-inspector-toggle/u);
  assert.match(libraryJS, /navigator\.mediaSession/u);
  assert.match(libraryJS, /reading-article-footer/u);
  assert.match(libraryJS, /window\.addEventListener\('scroll',\s*updateReadingProgress/u);
  assert.match(siteJS, /window\.innerWidth\s*<=\s*650\)\s*ctx\.showDetail\(\)/u);
  assert.match(aiJS, /document\.addEventListener\('selectionchange'/u);
  assert.match(aiJS, /wasNearBottom/u);
  assert.match(areasJS, /prepareImageUpload/u);
});

test('Wave 2 NAS parity UI contracts: partial restore, slug redirect, rich-text, devices, backups, health suppressions, auto-WebP, AI batch', () => {
  const wbJS = fs.readFileSync(path.join(RESOURCES_DIR, 'workbench.js'), 'utf8');
  const siteJS = fs.readFileSync(path.join(RESOURCES_DIR, 'workbench-site.js'), 'utf8');
  const mediaJS = fs.readFileSync(path.join(RESOURCES_DIR, 'workbench-media.js'), 'utf8');
  const aiJS = fs.readFileSync(path.join(RESOURCES_DIR, 'workbench-ai.js'), 'utf8');
  const transportJS = fs.readFileSync(path.join(RESOURCES_DIR, 'workbench-transport.js'), 'utf8');

  assert.match(wbJS, /RepoPressVersions/u);
  const versionsJS = fs.readFileSync(path.join(RESOURCES_DIR, 'workbench-versions.js'), 'utf8');
  assert.match(versionsJS, /version-partial-restore/u);
  assert.match(wbJS, /unpublish-impact/u);
  assert.match(wbJS, /slug-impact/u);
  assert.match(wbJS, /slug-apply/u);
  assert.match(wbJS, /export-richtext/u);
  const assetsJS = fs.readFileSync(path.join(RESOURCES_DIR, 'workbench-assets.js'), 'utf8');
  assert.match(assetsJS, /repopress\.autoWebP/u);
  assert.match(wbJS, /window\.workbenchAssets\.webp\(\)/u);
  assert.match(wbJS, /window\.workbenchAssets\.setWebp\(/u);

  assert.match(siteJS, /showDevices/u);
  assert.match(siteJS, /device-revoke/u);
  assert.match(siteJS, /site\/backups/u);
  assert.match(siteJS, /site\/backup-run/u);
  assert.match(siteJS, /site\/backup-download/u);
  assert.match(siteJS, /site\/health-suppress/u);
  assert.match(siteJS, /site\/link-audit/u);

  assert.match(mediaJS, /auto-webp-wrap/u);
  assert.match(mediaJS, /assets\.webp\(\)/u);
  assert.match(mediaJS, /assets\.setWebp\(/u);
  assert.match(assetsJS, /settings\(\)\.format==='original' && webp\(\)/u);
  assert.match(transportJS, /site\/backup-download/u);

  assert.match(aiJS, /ai\/test/u);
  assert.match(aiJS, /ai\/batch-preview/u);
  assert.match(aiJS, /ai\/batch-apply/u);
});

test('Wave 3 NAS parity UI contracts: AI review modes, writing stats heatmap, workspace exchange, RSS smart view management', () => {
  const wbJS = fs.readFileSync(path.join(RESOURCES_DIR, 'workbench.js'), 'utf8');
  const css = fs.readFileSync(path.join(RESOURCES_DIR, 'workbench.css'), 'utf8');
  const siteJS = fs.readFileSync(path.join(RESOURCES_DIR, 'workbench-site.js'), 'utf8');
  const aiJS = fs.readFileSync(path.join(RESOURCES_DIR, 'workbench-ai.js'), 'utf8');
  const libraryJS = fs.readFileSync(path.join(RESOURCES_DIR, 'workbench-library.js'), 'utf8');

  assert.match(aiJS, /terminologyReview/u);
  assert.match(aiJS, /internalLinksReview/u);
  assert.match(aiJS, /preview\.mode === 'review'/u);

  assert.match(wbJS, /writing-stats/u);
  assert.match(wbJS, /writing-heatmap-grid/u);
  assert.match(css, /\.writing-heatmap-cell/u);

  assert.match(siteJS, /showWorkspaceExchange/u);
  assert.match(siteJS, /site\/exchange-export/u);
  assert.match(siteJS, /site\/exchange-preview/u);
  assert.match(siteJS, /site\/exchange-import/u);

  assert.match(libraryJS, /reading\/smart-view-save/u);
  assert.match(libraryJS, /reading\/smart-view-remove/u);
});

test('Wave 4 Core block builders: tables, dynamic-fence code blocks, callouts, details, and footnote numbering', () => {
  const table = Core.buildMarkdownTable({ cols: 3, rows: 2, align: 'center', headers: ['功能', 'NAS|版'] });
  assert.match(table, /^\| 功能 \| NAS\\\|版 \| 列 3 \|\n\| :---: \| :---: \| :---: \|/u);
  assert.equal(table.split('\n').length, 4);

  const code = Core.buildCodeBlock({ language: 'markdown', code: '```js\nconsole.log(1)\n```' });
  assert.ok(code.startsWith('````markdown\n'));
  assert.ok(code.endsWith('\n````'));

  const callout = Core.buildCalloutBlock({ kind: 'WARNING', title: '注意', body: '第一行\n\n第二行' });
  assert.equal(callout, '> [!WARNING] 注意\n> 第一行\n>\n> 第二行');

  const details = Core.buildDetailsBlock({ summary: '展开<配置>', body: '详细内容' });
  assert.equal(details, '<details>\n<summary>展开配置</summary>\n\n详细内容\n</details>');

  const sampleBody = '正文[^1]与[^3]\n```md\n[^99]\n```\n';
  assert.equal(Core.nextFootnoteIndex(sampleBody), 4);
  const fn = Core.buildFootnoteInsertion({ bodyText: sampleBody, noteText: '来源链接' });
  assert.equal(fn.number, 4);
  assert.equal(fn.reference, '[^4]');
  assert.equal(fn.definition, '[^4]: 来源链接');
});

test('Wave 4 Offline reader store: caches docs with LRU eviction, queues offline reading states, and clears on sign-out', async () => {
  const source = fs.readFileSync(path.join(RESOURCES_DIR, 'workbench-areas.js'), 'utf8');
  const fakeStorage = createFakeStorage();
  const listeners = new Map();
  const context = vm.createContext({
    navigator: { language: 'zh-Hans' },
    localStorage: fakeStorage,
    window: {
      RepoPressEnglish: {},
      addEventListener(name, fn) { listeners.set(name, fn); }
    },
    NodeFilter: { SHOW_TEXT: 4 },
    document: {
      documentElement: { dataset: { workbenchHost: 'linux', workbenchMode: 'full', workbenchEdition: 'nas' } },
      getElementById: () => ({}), createTreeWalker: () => ({ nextNode: () => null }), querySelectorAll: () => []
    }
  });
  vm.runInContext(source, context);

  const store = context.window.RepoPressAreas.createOfflineReaderStore({ storage: fakeStorage, indexedDBImpl: null });
  await store.put('reading', { id: 'r1', title: 'Offline RSS', body: 'Full text body', read: false, starred: false });
  await store.put('library', { id: 'l1', title: 'Saved Note', body: 'Knowledge text' });
  assert.equal(await store.count('reading'), 1);
  assert.equal(await store.count('library'), 1);
  assert.equal((await store.get('reading', 'r1')).title, 'Offline RSS');
  assert.equal((await store.list('reading', { query: 'full text' })).length, 1);

  await store.queueReadingState('r1', { read: true, starred: true });
  assert.equal(store.pendingReadingStates().length, 1);
  assert.equal((await store.get('reading', 'r1')).read, true);

  const applied = [];
  const flushed = await store.flushReadingStates(async patch => { applied.push(patch); });
  assert.equal(flushed.flushed, 1);
  assert.equal(flushed.remaining, 0);
  assert.deepEqual(JSON.parse(JSON.stringify(applied)), [{ id: 'r1', read: true, starred: true }]);

  // Verify workbench-disconnect clears the singleton offline cache
  await context.window.RepoPressAreas.offlineReader.put('reading', { id: 'x', title: 'Private', body: 'Secret' });
  assert.equal(await context.window.RepoPressAreas.offlineReader.count('reading'), 1);
  listeners.get('workbench-disconnect')?.();
  await new Promise(r => setTimeout(r, 10));
  assert.equal(await context.window.RepoPressAreas.offlineReader.count('reading'), 0);
});

test('Wave 4 Mobile UX & A11y contracts: insert-block sheet, offline cache hooks, ARIA states & high-contrast tokens', () => {
  const html = fs.readFileSync(path.join(RESOURCES_DIR, 'workbench.html'), 'utf8');
  const css = fs.readFileSync(path.join(RESOURCES_DIR, 'workbench.css'), 'utf8');
  const wbJS = fs.readFileSync(path.join(RESOURCES_DIR, 'workbench.js'), 'utf8');
  const libraryJS = fs.readFileSync(path.join(RESOURCES_DIR, 'workbench-library.js'), 'utf8');
  const siteJS = fs.readFileSync(path.join(RESOURCES_DIR, 'workbench-site.js'), 'utf8');
  const mediaJS = fs.readFileSync(path.join(RESOURCES_DIR, 'workbench-media.js'), 'utf8');
  const aiJS = fs.readFileSync(path.join(RESOURCES_DIR, 'workbench-ai.js'), 'utf8');

  assert.match(html, /id="insert-block-btn"[^>]*aria-haspopup="dialog"/u);
  assert.match(wbJS, /function openInsertBlockDialog/u);
  assert.match(wbJS, /window\.RepoPressBlocks\.open\(/u);
  const blocksJS = fs.readFileSync(path.join(RESOURCES_DIR, 'workbench-blocks.js'), 'utf8');
  assert.match(blocksJS, /id = 'insert-block-dialog'/u);
  assert.match(css, /\.insert-block-tabs button\.is-active \{ background: var\(--primary-fill\); color: var\(--on-primary\)/u);
  assert.match(libraryJS, /openOfflineCacheDialog/u);
  assert.match(libraryJS, /aria-haspopup', 'menu'/u);
  assert.match(libraryJS, /sidebarToggleBtn\.setAttribute\('aria-expanded'/u);
  assert.equal(/[^a-zA-Z0-9_.]api\(/u.test(libraryJS), false, 'workbench-library.js must use ctx.api(...) instead of bare api(...)');
  assert.match(libraryJS, /window\.RepoPressCore\.markdownToHTML/u);
  assert.match(libraryJS, /window\.RepoPressCore\.safeExternalURLString/u);
  const coreMod = require(path.join(RESOURCES_DIR, 'workbench-core.js'));
  assert.equal(coreMod.safeExternalURLString('https://user:pass@example.com/a'), null);
  assert.equal(coreMod.safeExternalURLString('/docs/guide', 'https://example.com/base/'), 'https://example.com/docs/guide');
  assert.equal(coreMod.markdownToHTML('[cred](https://u:p@example.com/x)').includes('href='), false);
  assert.match(wbJS, /openInsertBlockDialog\(insertBlockBtn\)/u);
  assert.match(css, /\.area-form label\.inline-check \{ display: inline-flex;/u);
  assert.match(siteJS, /sidebarToggle\.setAttribute\('aria-expanded'/u);
  assert.match(mediaJS, /toggle-sidebar'\)\?\.setAttribute\('aria-expanded'/u);
  assert.match(aiJS, /dlg\.setAttribute\('aria-labelledby', titleID\)/u);
});

test('writing metrics track the last edit, not a merged undo step, with exact UTF-16 line starts', () => {
  const history = { text: '第一段\n二 e\u0301cole\n', undo: [], redo: [], typedAt: 0 };
  let metrics = Core.writingMetrics(history.text);
  let seed = 932733;
  const random = n => (seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0) % n;
  const edits = ['', '新', 'x', '\n', '　', '👩🏽‍💻', '\n## emoji 😃\n', '\u0301', '\n\n', 'é', '\r\n', 'x_y', '𠀀', 'ق'];
  function replace(start, length, insert, now) {
    const old = history.text;
    const text = old.slice(0,start) + insert + old.slice(start + length);
    const end = start + insert.length;
    const step = Core.recordBodyEdit(history, text, 'insertText', [start,start + length], [end,end], now);
    if (step) {
      const next = Core.writingMetrics(text, metrics, step);
      assert.deepEqual(next, Core.writingMetrics(text));
      const inverse = {start:step.start, added:step.removed, removed:step.added};
      assert.deepEqual(Core.writingMetrics(old,next,inverse), metrics);
      metrics = next;
    } else assert.equal(old,text);
  }
  replace(0,0,'A',1);
  replace(1,0,'B',2);
  assert.equal(history.undo.length,1);
  replace(0,history.text.length,'\n\n',3);
  replace(1,1,'abc',4);
  for (let i = 0; i < 1500; i++) {
    const start = random(history.text.length + 1);
    replace(start, Math.min(random(5),history.text.length - start), edits[random(edits.length)], i + 5);
  }
  const paste = '中文\n'.repeat(70000);
  replace(0,history.text.length,paste,5000);
  replace(history.text.length - 1,1,'',5001);
});

test('shared edit history coalesces typing and separates cursor jumps', () => {
  const history = { text: '', undo: [], redo: [1], typedAt: 0 };
  Core.recordBodyEdit(history, 'a', 'insertText', [0, 0], [1, 1], 20);
  Core.recordBodyEdit(history, 'ab', 'insertText', [1, 1], [2, 2], 45);
  assert.equal(history.undo.length, 1);
  assert.equal(history.undo[0].added, 'ab');
  assert.deepEqual(history.redo, []);
  Core.recordBodyEdit(history, 'cab', 'insertText', [0, 0], [1, 1], 60);
  assert.equal(history.undo.length, 2);
  assert.deepEqual(Core.normalizeTags('one， two; three'), ['one', 'two', 'three']);
  assert.equal(Core.formatShortDate('invalid'), '');
});

test('Keeping the selected article visible only scrolls its list when the reader was following it', () => {
  const list = { clientHeight: 300, scrollTop: 420,
    getBoundingClientRect: () => ({ top:100, bottom:400 }),
    querySelector: () => ({ getBoundingClientRect: () => ({ top, bottom: top + 50 }) }) };
  let top = 320;
  assert.equal(Flow.visibleRow(list), true);
  top = -320;
  Flow.followRow(list);
  assert.equal(list.scrollTop, 0);
  top = 500;
  assert.equal(Flow.visibleRow(list), false);
  Flow.followRow(list);
  assert.equal(list.scrollTop, 150);
  assert.match(Flow.gitLabel('noRepository', x => x), /未初始化/);
  assert.match(Flow.gitLabel('disabled', x => x), /未允许/);
  assert.equal(Flow.gitLabel(null, x => x), '');
});

test('Offline capture retry keeps rejected items, concurrent additions and separate sites', async () => {
  const storage = new Map();
  const sandbox = { module: {}, localStorage: { getItem:k=>storage.get(k), setItem:(k,v)=>storage.set(k,v), removeItem:k=>storage.delete(k) },
    crypto: {}, navigator: { onLine:true } };
  runInNewContext(fs.readFileSync(path.join(RESOURCES_DIR, 'workbench-flow.js'), 'utf8'), sandbox);
  let site = 'one';
  const queue = sandbox.module.exports.captureQueue({
    scope: () => site, session: () => true, nas:true, ui:key=>key, notice() {},
    async api(_, row) {
      if (row.title === 'bad') throw { status:403 };
      queue.enqueue({title:'later'});
    }
  });
  assert.ok(queue.enqueue({title:'first'}));
  assert.ok(queue.enqueue({title:'bad'}));
  await queue.flush();
  assert.deepEqual(Array.from(queue.list(), r=>r.title), ['bad','later']);
  site = 'two';
  assert.equal(queue.list().length,0);
  for (let i=0;i<20;i++) assert.ok(queue.enqueue({title:i}));
  assert.equal(queue.enqueue({title:'overflow'}),false);
  assert.equal(queue.list()[0].title,0);
});


test('Writing shortcuts and citations preserve paragraphs and label the source', () => {
  const editor = require(path.join(RESOURCES_DIR, 'workbench-editor.js'));
  assert.equal(editor.slashStart('a\n  ', 4), true);
  assert.equal(editor.slashStart('https:', 6), false);
  assert.equal(editor.slashStart('    ', 4), false);
  assert.equal(editor.sourceLine('book', 'file:///tmp'), 'book');
  assert.equal(editor.citation('a\nb', 'doc', 'https://example.org/'),
    '\n\n> a\n> b\n>\n> — [doc](<https://example.org/>)\n\n');
});

test('Writing shortcuts share the native mappings and respect focus, composition and modifiers', () => {
  const editor = require(path.join(RESOURCES_DIR, 'workbench-editor.js'));
  for (const mod of ['metaKey', 'ctrlKey']) {
    const action = (key, extra = {}, editing = true) =>
      editor.shortcutAction({ key, [mod]: true, ...extra }, editing);
    assert.equal(action('k'), 'link');
    assert.equal(action('k', {}, false), null);
    assert.equal(action('K', { shiftKey: true }, false), 'palette');
    assert.equal(action('/'), 'comment');
    assert.equal(action('/', {}, false), null);
    assert.equal(action('/', { altKey: true }, false), 'shortcuts');
    assert.equal(action('÷', { altKey: true, code: 'Slash' }), 'shortcuts');
    for (const extra of [{ isComposing: true }, { defaultPrevented: true }, { altKey: true },
      { metaKey: true, ctrlKey: true }]) assert.equal(action('k', extra), null);
    assert.equal(action('/', { shiftKey: true }), null);
    assert.equal(action('/', { altKey: true, getModifierState: k => k === 'AltGraph' }), null);
  }
  assert.equal(editor.shortcutAction({ key: '/' }, true), null);
  assert.equal(editor.shortcutLabel('palette', true), '⇧⌘K');
  assert.equal(editor.shortcutLabel('shortcuts', false), 'Ctrl+Alt+/');
  assert.equal(editor.shortcutLabel('link', false), 'Ctrl+K');
  const line = editor.commentRange('before\n  中英🙂  \nafter', 10, 10);
  assert.equal(line.replacement, '<!--   中英🙂   -->');
  assert.equal(editor.commentRange(line.replacement, 0, line.replacement.length).replacement, '  中英🙂  ');
  assert.equal(editor.commentRange('x paragraph y', 2, 11).replacement, '<!-- paragraph -->');
});

test('Slash commands use the same Markdown formatting as the toolbar and leave literal text alone', () => {
  const editor = require(path.join(RESOURCES_DIR, 'workbench-editor.js'));
  const context = {window: {RepoPressCore: Core, RepoPressEditor: editor}, document: {body: {dataset: {writingConnect:'manual'}}}};
  vm.runInNewContext(fs.readFileSync(path.join(RESOURCES_DIR, 'workbench-writing.js'), 'utf8'), context);
  const writing = context.window.RepoPressWriting;
  const trigger = text => writing.detectCompletionTrigger(text, text.length);
  for (const text of ['https://example.org', 'a/b', '    /h2', '/a/b', '~~~\n/h2', '```sh\n/table',
    '````\n```\n/h2', '  \t/h2', 'path /table', 'two / three', 'echo /h2',
    'inline ` /code', '- sentence /task']) assert.equal(trigger(text), null, text);
  assert.equal(trigger('~~~\n/path\n~~~\n  /h2').query, 'h2');
  assert.equal(trigger('> /table').query, 'table');
  assert.equal(trigger('  > 1. - [x] /ta').query, 'ta');
  assert.equal(trigger('>/h2').query, 'h2');
  assert.equal(trigger('[[Article').trigger, '[[');
  assert.equal(trigger('@source').trigger, '@');
  assert.equal(trigger('![](/upload').trigger, '](');
  const candidates = text => editor.slashCandidates(trigger(text), writing.formattedRange, key => key);
  for (const command of ['h1','h2','h3','quote','list','ol','task','code','table','callout','link']) {
    const token = '/' + command;
    const [item] = candidates('🙂\n  ' + token);
    assert.equal(item.title, token);
    assert.equal(item.expectedText, token);
    assert.deepEqual(item.range, { location: 5, length: token.length });
    const kind = ({list:'bullet', ol:'numbered', code:'codeblock'})[command] || command;
    const edit = writing.formattedRange(kind, '', 0, 0);
    assert.equal(item.replacement, edit.replacement);
    assert.deepEqual(item.selection, {location: 5 + edit.selectFrom, length: edit.selectTo - edit.selectFrom});
  }
  assert.equal(candidates('/H2')[0].replacement, '## ');
  assert.equal(candidates('/表格')[0].title, '/table');
  assert.equal(candidates('/unknown').length, 0);
  const local = candidates('/ta');
  const custom = { title: '/tagline', replacement: 'Summary' };
  const merged = editor.mergeSlashCandidates(local, [{ title:'/table' }, custom]);
  assert.equal(merged.filter(item => item.title === '/table').length, 1);
  assert.equal(merged.at(-1), custom);
});

test('Typing a new slash command, switching documents or going offline supersedes pending completions', async () => {
  const editor = require(path.join(RESOURCES_DIR, 'workbench-editor.js'));
  const node = () => Object.assign(new EventTarget(), {
    dataset:{}, classList:{ toggle() {}, add() {}, remove() {} }, rows:[],
    setAttribute() {}, removeAttribute() {}, append() {},
    replaceChildren(...rows) { this.rows = rows; }, querySelectorAll() { return this.rows; }
  });
  const body = Object.assign(node(), {value:'', selectionStart:0, selectionEnd:0});
  const nodes = { body, tableToolbar:node(), completionPopover:node() };
  const window = Object.assign(new EventTarget(), {RepoPressCore:Core, RepoPressEditor:editor});
  const document = Object.assign(new EventTarget(), {
    body:{dataset:{writingConnect:'manual'}}, documentElement:node(), createElement:node,
    getElementById:id => nodes[id] ?? null, querySelectorAll:() => []
  });
  const timers = new Set();
  const tick = () => { for (const run of timers) run(); timers.clear(); };
  vm.runInNewContext(fs.readFileSync(path.join(RESOURCES_DIR, 'workbench-writing.js'), 'utf8'), {
    window, document, workbenchSourceOnly:false, TextEncoder,
    setTimeout:fn => { timers.add(fn); return fn; }, clearTimeout:fn => timers.delete(fn)
  });
  let id = 'one', online = true, editable = true;
  const pending = [], edits = [];
  const writing = window.RepoPressWriting;
  writing.connect({
    getDocument:() => ({id}), canEdit:() => editable, canFetchCompletions:() => online,
    slashCandidates:state => editor.slashCandidates(state, writing.formattedRange, key => key),
    applyCompletion:edit => edits.push(edit.replacement),
    api:() => new Promise(resolve => pending.push(resolve))
  });
  const input = text => {
    body.value = text;
    body.selectionStart = body.selectionEnd = text.length;
    body.dispatchEvent(new Event('input'));
  };
  const key = key => body.dispatchEvent(Object.assign(new Event('keydown', {cancelable:true}), {key}));
  const respond = async () => {
    pending.shift()({candidates:[{title:'late',replacement:'stale'}]});
    await new Promise(resolve => setImmediate(resolve));
  };
  input('/custom'); tick();
  input('/h2');
  await respond();
  assert.equal(nodes.completionPopover.rows.length,1);
  assert.equal(key('Enter'),false);
  assert.deepEqual(edits,['## ']);
  input('/another'); tick();
  id = 'two';
  window.dispatchEvent(new Event('workbench:draft-opened'));
  await respond();
  assert.equal(nodes.completionPopover.hidden,true);
  input('/table'); tick();
  assert.equal(key('Escape'),false);
  await respond();
  assert.equal(nodes.completionPopover.hidden,true);
  online = false;
  input('/h3'); tick();
  assert.equal(key('Tab'),false);
  assert.deepEqual(edits,['## ','### ']);
  editable = false;
  input('/h2'); tick();
  assert.equal(key('Enter'),true);
  assert.equal(pending.length,0);
  assert.deepEqual(edits,['## ','### ']);
});

test('Media presets clamp dimensions and similarity only suggests close thumbnails', () => {
  const assets = require(path.join(RESOURCES_DIR, 'workbench-assets.js'));
  assert.deepEqual(assets.options({quality:108,dimension:120,format:'svg'}),
    {quality:100,dimension:320,format:'original'});
  assert.equal(assets.distance([1,2,3,4],[1,2,3,4]),0);
  assert.ok(assets.distance([0,0,0,255],[255,255,255,255])>9);
});

test('Source triage combines annotations and suggests normalized URL or title matches', () => {
  const notes = require(path.join(RESOURCES_DIR, 'workbench-notebook.js'));
  const items = [{id:'1',title:'A Note',sourceURL:'https://example.org/a'},
    {id:'2',title:' A   note '}, {id:'3',title:'other',url:'https://example.org/a?utm_source=news#top'},
    {id:'4',title:'different'}];
  assert.deepEqual(notes.duplicates(items[0], items).map(i=>i.id),['2','3']);
  assert.equal(notes.excerpt({body:'body',annotations:[{quote:'First',note:'my note'},{quote:'Second'}]}),
    'First\nmy note\n\nSecond');
});

test('AI selection review identifies a change that also rewrites the rest of the article', () => {
  const tools = require(path.join(RESOURCES_DIR, 'workbench-tools.js'));
  const original={bodyMarkdown:'a海洋b',selectionStart:1,selectionEnd:3,selectedText:'海洋'};
  assert.deepEqual(tools.selectionChange(original,'a山川b'),{before:'海洋',after:'山川'});
  assert.deepEqual(tools.selectionChange(original,'x山川b'),{outside:true});
  assert.equal(tools.selectionChange({...original,selectedText:'stale'},'a山川b'),null);
});

test('Article search chips compose fields and replace only an unfinished prefix', () => {
  assert.equal(Flow.appendSearchPrefix('', 'category:'), 'category:');
  assert.equal(Flow.appendSearchPrefix('category:随笔 tag:', '-tag:'), 'category:随笔 -tag:');
  assert.equal(Flow.appendSearchPrefix('内容  ', 'body:'), '内容 body:');
  assert.equal(Flow.appendSearchPrefix('正文tag:', 'body:'), '正文tag: body:');
  assert.equal(Flow.editorHint(key => key, false, false, false), '输入 / 插入块');
  const full = Flow.editorHint(key => key, true, true, true);
  for (const hint of ['/', '[[', '@', '粘贴图片']) assert.ok(full.includes(hint));
  assert.ok(!Flow.editorHint(key => key, true, false, true).includes('@'));
});

test('Article field search rechecks unsaved copies without resurrecting stale server matches', () => {
  const copy = {title:'Memo', body:'📖 术语 A+B (test)', tags:['本周','速记'], categories:['读书笔记']};
  const {match, matchCopy} = Flow.articleSearch('category:读书 tag:速记 -tag:旧版 body:“a+b (test)”');
  const hit = match(copy);
  assert.deepEqual([hit.field,hit.start,hit.match], ['body',copy.body.indexOf('A'), 'A+B (test)']);
  assert.equal(matchCopy(hit, null), hit);
  assert.deepEqual(matchCopy(null, copy), hit);
  assert.equal(matchCopy(hit, {...copy, body:'old'}), null);
  assert.equal(matchCopy(hit, {...copy, tags:['速记','旧版']}), null);
  assert.equal(matchCopy(hit, {...copy, categories:['速记']}), null);
  assert.equal(Flow.articleSearch('tag:"本周 · 速记"').match(copy), null);
  const exactTag = Flow.articleSearch('tag:"本周 · 速记"').match({...copy,tags:[...copy.tags,'本周 · 速记']});
  assert.equal(exactTag.start, '本周 · 速记 · '.length);
  assert.equal(Flow.articleSearch('body:').match(copy), null);
  assert.equal(Flow.articleSearch('-tag:旧版').match(copy).match, '');
  assert.equal(Flow.articleSearch('a+b (test)').match(copy).field, 'body');
  assert.equal(Flow.articleSearch('a+b  (test)').match(copy), null);
  assert.equal(Flow.articleSearch('tag:速记', true).match(copy), null);
  assert.equal(Flow.articleSearch('body:"术语 A+B"', true).match(copy).field, 'body');
});

test('Writing home uses current visible rows, counts recovery separately and respects the 90-day boundary', () => {
  const studio = require(path.join(RESOURCES_DIR, 'workbench-studio.js'));
  const row = { id:'old', articleState:'ready', siteDraft:false, updatedAt:'2026-02-18' };
  const rows = [row, {...row, id:'local', localDraft:true, updatedAt:'2026-05-18'},
    {...row, id:'private', isPrivate:true, updatedAt:'2026-05-21'},
    {id:'exact', updatedAt:'2026-02-19'}, {id:'none'}];
  const seen = [];
  const groups = studio.homeGroups(rows, item => { seen.push(item.id); return item.id === 'exact'; }, new Date(2026,4,20));
  const ids = group => group.map(item=>item.id);
  assert.deepEqual(ids(groups.recent), ['local','exact','old','none']);
  assert.deepEqual(ids(groups.ready), ['old']);
  assert.deepEqual(ids(groups.tasks), ['exact']);
  assert.deepEqual(ids(groups.stale), ['old']);
  assert.deepEqual(seen, ['old','local','exact','none']);
  const masked = studio.homeGroups([row], () => ({isPrivate:true}), new Date(2026,4,20));
  for (const key of ['recent','ready','tasks','stale']) assert.deepEqual(masked[key], []);
  assert.equal(rows[0].id, 'old');
  assert.deepEqual(studio.homeGroups([],()=>true).recent, []);
  const days = Array.from({length:30},(_,i)=>studio.dayKey(new Date(2026,4,21-i)));
  const activity = studio.activity(days.map((date,i)=>({date,siteDraft:i===2,isPrivate:i===8,localDraft:i===28})),
    new Date(2026,4,20));
  assert.deepEqual(activity.weeks,[6,7,6,6]);
});

test('Dashboard limits published trends to public site articles and groups only reviewed files', () => {
  const studio = require(path.join(RESOURCES_DIR, 'workbench-studio.js'));
  const publish = require(path.join(RESOURCES_DIR, 'workbench-publish.js'));
  const row={date:'2026-05-19',siteDraft:false,updatedAt:'2026-01-15'};
  const data=studio.activity([row,{...row,siteDraft:true},{...row,isPrivate:true},{...row,date:'2026-06-01'}],
    new Date(2026,4,20));
  assert.deepEqual(data.weeks,[0,0,0,1]);
  const grouped=publish.fileGroups({files:['a','c'],changedFiles:[{path:'a',status:'D'},{path:'b',status:'A'}]},x=>x);
  assert.deepEqual(Array.from(grouped.values()).flat(),['a','c']);
  assert.deepEqual(grouped.get('删除'),['a']);
});

test('Transport: late rejection, 401 and success from an older remembered pairing have no effects', async () => {
  for (const status of [0, 401, 200]) {
    const pending = Promise.withResolvers();
    const effects = [];
    let generation = 1;
    const transport = Transport.createTransport({
      fetchImpl: () => pending.promise, getToken: () => 'remembered-device',
      getTabID: () => 'one', getDeviceKey: () => 'test-only', getSiteID: () => 'site',
      capturePairing() { const start = generation; return () => start === generation; },
      isOnline: () => false, setOnline: () => effects.push('online'), onOffline: () => effects.push('offline'),
      onExpired: () => effects.push('expired'), onNotice: () => effects.push('notice'),
      onSiteRefresh: () => effects.push('site'), onRenderControls: () => effects.push('render')
    });
    const first = transport.api('list');
    generation++;
    if (status) pending.resolve({ ok:status === 200, status, json:async () => ({}) });
    else pending.reject(new Error('offline'));
    await assert.rejects(first, /浏览器会话已更改/);
    assert.deepEqual(effects, []);
  }
});

test('Writing: draft-specific save state takes priority over stale project and publication labels', () => {
  const article = { publicationStage:'verifiedOnline', saveProgress:'applicationSaving' };
  const state = () => Publish.savePresentation({article});
  assert.equal(state().dot, 'saving');
  assert.equal(state().status, '正在保存到软件…');
  assert.ok(Publish.updateProgress(article, {...article, saveProgress:'projectSaving'}));
  assert.equal(state().status, '正在保存到项目…');
  assert.ok(Publish.updateProgress(article, {...article, saveProgress:'projectFailed',filePending:true}));
  assert.equal(state().dot, 'conflict');
  assert.equal(state().status, '项目保存失败');
  Publish.updateProgress(article, {saveProgress:'unbound',publicationStage:'ready'});
  assert.equal(state().status, '已保存在软件，尚未写入项目');
  assert.equal(article.filePending, undefined);
  Publish.updateProgress(article, {saveProgress:'project',publicationStage:'draft'});
  assert.equal(state().status,'已保存到项目');
  Publish.updateProgress(article, {saveProgress:'project',publicationStage:'needsAttention'});
  assert.equal(state().dot, 'conflict');
  assert.equal(state().status, '发布需要核对');
  assert.equal(Publish.updateProgress(article, {...article}), false);
});
