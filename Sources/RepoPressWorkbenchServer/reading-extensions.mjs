import { createHash, randomUUID } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { WorkbenchError } from './errors.mjs';
import { detectImageMagic } from './media-store.mjs';
import { assertSafeRemoteURL, safeRemoteFetch } from './ssrf-fetch.mjs';

const MAX_RSS_IMAGE_BYTES = 5 * 1024 * 1024;
const MAX_IMAGE_CACHE_BYTES = 50 * 1024 * 1024;
const VALID_RULE_FIELDS = new Set(['title', 'body', 'author', 'tag', 'feedTitle']);
const VALID_RULE_OPS = new Set(['contains', 'notContains', 'equals', 'regex']);
const VALID_RULE_ACTIONS = new Set(['markRead', 'star', 'addTag']);

function sha256(text) {
  return createHash('sha256').update(String(text ?? '')).digest('hex');
}

export function evaluateRuleMatch(rule, item, feedTitle = '') {
  if (!rule || !rule.enabled) return false;
  if (rule.feed_id && rule.feed_id !== item.feed_id) return false;
  const pattern = String(rule.pattern || '');
  if (!pattern) return false;
  let haystack = '';
  if (rule.field === 'title') haystack = String(item.title || '');
  else if (rule.field === 'body') haystack = String(item.body || '');
  else if (rule.field === 'author') haystack = String(item.author || '');
  else if (rule.field === 'feedTitle') haystack = String(feedTitle || '');
  else if (rule.field === 'tag') {
    const tags = Array.isArray(item.tags) ? item.tags : JSON.parse(item.tags_json || '[]');
    haystack = tags.join(' ');
  }
  const lowerHay = haystack.toLowerCase();
  const lowerPat = pattern.toLowerCase();
  if (rule.operator === 'contains') return lowerHay.includes(lowerPat);
  if (rule.operator === 'notContains') return !lowerHay.includes(lowerPat);
  if (rule.operator === 'equals') return lowerHay.trim() === lowerPat.trim();
  if (rule.operator === 'regex') {
    if (pattern.length > 200) return false;
    try {
      return new RegExp(pattern, 'iu').test(haystack.slice(0, 16_000));
    } catch {
      return false;
    }
  }
  return false;
}

export function applyRulesToEntry(rules, item, feedTitle = '') {
  let read = Boolean(item.read);
  let starred = Boolean(item.starred);
  const tags = Array.isArray(item.tags) ? [...item.tags] : JSON.parse(item.tags_json || '[]');
  for (const rule of rules) {
    if (!evaluateRuleMatch(rule, { ...item, tags }, feedTitle)) continue;
    if (rule.action === 'markRead') read = true;
    else if (rule.action === 'star') starred = true;
    else if (rule.action === 'addTag') {
      const tag = String(rule.action_value || '').trim();
      if (tag && !tags.some(t => t.toLowerCase() === tag.toLowerCase())) tags.push(tag);
    }
  }
  return { read: read ? 1 : 0, starred: starred ? 1 : 0, tags };
}

export function validateRuleInput(payload = {}) {
  const name = String(payload.name || '').trim().slice(0, 100);
  if (!name) throw new WorkbenchError(400, 'Enter a rule name.');
  const field = String(payload.field || 'title').trim();
  const operator = String(payload.operator || 'contains').trim();
  const action = String(payload.action || 'markRead').trim();
  const pattern = String(payload.pattern || '').trim().slice(0, 200);
  if (!VALID_RULE_FIELDS.has(field)) throw new WorkbenchError(400, 'Invalid rule field.');
  if (!VALID_RULE_OPS.has(operator)) throw new WorkbenchError(400, 'Invalid rule operator.');
  if (!VALID_RULE_ACTIONS.has(action)) throw new WorkbenchError(400, 'Invalid rule action.');
  if (!pattern) throw new WorkbenchError(400, 'Enter a match pattern for the rule.');
  if (operator === 'regex') {
    try { new RegExp(pattern, 'iu'); }
    catch { throw new WorkbenchError(400, 'Invalid regular expression in rule.'); }
  }
  const actionValue = String(payload.actionValue || '').trim().slice(0, 60);
  if (action === 'addTag' && !actionValue) throw new WorkbenchError(400, 'Specify a tag name for addTag action.');
  return {
    id: payload.id ? String(payload.id).trim() : randomUUID(),
    name,
    enabled: payload.enabled !== false ? 1 : 0,
    feedID: String(payload.feedID || '').trim(),
    field,
    operator,
    pattern,
    action,
    actionValue
  };
}

export async function fetchCachedRSSImage(db, { url, allowLoopbackForTest = false }) {
  const parsed = await assertSafeRemoteURL(url, { allowHttp: true, allowLoopbackForTest });
  const cleanURL = parsed.href;
  const hash = sha256(cleanURL);
  const cached = db.prepare('SELECT mime_type, data FROM reading_image_cache WHERE url_hash = ?').get(hash);
  if (cached?.data) {
    return { mimeType: cached.mime_type, image: Buffer.from(cached.data).toString('base64'), cached: true };
  }
  const fetched = await safeRemoteFetch(cleanURL, {
    allowHttp: true,
    maxBytes: MAX_RSS_IMAGE_BYTES,
    accept: 'image/png,image/jpeg,image/webp,image/gif;q=0.9,*/*;q=0.1',
    allowLoopbackForTest
  });
  const magic = detectImageMagic(fetched.bytes);
  let mimeType = magic?.mimeType || '';
  if (!mimeType && fetched.bytes.length >= 6) {
    const hdr = fetched.bytes.subarray(0, 6).toString('ascii');
    if (hdr === 'GIF87a' || hdr === 'GIF89a') mimeType = 'image/gif';
  }
  if (!['image/png', 'image/jpeg', 'image/webp', 'image/gif'].includes(mimeType)) {
    throw new WorkbenchError(415, 'Remote image format is unsupported.');
  }
  const now = new Date().toISOString();
  db.prepare(`INSERT OR REPLACE INTO reading_image_cache (url_hash, url, mime_type, data, bytes, fetched_at)
    VALUES (?, ?, ?, ?, ?, ?)`).run(hash, cleanURL, mimeType, fetched.bytes, fetched.bytes.length, now);
  // Enforce bounded LRU cache size (50 MiB)
  const totalBytes = Number(db.prepare('SELECT COALESCE(SUM(bytes), 0) AS total FROM reading_image_cache').get()?.total || 0);
  if (totalBytes > MAX_IMAGE_CACHE_BYTES) {
    const oldest = db.prepare('SELECT url_hash, bytes FROM reading_image_cache ORDER BY fetched_at ASC').all();
    let remaining = totalBytes;
    const del = db.prepare('DELETE FROM reading_image_cache WHERE url_hash = ?');
    for (const row of oldest) {
      if (remaining <= Math.floor(MAX_IMAGE_CACHE_BYTES * 0.8)) break;
      del.run(row.url_hash);
      remaining -= Number(row.bytes) || 0;
    }
  }
  return { mimeType, image: fetched.bytes.toString('base64'), cached: false };
}

function resolveSyncToken(syncConfig) {
  if (!syncConfig) return '';
  if (typeof syncConfig.token === 'string' && syncConfig.token.trim()) return syncConfig.token.trim();
  if (typeof syncConfig.tokenEnv === 'string' && syncConfig.tokenEnv.trim()) {
    return String(process.env[syncConfig.tokenEnv.trim()] || '').trim();
  }
  if (typeof syncConfig.tokenFile === 'string' && syncConfig.tokenFile.trim()) {
    try { return readFileSync(syncConfig.tokenFile.trim(), 'utf8').trim(); } catch { return ''; }
  }
  return '';
}

// Normalize both remote protocols before writing one SQLite page transaction.
function externalFeed(feed, miniflux) {
  const id = String(feed.id ?? '');
  const url = String(miniflux ? feed.feed_url || '' : feed.url || id.replace(/^feed\//u, ''));
  try {
    const parsed = new URL(url);
    if (!id || !['http:', 'https:'].includes(parsed.protocol) || parsed.username || parsed.password) return null;
    return { id, url: parsed.href, title: String(feed.title || parsed.hostname).slice(0, 200),
      folder: String((miniflux ? feed.category?.title : feed.categories?.[0]?.label) || '').slice(0, 200) };
  } catch { return null; }
}

function externalEntry(item, miniflux) {
  const id = String(item.id ?? '');
  if (!id || (miniflux && (!Number.isSafeInteger(item.id) || item.id <= 0 || item.status === 'removed'))) return null;
  const tags = Array.isArray(item.categories) ? item.categories : [];
  const url = String((miniflux ? item.url : item.canonical?.[0]?.href || item.alternate?.[0]?.href) || '');
  const stamp = miniflux ? Date.parse(item.published_at) : Number(item.published) * 1000;
  return { id, feed: String(miniflux ? item.feed_id : item.origin?.streamId), url,
    guid: String(miniflux ? item.hash || url || id : id), title: String(item.title || 'Untitled').slice(0, 400),
    markup: String((miniflux ? item.content : item.content?.content || item.summary?.content) || ''),
    author: String(item.author || '').slice(0, 200),
    date: Number.isFinite(stamp) && Math.abs(stamp) < 8.64e15 ? new Date(stamp).toISOString() : new Date().toISOString(),
    read: Number(miniflux ? item.status === 'read' : tags.some(tag => String(tag).endsWith('/state/com.google/read'))),
    starred: Number(miniflux ? item.starred === true : tags.some(tag => String(tag).endsWith('/state/com.google/starred'))) };
}

function applyExternalPage(store, feeds, entries, { account, provider, pushStates, cursorKey, next }) {
  const db = store.ensureDB();
  const now = new Date().toISOString();
  const feedIDs = new Map();
  const result = { feedsImported: 0, entriesAdded: 0, entriesUpdated: 0 };
  db.exec('SAVEPOINT rss_sync_page');
  try {
    for (const feed of feeds) {
      const current = db.prepare('SELECT id FROM reading_feeds WHERE url = ?').get(feed.url);
      const id = current?.id || randomUUID();
      db.prepare(`INSERT INTO reading_feeds (id, url, title, folder, created_at, external_source, external_id)
        VALUES (?, ?, ?, ?, ?, ?, ?) ON CONFLICT(url) DO UPDATE SET title=excluded.title,
        folder=excluded.folder, external_source=excluded.external_source, external_id=excluded.external_id`)
        .run(id, feed.url, feed.title, feed.folder, now, provider, feed.id);
      if (!current) result.feedsImported++;
      feedIDs.set(feed.id, id);
    }
    for (const item of entries) {
      const feedID = feedIDs.get(item.feed);
      if (!feedID) continue;
      const columns = 'id, read, starred, external_account, external_id, pending_external_read, pending_external_starred';
      const existing = db.prepare(`SELECT ${columns} FROM reading_entries WHERE external_account <> '' AND external_account = ? AND external_id = ? LIMIT 1`).get(account, item.id)
        || db.prepare(`SELECT ${columns} FROM reading_entries WHERE feed_id = ? AND guid = ?`).get(feedID, item.guid)
        || (item.url && db.prepare(`SELECT ${columns} FROM reading_entries WHERE feed_id = ? AND original_url = ? ORDER BY id LIMIT 1`).get(feedID, item.url));
      if (existing) {
        const sameAccount = existing.external_account === account && existing.external_id === item.id;
        const pendingRead = pushStates && sameAccount ? existing.pending_external_read : null;
        const pendingStar = pushStates && sameAccount ? existing.pending_external_starred : null;
        const read = pendingRead ?? item.read;
        const starred = pendingStar ?? item.starred;
        db.prepare(`UPDATE reading_entries SET read=?, starred=?, external_id=?, external_account=?,
          pending_external_read=?, pending_external_starred=? WHERE id=?`)
          .run(read, starred, item.id, account, pendingRead, pendingStar, existing.id);
        if (existing.read !== read || existing.starred !== starred) result.entriesUpdated++;
      } else {
        const id = randomUUID();
        const body = item.markup.replace(/<[^>]+>/gu, ' ').replace(/\s+/gu, ' ').trim();
        const version = sha256(JSON.stringify([item.title, body, item.markup])).slice(0, 32);
        db.prepare(`INSERT INTO reading_entries (id, feed_id, guid, title, author, summary, body, markup, original_url,
          source_kind, published_at, read, starred, version, created_at, updated_at, external_id, external_account)
          VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 'feed', ?, ?, ?, ?, ?, ?, ?, ?)`)
          .run(id, feedID, item.guid, item.title, item.author, body.slice(0, 280), body, item.markup, item.url,
            item.date, item.read, item.starred, version, now, now, item.id, account);
        store.syncFTS({ id, title: item.title, author: item.author, body });
        result.entriesAdded++;
      }
    }
    store.database.setState(cursorKey, next || null);
    db.exec('RELEASE rss_sync_page');
    return result;
  } catch (error) {
    db.exec('ROLLBACK TO rss_sync_page; RELEASE rss_sync_page');
    throw error;
  }
}

async function pushExternalStates(db, account, miniflux, request, json) {
  const rows = db.prepare(`SELECT id, external_id, pending_external_read, pending_external_starred FROM reading_entries
    WHERE external_account = ? AND (pending_external_read IS NOT NULL OR pending_external_starred IS NOT NULL)
    ORDER BY id LIMIT 50`).all(account);
  let pushed = 0;
  for (const row of rows) {
    for (const field of ['read', 'starred']) {
      const column = 'pending_external_' + field;
      const wanted = row[column];
      if (wanted === null) continue;
      if (miniflux) {
        const id = Number(row.external_id);
        if (!Number.isSafeInteger(id) || id <= 0) throw new WorkbenchError(422, 'Invalid Miniflux entry ID.');
        if (field === 'read') {
          await request('/v1/entries', { method: 'PUT', mime: 'application/json',
            body: JSON.stringify({ entry_ids: [id], status: wanted ? 'read' : 'unread' }) });
        } else {
          // This endpoint toggles. A lost acknowledgement must never toggle a second time on retry.
          const latest = await json('/v1/entries/' + id);
          if (latest?.id !== id || typeof latest.starred !== 'boolean') throw new WorkbenchError(502, 'Invalid Miniflux bookmark state.');
          if (latest.starred !== Boolean(wanted)) await request('/v1/entries/' + id + '/bookmark', { method: 'PUT' });
        }
      } else {
        const form = new URLSearchParams({ i: row.external_id, [wanted ? 'a' : 'r']: 'user/-/state/com.google/' + field });
        await request('/reader/api/0/edit-tag', { method: 'POST', mime: 'application/x-www-form-urlencoded', body: form.toString() });
      }
      // A browser edit during the request remains queued for the next sync.
      db.prepare(`UPDATE reading_entries SET ${column} = NULL WHERE id=? AND external_account=? AND external_id=? AND ${column}=?`)
        .run(row.id, account, row.external_id, wanted);
      pushed++;
    }
  }
  return pushed;
}

export async function syncExternalRSS(store, payload = {}) {
  if (Object.keys(payload).length) throw new WorkbenchError(403, 'External RSS settings are managed on the host.');
  const cfg = store.externalSyncConfig;
  const provider = String(cfg?.provider || '').trim().toLowerCase();
  if (!['miniflux', 'freshrss'].includes(provider)) throw new WorkbenchError(422, 'Configure a Miniflux or FreshRSS provider in readingExternalSync on the host.');
  const base = await assertSafeRemoteURL(cfg.baseURL, { allowLoopbackForTest: store.allowLoopbackForTest });
  if (base.search || base.hash) throw new WorkbenchError(422, 'The external RSS base URL must not include a query or fragment.');
  const baseURL = base.href.replace(/\/+$/u, '');
  const token = resolveSyncToken(cfg);
  if (!token) throw new WorkbenchError(422, 'Configure the external RSS token on the host.');
  const miniflux = provider === 'miniflux';
  const auth = miniflux ? { 'X-Auth-Token': token } : { Authorization: token.startsWith('GoogleLogin ') ? token : 'GoogleLogin auth=' + token };
  const request = (path, { method = 'GET', mime, body } = {}) => safeRemoteFetch(baseURL + path, {
    method, body, headers: { ...auth, ...(mime ? { 'Content-Type': mime } : {}) }, accept: 'application/json',
    allowRedirects: false, allowLoopbackForTest: store.allowLoopbackForTest
  });
  const json = async path => {
    const response = await request(path);
    try { return JSON.parse(response.bytes.toString('utf8')); }
    catch { throw new WorkbenchError(502, 'External RSS server returned invalid JSON.'); }
  };
  const account = sha256(JSON.stringify([provider, baseURL, token]));
  const cursorKey = 'rss-sync-cursor:' + account;
  const pushStates = cfg.pushStates === true;
  const subs = await json(miniflux ? '/v1/feeds' : '/reader/api/0/subscription/list?output=json');
  const rawFeeds = miniflux ? subs : subs?.subscriptions;
  if (!Array.isArray(rawFeeds)) throw new WorkbenchError(502, 'Invalid external subscriptions response.');
  const feeds = rawFeeds.filter(Boolean).map(feed => externalFeed(feed, miniflux)).filter(Boolean);
  const counts = { feedsImported: 0, entriesAdded: 0, entriesUpdated: 0 };
  let cursor = store.database.getState(cursorKey) || '';
  // Limit each invocation to four 200-entry pages. Cursor and rows commit together.
  for (let page = 0; page < 4; page++) {
    const path = miniflux
      ? '/v1/entries?limit=200&order=id&direction=desc' + (cursor ? '&before_entry_id=' + encodeURIComponent(cursor) : '')
      : '/reader/api/0/stream/contents/user/-/state/com.google/reading-list?output=json&n=200' + (cursor ? '&c=' + encodeURIComponent(cursor) : '');
    const data = await json(path);
    const raw = miniflux ? data?.entries : data?.items;
    if (!Array.isArray(raw) || raw.length > 200) throw new WorkbenchError(502, 'Invalid external entries page.');
    const next = miniflux ? (raw.length === 200 ? String(raw.at(-1)?.id || '') : '') : String(data.continuation || '');
    if (next && (next === cursor || next.length > 4096 || (miniflux && (!/^\d+$/u.test(next) || (cursor && Number(next) >= Number(cursor)))))) {
      throw new WorkbenchError(502, 'External RSS continuation did not advance.');
    }
    const entries = raw.filter(Boolean).map(item => externalEntry(item, miniflux)).filter(Boolean);
    const changes = applyExternalPage(store, feeds, entries, { account, provider, pushStates, cursorKey, next });
    for (const key of Object.keys(counts)) counts[key] += changes[key];
    cursor = next;
    if (!next) break;
  }
  const db = store.ensureDB();
  const statesPushed = pushStates ? await pushExternalStates(db, account, miniflux, request, json) : 0;
  const pending = pushStates && db.prepare(`SELECT 1 FROM reading_entries WHERE external_account = ?
    AND (pending_external_read IS NOT NULL OR pending_external_starred IS NOT NULL) LIMIT 1`).get(account);
  return { provider, ...counts, statesPushed, more: Boolean(cursor || pending) };
}
