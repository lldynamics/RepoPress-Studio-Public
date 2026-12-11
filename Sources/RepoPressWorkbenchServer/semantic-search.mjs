import { WorkbenchError } from './errors.mjs';

const MAX_EMBED_BODY_CHARS = 6000;

// Only an administrator-selected loopback service may receive the local corpus.
async function embeddings(endpoint, model, input) {
  const target = new URL(endpoint);
  if (!['http:', 'https:'].includes(target.protocol) || !['127.0.0.1', '[::1]'].includes(target.hostname) ||
      target.username || target.password) throw new WorkbenchError(400, 'Configure a loopback embedding endpoint.');
  let result;
  try {
    const response = await fetch(target, { method: 'POST', redirect: 'error', signal: AbortSignal.timeout(45000),
      headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ model, input }) });
    if (!response.ok) { await response.body?.cancel(); throw Error(); }
    let size = 0;
    const chunks = [];
    for await (const chunk of response.body) {
      size += chunk.length;
      if (size > 4 * 1024 * 1024) throw Error();
      chunks.push(chunk);
    }
    result = JSON.parse(Buffer.concat(chunks)).data;
    if (!Array.isArray(result) || result.length !== input.length) throw Error();
    return result.sort((a, b) => a.index - b.index).map(({ index, embedding }, i) => {
      if (index !== i || !Array.isArray(embedding) || !embedding.length || embedding.length > 8192 ||
          !embedding.every(Number.isFinite)) throw Error();
      const norm = Math.hypot(...embedding);
      if (!Number.isFinite(norm) || !norm) throw Error();
      return embedding.map(n => n / norm);
    });
  } catch { throw new WorkbenchError(503, 'Check the local embedding service and model.'); }
}

function modelKey(embeddingURL, embeddingModel) {
  return JSON.stringify([embeddingURL, embeddingModel]);
}

function pendingRows(db, key, limit) {
  return db.prepare(`SELECT i.id,i.version,i.title,i.tags_json,substr(i.body,1,${MAX_EMBED_BODY_CHARS}) AS body FROM library_items i
    LEFT JOIN library_embeddings e ON e.id=i.id AND e.version=i.version AND e.model=?
    WHERE i.deleted_at IS NULL
      AND NOT EXISTS (SELECT 1 FROM library_archived_notes a WHERE a.item_id = i.id)
      AND e.id IS NULL
    ORDER BY i.updated_at DESC LIMIT ?`).all(key, limit);
}

function scoreVectors(db, key, queryVector, minScore = 0.25) {
  const matches = [];
  for (const row of db.prepare(`SELECT e.id,e.vector FROM library_embeddings e JOIN library_items i ON i.id=e.id
    WHERE e.model=? AND i.version=e.version AND i.deleted_at IS NULL
      AND NOT EXISTS (SELECT 1 FROM library_archived_notes a WHERE a.item_id = i.id)`).iterate(key)) {
    const v = JSON.parse(row.vector);
    if (v.length !== queryVector.length) continue;
    const score = v.reduce((sum, x, i) => sum + x * queryVector[i], 0);
    if (score >= minScore) matches.push({ id: row.id, score });
  }
  matches.sort((a, b) => b.score - a.score || a.id.localeCompare(b.id));
  return matches;
}

export async function backfillEmbeddings(store, { batchSize = 24, maxBatches = 1 } = {}) {
  const { embeddingURL, embeddingModel } = store.tools || {};
  if (!embeddingURL || !embeddingModel) {
    return { enabled: false, indexed: 0, remaining: 0 };
  }
  const db = store.ensureDB();
  const key = modelKey(embeddingURL, embeddingModel);
  const write = db.prepare('INSERT OR REPLACE INTO library_embeddings(id,version,model,vector) SELECT id,version,?,? FROM library_items WHERE id=? AND version=? AND deleted_at IS NULL');
  let indexed = 0;
  let remaining = 0;
  const capBatch = Math.max(1, Math.min(Number(batchSize) || 24, 48));
  const rounds = Math.max(1, Math.min(Number(maxBatches) || 1, 10));
  for (let round = 0; round < rounds; round++) {
    const rows = pendingRows(db, key, capBatch + 1);
    const batch = rows.slice(0, capBatch);
    remaining = Math.max(0, rows.length - batch.length);
    if (!batch.length) break;
    const vectors = await embeddings(embeddingURL, embeddingModel, batch.map(i => [i.title, i.tags_json, i.body].join('\n')));
    batch.forEach((row, i) => write.run(key, JSON.stringify(vectors[i]), row.id, row.version));
    indexed += batch.length;
    if (!remaining) break;
  }
  const totalPending = Number(db.prepare(`SELECT COUNT(*) AS cnt FROM library_items i
    LEFT JOIN library_embeddings e ON e.id=i.id AND e.version=i.version AND e.model=?
    WHERE i.deleted_at IS NULL
      AND NOT EXISTS (SELECT 1 FROM library_archived_notes a WHERE a.item_id = i.id)
      AND e.id IS NULL`).get(key)?.cnt || 0);
  return { enabled: true, indexed, remaining: totalPending };
}

export async function semanticPage(store, payload) {
  const { embeddingURL, embeddingModel } = store.tools || {};
  const enabled = Boolean(embeddingURL && embeddingModel);
  const q = String(payload.query || '').trim();
  if (!q) {
    return { ...store.list(payload), semanticAvailable: enabled };
  }
  // Hybrid Reciprocal Rank Fusion (0.62 FTS5 + 0.38 semantic) in 'related' mode when local embeddings are configured.
  if (payload.mode === 'related' && enabled) {
    const db = store.ensureDB();
    const key = modelKey(embeddingURL, embeddingModel);
    const ftsIDs = store.rankedFullTextIDs(q, 120);
    try {
      const pending = pendingRows(db, key, 13);
      const batch = pending.slice(0, 12);
      const [queryVec, ...vectors] = await embeddings(embeddingURL, embeddingModel, [
        q.slice(0, 512), ...batch.map(i => [i.title, i.tags_json, i.body].join('\n'))
      ]);
      const write = db.prepare('INSERT OR REPLACE INTO library_embeddings(id,version,model,vector) SELECT id,version,?,? FROM library_items WHERE id=? AND version=? AND deleted_at IS NULL');
      batch.forEach((row, i) => write.run(key, JSON.stringify(vectors[i]), row.id, row.version));
      const semanticHits = scoreVectors(db, key, queryVec, 0.25);
      const rrf = new Map();
      const k = 60;
      ftsIDs.forEach((id, rank) => rrf.set(id, (rrf.get(id) || 0) + 0.62 / (k + rank + 1)));
      semanticHits.forEach((hit, rank) => rrf.set(hit.id, (rrf.get(hit.id) || 0) + 0.38 / (k + rank + 1)));
      const fused = [...rrf.entries()].sort((a, b) => b[1] - a[1] || a[0].localeCompare(b[0])).map(([id]) => id);
      if (fused.length) {
        return { ...store.list(payload, fused), semanticAvailable: true, hybrid: true, indexing: pending.length > batch.length };
      }
    } catch {
      // Gracefully fall back to FTS5-only when local embedding service is temporarily offline.
    }
    return { ...store.list(payload), semanticAvailable: enabled };
  }
  if (payload.mode !== 'semantic') {
    return { ...store.list(payload), semanticAvailable: enabled };
  }
  if (!enabled) throw new WorkbenchError(422, 'Configure a local embedding model first.');
  const db = store.ensureDB();
  const key = modelKey(embeddingURL, embeddingModel);
  const pending = pendingRows(db, key, 13);
  const batch = pending.slice(0, 12);
  const [query, ...vectors] = await embeddings(embeddingURL, embeddingModel, [
    q.slice(0, 512), ...batch.map(i => [i.title, i.tags_json, i.body].join('\n'))]);
  const write = db.prepare('INSERT OR REPLACE INTO library_embeddings(id,version,model,vector) SELECT id,version,?,? FROM library_items WHERE id=? AND version=? AND deleted_at IS NULL');
  batch.forEach((row, i) => write.run(key, JSON.stringify(vectors[i]), row.id, row.version));
  const matches = scoreVectors(db, key, query, 0.25);
  return { ...store.list(payload, matches.map(r => r.id)), semanticAvailable: true, indexing: pending.length > batch.length };
}
