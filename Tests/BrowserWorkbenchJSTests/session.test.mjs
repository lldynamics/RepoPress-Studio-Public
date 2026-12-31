import test from 'node:test';
import assert from 'node:assert/strict';
import { webcrypto as crypto } from 'node:crypto';
import { createRequire } from 'node:module';

const require = createRequire(import.meta.url);
const resources = '../../Sources/PersonalSitePublisherMac/Resources/';
const Session = require(resources + 'workbench-session.js');
const Pairing = require(resources + 'workbench-pairing.js');
const Core = require(resources + 'workbench-core.js');
const Recovery = require(resources + 'workbench-recovery.js');

function events() {
  const handlers = new Map();
  return {
    addEventListener(name, handler) {
      if (!handlers.has(name)) handlers.set(name, []);
      handlers.get(name).push(handler);
    },
    fire(name, event = {}) {
      for (const fn of handlers.get(name) || []) fn(event);
    }
  };
}

function storage() {
  return Object.create({
    getItem(key) { return this[key] ?? null; },
    setItem(key, value) { this[key] = String(value); },
    removeItem(key) { delete this[key]; }
  });
}

function fixture({
  localStorage = storage(), sessionStorage = storage(), prefix = 'repopress.',
  navigation = 'navigate', protocol = 'https:', hash = ''
} = {}) {
  const logs = [], requests = [], controls = new Map(), timers = new Set();
  const $ = id => {
    if (!controls.has(id)) controls.set(id, { ...events(), value:'', textContent:'' });
    return controls.get(id);
  };
  const host = {
    ...events(), crypto, localStorage, sessionStorage,
    document:{ ...events(), visibilityState:'visible' },
    location:{ protocol, hostname:'example.test', pathname:'/desk', search:'?ui=1', hash },
    history:{ replaceState(_state, _unused, url) { logs.push(['url',url]); host.location.hash = ''; } },
    performance:{ getEntriesByType: () => [{type:navigation}] },
    setTimeout(fn, delay) { timers.add(fn); assert.equal(delay, 250); return fn; },
    clearTimeout(fn) { timers.delete(fn); },
    CustomEvent:class { constructor(type, {detail}) { this.type = type; this.detail = detail; } },
    dispatchEvent(event) { logs.push([event.type,event.detail]); },
    confirm:() => true, RepoPressCore:Core, RepoPressRecovery:Recovery, RepoPressAreas:{},
    RepoPressPairing:{ resetFields:(_fields, _ui, explicit)=>logs.push(['fields',explicit]) }
  };
  const pairing = Pairing.createFence(host);
  const store = Core.createSessionStore(sessionStorage, pairing);
  const stash = Core.createStash({ localStorage, indexedDB:null, fence:pairing });
  const context = { host, prefix, store, pairing, stash };
  const session = Session.connect(context);
  const draft = { id:'a', version:'1', body:'draft', siteId:'first', sourceCheckpoint:{key:'previous',savedAt:7},
    reviewBeforeSave:true, recoveredForManualSave:true, mergedForManualSave:false };
  const checkpoints = Session.createCheckpoints(context, {
    currentSite:() => draft.siteId, onStatus:()=>logs.push(['checkpoint']),
    capture() {
      logs.push(['capture']);
      return { dirty:workspace.dirty, copy:{ ...draft } };
    }
  });
  const workspace = {
    token:session.savedToken, busy:false, dirty:true, checkpoints,
    areas:{ reset:explicit=>logs.push(['areas',explicit]), leaveAllowed:()=>true, dirty:false },
    transport:{ startSSE:()=>logs.push(['start']), stopSSE:()=>logs.push(['stop']) },
    pairingGuide:{ paired:()=>logs.push(['paired']) },
    reset:()=>logs.push(['reset']), clearPlan:()=>logs.push(['clearPlan']),
    returnedToPage:()=>logs.push(['resume']),
    open:async restored=>logs.push(['open',restored,workspace.token])
  };
  const page = {
    $, ui:key=>key, renderList(){}, refreshControls(){}, notice:text=>logs.push(['notice',text]),
    api:async (...args) => { requests.push(args); return page.reply(...args); },
    reply:async () => ({}), perform:work=>{ page.job = work(); return page.job; }
  };
  const lifecycle = session.bind(page, workspace);
  return { ...context, $, draft, session, checkpoints, workspace, lifecycle, page, logs, requests, timers };
}

test('Session: a reload resumes its writer, while copied tabs and merge recovery get independent writers', async () => {
  const sessionStorage = storage(), localStorage = storage();
  const first = fixture({sessionStorage, localStorage});
  first.checkpoints.flush();
  const copy = first.checkpoints.readStash('a');
  assert.deepEqual(copy.sourceCheckpoint, first.draft.sourceCheckpoint);
  assert.equal(copy.reviewBeforeSave, true);
  assert.equal(copy.recoveredForManualSave, true);
  const reload = fixture({sessionStorage, localStorage, navigation:'reload'});
  assert.equal(reload.checkpoints.ownCheckpointKey('a','first'), copy.checkpoint.key);
  assert.notEqual(reload.session.tabID, first.session.tabID);
  assert.match(reload.session.tabID, /^[0-9a-f]{64}$/);
  const peer = fixture({sessionStorage:Object.assign(storage(), sessionStorage), localStorage});
  assert.notEqual(peer.checkpoints.ownCheckpointKey('a','first'), copy.checkpoint.key);
  peer.workspace.dirty = false;
  peer.checkpoints.flush();
  assert.equal((await first.stash.copies('a')).length, 1, 'a clean sibling cannot erase the original');
  const before = peer.checkpoints.ownCheckpointKey('a','first');
  peer.checkpoints.rotateWriterID();
  assert.notEqual(peer.checkpoints.ownCheckpointKey('a','first'), before);
  reload.workspace.dirty = false;
  reload.checkpoints.flush();
  assert.equal((await first.stash.copies('a')).length, 0);
});

test('Session: storage is scoped to site and host, rejects corrupt data, and keeps increasing edit timestamps', () => {
  const ctx = fixture({prefix:'repopress.standalone.'});
  const key = 'repopress.standalone.recovery.a';
  ctx.store.remember(key, JSON.stringify({ ...ctx.draft, checkpoint:{savedAt:Date.now()+10_000} }));
  assert.equal(ctx.checkpoints.readStash('a','another'), null);
  assert.equal(ctx.checkpoints.readStash('a').body, 'draft');
  const legacy = ctx.checkpoints.readStash('a');
  ctx.checkpoints.schedule(32768);
  const copy = ctx.checkpoints.readStash('a');
  assert.ok(copy.checkpoint.savedAt > legacy.checkpoint.savedAt);
  assert.equal(ctx.store.stored('repopress.recovery.a.first'), null);
  ctx.store.remember(key + '.first', 'not JSON');
  assert.equal(ctx.checkpoints.readStash('a'), null);
  ctx.store.remember(key + '.first', JSON.stringify({body:'no version'}));
  assert.equal(ctx.checkpoints.readStash('a'), null);
});

test('Session: large drafts debounce, pagehide flushes, and only persisted pageshow resumes the page', () => {
  const ctx = fixture();
  ctx.lifecycle.start();
  ctx.checkpoints.schedule(32769);
  ctx.checkpoints.schedule(50000);
  assert.equal(ctx.checkpoints.pending, true);
  assert.equal(ctx.timers.size, 1);
  assert.equal(ctx.checkpoints.readStash('a'), null);
  ctx.draft.body = 'new text';
  ctx.host.fire('pagehide');
  assert.equal(ctx.checkpoints.pending, false);
  assert.equal(ctx.timers.size, 0);
  assert.equal(ctx.checkpoints.readStash('a').body, 'new text');
  assert.equal(ctx.logs.at(-1)[0], 'stop');
  ctx.host.fire('pageshow', {persisted:false});
  ctx.host.fire('pageshow', {persisted:true});
  assert.equal(ctx.logs.filter(([name])=>name === 'resume').length, 1);
  ctx.host.document.visibilityState = 'hidden';
  ctx.draft.body = 'newer text';
  ctx.host.document.fire('visibilitychange');
  assert.equal(ctx.checkpoints.readStash('a').body, 'newer text');
  assert.equal(ctx.logs.filter(([name])=>name === 'stop').length, 1);
  ctx.host.document.visibilityState = 'visible';
  ctx.host.document.fire('visibilitychange');
  assert.equal(ctx.logs.filter(([name])=>name === 'resume').length, 2);
});

test('Session: beforeunload protects edits held only in memory, even after switching to a clean article', () => {
  const blocked = storage();
  blocked.setItem = function(key, value) {
    if (key.startsWith('repopress.recovery.')) throw new Error('quota');
    this[key] = value;
  };
  const ctx = fixture({sessionStorage:blocked});
  ctx.checkpoints.flush();
  assert.equal(ctx.checkpoints.failed('a','first'), true);
  assert.equal(ctx.checkpoints.readStash('a').body, 'draft');
  ctx.workspace.dirty = false;
  ctx.draft.id = 'clean';
  let warnings = 0;
  const event = { preventDefault(){ warnings++; } };
  ctx.host.fire('beforeunload', event);
  assert.equal(event.returnValue, '');
  assert.equal(warnings, 1);
  ctx.store.remember('repopress.recovery.a.first', null);
  ctx.host.fire('beforeunload', event);
  assert.equal(warnings, 1);
});

test('Session: ordinary expiry checkpoints before disconnecting and only drops the current credential', () => {
  const ctx = fixture();
  ctx.workspace.token = ctx.session.deviceSession;
  ctx.host.localStorage.setItem('repopress.rememberedBrowser', 'credential');
  ctx.host.localStorage.setItem('repopress.standalone.rememberedBrowser', 'other');
  ctx.lifecycle.expire();
  assert.equal(ctx.workspace.token, null);
  assert.equal(ctx.checkpoints.readStash('a').body, 'draft');
  assert.deepEqual(ctx.logs.slice(0,4), [
    ['capture'], ['stop'], ['areas',false], ['workbench-disconnect',{remembered:true,explicit:false}]
  ]);
  assert.equal(ctx.host.localStorage.getItem('repopress.rememberedBrowser'), null);
  assert.equal(ctx.host.localStorage.getItem('repopress.standalone.rememberedBrowser'), 'other');
});

test('Session: pairing links remove the secret, wait for editing to finish and take precedence over remembered login', async () => {
  const localStorage = storage();
  localStorage.setItem('repopress.rememberedBrowser', 'old');
  localStorage.setItem('repopress.deviceName', 'This tab');
  const ctx = fixture({hash:'#code=abc12345', localStorage});
  ctx.workspace.busy = true;
  ctx.page.reply = async () => ({ token:'new', device:{ id:'09ABCDEF', name:'Desk' } });
  ctx.lifecycle.start();
  assert.deepEqual(ctx.logs, [['url', '/desk?ui=1']]);
  assert.equal(ctx.workspace.token, null);
  ctx.workspace.busy = false;
  ctx.lifecycle.processPairingLink();
  await ctx.page.job;
  assert.deepEqual(ctx.requests, [['pair',{code:'abc12345',name:'This tab'}]]);
  assert.equal(ctx.session.savedToken, 'new');
  assert.equal(ctx.session.profile.id, '09ABCDEF');
  assert.equal(localStorage.getItem('repopress.deviceName'), 'Desk');
  assert.deepEqual(ctx.logs.slice(-3), [['paired'],['open',false,'new'],['start']]);
});

test('Session: a valid session wins over a stale link, and a revoked session cannot silently re-pair', async () => {
  const ctx = fixture();
  ctx.lifecycle.start();
  ctx.workspace.token = 'old';
  ctx.host.location.hash = '#code=abcdef12';
  ctx.host.fire('hashchange');
  await ctx.page.job;
  assert.deepEqual(ctx.requests, [['list']]);
  let rejectList;
  ctx.page.reply = () => new Promise((_, reject) => { rejectList = reject; });
  ctx.host.location.hash = '#code=other123';
  ctx.host.fire('hashchange');
  await ctx.pairing.logout(async()=>{}, async()=>true);
  rejectList(new Error('stale'));
  await ctx.page.job;
  assert.deepEqual(ctx.requests, [['list'],['list']]);
  assert.equal(ctx.workspace.token, null);
});

test('Session: paste extracts a code, and a late pairing response after explicit logout cannot install credentials', async () => {
  const ctx = fixture();
  ctx.lifecycle.start();
  const input = ctx.$('pair-code');
  let prevented = false;
  input.fire('paste', {
    clipboardData:{getData:()=> 'https://example.test/#code=abc12345'},
    preventDefault(){ prevented = true; }
  });
  assert.equal(prevented, true);
  assert.equal(input.value, 'abc12345');
  let finish;
  ctx.page.reply = () => new Promise(resolve => { finish = resolve; });
  ctx.$('pair-form').fire('submit', {preventDefault(){}});
  await ctx.pairing.logout(async()=>{}, async()=>true);
  finish({token:'old'});
  await ctx.page.job;
  assert.equal(ctx.session.savedToken, null);
  assert.equal(ctx.workspace.token, null);
  assert.equal(ctx.logs.some(([name]) => name === 'open'), false);
});

test('Session: a rejected logout keeps drafts, while successful logout clears the active origin and cancels a large pending edit', async () => {
  const ctx = fixture();
  ctx.lifecycle.start();
  ctx.workspace.token = 'current';
  ctx.checkpoints.flush();
  ctx.checkpoints.schedule(65536);
  ctx.host.confirm = () => false;
  await ctx.lifecycle.logout();
  assert.equal(ctx.$('area-panel').inert, false);
  assert.equal(ctx.requests.length, 0);
  assert.equal(ctx.checkpoints.readStash('a').body, 'draft');
  ctx.host.confirm = () => true;
  ctx.page.reply = async () => { throw new Error('offline'); };
  await assert.rejects(ctx.lifecycle.logout(), /offline/);
  assert.equal(ctx.$('area-panel').inert, false);
  assert.equal(ctx.workspace.token, 'current');
  const callback = [...ctx.timers][0];
  ctx.page.reply = async () => ({});
  ctx.$('close-session').fire('click');
  await ctx.page.job;
  assert.equal(ctx.workspace.token, null);
  assert.equal(ctx.checkpoints.pending, false);
  assert.equal(ctx.timers.size, 0);
  assert.equal(ctx.checkpoints.readStash('a'), null);
  assert.equal(Object.keys(ctx.host.localStorage).some(k=>k.startsWith('repopress.idbStash.')), false);
  ctx.pairing.paired();
  callback();
  assert.equal(ctx.checkpoints.readStash('a'), null);
  assert.equal(ctx.logs.filter(([name])=>name === 'capture').length, 1);
});

test('Session: remembered HTTP credentials require a valid server key and cannot be installed by an old callback', async () => {
  const ctx = fixture({protocol:'http:'});
  ctx.lifecycle.start();
  ctx.workspace.token = 'current';
  ctx.session.acceptList({canRemember:true});
  ctx.page.reply = async () => ({deviceKey:'bad'});
  ctx.$('remember-device').fire('click');
  await assert.rejects(ctx.page.job, /设备凭据无效/);
  assert.equal(ctx.session.deviceKey(), null);
  assert.equal(ctx.workspace.token, 'current');
  let finish;
  ctx.page.reply = () => new Promise(resolve => { finish = resolve; });
  ctx.$('remember-device').fire('click');
  await ctx.pairing.logout(async()=>{}, async()=>true);
  finish({deviceKey:'f'.repeat(64)});
  await ctx.page.job;
  assert.equal(ctx.host.localStorage.getItem('repopress.rememberedBrowser'), null);
  assert.equal(ctx.workspace.token, null);
});

test('Session: remembering a trusted device stores its credential and reopens the workspace in a new tab', async () => {
  for (const protocol of ['https:', 'http:']) {
    const localStorage = storage();
    const ctx = fixture({localStorage, protocol});
    ctx.lifecycle.start();
    ctx.workspace.token = 'active';
    ctx.session.acceptList({canRemember:true});
    ctx.$('includeLocalToggle').checked = true;
    ctx.page.reply = async path => path === 'remember' ? {deviceKey:'a'.repeat(64)} : {};
    ctx.$('remember-device').fire('click');
    await ctx.page.job;
    assert.equal(ctx.workspace.token, 'remembered-device');
    assert.equal(ctx.session.savedToken, 'remembered-device');
    assert.deepEqual(ctx.requests, [['remember'], ['areas',{includeLocal:true}]]);
    if (protocol === 'http:') assert.equal(ctx.session.deviceKey(), 'a'.repeat(64));
    else assert.match(ctx.session.deviceKey(), /^[a-f0-9-]{36}$/);
    assert.deepEqual(ctx.logs.slice(0,3), [['stop'], ['clearPlan'], ['start']]);
    const next = fixture({localStorage, protocol});
    next.lifecycle.start();
    await Promise.resolve();
    assert.equal(next.workspace.token, 'remembered-device');
    assert.deepEqual(next.logs, [['open',true,'remembered-device'],['start']]);
  }
});

test('Session: opening a workspace cannot restart a connection after another tab logged out', async () => {
  const localStorage = storage();
  const ctx = fixture({localStorage});
  const owner = fixture({localStorage});
  let finish;
  ctx.workspace.token = 'stale';
  ctx.workspace.open = () => new Promise(resolve => { finish = resolve; });
  ctx.lifecycle.start();
  await owner.pairing.logout(async()=>{}, async()=>true);
  finish();
  await Promise.resolve();
  assert.equal(ctx.workspace.token, null);
  assert.equal(ctx.logs.some(([name]) => name === 'start'), false);
  assert.equal(ctx.logs.some(([name]) => name === 'capture'), false);
});
