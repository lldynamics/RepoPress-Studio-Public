import assert from 'node:assert/strict';
import test from 'node:test';
import { createRequire } from 'node:module';

const require = createRequire(import.meta.url);
const Core = require('../../Sources/PersonalSitePublisherMac/Resources/workbench-core.js');
const Input = require('../../Sources/PersonalSitePublisherMac/Resources/workbench-input.js');
const Events = require('../../Sources/PersonalSitePublisherMac/Resources/workbench-events.js');

function element(ownerDocument) {
  const listeners = new Map(), classes = new Set();
  return {
    ownerDocument, value: '', hidden: false, textContent: '', attributes: {},
    selectionStart: 0, selectionEnd: 0, selectionDirection: 'none',
    setAttribute(key, value) { this.attributes[key] = value; },
    classList: {
      add: value => classes.add(value), remove: value => classes.delete(value),
      contains: value => classes.has(value),
      toggle(key, on) { if (on) classes.add(key); else classes.delete(key); }
    },
    focus() { ownerDocument.activeElement = this; },
    select() { this.setSelectionRange(0, this.value.length); },
    setSelectionRange(start, end, direction = 'none') {
      this.selectionStart = start;
      this.selectionEnd = end;
      this.selectionDirection = direction;
    },
    setRangeText(value, start, end) {
      this.value = this.value.slice(0, start) + value + this.value.slice(end);
      this.setSelectionRange(start + value.length, start + value.length);
    },
    addEventListener(type, handler) {
      if (!listeners.has(type)) listeners.set(type, []);
      listeners.get(type).push(handler);
    },
    emit(type, options = {}) {
      const event = { defaultPrevented: false, preventDefault() { this.defaultPrevented = true; }, ...options };
      for (const listener of listeners.get(type) || []) listener(event);
      return event.defaultPrevented;
    }
  };
}

function harness(text = 'abc', sourceOnly = false) {
  const document = element(), fields = new Map();
  const $ = id => {
    if (!fields.has(id)) fields.set(id, element(document));
    return fields.get(id);
  };
  const body = $('body'), notices = [], uploads = [], pending = Promise.withResolvers();
  const state = {
    article: { id: 'one' }, token: 'session', editorRevision: 0, articleSiteID: 'site', currentSiteID: 'site',
    busy: false, saveBusy: false, composing: false, generation: 0, cursors: 0, pairingChecks: 0
  };
  body.value = text;
  body.focus();
  $('editor-find-bar').hidden = $('editor-replace-row').hidden = $('article-title-inline').hidden = true;
  $('edit-title').value = 'Title';
  $('metaCover').tagName = 'SELECT';
  const writing = {
    closeCompletionPopover() {},
    jumpToHeading(start, length) { body.focus(); body.setSelectionRange(start, start + length); }
  };
  let events;
  function editorChanged() {
    state.editorRevision++;
    if (!$('editor-find-bar').hidden) events.invalidateEditorFindMatches();
  }
  const edits = Events.createHistory({
    $, Core, writing, editorChanged, opened: () => state.editorRevision++,
    canReplay: () => state.article && !state.busy && !state.composing,
    updateMetrics(previous, next, step) {
      assert.equal(previous.slice(step.start, step.start + step.removed.length), step.removed);
      assert.equal(previous.slice(0, step.start) + step.added + previous.slice(step.start + step.removed.length), next);
    }
  });
  edits.openHistory('one', text);
  events = Events.connect({
    $, document, Core, writing, editorChanged, edits, paste: Input.paste,
    ui: key => key, notice: n => notices.push(n), workbenchSourceOnly: sourceOnly,
    state: () => ({ ...state }), isSourceOnlyEditor: () => sourceOnly,
    canEditBody: () => state.token && state.article && !state.busy,
    setComposing(value) { state.composing = value; },
    renderControls() {}, renderCursor() { state.cursors++; },
    processPairingLink() { state.pairingChecks++; },
    pairing: { capture() { const start = state.generation; return () => start === state.generation; } },
    uploadInlineImage: image => uploads.push(image), uploadInlineImages: images => uploads.push(...images),
    api(path) { assert.equal(path, 'editor/table-paste'); return pending.promise; }
  });
  function find(query, replacement) {
    events.openEditorFindBar(true);
    $('editor-find-input').value = query;
    $('editor-find-input').emit('input');
    $('editor-replace-input').value = replacement;
  }
  return { $, events, edits, state, document, body, find, notices, pending, uploads };
}

test('Inline title syncs metadata, respects IME, reverts Escape and commits on blur or Enter', () => {
  const { $, state, body, document } = harness();
  const title = $('article-title'), input = $('article-title-inline'), metadata = $('edit-title');
  for (const field of ['busy', 'composing']) {
    state[field] = true;
    title.emit('click');
    assert.equal(input.hidden, true);
    state[field] = false;
  }
  assert.equal(title.emit('keydown', { key: ' ' }), true);
  assert.equal(input.value, 'Title');
  input.value = '临时标题';
  input.emit('input');
  assert.equal(metadata.value, input.value);
  assert.equal(input.emit('keydown', { key: 'Enter', isComposing: true }), false);
  assert.equal(input.hidden, false);
  input.emit('keydown', { key: 'Escape' });
  assert.equal(document.activeElement, title);
  assert.equal(metadata.value, 'Title');
  for (const action of ['blur', 'keydown']) {
    title.emit('click');
    input.value = '  ' + action + '  ';
    input.emit(action, { key: 'Enter' });
    assert.equal(title.textContent, action);
    assert.equal(metadata.value, action);
    assert.equal(input.hidden, true);
  }
  assert.equal(document.activeElement, body);
  metadata.value = '';
  metadata.emit('input');
  assert.equal(title.textContent, '无标题文章');
  const revision = state.editorRevision;
  $('metaCover').emit('change');
  assert.equal(state.editorRevision, revision + 1);
});

test('Find seeds a literal from selection, wraps, preserves IME and exposes ARIA state', () => {
  const { $, body, events, document } = harness('a.b axb A.B');
  body.setSelectionRange(0, 3);
  events.openEditorFindBar(true);
  const input = $('editor-find-input'), count = $('editor-find-count');
  assert.equal(input.value, 'a.b');
  assert.equal(count.textContent, '1 / 2');
  assert.equal($('open-find').attributes['aria-expanded'], 'true');
  assert.equal($('editor-find-replace-toggle').attributes['aria-expanded'], 'true');
  input.emit('keydown', { key: 'Enter', shiftKey: true });
  assert.equal(count.textContent, '2 / 2');
  assert.equal(body.selectionStart, 8);
  assert.equal(document.activeElement, input);
  input.emit('keydown', { key: 'Escape', isComposing: true });
  assert.equal($('editor-find-bar').hidden, false);
  $('editor-find-case').emit('click');
  assert.equal(count.textContent, '1 / 1');
  $('editor-find-regex').emit('click');
  assert.equal(count.textContent, '1 / 2');
  input.emit('keydown', { key: 'Escape' });
  assert.equal($('open-find').attributes['aria-expanded'], 'false');
  assert.equal(document.activeElement, body);
});

test('Replace refreshes stale offsets, treats replacement literally and records each operation once', () => {
  const { $, edits, body, find } = harness('one one');
  find('one', '$&');
  body.value = 'two one one';
  edits.openHistory('one', body.value);
  $('editor-replace-one').emit('click');
  assert.equal(body.value, 'two $& one');
  $('editor-replace-all').emit('click');
  assert.equal(body.value, 'two $& $&');
  assert.equal(edits.current.undo.length, 2);
  edits.replayEdit(false);
  assert.equal(body.value, 'two $& one');
  edits.replayEdit(false);
  assert.equal(body.value, 'two one one');
  edits.replayEdit(true);
  assert.equal(body.value, 'two $& one');
});

test('Locked, oversized, invalid and zero-width replacements leave text and history intact', () => {
  const { $, edits, body, find, state, notices } = harness('abc');
  find('a', 'x');
  for (const key of ['saveBusy', 'composing', 'busy']) {
    state[key] = true;
    $('editor-replace-one').emit('click');
    $('editor-replace-all').emit('click');
    state[key] = false;
    assert.equal(body.value, 'abc');
  }
  find('a', '汉'.repeat(350000));
  $('editor-replace-one').emit('click');
  $('editor-replace-all').emit('click');
  assert.deepEqual(notices, Array(2).fill('替换后的正文超过编辑上限。'));
  $('editor-find-regex').emit('click');
  find('[', 'x');
  $('editor-replace-all').emit('click');
  assert.equal(notices.at(-1), '正则无效');
  find('(?=a)', 'x');
  $('editor-replace-all').emit('click');
  assert.equal(notices.at(-1), '本文没有匹配的文字。');
  assert.equal(body.value, 'abc');
  assert.equal(edits.current.undo.length, 0);
});

test('Composition commits a single undo step and handles both native history event paths', () => {
  const { body, edits, state, $, find, events } = harness('🍏旧文');
  find('旧文', 'x');
  body.focus();
  body.setSelectionRange(2, 4, 'backward');
  body.emit('compositionstart');
  body.value = '🍏xin';
  body.emit('input', { inputType: 'insertCompositionText', isComposing: true });
  body.setSelectionRange(5, 5);
  assert.equal(body.emit('beforeinput', { inputType: 'historyUndo', cancelable: true }), false);
  assert.equal(edits.current.undo.length, 0);
  assert.equal($('editor-find-count').textContent, '');
  body.value = '🍏新';
  body.setSelectionRange(3, 3);
  body.emit('compositionend');
  body.emit('input', { inputType: 'insertText' });
  assert.equal(state.composing, false);
  assert.equal(state.pairingChecks, 1);
  assert.equal(edits.current.undo.length, 1);
  assert.equal(body.emit('beforeinput', { inputType: 'historyUndo', cancelable: true }), true);
  assert.equal(body.value, '🍏旧文');
  assert.deepEqual(edits.bodySelection(), [2, 4, 'backward']);
  assert.equal(body.emit('beforeinput', { inputType: 'historyRedo', cancelable: false }), false);
  body.value = 'browser change';
  body.emit('input', { inputType: 'historyRedo' });
  assert.equal(body.value, '🍏新');
  assert.deepEqual(edits.bodySelection(), [3, 3, 'none']);
  events.closeEditorFindBar(false);
});

test('History follows matching article text, stays bounded and clears on disconnect', () => {
  const { body, edits } = harness();
  body.setSelectionRange(3, 3);
  body.emit('beforeinput', { inputType: 'insertText' });
  body.value += '!';
  body.setSelectionRange(4, 4);
  body.emit('input', { inputType: 'insertText' });
  const first = edits.current;
  edits.openHistory('another', 'abc!');
  assert.equal(edits.current.undo.length, 0);
  edits.openHistory('one', 'abc!');
  assert.equal(edits.current, first);
  for (let i = 0; i < 6; i++) edits.openHistory(String(i), 'other');
  edits.openHistory('one', 'abc!');
  assert.notEqual(edits.current, first);
  const original = edits.current;
  edits.openHistory('one', 'upstream');
  assert.notEqual(edits.current, original);
  edits.clear();
  assert.equal(edits.current, null);
});

test('Paste checkpoint rechecks the article, revision, site, save state and pairing after conversion', async () => {
  const raw = 'A\tB\nC\tD';
  for (const change of [
    { editorRevision: 99 }, { article: { id: 'one' } }, { token: 'new' }, { articleSiteID: 'new' },
    { currentSiteID: 'new' }, { saveBusy: true }, { conflict: {} }, { generation: 1 }, { composing: true }, null
  ]) {
    const { body, edits, state, pending } = harness('');
    assert.equal(body.emit('paste', { clipboardData: { getData: () => raw } }), true);
    assert.equal(body.value, raw);
    Object.assign(state, change);
    pending.resolve({ converted: true, replacement: 'table' });
    await Promise.resolve();
    assert.equal(body.value, change ? raw : 'table');
    assert.equal(edits.current.undo.length, change ? 1 : 2);
    if (!change) {
      edits.replayEdit(false);
      assert.equal(body.value, raw);
      edits.replayEdit(false);
      assert.equal(body.value, '');
    }
  }
});

test('Source-only mode suppresses title and file edits while regular mode accepts only dropped images', () => {
  const image = { type: '', name: 'pic.HEIC' }, file = { type: 'text/plain', name: 'a.txt' };
  const dataTransfer = { files: [image, file], types: ['Files'] };
  for (const sourceOnly of [false, true]) {
    const { $, body, uploads, document, state } = harness('text', sourceOnly);
    $('article-title').emit('click');
    assert.equal($('article-title-inline').hidden, sourceOnly);
    body.focus();
    document.emit('selectionchange');
    $('edit-title').focus();
    document.emit('selectionchange');
    assert.equal(state.cursors, 1);
    assert.equal(body.emit('dragover', { dataTransfer }), !sourceOnly);
    assert.equal(body.classList.contains('dragover'), !sourceOnly);
    assert.equal(body.emit('drop', { dataTransfer }), true);
    assert.equal(body.classList.contains('dragover'), false);
    assert.deepEqual(uploads, sourceOnly ? [] : [image]);
  }
});
