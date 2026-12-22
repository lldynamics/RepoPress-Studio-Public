import { computeLineDiff } from './editor-helpers.mjs';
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

export const snapshotLabels = {
  title: '标题', summary: '摘要', slug: '网址别名', date: '日期', tags: '标签',
  categories: '分类', authors: '作者', coverAttachmentID: '封面', isPrivate: '私密状态', siteDraft: '草稿状态'
};

// Historical snapshots use NULL for fields not captured by that version.
export function computeBodyHunks(currentBody, restoredBody) {
  const curNorm = String(currentBody || '').replace(/\r\n?/gu, '\n');
  const resNorm = String(restoredBody || '').replace(/\r\n?/gu, '\n');
  const diff = computeLineDiff(curNorm, resNorm);
  const hunks = [];
  let curLine = 0;
  let active = null;
  const flush = () => {
    if (!active) return;
    hunks.push({
      index: hunks.length,
      currentStart: active.currentStart,
      currentEnd: active.currentEnd,
      currentLines: active.currentLines,
      restoredLines: active.restoredLines
    });
    active = null;
  };
  for (const item of diff.lines || []) {
    if (item.kind === 'skipped') {
      flush();
      curLine += Number.parseInt(item.text, 10) || 0;
    } else if (item.kind === 'unchanged' || item.kind === 'context') {
      flush();
      curLine += 1;
    } else {
      if (!active) {
        active = { currentStart: curLine, currentEnd: curLine, currentLines: [], restoredLines: [] };
      }
      if (item.kind === 'removed') {
        active.currentLines.push(item.text);
        curLine += 1;
        active.currentEnd = curLine;
      } else if (item.kind === 'added') {
        active.restoredLines.push(item.text);
      }
    }
  }
  flush();
  return hunks;
}

export function applySelectedBodyHunks(currentBody, restoredBody, selectedIndices) {
  const hunks = computeBodyHunks(currentBody, restoredBody);
  const chosen = new Set(selectedIndices.map(n => Number(n)).filter(n => Number.isInteger(n) && n >= 0 && n < hunks.length));
  if (!chosen.size) return currentBody;
  const currentLines = String(currentBody || '').replace(/\r\n?/gu, '\n').split('\n');
  const out = [];
  let cursor = 0;
  for (const hunk of hunks) {
    if (!chosen.has(hunk.index)) continue;
    while (cursor < hunk.currentStart && cursor < currentLines.length) {
      out.push(currentLines[cursor]);
      cursor += 1;
    }
    for (const line of hunk.restoredLines) out.push(line);
    cursor = hunk.currentEnd;
  }
  while (cursor < currentLines.length) {
    out.push(currentLines[cursor]);
    cursor += 1;
  }
  return out.join('\n');
}

export function snapshotMetadata(snap) {
  return {
    title: snap.title,
    summary: snap.summary,
    slug: snap.slug ?? '',
    date: snap.date,
    tags: JSON.parse(snap.tags_json || '[]'),
    categories: JSON.parse(snap.categories_json || '[]'),
    authors: JSON.parse(snap.authors_json || '[]'),
    ...(snap.cover_attachment_id !== null ? { coverAttachmentID: snap.cover_attachment_id } : {}),
    ...(snap.is_private !== null ? { isPrivate: Boolean(snap.is_private) } : {}),
    ...(snap.site_draft !== null ? { siteDraft: Boolean(snap.site_draft) } : {}),
  };
}

// Derive only from the verified current file, never persist article text in the device checkpoint.
export function handoffHeading(body, caret) {
  let fence = '', heading = '';
  for (const line of body.slice(0, caret).split('\n')) {
    if (fence) {
      const end = /^ {0,3}(\x60{3,}|~{3,})\s*$/.exec(line);
      if (end && end[1].startsWith(fence)) fence = '';
      continue;
    }
    fence = /^ {0,3}(\x60{3,}|~{3,})/.exec(line)?.[1] || '';
    const title = /^ {0,3}#{1,6}\s+(.+)$/.exec(line);
    if (title) heading = Array.from(title[1].trim()).slice(0, 80).join('');
  }
  return heading ? { heading } : {};
}
