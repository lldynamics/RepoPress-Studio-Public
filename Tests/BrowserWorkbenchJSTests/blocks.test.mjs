import assert from 'node:assert/strict';
import test from 'node:test';
import { createRequire } from 'node:module';

const require = createRequire(import.meta.url);
const Core = require('../../Sources/PersonalSitePublisherMac/Resources/workbench-core.js');
const Blocks = require('../../Sources/PersonalSitePublisherMac/Resources/workbench-blocks.js');

function editor() {
  const host = new EventTarget();
  host.Option = class { constructor(label, value) { Object.assign(this, {label, value}); } };
  class Element extends EventTarget {
    children = [];
    value = '';
    classList = {toggle() {}};
    append(...items) { this.children.push(...items); }
    replaceChildren() { this.children = []; }
    setAttribute(key, value) { this[key] = value; }
    focus() { ownerDocument.activeElement = this; }
    remove() { this.isConnected = false; }
    showModal() { this.open = true; }
    close() { this.open = false; this.dispatchEvent(new Event('close')); }
    setRangeText(text, start, end) {
      this.value = this.value.slice(0, start) + text + this.value.slice(end);
      this.setSelectionRange(start + text.length, start + text.length);
    }
    setSelectionRange(start, end, direction = 'none') {
      Object.assign(this, {selectionStart:start, selectionEnd:end, selectionDirection:direction});
    }
  }
  const ownerDocument = { defaultView:host, body:new Element(), createElement:() => new Element(),
    getElementById:() => null };
  const field = Object.assign(new Element(), {value:'🍏旧文！', ownerDocument});
  field.setSelectionRange(2, 4, 'backward');
  const history = { text:field.value, undo:[], redo:[], typedAt:0 };
  let valid = true, edits = 0;
  const dialog = Blocks.open({
    field, Core, ui:key => key, notice() {}, renderCursor() {},
    editorChanged() { edits++; }, current:() => valid,
    recordBodyEdit(type, selection) {
      Core.recordBodyEdit(history, field.value, type, selection,
        [field.selectionStart,field.selectionEnd,field.selectionDirection], 25);
    }
  });
  return { host, field, history, dialog, tabs:dialog.children[1],
    insert:() => dialog.children.at(-1).onclick(),
    invalidate() { valid = false; }, edits:() => edits };
}

for (const index of [0, 1, 2, 3, 4]) {
  test('Insert block ' + index + ' records a reversible edit with the original UTF-16 selection', () => {
    const {field, history, dialog, tabs, insert, edits} = editor();
    tabs.children[index].onclick();
    insert();
    assert.equal(dialog.open, false);
    assert.equal(edits(), 1);
    assert.equal(history.undo.length, 1);
    const step = history.undo.pop();
    assert.deepEqual(step.before, [2, 4, 'backward']);
    field.setRangeText(step.removed, step.start, step.start + step.added.length);
    field.setSelectionRange(...step.before);
    assert.equal(field.value, '🍏旧文！');
    assert.equal(field.selectionDirection, 'backward');
  });
}

test('Block dialog will not insert stale selections on edits, switches, read-only changes or logout', () => {
  for (const change of [e => e.invalidate(), e => { e.field.value = 'new'; },
    e => { e.field.readOnly = true; }, e => e.host.dispatchEvent(new Event('workbench-disconnect'))]) {
    const state = editor();
    change(state);
    const previous = state.field.value;
    state.insert();
    assert.equal(state.dialog.open, false);
    assert.equal(state.field.value, previous);
    assert.equal(state.edits(), 0);
  }
});

test('Arrow and Home keys move the selected block tab and keep one keyboard stop', () => {
  const {tabs,field} = editor();
  for (const [key, index] of [['ArrowLeft',4],['Home',0],['ArrowRight',1],['End',4]]) {
    tabs.dispatchEvent(Object.assign(new Event('keydown'), {key}));
    assert.equal(field.ownerDocument.activeElement, tabs.children[index]);
    assert.deepEqual(tabs.children.filter(t => t.tabIndex === 0), [tabs.children[index]]);
    assert.equal(tabs.children[index]['aria-selected'],'true');
  }
});
