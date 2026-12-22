import { WorkbenchError } from './errors.mjs';
import { computeLineDiff } from './editor-helpers.mjs';

export function parsePorcelainPath(rawPath) {
  let p = String(rawPath || '').replace(/^"|"$/gu, '');
  const arrowIdx = p.indexOf(' -> ');
  if (arrowIdx !== -1) {
    p = p.slice(arrowIdx + 4).replace(/^"|"$/gu, '');
  }
  return p;
}

export function readGoal(db, store, result) {
  const goal = Number(db.getState('wordGoal:' + store.siteID + ':' + result.id));
  if (Number.isInteger(goal) && goal > 0) result.wordGoal = goal;
}

export function wordGoal(payload, db, currentStore) {
  const docID = typeof payload.id === 'string' ? payload.id.trim() : '';
  if (!docID || docID.length > 500) throw new WorkbenchError(400, 'Specify a valid article ID.');
  const goal = Math.floor(Number(payload.wordGoal) || 0);
  if (!Number.isFinite(goal) || goal < 0 || goal > 500_000) {
    throw new WorkbenchError(400, 'Specify a word goal between 0 and 500000.');
  }
  const stateKey = `wordGoal:${currentStore.siteID}:${docID}`;
  db.setState(stateKey, goal > 0 ? String(goal) : null);
  return { ok: true, id: docID, wordGoal: goal };
}

export async function changedPaths(git, snapshot, indexFile) {
  const diff = await git.runGit(['diff', '--cached', '--no-renames', '--name-status', '-z',
    ...(snapshot.head ? [snapshot.head] : [])], { indexFile });
  const parts = diff.stdout.split('\0'), changes = [];
  for (let i = 0; i + 1 < parts.length; i += 2) changes.push({ path:parts[i+1], status:parts[i] });
  return changes;
}

export async function verifiedDiff(git, store, doc) {
  const tree = await git.writingPublication();
  const oid = tree?.deployed && tree.blobs.get(doc.id);
  if (!oid || doc.isPrivate || doc.isLocalDraft) return { available:false };
  const {stdout} = await git.runGit(['cat-file','blob',oid], { timeout:4000, localOnly:true });
  const previous = store.parseFile({bytes:Buffer.from(stdout),relative:Buffer.from(doc.id,'base64url').toString()});
  if (previous.meta?.isPrivate || store.open(doc.id).version !== doc.version) return { available:false };
  const diff = computeLineDiff(previous.body,doc.body);
  return {available:true,version:doc.version,added:diff.added,removed:diff.removed,
    lines:diff.lines.slice(0,400),truncated:diff.lines.length>400};
}

// Leases never store article text and expire after two missed heartbeats.
const active = new WeakMap();
export function editPresence(store, doc, tab, auth, payload, now=Date.now()) {
  if (!tab || doc.isPrivate || doc.isLocalDraft) return { peers:[] };
  const entries = active.get(store) || new Map();
  active.set(store,entries);
  const sender = auth.shortID + ':' + tab;
  entries.delete(sender);
  for (const [id, item] of entries) if (item.until<=now) entries.delete(id);
  const peers = Array.from(entries.values()).filter(item=>item.article===doc.id)
    .map(({name,dirty})=>({name,dirty}));
  if (entries.size >= 128) entries.delete(entries.keys().next().value);
  if (!payload.leave) entries.set(sender,{ article:doc.id, name:auth.name || auth.shortID,
    dirty:payload.dirty===true,until:now+45000 });
  return { peers, changed:doc.version!==payload.version };
}

export function receiptSummary(database, siteID, receiptID) {
  if (!database) return { id: receiptID, phase: 'unknown', status: '' };
  const row = database.db.prepare(
    'SELECT id, phase, commit_sha, status, error_message FROM publish_receipts WHERE id = ? AND site_id = ?'
  ).get(receiptID, siteID);
  if (!row) return { id: receiptID, phase: 'unknown', status: '未找到记录' };
  return {
    id: row.id,
    phase: row.phase,
    deploymentMatches: row.phase === 'pushed' && Boolean(row.commit_sha) &&
      database.db.prepare('SELECT verified_sha FROM publish_followup WHERE receipt_id=?')
        .get(receiptID)?.verified_sha === row.commit_sha,
    commit: row.commit_sha ? row.commit_sha.slice(0, 8) : '',
    status: row.error_message ? `${row.status}：${row.error_message}` : row.status
  };
}
