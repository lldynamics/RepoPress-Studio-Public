import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';

import { openWorkbenchDatabase } from '../../Sources/RepoPressWorkbenchServer/database.mjs';
import { LibraryStore } from '../../Sources/RepoPressWorkbenchServer/library-store.mjs';

function library(t, directory = null) {
  const database = openWorkbenchDatabase(directory);
  t.after(() => database.close());
  return { database, store: new LibraryStore({ database }), db: database.db };
}

test('capture receipts survive restart, lost replies and later changes to a note', t => {
  const directory = mkdtempSync(join(tmpdir(), 'repopress-capture-'));
  t.after(() => rmSync(directory, { recursive: true, force: true }));
  const first = library(t, directory);
  const request = { title: '  Field notes ', body: 'unchanged', folderID: null, tags: [' tag '], operationID: randomUUID() };
  const created = first.store.createNote(request);
  first.database.close();
  const { store, db } = library(t, directory);
  const replay = store.createNote({ ...request, title: 'Field notes', tags: ['tag'] });
  assert.deepEqual(replay, created);
  for (const table of ['library_items', 'library_revisions', 'library_fts']) {
    assert.equal(db.prepare('SELECT count(*) AS n FROM ' + table).get().n, 1);
  }
  const edited = store.saveNote({ ...created, title: 'Renamed', body: 'Later writing' });
  assert.deepEqual(store.createNote(request), edited);
  assert.equal(db.prepare('SELECT count(*) AS n FROM library_revisions').get().n, 2);
  const second = store.createNote({ ...request, operationID: randomUUID() });
  assert.notEqual(second.id, created.id);
});

test('capture rejects different content for one ID, invalid IDs and resurrection after deletion', t => {
  const { store, db } = library(t);
  const request = { title: 'Sample', body: 'Text', tags: ['a'], operationID: randomUUID() };
  const note = store.createNote(request);
  for (const patch of [{ title: 'B' }, { body: 'B' }, { tags: ['b'] }, { folder: 'b' }]) {
    assert.throws(() => store.createNote({ ...request, ...patch }), { status: 409 });
  }
  for (const operationID of [null, {}, '', 'a b', 'a'.repeat(129)]) {
    assert.throws(() => store.createNote({ ...request, operationID }), { status: 400 });
  }
  assert.deepEqual(store.openItem({ id: note.id }), note);
  store.recycle({ items: [note] });
  assert.throws(() => store.createNote(request), { status: 410 });
  store.recycleDelete({ items: store.recycleBin().items, confirmed: true });
  assert.throws(() => store.createNote(request), { status: 410 });
  assert.equal(db.prepare('SELECT count(*) AS n FROM library_items').get().n, 0);
  assert.notEqual(store.createNote({ title: 'Same' }).id, store.createNote({ title: 'Same' }).id);
});

test('failure recording the capture receipt rolls back the note, search index and revision', t => {
  const { store, db } = library(t);
  const request = { operationID: randomUUID(), title: 'Atomic', body: 'transaction' };
  db.exec(`CREATE TRIGGER fail_capture BEFORE UPDATE OF item_id ON library_note_creations
    BEGIN SELECT RAISE(ABORT, 'receipt failed'); END`);
  assert.throws(() => store.createNote(request), /receipt failed/);
  for (const table of ['library_note_creations', 'library_items', 'library_revisions', 'library_fts']) {
    assert.equal(db.prepare('SELECT count(*) AS n FROM ' + table).get().n, 0);
  }
  db.exec('DROP TRIGGER fail_capture');
  assert.throws(() => store.createNote({ ...request, folderID: 'gone' }), { status: 409 });
  assert.equal(store.createNote(request).id, store.createNote(request).id);
});
