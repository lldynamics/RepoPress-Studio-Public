import { randomUUID } from 'node:crypto';
import { WorkbenchError } from './errors.mjs';

// Browser URLs keep using relative paths. History follows one logical article
// through local draft conversion, recycling, and restoration under another name.
export function historyKey(db, site, locator, create = false) {
  const read = () => db.prepare('SELECT document_id FROM article_identities WHERE site_id=? AND locator=?')
    .get(site, locator)?.document_id;
  const existing = read();
  if (existing) return existing;
  if (!create) return locator; // legacy snapshots are adopted on the first mutation
  db.prepare('INSERT OR IGNORE INTO article_identities (site_id,locator,document_id) VALUES (?,?,?)')
    .run(site, locator, 'document:' + randomUUID());
  const key = read();
  db.prepare('UPDATE article_snapshots SET article_id=? WHERE site_id=? AND article_id=?')
    .run(key, site, locator);
  return key;
}

export function recycleLocator(id) {
  return 'recycled:' + id;
}

// Called inside the same savepoint as the corresponding change of ownership.
export function moveHistory(db, site, from, to, transfer = null) {
  const key = historyKey(db, site, from, true);
  if (historyKey(db, site, to) !== to ||
      db.prepare('SELECT 1 FROM article_snapshots WHERE site_id=? AND article_id=?').get(site, to)) {
    throw new WorkbenchError(409, '目标路径已有独立版本记录，请改用其他路径恢复。');
  }
  db.prepare('UPDATE article_identities SET locator=? WHERE site_id=? AND document_id=?')
    .run(to, site, key);
  for (const table of ['ai_conversation_copies', 'edit_activity', 'library_backlinks', 'publish_receipts']) {
    db.prepare('UPDATE ' + table + ' SET article_id=? WHERE site_id=? AND article_id=?').run(to, site, from);
  }
  db.prepare('DELETE FROM publish_plans WHERE site_id=? AND article_id=?').run(site, from);
  if (!transfer) return;
  db.prepare('UPDATE article_snapshots SET is_local_draft=0 WHERE site_id=? AND article_id=?').run(site, key);
  // Only the exact version converted by this transfer is still eligible for
  // automatic rollback. Older batches must retain their conflict checks.
  const batches = db.prepare('SELECT id, items_json FROM replace_rollbacks WHERE site_id=? AND instr(items_json,?)>0').all(site, from);
  for (const row of batches) {
    const items = JSON.parse(row.items_json);
    let changed = false;
    for (const item of items) {
      if (item.id !== from || !item.localDraft) continue;
      if (item.newVersion === transfer.version) {
        item.newVersion = transfer.nextVersion;
        item.newContentHash = transfer.hash;
      }
      item.id = to;
      item.localDraft = false;
      changed = true;
    }
    if (changed) db.prepare('UPDATE replace_rollbacks SET items_json=? WHERE site_id=? AND id=?')
      .run(JSON.stringify(items), site, row.id);
  }
}

export function rollbackTarget(db, site, item) {
  // Resolve by the snapshot's UUID, never by a subsequently reused path.
  const row = db.prepare(`SELECT a.locator, s.body, s.is_local_draft, s.article_id FROM article_snapshots s
    LEFT JOIN article_identities a ON a.site_id=s.site_id AND a.document_id=s.article_id
    WHERE s.id=? AND s.site_id=?`).get(item.snapshotID, site);
  if (!row) throw new WorkbenchError(409, 'The rollback snapshot is unavailable.');
  if (!row.locator && row.article_id !== item.id) throw new WorkbenchError(409, '无法确认快照归属。');
  if (row.locator?.startsWith('recycled:')) return null;
  return { ...item, id: row.locator || item.id, localDraft: Boolean(row.is_local_draft), body: row.body };
}
