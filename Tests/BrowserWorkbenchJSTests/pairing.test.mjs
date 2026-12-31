import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { runInNewContext } from 'node:vm';
import { webcrypto as crypto } from 'node:crypto';

const require = createRequire(import.meta.url);
const resources = '../../Sources/PersonalSitePublisherMac/Resources/';
const Core = require(resources + 'workbench-core.js');
const Pairing = require(resources + 'workbench-pairing.js');
const Recovery = require(resources + 'workbench-recovery.js');
const Session = require(resources + 'workbench-session.js');
const source = file => readFileSync(new URL(resources + file, import.meta.url), 'utf8');
const app = source('workbench.js');

function storage() {
  return Object.create({
    getItem(key) { return this[key] ?? null; },
    setItem(key, value) { this[key] = String(value); },
    removeItem(key) { delete this[key]; }
  });
}

function tab(localStorage, sessionStorage = storage(), BroadcastChannel) {
  const listeners = new Map();
  const host = {
    crypto, localStorage, sessionStorage, BroadcastChannel,
    addEventListener(type, fn) {
      if (!listeners.has(type)) listeners.set(type, []);
      listeners.get(type).push(fn);
    },
    fire(type, event) { for (const fn of listeners.get(type) || []) fn(event); }
  };
  const fence = host.RepoPressPairingFence = Pairing.createFence(host);
  const session = Core.createSessionStore(sessionStorage, fence);
  const stash = Core.createStash({ localStorage, indexedDB: null, fence });
  let disconnected = 0;
  fence.listen(() => {
    disconnected++;
    session.clearPaired();
    host.fire('workbench-disconnect', { detail: { explicit:true } });
  });
  const logout = (send = async () => {}) => fence.logout(send, () =>
    Recovery.clearPairedContent({ host, session, stash, reader: host.RepoPressAreas?.offlineReader }));
  return { host, session, stash, fence, logout, disconnected: () => disconnected };
}

function loadAreas(page) {
  runInNewContext(source('workbench-areas.js'), {
    window:page.host, navigator:{ language:'zh-Hans' }, localStorage:page.host.localStorage,
    document:{ documentElement:{dataset:{}}, getElementById:() => ({}) }
  });
  return page.host.RepoPressAreas;
}

test('Pairing: pagehide and expired cannot recreate edits before a delayed logout event', async () => {
  const local = storage(), owner = tab(local), peer = tab(local);
  local.setItem('repopress.rememberedBrowser', 'old-key');
  local.setItem('repopress.language', 'en');
  for (const key of ['repopress.session','repopress.standalone.session','repopress.area-recovery.x',
    'repopress.recovery.a','repopress.standalone.recovery.b','repopress.ai.chat',
    'repopress.pins.a.open','repopress.article','repopress.sourceCreate.site','repopress.reader.progress.a']) {
    peer.session.remember(key, 'private');
  }
  peer.session.remember('layout', 'keep');
  const checkpoints = Session.createCheckpoints({
    host:{ ...peer.host, performance, clearTimeout }, prefix:'repopress.',
    pairing:peer.fence, store:peer.session, stash:peer.stash
  }, { capture:() => assert.fail('revoked editor must not be read') });
  const writer = peer.session.stored('repopress.writer');
  await peer.stash.put({draftId:'a:tab', body:'private', savedAt:12});
  assert.equal(await owner.logout(), true);
  assert.equal(peer.disconnected(), 0, 'storage event deliberately withheld');
  checkpoints.flush();
  assert.equal(peer.disconnected(), 1);
  peer.fence.expire(() => assert.fail('stale 401 must not checkpoint'));
  peer.host.fire('pagehide');
  peer.host.fire('storage', {key:'repopress.pairing.logout'});
  assert.equal(peer.disconnected(), 1);
  assert.deepEqual(Object.keys(peer.host.sessionStorage), ['layout', 'repopress.writer']);
  assert.deepEqual([...peer.session.memory], [['layout', 'keep'], ['repopress.writer', writer]]);
  assert.equal(peer.session.stored('repopress.session'), null);
  assert.equal(local.getItem('repopress.rememberedBrowser'), null);
  assert.equal(local.getItem('repopress.language'), 'en');
  assert.equal(local.getItem('repopress.idbStash.a:tab'), null);
  assert.equal((await owner.stash.copies('a')).length, 0);
});

test('Pairing: ordinary expiry and failed logout keep unsent drafts and the reading queue', async () => {
  const local = storage(), peer = tab(local);
  const reader = loadAreas(peer).offlineReader;
  await reader.queueReadingState('one', { starred:true });
  const save = () => peer.session.remember('repopress.recovery.a', 'offline');
  peer.fence.expire(save);
  await peer.stash.put({draftId:'a:old', body:'still here', savedAt:1});
  await assert.rejects(peer.logout(async () => {
    peer.fence.expire(save);
    throw new Error('offline');
  }), /offline/);
  assert.equal(peer.disconnected(), 0);
  assert.equal(peer.session.stored('repopress.recovery.a'), 'offline');
  assert.equal((await peer.stash.copies('a'))[0].body, 'still here');
  assert.equal(reader.pendingReadingStates()[0].starred, true);
  let premature = false;
  assert.equal(await peer.logout(async () => { peer.fence.expire(() => { premature = true; }); }), true);
  assert.equal(premature, false);
  assert.equal(local.getItem('repopress.offline.readingActions'), null);
});

test('Pairing: suspended reload discards old memory, late events leave a new pairing intact', async () => {
  const local = storage(), old = storage(), owner = tab(local);
  old.setItem('repopress.recovery.d', 'old text');
  old.setItem('repopress.session', 'old credential');
  await owner.logout();
  const restored = tab(local, old);
  assert.equal(restored.disconnected(), 1);
  assert.equal(restored.fence.active(), false);
  assert.equal(old.getItem('repopress.recovery.d'), null);
  const rejected = restored.fence.capture();
  const login = restored.fence.capture(true);
  assert.equal(login(), true);
  restored.fence.paired();
  restored.session.remember('repopress.session', 'new credential');
  local.setItem('repopress.rememberedBrowser', 'new key');
  restored.host.fire('storage', {key:'repopress.pairing.logout',newValue:'old'});
  restored.host.fire('pageshow', {persisted:true});
  assert.equal(rejected(), false);
  assert.equal(restored.fence.active(), true);
  assert.equal(restored.session.stored('repopress.session'), 'new credential');
  assert.equal(tab(local, old).session.stored('repopress.session'), 'new credential');
  assert.equal(local.getItem('repopress.rememberedBrowser'), 'new key');
});

test('Pairing: delayed IndexedDB opens cannot restore draft or reader data after re-pairing', async () => {
  const local = storage(), owner = tab(local), peer = tab(local);
  const pending = [], writes = [];
  const indexedDB = { open() {
    const request = { result:{ transaction() {
      writes.push('stale transaction');
      throw new Error('unexpected transaction');
    } } };
    pending.push(request);
    return request;
  } };
  const stash = Core.createStash({localStorage:local, indexedDB, fence:peer.fence});
  const areas = loadAreas(peer);
  const reader = areas.createOfflineReaderStore({storage:local, indexedDBImpl:indexedDB});
  const draft = stash.put({draftId:'a:peer', body:'old', savedAt:5});
  const doc = reader.put('reading', {id:'one', body:'old private article'});
  assert.equal(pending.length, 2);
  await owner.logout();
  peer.host.fire('pagehide');
  peer.fence.paired();
  for (const request of pending) request.onsuccess();
  await draft;
  assert.equal(await doc, null);
  assert.deepEqual(writes, []);
  assert.equal(local.getItem('repopress.idbStash.a:peer'), null);
});

test('Pairing: offline reader forgets memory and stale flush callbacks cannot delete newer entries', async () => {
  const local = storage(), owner = tab(local), peer = tab(local);
  const reader = loadAreas(peer).offlineReader;
  await reader.put('reading', {id:'one', body:'private'});
  await reader.queueReadingState('one', {read:true});
  const oldQueue = local.getItem('repopress.offline.readingActions');
  let complete;
  const pending = reader.flushReadingStates(() => new Promise(resolve => { complete = resolve; }));
  await owner.logout();
  peer.host.fire('storage', {key:'repopress.pairing.logout'});
  assert.equal(await reader.put('reading', {id:'two', body:'stale'}), null);
  assert.equal(await reader.queueReadingState('one', {read:false}), null);
  peer.fence.paired();
  local.setItem('repopress.offline.readingActions', oldQueue);
  complete();
  assert.equal((await pending).flushed, 0);
  assert.equal(await reader.get('reading', 'one'), null);
  assert.equal(local.getItem('repopress.offline.readingActions'), oldQueue);
});

test('Pairing: a late API response or stale pairing request cannot authenticate or repopulate the UI', async () => {
  for (const path of ['open', 'remember', 'pair']) {
    const local = storage(), owner = tab(local), peer = tab(local);
    let resolve;
    const context = {
      pairing:peer.fence, ui:key=>key,
      transport:{api:() => new Promise(done=>{resolve=done;})}
    };
    runInNewContext(app.slice(app.indexOf('  async function api(path,'), app.indexOf('  let publicationRefreshTimer;')), context);
    const result = context.api(path);
    await owner.logout();
    peer.host.fire('focus');
    peer.fence.paired();
    resolve({token:'old', body:'private'});
    await assert.rejects(result, /浏览器会话已更改/u);
  }
});

test('Pairing: blocked origin storage still disconnects peers through BroadcastChannel and reports partial cleanup', async () => {
  const channels = [];
  class BroadcastChannel {
    constructor() { channels.push(this); }
    postMessage(data) { for (const peer of channels) if (peer !== this) peer.onmessage({data}); }
  }
  const blocked = { setItem() { throw new Error('blocked'); }, getItem() { throw new Error('blocked'); } };
  const owner = tab(blocked, storage(), BroadcastChannel), peer = tab(blocked, storage(), BroadcastChannel);
  peer.session.remember('repopress.private-layout', 'keep');
  peer.session.remember('repopress.recovery.old', 'secret');
  assert.equal(await owner.logout(), false);
  assert.equal(peer.disconnected(), 1);
  assert.equal(peer.fence.active(), false);
  assert.equal(peer.session.stored('repopress.recovery.old'), null);
  assert.equal(peer.session.stored('repopress.private-layout'), 'keep');
});

test('Pairing: a failed removal does not prevent erasing other origin copies', async () => {
  const local = storage();
  const locked = 'repopress.idbStash.locked';
  local.setItem(locked, 'locked');
  local.setItem('repopress.offlineCaptureQueue.site', 'pending');
  local.setItem('repopress.studio.offline.auto.private', 'private');
  local.setItem('repopress.standalone.rememberedBrowser', 'credential');
  local.removeItem = function(key) {
    if (key === locked) throw new Error('locked');
    delete this[key];
  };
  const owner = tab(local);
  assert.equal(await owner.logout(), false);
  assert.equal(local.getItem(locked), 'locked');
  assert.equal(local.getItem('repopress.offlineCaptureQueue.site'), null);
  assert.equal(local.getItem('repopress.studio.offline.auto.private'), null);
  assert.equal(local.getItem('repopress.standalone.rememberedBrowser'), null);
});

test('Pairing: explicit disconnect clears the editor and capture URL without invoking the recovery path', () => {
  const controls = new Map();
  const $ = id => {
    if (!controls.has(id)) controls.set(id, {
      hidden:false, open:true, textContent:'secret', value:'secret', addEventListener(){},
      classList:{add(){}, remove(){}}, setAttribute(){},
      replaceChildren(){ this.textContent=''; }, close(){ this.open=false; }
    });
    return controls.get(id);
  };
  const document = {
    querySelectorAll(selector) {
      return selector.startsWith('dialog[open]') ? [$('copy-dialog')]
        : selector.startsWith('textarea') ? [$('area-recovery-text'), $('body'), $('recovery-body')]
          : [$('copy-preview'), $('recovery-title')];
    }
  };
  const window = {
    dispatchEvent(){}, addEventListener(){}, document, crypto, CustomEvent:class {},
    location:{pathname:'/capture',hash:''}, history:{replaceState(_state, _title, url){ this.url = url; }}
  };
  document.addEventListener = () => {};
  runInNewContext(source('workbench-pairing.js'), { window, document, Option:class {} });
  const noop = () => {};
  const context = {
    token:'secret', areas:{reset:explicit=>assert.equal(explicit,true)}, transport:{stopSSE:noop}, reset:noop,
    checkpoints:{cancel:noop, flush:()=>assert.fail('explicit logout must never stash')}
  };
  Session.connect({
    host:window, prefix:'repopress.', store:{clearPaired:noop, remember:noop},
    pairing:{active:()=>false, listen:callback=>callback()}
  }).bind({ $, ui:key=>key, notice:noop, renderList:noop, refreshControls:noop }, context).start();
  assert.equal(window.history.url, '/');
  assert.equal(context.token, null);
  assert.equal($('body').value, '');
  assert.equal($('copy-dialog').open, false);
  assert.equal($('recovery-panel').hidden, true);
  assert.equal($('recovery-body').value, '');
  assert.equal($('area-recovery-text').value, '');
  assert.equal($('copy-preview').textContent, '');
});

test('Pairing: an old remembered-device 401 cannot expire the newly paired device', async () => {
  const Transport = require(resources + 'workbench-transport.js');
  const local = storage(), owner = tab(local), peer = tab(local);
  let reply, expired = 0;
  const transport = Transport.createTransport({
    capturePairing:peer.fence.capture,
    getToken:()=>'remembered-device', getTabID:()=>'old-tab', getSiteID:()=>'site',
    getDeviceKey:()=>'old', isOnline:()=>true, onExpired:()=>{ expired++; },
    onNotice:()=>{}, fetchImpl:()=>new Promise(resolve => { reply = resolve; })
  });
  const request = transport.api('open', { id:'private' });
  await owner.logout();
  peer.host.fire('pagehide');
  peer.fence.paired();
  local.setItem('repopress.rememberedBrowser', 'new');
  reply({ok:false, status:401, json:async()=>({error:'old credential'})});
  await assert.rejects(request, /浏览器会话已更改/u);
  assert.equal(expired, 0);
  assert.equal(peer.fence.active(), true);
  assert.equal(local.getItem('repopress.rememberedBrowser'), 'new');
});
