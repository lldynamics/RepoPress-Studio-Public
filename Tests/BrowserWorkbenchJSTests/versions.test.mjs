import assert from 'node:assert/strict';
import test from 'node:test';
import { createRequire } from 'node:module';
import { applySelectedBodyHunks, computeBodyHunks } from '../../Sources/RepoPressWorkbenchServer/article-history.mjs';

const require = createRequire(import.meta.url);
const Versions = require('../../Sources/PersonalSitePublisherMac/Resources/workbench-versions.js');
const Recovery = require('../../Sources/PersonalSitePublisherMac/Resources/workbench-recovery.js');
const history = { versions: ['v', 'other'].map(id => ({ id, at: '2026-04-01', reason: 'manual' })) };
const restoreResult = { id: 'one', version: '2', title: 'Title', body: 'restored' };
const comparison = {
  changes: [{ label: 'Title', current: 'Title', restored: 'Restored' }],
  fieldChanges: [{ key: 'title', label: 'Title' }],
  added: 1, removed: 2, lines: [{ kind: 'removed', text: 'restored' }],
  hunks: computeBodyHunks('one\nbetween\ntwo', 'first\nbetween\nsecond')
};

function harness(allowPartial = true) {
  const elements = new Map();
  function node(tag) {
    return {
      tag, children: [], dataset: {}, textContent: '', value: '',
      addEventListener(name, listener) { this['on' + name] = listener; },
      append(...children) { this.children.push(...children); },
      replaceChildren(...children) {
        this.children = children;
        this.value = children[0]?.value ?? '';
      },
      after(child) { elements.set(child.id, child); },
      remove() { elements.delete(this.id); }
    };
  }
  const document = {
    documentElement: { lang: 'en' }, createElement: node,
    createTextNode: text => ({ textContent: text })
  };
  for (const id of ['load-versions', 'create-version', 'version-list', 'restore-version', 'version-diff', 'version-panel']) {
    elements.set(id, node(id));
  }
  const $ = key => elements.get(key);
  const state = {
    article: { id: 'one', version: '1', title: 'Title', body: 'original' }, site: 'site', articleSite: 'site',
    localDraft: false, token: 'session', composing: false, conflict: null, revision: 0,
    body: 'original', title: 'Title', reviewBeforeSave: false, held: null, generation: 0, refreshes: 0, accepts: true
  };
  const calls = [], notices = [], confirmations = [], waits = new Map();
  const responses = { versions: history, 'version-diff': comparison,
    'version-restore': restoreResult, 'version-partial-restore': restoreResult, snapshot: { ok: true } };
  function pause(path) {
    const pending = Promise.withResolvers();
    waits.set(path, pending);
    return pending;
  }
  const changed = () => state.article && (state.body !== state.article.body || state.title !== state.article.title);
  const panel = Versions.connect({
    $, document, ui: key => key, state: () => state, allowPartial, restorePreview: Recovery.restorePreview,
    capturePairing() { const prior = state.generation; return () => prior === state.generation; },
    async perform(work) {
      panel.update(true, changed());
      try { await work(); }
      finally { panel.update(false, changed()); }
    },
    api(path, payload) {
      calls.push({ path, payload });
      const pending = waits.get(path);
      waits.delete(path);
      return pending ? pending.promise : Promise.resolve(responses[path]);
    },
    confirm(message) { confirmations.push(message); return state.accepts; },
    changed, snapshot: () => ({ ...state.article, body: state.body, title: state.title }),
    editorStillMatches: before => before.body === state.body && before.title === state.title,
    preserveEdits() { state.reviewBeforeSave = true; state.held = state.body; },
    queueDraftRefresh() { state.refreshes++; }, notice(message) { notices.push(message); },
    validateDoc(doc, id) { if (doc.id !== id) throw new Error('wrong article'); return doc; },
    showArticle(doc, copy) {
      assert.equal(copy, null);
      state.article = doc;
      state.body = doc.body;
      panel.reset();
    }
  });
  panel.reset();
  function partial() {
    const [summary, choices, apply] = $('version-partial-box').children[0].children;
    const checks = choices.children.map(label => label.children[0]);
    return { checks, apply, summary };
  }
  const load = () => $('load-versions').onclick();
  const compare = id => { $('version-list').value = id; return $('version-list').onchange(); };
  const restore = () => $('restore-version').onclick();
  return { $, state, responses, load, compare, restore, panel, partial, calls, notices, confirmations, pause };
}

test('NAS history permits a full repair only from a verified source and disables invalid snapshots', async () => {
  for (const restorable of [true, false]) {
    const h = harness();
    h.responses['version-diff'] = { ...comparison, restorable, partial: false };
    await h.load();
    assert.equal(h.$('restore-version').disabled, !restorable);
    assert.equal(h.$('version-partial-box'), undefined);
    await h.restore();
    assert.equal(h.calls.some(call => call.path === 'version-restore'), restorable);
  }
});

const slugRoutes = { preview: 'slug-impact', apply: 'slug-apply' };
const impact = { id: 'one', version: '1', digest: 'reviewed-plan', newSlug: 'updated' };
test('slug confirmation sends only the selected references and the exact reviewed revision and digest', async () => {
  const h = harness();
  const review = h.panel.beginSlugReview(slugRoutes);
  h.responses['slug-impact'] = impact;
  h.responses['slug-apply'] = { article: restoreResult };
  const viewed = await review.preview('updated');
  const applied = await review.apply(viewed, 'updated', false, ['selected']);
  assert.equal(applied.article, restoreResult);
  assert.deepEqual(h.calls.at(-1), { path: 'slug-apply', payload: {
    id: 'one', version: '1', slug: 'updated', addAlias: false, updateArticleIDs: ['selected'],
    confirmed: true, expected: 'reviewed-plan'
  } });
  assert.equal(h.state.article, restoreResult);
});

test('changing the slug field, revision, pairing or editor invalidates a reviewed slug change', async () => {
  for (const invalidate of [
    h => h.state.revision++, h => h.state.generation++, h => { h.state.article = { ...h.state.article }; },
    h => { h.state.body = 'typed'; }, h => { h.state.article.version = '2'; },
    (_, review) => review.invalidate()
  ]) {
    const h = harness();
    const review = h.panel.beginSlugReview(slugRoutes);
    h.responses['slug-impact'] = impact;
    const viewed = await review.preview('updated');
    invalidate(h, review);
    await review.apply(viewed, 'updated', true, []);
    assert.equal(h.calls.length, 1);
  }
  const h = harness();
  h.responses['slug-impact'] = impact;
  const review = h.panel.beginSlugReview(slugRoutes);
  const pending = h.pause('slug-impact');
  const previous = review.preview('updated');
  const current = await review.preview('updated');
  pending.resolve(impact);
  assert.equal(await previous, undefined);
  await review.apply(current, 'different', false, []);
  assert.equal(h.calls.length, 2);
});

test('a delayed slug response preserves new edits and never replaces a reopened document', async () => {
  for (const reopen of [false, true]) {
    const h = harness();
    const review = h.panel.beginSlugReview(slugRoutes);
    h.responses['slug-impact'] = impact;
    const viewed = await review.preview('updated');
    const pending = h.pause('slug-apply');
    const job = review.apply(viewed, 'updated', true, []);
    if (reopen) h.state.article = { ...h.state.article };
    h.state.body = 'late edits';
    pending.resolve({ article: restoreResult });
    assert.equal(await job, undefined);
    assert.equal(h.state.body, 'late edits');
    assert.equal(h.state.reviewBeforeSave, !reopen);
  }
});

for (const partial of [false, true]) {
  const path = partial ? 'version-partial-restore' : 'version-restore';
  function apply(h) {
    if (!partial) return h.restore();
    const { checks, apply } = h.partial();
    checks[0].checked = true;
    return apply.onclick();
  }

  test((partial ? 'Partial restore' : 'Version restore') +
    ' keeps typing and IME edits made during the request for manual review', async () => {
    for (const mode of ['unchanged', 'new input', 'composition', 'site changed', 'metadata', 'conflict', 'version', 'revision']) {
      const h = harness(), s = h.state;
      await h.load();
      const pending = h.pause(path);
      const request = apply(h);
      assert.equal(h.calls.at(-1).path, path);
      if (mode === 'new input') s.body = 'fresh words';
      if (mode === 'composition') s.composing = true;
      if (mode === 'site changed') s.site = 'other';
      if (mode === 'metadata') s.title = 'New title';
      if (mode === 'conflict') s.conflict = {};
      if (mode === 'version') s.article.version = '3';
      if (mode === 'revision') s.revision++;
      pending.resolve(restoreResult);
      await request;
      assert.equal(s.body, mode === 'unchanged' ? 'restored' : mode === 'new input' ? 'fresh words' : 'original', mode);
      assert.equal(s.refreshes, mode === 'site changed' ? 0 : 1);
      if (mode !== 'unchanged' && mode !== 'site changed') {
        assert.equal(s.held, s.body, mode);
        assert.equal(s.reviewBeforeSave, true, mode);
        assert.match(h.notices[0], /请对比后再保存/u);
      } else {
        assert.equal(s.held, null);
        assert.equal(s.reviewBeforeSave, false);
      }
    }
  });

  test(path + ' does not replace a reopened article, another scope or a different pairing', async () => {
    for (const change of [
      s => { s.article = { ...s.article, id: 'another' }; },
      s => { s.article = { ...s.article }; },
      s => { s.article = null; },
      s => { s.articleSite = 'elsewhere'; },
      s => { s.token = 'new'; },
      s => { s.localDraft = true; },
      s => { s.generation++; }
    ]) {
      const h = harness();
      await h.load();
      const pending = h.pause(path), request = apply(h);
      change(h.state);
      pending.resolve(restoreResult);
      await request;
      assert.equal(h.state.body, 'original');
      assert.deepEqual(h.notices, []);
      assert.equal(h.state.refreshes, 0);
      assert.equal(h.state.held, null);
      assert.equal(h.$('version-partial-box'), undefined);
    }
  });

  test(path + ' requires a current preview, a clean editor, and confirmation', async () => {
    const h = harness();
    await h.load();
    h.state.composing = true;
    await apply(h);
    h.state.composing = false;
    h.state.body = 'unsaved';
    await apply(h);
    h.state.body = 'original';
    h.state.conflict = {};
    await apply(h);
    h.state.conflict = null;
    h.$('version-list').value = 'other';
    await apply(h);
    h.$('version-list').value = 'v';
    assert.equal(h.confirmations.length, 0);
    h.state.accepts = false;
    await apply(h);
    assert.equal(h.confirmations.length, 1);
    assert.deepEqual(h.calls.map(c => c.path), ['versions', 'version-diff']);
  });
}

test('History loads and compares the saved local draft, with no partial controls on Mac', async () => {
  const h = harness(false);
  h.state.localDraft = true;
  await h.$('create-version').onclick();
  await h.load();
  const payload = { id: 'one', version: '1', localDraft: true };
  assert.deepEqual(h.calls, [
    { path: 'snapshot', payload }, { path: 'versions', payload },
    { path: 'version-diff', payload: { ...payload, snapshot: 'v' } }
  ]);
  assert.match(h.$('version-diff').textContent, /\+ restored/u);
  assert.equal(h.$('version-diff').dataset.snapshot, 'v');
  assert.equal(h.$('restore-version').disabled, false);
  assert.equal(h.$('version-partial-box'), undefined);
  await h.restore();
  assert.deepEqual(h.calls.at(-1), { path: 'version-restore', payload: { ...payload, snapshot: 'v' } });
  assert.equal(h.state.body, 'restored');
  assert.equal(h.$('version-list').hidden, true);
  assert.equal(h.$('version-diff').textContent, '');
});

test('A new comparison clears old controls immediately and drops late A → B → A replies', async () => {
  const h = harness();
  await h.load();
  const old = h.partial();
  old.checks[0].checked = true;
  const late = h.pause('version-diff'), comparing = h.compare('v');
  assert.equal(h.$('version-diff').dataset.snapshot, undefined);
  assert.equal(h.$('version-partial-box'), undefined);
  assert.equal(h.$('restore-version').disabled, true);
  await h.restore();
  await h.compare('other');
  await h.compare('v');
  await old.apply.onclick();
  assert.equal(h.confirmations.length, 0);
  late.resolve({ ...comparison, lines: [{ kind: 'added', text: 'late' }], fieldChanges: [], hunks: [] });
  await comparing;
  assert.match(h.$('version-diff').textContent, /restored/u);
  assert.equal(h.partial().checks.length, 3);
  assert.equal(h.$('version-diff').dataset.snapshot, 'v');
  assert.equal(h.$('restore-version').disabled, false);
});

test('Reopening invalidates pending history, diff and snapshot requests, including old errors', async () => {
  for (const route of ['versions', 'version-diff', 'snapshot']) {
    for (const fails of [false, true]) {
      const h = harness();
      await h.load();
      const late = h.pause(route);
      const job = route === 'versions' ? h.load() :
        route === 'snapshot' ? h.$('create-version').onclick() : h.compare('other');
      h.state.article = { ...h.state.article };
      h.panel.reset();
      if (fails) late.reject(new Error('old document'));
      else late.resolve(h.responses[route]);
      await job;
      assert.equal(h.$('version-list').value, '');
      assert.equal(h.$('version-diff').textContent, '');
      assert.equal(h.$('version-partial-box'), undefined);
      assert.equal(h.$('restore-version').hidden, true);
      assert.deepEqual(h.notices, []);
    }
  }
});

test('Empty or failed history never reuses a previous selection or preview', async () => {
  const h = harness();
  await h.load();
  const pending = h.pause('version-diff'), job = h.compare('other');
  pending.reject(new Error('unavailable'));
  await assert.rejects(job, /unavailable/u);
  await h.restore();
  assert.equal(h.$('version-partial-box'), undefined);
  assert.equal(h.confirmations.length, 0);
  h.responses.versions = { versions: [] };
  await h.load();
  assert.equal(h.$('version-list').hidden, true);
  assert.equal(h.$('restore-version').hidden, true);
  assert.match(h.$('version-diff').textContent, /没有历史版本/u);
});

test('NAS partial restore sends only the checked metadata and body changes', async () => {
  for (const [selected, fields, bodyMode, indices] of [
    [[], [], 'none', []], [[0], ['title'], 'none', []],
    [[0, 2], ['title'], 'selected', [1]], [[1, 2], [], 'all', [0, 1]]
  ]) {
    const h = harness();
    await h.load();
    const { checks, apply } = h.partial();
    for (const i of selected) checks[i].checked = true;
    await apply.onclick();
    if (!selected.length) {
      assert.equal(h.confirmations.length, 0);
      assert.match(h.notices[0], /至少勾选一项/u);
      assert.equal(h.calls.length, 2);
      continue;
    }
    assert.deepEqual(h.calls.at(-1), { path: 'version-partial-restore',
      payload: { id: 'one', version: '1', localDraft: false, snapshot: 'v',
        restoreFields: fields, bodyMode, bodyHunkIndices: indices } });
    assert.equal(h.state.body, 'restored');
  }
});

test('Checking all 64 visible NAS hunks leaves the unlisted 65th change intact', async () => {
  const body = prefix => Array.from({ length: 65 }, (_, i) => prefix + i + '\nanchor' + i).join('\n');
  const saved = body('original'), prior = body('previous');
  const hunks = computeBodyHunks(saved, prior);
  assert.equal(hunks.length, 65);
  const h = harness();
  h.state.article.body = h.state.body = saved;
  h.responses['version-diff'] = { ...comparison, fieldChanges: [], hunks: hunks.slice(0, 64) };
  await h.load();
  const { checks, apply } = h.partial();
  for (const input of checks) input.checked = true;
  const pending = h.pause('version-partial-restore'), request = apply.onclick();
  const { bodyMode, bodyHunkIndices } = h.calls.at(-1).payload;
  assert.equal(bodyMode, 'selected');
  assert.deepEqual(bodyHunkIndices, Array.from({ length: 64 }, (_, i) => i));
  const restored = applySelectedBodyHunks(saved, prior, bodyHunkIndices);
  pending.resolve({ ...restoreResult, body: restored });
  await request;
  assert.equal(h.state.body, prior.replace('previous64', 'original64'));
});

test('A malformed restore response cannot replace the current article', async () => {
  const h = harness();
  await h.load();
  h.responses['version-restore'] = { ...restoreResult, id: 'wrong' };
  await assert.rejects(h.restore(), /wrong article/u);
  assert.equal(h.state.body, 'original');
});
