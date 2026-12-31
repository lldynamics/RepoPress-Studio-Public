import { createHash } from 'node:crypto';
import { WorkbenchError } from './errors.mjs';

// The receipt survives deletion so a stale offline queue cannot recreate a
// note the user has deliberately removed. No title, body or tags are copied.
export const noteCreationSchema = `
CREATE TABLE IF NOT EXISTS library_note_creations (
  operation_id TEXT PRIMARY KEY NOT NULL,
  request_digest TEXT NOT NULL,
  item_id TEXT REFERENCES library_items(id) ON DELETE SET NULL
);
CREATE INDEX IF NOT EXISTS idx_library_note_creations_item ON library_note_creations(item_id);
`;

// The caller's SAVEPOINT also contains the note, revision and FTS writes.
// Claim the key with a write before reading so simultaneous callers serialize.
export function createNoteOnce(db, operationID, note, insert) {
  if (operationID === undefined) return insert();
  if (typeof operationID !== 'string' || !/^[A-Za-z0-9._-]{1,128}$/u.test(operationID)) {
    throw new WorkbenchError(400, 'Invalid note operation ID.');
  }
  const digest = createHash('sha256')
    .update(JSON.stringify([note.title, note.body, note.folder, note.tags])).digest('hex');
  const claim = db.prepare(`INSERT INTO library_note_creations (operation_id, request_digest)
    VALUES (?, ?) ON CONFLICT(operation_id) DO NOTHING`).run(operationID, digest);
  if (!claim.changes) {
    const receipt = db.prepare('SELECT request_digest, item_id FROM library_note_creations WHERE operation_id = ?').get(operationID);
    if (receipt.request_digest !== digest) throw new WorkbenchError(409, 'Note operation ID already used for different content.');
    const existing = db.prepare("SELECT * FROM library_items WHERE id = ? AND kind = 'note' AND deleted_at IS NULL")
      .get(receipt.item_id);
    if (!existing) throw new WorkbenchError(410, 'The previously created note was deleted.');
    return existing;
  }
  const row = insert();
  const receipt = db.prepare('UPDATE library_note_creations SET item_id = ? WHERE operation_id = ?').run(row.id, operationID);
  if (receipt.changes !== 1) throw new WorkbenchError(409, 'Note creation could not be recorded.');
  return row;
}
