import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { runInNewContext } from 'node:vm';

const resources = new URL('../../Sources/PersonalSitePublisherMac/Resources/', import.meta.url);
const workbench = name => readFileSync(new URL('workbench-' + name + '.js', resources), 'utf8');
const workspace = '1'.repeat(64);
const scope = (device, site = 'site', root = workspace) => JSON.stringify([site, root, device]);
const current = scope('C0FFEE00'), previous = scope('DEADBEEF');
const shelf = s => 'repopress.studio.offline.' + s;
const queue = s => 'repopress.offlineCaptureQueue.' + s;
const article = (id = 'a', dirty = true) => ({ id, title:'Article ' + id, version:'v1', text:'Copy ' + id, dirty });
const note = { uid:'note-id', mode:'note', title:'Note', body:'Local note', tags:['local'] };

class Element extends EventTarget {
  constructor(tag) { super(); this.tag = tag; this.children = []; this.textContent = ''; }
  append(...nodes) { this.children.push(...nodes); }
  replaceChildren(...nodes) { this.children = nodes; }
  setAttribute(name, value) { this[name] = value; }
  closest() { return this; }
  querySelectorAll() { return []; }
  querySelector() { return this; }
  contains(el) { return this === el || this.children.some(child => child.contains?.(el)); }
  click() { return this.onclick?.({currentTarget:this}); }
  showModal() { this.open = true; }
  close() { this.open = false; this.dispatchEvent(new Event('close')); }
  find(match) {
    if (match(this)) return this;
    for (const child of this.children) {
      const found = child.find?.(match);
      if (found) return found;
    }
  }
  button(label) {
    const result = this.find(el => el.tag === 'button' && el.textContent.startsWith(label));
    assert.ok(result, 'Missing button ' + label);
    return result;
  }
}

function fixture() {
  const store = Object.create(null);
  const get = key => Object.hasOwn(store, key) ? JSON.parse(store[key]) : null;
  const put = (key, value) => { store[key] = JSON.stringify(value); };
  const elements = new Map(), downloads = [];
  const $ = key => {
    if (!elements.has(key)) elements.set(key, new Element('div'));
    return elements.get(key);
  };
  const state = {
    site:'site', online:true, writing:true, dirty:false, rows:[],
    current:{id:'a', title:'Article a', version:'v1', body:'Original', isPrivate:false, isLocalDraft:false}
  };
  const auth = { scope:current, active:true, generation:0, session:'paired', workspace };
  const window = Object.assign(new EventTarget(), {
    RepoPressPairingFence:{
      active:() => auth.active,
      capture() { const before = auth.generation; return () => before === auth.generation && auth.active; }
    },
    RepoPressAreas:{ offlineReader:{pendingReadingStates:() => []} },
    confirm:() => true
  });
  Object.defineProperties(store, {
    getItem:{ value:key => store[key] ?? null },
    setItem:{ value:(key, value) => { store[key] = value; } },
    removeItem:{ value:key => { delete store[key]; } }
  });
  const sandbox = {
    window, navigator:{onLine:true}, localStorage:store, Blob, crypto:{}, Event,
    URL:{createObjectURL:blob => {downloads.push(blob);return 'blob:local';}, revokeObjectURL() {}},
    document:{createElement:tag => new Element(tag), querySelector:$},
    setTimeout:fn => fn()
  };
  for (const name of ['offline', 'flow', 'studio']) runInNewContext(workbench(name), sandbox);
  const ctx = {
    ui:key => key, $, notice() {}, nas:true, state:() => state, recoveryScope:() => auth.workspace,
    scope:() => auth.scope, session:() => auth.session, rememberedDevice:() => false, readStash:() => null,
    modal(id) { const el = new Element('dialog'); elements.set(id, el); return el; }
  };
  const offline = window.RepoPressOffline, flow = window.RepoPressFlow;
  return { ctx, state, auth, store, get, put, offline, flow, window, downloads, $ };
}

test('Earlier copies require a live matching workspace and site; auto, malformed and active keys stay out', () => {
  const { ctx, put, offline, auth } = fixture();
  for (const s of [previous, current, scope('AAAAAABB','other'), scope('AAAAAACC','site','3'.repeat(64)),
    scope(null), scope('DDDDDDDD','site',null), scope('bad'), 'garbage']) {
    put(shelf(s), {a:article()});
    put(queue(s), [note]);
  }
  put(shelf('auto.' + previous), {a:article()});
  put('repopress.offlineCaptureQueue', [note]);
  put(shelf(scope('11111111')), {a:{...article(), dirty:'false'}});
  assert.deepEqual(Array.from(offline.earlier(ctx, true), item => item.key).sort(),
    [shelf(previous), queue(previous)].sort());
  assert.equal(offline.earlier(ctx, false).length, 1);
  ctx.nas = false;
  assert.equal(offline.earlier(ctx, true).length, 1);
  auth.workspace = null;
  assert.equal(offline.earlier(ctx, true).length, 0);
  auth.workspace = workspace;
  auth.session = null;
  assert.equal(offline.earlier(ctx, true).length, 0);
});

test('An explicit move preserves siblings and metadata, rejects changes and never overwrites a competing copy', () => {
  const { ctx, put, get, offline, flow, auth, store } = fixture();
  const old = shelf(previous), target = shelf(current);
  put(old, {a:article(), b:article('b')});
  const item = offline.earlier(ctx, false)[0];
  assert.equal(get(target), null);
  put(target, {a:{...article(), text:'Competing edit'}});
  assert.equal(offline.recover(ctx, item, null, flow.write), 'conflict');
  assert.equal(get(target).a.text, 'Competing edit');
  store[target] = 'not JSON';
  assert.equal(offline.recover(ctx, item, null, flow.write), 'blocked');
  assert.equal(store[target], 'not JSON');
  put(target, {c:article('c')});
  auth.scope = scope('C0FFEE00','other');
  assert.equal(offline.recover(ctx, item, null, flow.write), 'changed');
  auth.scope = current;
  put(old, {a:{...article(), text:'Updated in a different tab'}, b:article('b')});
  assert.equal(offline.recover(ctx, item, null, flow.write), 'changed');
  assert.deepEqual(get(target), {c:article('c')});
  const latest = offline.earlier(ctx, false)[0];
  assert.equal(offline.recover(ctx, latest, null, flow.write), 'moved');
  assert.equal(get(target).a.text, 'Updated in a different tab');
  assert.deepEqual(get(target).c, article('c'));
  assert.deepEqual(get(old), {b:article('b')});
});

test('Quota errors and an interrupted move retain the source; retry safely completes an identical move', () => {
  const { ctx, put, get, offline, flow, auth } = fixture();
  const old = shelf(previous), target = shelf(current);
  put(old, {a:article()});
  const item = offline.earlier(ctx, false)[0];
  assert.equal(offline.recover(ctx, item, null, () => false), 'blocked');
  assert.equal(get(target), null);
  assert.equal(offline.recover(ctx, item, null, (key,value) => key !== old && flow.write(key,value)), 'copied');
  assert.deepEqual(get(old), get(target));
  auth.active = false;
  assert.equal(flow.write(target, {a:article('changed')}), false);
  assert.equal(offline.recover(ctx, item, null, flow.write), 'changed');
  assert.deepEqual(get(old), get(target));
  auth.active = true;
  assert.equal(offline.recover(ctx, item, null, flow.write), 'moved');
  assert.equal(get(old), null);
  assert.deepEqual(get(target), {a:article()});
});

test('Notes are passed to capture recovery unchanged only after explicit review and confirmation', async () => {
  const { ctx, put, get, offline, $, window, downloads } = fixture();
  put(queue(previous), [note]);
  let calls = 0;
  const capture = { recover(key, row) {
    calls++;
    assert.equal(key, queue(previous));
    assert.deepEqual(JSON.parse(JSON.stringify(row)), note);
    return false;
  }};
  const host = $('panel');
  offline.addRecovery(ctx, host, capture, () => assert.fail('failed moves do not refresh'));
  assert.equal(host.children.length, 1);
  assert.doesNotMatch(host.children[0].textContent, /Note/);
  host.button('核对旧配对副本').click();
  const dlg = $('offline-recovery');
  dlg.button('离线收集').click();
  assert.match(dlg.find(el => el.tag === 'textarea').value, /Local note/);
  dlg.button('导出 JSON').click();
  assert.deepEqual(JSON.parse(await downloads[0].text()), note);
  window.confirm = () => false;
  dlg.button('移到当前配对').click();
  assert.equal(calls, 0);
  window.confirm = () => true;
  dlg.button('移到当前配对').click();
  assert.equal(calls, 1);
  assert.deepEqual(get(queue(previous)), [note]);
  assert.equal(get(queue(current)), null);
});

test('Review exports the original Markdown and a replaced pairing cannot use an old dialog', async () => {
  const { ctx, offline, put, get, $, downloads, auth } = fixture();
  put(shelf(previous), {a:article()});
  let refreshed = 0;
  const show = () => {
    const host = new Element('div');
    offline.addRecovery(ctx, host, null, () => refreshed++);
    host.button('核对旧配对副本').click();
    const dialog = $('offline-recovery');
    dialog.button('文章').click();
    return dialog;
  };
  const dialog = show();
  dialog.button('导出 Markdown').click();
  assert.equal(await downloads[0].text(), article().text);
  auth.generation++;
  dialog.button('移到当前配对').click();
  assert.equal(dialog.open, false);
  assert.equal(get(shelf(current)), null);
  show().button('移到当前配对').click();
  assert.equal(refreshed, 1);
  assert.deepEqual(get(shelf(current)), {a:article()});
  assert.equal(get(shelf(previous)), null);
});

test('Only edited copies count as pending; stashes, the editor and shelf are deduplicated by article ID', () => {
  const { ctx, state, put, offline, flow, $ } = fixture();
  const legacy = article('legacy');
  delete legacy.dirty;
  put(shelf(current), {a:article(), b:article('b'), pin:article('pin',false), legacy});
  put(shelf('auto.' + current), {limit:3, items:[article('auto')]});
  put(shelf(previous), {z:article('z')});
  state.rows = [{id:'a',title:'A'}, {id:'c',title:'C'}];
  state.dirty = true;
  ctx.readStash = id => id === 'c';
  const pending = offline.pending(ctx, state.rows);
  assert.equal(pending.count, 3);
  assert.equal(pending.edits, 2);
  flow.connect(ctx).showPending();
  const panel = $('sync-center');
  assert.equal(panel.children[0].textContent, '本机待同步 · 3');
  panel.button('核对离线书架 · 2');
  panel.button('核对旧配对副本 · 1');
});

test('Opening or saving a verified matching server body clears dirty state, staging or conflicts do not', () => {
  const { ctx, state, put, get, flow, offline } = fixture();
  const key = shelf(current);
  put(key, {a:article(), b:article('b')});
  const sync = reason => offline.reconcile(ctx, reason, flow.write);
  state.current.body = article().text;
  state.current.version = 'v2';
  sync('check');
  assert.equal(get(key).a.dirty, true);
  state.conflict = true;
  sync('save');
  assert.equal(get(key).a.dirty, true);
  state.conflict = false;
  state.current.body = 'Newer text';
  sync('open');
  assert.equal(get(key).a.dirty, true);
  state.current.body = article().text;
  sync('save');
  assert.equal(get(key).a.dirty, false);
  assert.equal(get(key).a.version, 'v2');
  assert.equal(get(key).b.dirty, true);
  const legacy = article(); delete legacy.dirty;
  put(key, {a:legacy});
  state.current.body = 'Different';
  sync('open');
  assert.equal(get(key).a.dirty, undefined);
  state.current.version = 'v1';
  sync('open');
  assert.equal(get(key).a.dirty, true);
});

test('Pinned and automatic copies stay clean until edited, and undoing the edit restores the clean state', () => {
  const { offline } = fixture();
  for (const copy of [article('a', false), {...article(), automatic:true}]) {
    const changed = offline.edited(copy, 'Update');
    assert.equal(changed.dirty, true);
    assert.equal(changed.automatic, undefined);
    assert.equal(offline.edited(copy, copy.text).dirty, false);
  }
});

test('The shelf saves manual edits without remember-device, and re-pairing during comparison prevents staging', async () => {
  const { ctx, put, get, window, $, auth, state } = fixture();
  const key = shelf(current);
  put(key, {a:article('a',false)});
  let resolve;
  ctx.api = () => new Promise(done => { resolve = done; });
  ctx.stageCopy = () => assert.fail('staged across pairing');
  const studio = window.RepoPressStudio.connect(ctx);
  studio.offline();
  const dlg = $('studio-offline');
  dlg.button('Article a').click();
  const editor = dlg.find(el => el.tag === 'textarea');
  editor.value = 'Edited on the train';
  editor.oninput();
  assert.deepEqual(get(key).a, {...article(),text:editor.value});
  const comparing = dlg.button('重连核对').click();
  auth.generation++;
  resolve(state.current);
  await comparing;
  assert.equal(dlg.find(el => el.tag === 'button' && el.textContent === '载入编辑器，手动保存'), undefined);
  editor.value = 'Not authorized';
  editor.oninput();
  assert.equal(get(key).a.text, 'Edited on the train');
});

test('The real task center moves a legacy title-only capture without sending it or losing the operation ID', () => {
  const { ctx, flow, put, get, $ } = fixture();
  const legacy = { title:'Earlier', uid:'stable-id', savedAt:7 };
  put(queue(previous), [legacy, note]);
  let calls = 0;
  ctx.api = () => { calls++; };
  const tools = flow.connect(ctx);
  tools.showPending();
  const panel = $('sync-center');
  panel.button('核对旧配对副本 · 2').click();
  const dlg = $('offline-recovery');
  dlg.button('离线收集 · Earlier').click();
  dlg.button('移到当前配对').click();
  assert.equal(panel.children[0].textContent, '本机待同步 · 1');
  assert.equal(get(queue(previous)).length, 1);
  assert.equal(get(queue(previous))[0].uid, note.uid);
  assert.deepEqual(get(queue(current)), [{...legacy, operationID:legacy.uid}]);
  assert.equal(calls, 0);
  panel.button('核对旧配对副本 · 1');
});

test('A legacy manual shelf can be reviewed and staged without confusing its own dirty marker with another tab', async () => {
  const { ctx, put, get, window, $, state } = fixture();
  const key = shelf(current), old = article();
  delete old.dirty;
  put(key, {a:old});
  let staged;
  ctx.api = async () => state.current;
  ctx.open = async () => {
    const opened = new Event('workbench:draft-opened');
    opened.detail = {article:state.current};
    window.dispatchEvent(opened);
  };
  ctx.stageCopy = text => { staged = text; };
  const studio = window.RepoPressStudio.connect(ctx);
  studio.offline();
  const dialog = $('studio-offline');
  dialog.button('Article a').click();
  await dialog.button('重连核对').click();
  assert.equal(get(key).a.dirty, true);
  await dialog.button('载入编辑器，手动保存').click();
  assert.equal(staged, old.text);
  assert.equal(get(key).a.dirty, true);
  state.current = {...state.current, version:'v2', body:staged};
  studio.syncOffline('save');
  assert.equal(get(key).a.dirty, false);
});

test('An explicit sign-out event received by a suspended tab cannot remove newer automatic caches', () => {
  const { ctx, put, get, window } = fixture();
  const key = shelf('auto.' + current);
  const cached = {limit:3, items:[article()]};
  put(key, cached);
  window.RepoPressStudio.connect(ctx);
  const logout = new Event('workbench-disconnect');
  logout.detail = {explicit:true, remembered:true};
  window.dispatchEvent(logout);
  assert.deepEqual(get(key), cached);
  const revoked = new Event('workbench-disconnect');
  revoked.detail = {remembered:true};
  window.dispatchEvent(revoked);
  assert.equal(get(key), null);
});
