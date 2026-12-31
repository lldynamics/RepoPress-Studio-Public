import assert from 'node:assert/strict';
import test from 'node:test';
import { createRequire } from 'node:module';

const require = createRequire(import.meta.url);
const Core = require('../../Sources/PersonalSitePublisherMac/Resources/workbench-core.js');
const Input = require('../../Sources/PersonalSitePublisherMac/Resources/workbench-input.js');
const table = 'A\tB\r\nC\tD';
const formatted = '| A | B |\n|---|---|\n| C | D |';
const source = '🍏旧文！';
const raw = '🍏A\tB\nC\tD！';
const result = { converted: true, range: { location: 2, length: 2 }, replacement: formatted,
  selection: { location: 4, length: 1 } };

function harness(text = table, image = null, composing = false) {
  let revision = 0, editable = true, prevented = false, payload;
  const notices = [], uploads = [];
  const pending = Promise.withResolvers();
  const field = {
    value: source, selectionStart: 2, selectionEnd: 4,
    setSelectionRange(start, end) { this.selectionStart = start; this.selectionEnd = end; },
    setRangeText(value, start, end, mode) {
      assert.equal(mode, 'end');
      const normalized = value.replace(/\r\n?/g, '\n');
      this.value = this.value.slice(0, start) + normalized + this.value.slice(end);
      this.setSelectionRange(start + normalized.length, start + normalized.length);
    }
  };
  field.ownerDocument = { activeElement: field };
  const bodySelection = () => [field.selectionStart, field.selectionEnd, 'none'];
  const history = { text: source, undo: [], redo: [], typedAt: 0 };
  const ctx = {
    Core, bodySelection, ui: k => k, notice: n => notices.push(n), uploadInlineImage: f => uploads.push(f),
    editable: () => editable,
    checkpoint: () => { const at = revision; return () => at === revision; },
    api(path, body) { assert.equal(path, 'editor/table-paste'); payload = body; return pending.promise; },
    editorChanged() { revision++; },
    recordBodyEdit(kind, selection) { Core.recordBodyEdit(history, field.value, kind, selection, bodySelection(), 1); }
  };
  Input.paste({ preventDefault() { prevented = true; }, isComposing: composing,
    clipboardData: { getData: () => text, files: image ? [image] : [] } }, field, ctx);
  return { field, history, payload, pending, notices, prevented, uploads, ctx, disable() { editable = false; } };
}

for (const response of ['late success', 'network failure']) {
  test('Table paste preserves text and intervening typing on ' + response, async () => {
    const h = harness();
    assert.equal(h.prevented, true);
    assert.equal(h.field.value, raw);
    assert.equal(h.history.text, raw);
    assert.equal(h.payload.bodyMarkdown, source);
    assert.equal(h.payload.text, table);
    const pos = h.ctx.bodySelection();
    h.field.setRangeText('!', pos[0], pos[1], 'end');
    h.ctx.recordBodyEdit('insertText', pos);
    h.ctx.editorChanged();
    if (response === 'late success') h.pending.resolve(result);
    else h.pending.reject(new Error('offline'));
    await Promise.resolve();
    assert.equal(h.field.value, '🍏A\tB\nC\tD!！');
    assert.equal(h.history.undo.length, 2);
    assert.deepEqual(h.notices, []);
  });
}

test('Table conversion handles CRLF and UTF-16 selection and can undo to raw and original in order', async () => {
  const h = harness();
  h.pending.resolve(result);
  await Promise.resolve();
  assert.equal(h.field.value, '🍏' + formatted + '！');
  assert.deepEqual(h.ctx.bodySelection(), [4, 5, 'none']);
  assert.equal(h.notices.length, 1);
  let value = h.field.value;
  for (const expected of [raw, source]) {
    const step = h.history.undo.pop();
    value = value.slice(0, step.start) + step.removed + value.slice(step.start + step.added.length);
    assert.equal(value, expected);
  }
});

test('Late table conversion cannot change a new session, selection, input method, blur or unrelated range', async () => {
  for (const mutate of [
    h => h.ctx.editorChanged(), h => h.field.setSelectionRange(0, 0), h => h.disable(),
    h => { h.field.ownerDocument.activeElement = null; },
    () => ({ ...result, range: { location: 0, length: 1 } }),
    () => ({ converted: false }), () => ({ ...result, replacement: '' })
  ]) {
    const h = harness();
    h.pending.resolve(mutate(h) ?? result);
    await Promise.resolve();
    assert.equal(h.field.value, raw);
    assert.equal(h.history.undo.length, 1);
    assert.deepEqual(h.notices, []);
  }
});

test('Native paste, composition, images and cleaned link wrapping retain their original paths', () => {
  assert.equal(harness('ordinary').prevented, false);
  assert.equal(harness(table, null, true).prevented, false);
  const file = { name: 'a.png', type: 'image/png' };
  const image = harness(table, file);
  assert.deepEqual(image.uploads, [file]);
  assert.equal(image.field.value, source);
  assert.equal(harness('https://example.org/story?utm_source=a&x=1').field.value,
    '🍏[旧文](https://example.org/story?x=1)！');
});
