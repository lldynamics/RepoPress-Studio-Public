export function buildFolderGraph(db, activeRows = null) {
  const stored = db.prepare(
    'SELECT id, name, parent_id, default_corpus_role, created_at, updated_at FROM library_folders ORDER BY name COLLATE NOCASE ASC, created_at ASC'
  ).all();
  const byID = new Map(stored.map(f => [f.id, f]));
  const childrenByParent = new Map();
  for (const folder of stored) {
    const parentKey = folder.parent_id && byID.has(folder.parent_id) ? folder.parent_id : '';
    const list = childrenByParent.get(parentKey) || [];
    list.push(folder);
    childrenByParent.set(parentKey, list);
  }
  const directCounts = new Map();
  const legacyFolders = new Set();
  if (activeRows) {
    for (const row of activeRows) {
      if (!row.folder) continue;
      directCounts.set(row.folder, (directCounts.get(row.folder) || 0) + 1);
      if (!byID.has(row.folder)) legacyFolders.add(row.folder);
    }
  }
  const displayPathFor = id => {
    if (!id) return '';
    if (!byID.has(id)) return id;
    const parts = [];
    const seen = new Set();
    let cursor = id;
    while (cursor && byID.has(cursor) && !seen.has(cursor)) {
      seen.add(cursor);
      const node = byID.get(cursor);
      parts.push(node.name);
      cursor = node.parent_id || '';
    }
    return parts.reverse().join(' / ');
  };
  const descendantIDsFor = id => {
    const result = new Set([id]);
    const queue = [id];
    for (let head = 0; head < queue.length; head++) {
      const current = queue[head];
      for (const child of childrenByParent.get(current) || []) {
        if (!result.has(child.id)) {
          result.add(child.id);
          queue.push(child.id);
        }
      }
    }
    return result;
  };
  const effectiveRoleFor = id => {
    if (!id || !byID.has(id)) return '';
    const seen = new Set();
    let cursor = id;
    while (cursor && byID.has(cursor) && !seen.has(cursor)) {
      seen.add(cursor);
      const node = byID.get(cursor);
      if (node.default_corpus_role) return node.default_corpus_role;
      cursor = node.parent_id || '';
    }
    return '';
  };
  const flattened = [];
  const visited = new Set();
  const walk = (parentKey, depth) => {
    let count = 0;
    for (const folder of childrenByParent.get(parentKey) || []) {
      if (visited.has(folder.id)) continue;
      visited.add(folder.id);
      const entry = {
        id: folder.id,
        name: folder.name,
        parentID: folder.parent_id || '',
        depth,
        displayPath: displayPathFor(folder.id),
        defaultCorpusRole: folder.default_corpus_role || '',
        effectiveDefaultCorpusRole: effectiveRoleFor(folder.id),
        documentCount: directCounts.get(folder.id) || 0
      };
      flattened.push(entry);
      entry.documentCount += walk(folder.id, depth + 1);
      count += entry.documentCount;
    }
    return count;
  };
  walk('', 0);
  for (const name of [...legacyFolders].sort((a, b) => a.localeCompare(b))) {
    flattened.push({
      id: name,
      name,
      parentID: '',
      depth: 0,
      displayPath: name,
      defaultCorpusRole: '',
      effectiveDefaultCorpusRole: '',
      documentCount: directCounts.get(name) || 0
    });
  }
  return { byID, flattened, displayPathFor, descendantIDsFor, effectiveRoleFor };
}
