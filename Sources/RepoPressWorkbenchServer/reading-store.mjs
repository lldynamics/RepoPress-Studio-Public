import { execFile } from 'node:child_process';
import { mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { promisify } from 'node:util';
import { createHash, randomUUID } from 'node:crypto';
import { extractReadableHTML } from './document-extractors.mjs';
import { WorkbenchError } from './errors.mjs';
import {
  applyRulesToEntry, fetchCachedRSSImage, syncExternalRSS, validateRuleInput
} from './reading-extensions.mjs';
import { assertSafeRemoteURL, safeRemoteFetch } from './ssrf-fetch.mjs';

const execFileAsync = promisify(execFile);

const PAGE_SIZE = 30;
const CHUNK_SIZE = 32_768;
const TRANSLATE_CHUNK = 4000;
const ALLOWED_COLORS = new Set(['amber', 'emerald', 'sapphire', 'coral', 'violet']);
const TAG_REGEX_CACHE = new Map();
const ATTR_REGEX_CACHE = new Map();

function sha256(text) {
  return createHash('sha256').update(String(text ?? '')).digest('hex');
}

function decodeEntities(raw) {
  return String(raw || '')
    .replace(/<!\[CDATA\[([\s\S]*?)\]\]>/gu, '$1')
    .replace(/&lt;/gu, '<')
    .replace(/&gt;/gu, '>')
    .replace(/&quot;/gu, '"')
    .replace(/&#39;/gu, "'")
    .replace(/&apos;/gu, "'")
    .replace(/&amp;/gu, '&')
    .trim();
}

function escapeXML(raw) {
  return String(raw || '')
    .replace(/&/gu, '&amp;')
    .replace(/</gu, '&lt;')
    .replace(/>/gu, '&gt;')
    .replace(/"/gu, '&quot;');
}

function htmlToPlain(html) {
  return String(html || '')
    .replace(/<(script|style|noscript|svg|head)[^>]*>[\s\S]*?<\/\1>/giu, ' ')
    .replace(/<br\s*\/?>/giu, '\n')
    .replace(/<\/(?:p|div|h[1-6]|li|blockquote|article|section|tr)>/giu, '\n\n')
    .replace(/<[^>]+>/gu, ' ')
    .replace(/&nbsp;/giu, ' ')
    .replace(/&lt;/gu, '<')
    .replace(/&gt;/gu, '>')
    .replace(/&quot;/gu, '"')
    .replace(/&#39;/gu, "'")
    .replace(/&amp;/gu, '&')
    .replace(/[ \t]+\n/gu, '\n')
    .replace(/\n{3,}/gu, '\n\n')
    .trim();
}

function extractTag(block, names) {
  for (const name of names) {
    let re = TAG_REGEX_CACHE.get(name);
    if (!re) {
      const escaped = name.replace(/[.*+?^${}()|[\]\\]/gu, '\\$&');
      re = new RegExp(`<${escaped}(?:\\s[^>]*)?>([\\s\\S]*?)<\\/${escaped}>`, 'iu');
      TAG_REGEX_CACHE.set(name, re);
    }
    const m = re.exec(block);
    if (m) return decodeEntities(m[1]);
  }
  return '';
}

function extractAttr(tag, attrName) {
  let re = ATTR_REGEX_CACHE.get(attrName);
  if (!re) {
    const escaped = attrName.replace(/[.*+?^${}()|[\]\\]/gu, '\\$&');
    re = new RegExp(`\\b${escaped}\\s*=\\s*(?:"([^"]*)"|'([^']*)')`, 'iu');
    ATTR_REGEX_CACHE.set(attrName, re);
  }
  const m = re.exec(tag);
  return m ? decodeEntities(m[1] ?? m[2] ?? '') : '';
}

function parseDateISO(raw) {
  if (!raw) return new Date().toISOString();
  const ts = Date.parse(raw);
  return Number.isFinite(ts) ? new Date(ts).toISOString() : new Date().toISOString();
}

export function parseFeedXML(xmlText, feedURL) {
  const text = String(xmlText || '');
  const isAtom = /<feed\b/iu.test(text) && !/<rss\b/iu.test(text);
  const header = text.split(isAtom ? /<entry\b/iu : /<item\b/iu, 1)[0];
  const feedTitle = extractTag(header, ['title']) || feedURL;
  const entryPattern = isAtom
    ? /<entry\b[^>]*>([\s\S]*?)<\/entry>/giu
    : /<item\b[^>]*>([\s\S]*?)<\/item>/giu;
  const entries = [];
  for (const [, block] of text.matchAll(entryPattern)) {
    const title = extractTag(block, ['title']) || 'Untitled';
    const guid = extractTag(block, [isAtom ? 'id' : 'guid']);
    const publishedAt = parseDateISO(extractTag(block, isAtom ? ['published', 'updated'] : ['pubDate', 'dc:date', 'published']));
    let original = '';
    let author;
    let tags;
    const audio = [];
    if (isAtom) {
      for (const lt of block.matchAll(/<link\b[^>]*>/giu)) {
        const href = extractAttr(lt[0], 'href');
        const rel = extractAttr(lt[0], 'rel') || 'alternate';
        const type = extractAttr(lt[0], 'type');
        if (rel === 'enclosure' && /^audio\//iu.test(type) && /^https:\/\//iu.test(href)) {
          audio.push(href);
        } else if (!original && (rel === 'alternate' || !rel) && /^https?:\/\//iu.test(href)) {
          original = href;
        }
      }
      const authorBlock = /<author\b[^>]*>([\s\S]*?)<\/author>/iu.exec(block)?.[1] || '';
      author = extractTag(authorBlock, ['name']) || extractTag(block, ['dc:creator', 'author']);
      tags = [...block.matchAll(/<category\b[^>]*>/giu)]
        .map(m => extractAttr(m[0], 'term') || extractAttr(m[0], 'label'));
    } else {
      original = extractTag(block, ['link']);
      author = extractTag(block, ['dc:creator', 'author']);
      tags = [...block.matchAll(/<category\b[^>]*>([\s\S]*?)<\/category>/giu)]
        .map(m => decodeEntities(m[1]));
      for (const enc of block.matchAll(/<enclosure\b[^>]*>/giu)) {
        const url = extractAttr(enc[0], 'url');
        const type = extractAttr(enc[0], 'type');
        if (/^audio\//iu.test(type) && /^https:\/\//iu.test(url)) audio.push(url);
      }
    }
    const content = extractTag(block, [isAtom ? 'content' : 'content:encoded']);
    const summary = extractTag(block, [isAtom ? 'summary' : 'description']);
    const markup = content || summary;
    const body = htmlToPlain(markup);
    entries.push({
      guid: guid || original || sha256(`${title}:${publishedAt}`),
      title,
      author,
      tags: [...new Set(tags.filter(Boolean))],
      summary: (summary && summary !== markup ? htmlToPlain(summary) : body).slice(0, 280),
      body,
      markup,
      original: /^https?:\/\//iu.test(original) ? original : '',
      sourceKind: content ? 'feed' : 'summary',
      audio,
      publishedAt
    });
  }
  return { feedTitle, entries };
}

export function parseJSONFeed(rawText, feedURL) {
  let doc;
  try { doc = JSON.parse(String(rawText || '')); }
  catch { throw new WorkbenchError(422, 'Invalid JSON Feed document.'); }
  if (!doc || typeof doc !== 'object' || !Array.isArray(doc.items)) {
    throw new WorkbenchError(422, 'Missing items array in JSON Feed.');
  }
  const feedTitle = String(doc.title || feedURL).trim();
  const entries = [];
  for (const item of doc.items.slice(0, 200)) {
    if (!item || typeof item !== 'object') continue;
    const title = String(item.title || item.summary || 'Untitled').trim();
    const publishedAt = parseDateISO(item.date_published || item.date_modified);
    const original = typeof item.url === 'string' && /^https?:\/\//iu.test(item.url)
      ? item.url
      : (typeof item.external_url === 'string' && /^https?:\/\//iu.test(item.external_url) ? item.external_url : '');
    const author = Array.isArray(item.authors)
      ? item.authors.map(a => a?.name).filter(Boolean).join(', ')
      : String(item.author?.name || '');
    const tags = Array.isArray(item.tags) ? item.tags.map(String).filter(Boolean) : [];
    const markup = String(item.content_html || '');
    const body = item.content_text ? String(item.content_text).trim() : htmlToPlain(markup || item.summary || '');
    const summary = String(item.summary || body).slice(0, 280);
    const audio = [];
    for (const att of (Array.isArray(item.attachments) ? item.attachments : [])) {
      if (typeof att?.url === 'string' && /^https:\/\//iu.test(att.url) && /^audio\//iu.test(String(att.mime_type || ''))) {
        audio.push(att.url);
      }
    }
    entries.push({
      guid: String(item.id || original || sha256(`${title}:${publishedAt}`)),
      title,
      author,
      tags: [...new Set(tags)],
      summary,
      body,
      markup: markup || body,
      original,
      sourceKind: (item.content_html || item.content_text) ? 'feed' : 'summary',
      audio,
      publishedAt
    });
  }
  return { feedTitle, entries };
}

export function parseFeedDocument(rawText, feedURL, contentType = '') {
  const trimmed = String(rawText || '').trimStart();
  if (/json/iu.test(contentType) || trimmed.startsWith('{')) {
    try { return parseJSONFeed(trimmed, feedURL); } catch {}
  }
  return parseFeedXML(rawText, feedURL);
}

function sanitizeFTSQuery(raw) {
  const input = String(raw || '').trim();
  if (!input) return '';
  // Support boolean RSS search: "exact phrase", OR, and -exclude terms safely.
  const tokenRe = /(-?)"([^"]+)"|(\S+)/gu;
  const parts = [];
  let pendingOr = false;
  for (const m of input.matchAll(tokenRe)) {
    if (m[2] !== undefined) {
      const clean = m[2].replace(/["*^():]/gu, ' ').replace(/\s+/gu, ' ').trim();
      if (!clean) continue;
      const expr = `"${clean}"`;
      if (m[1] === '-') {
        if (parts.length) parts.push('NOT', expr);
      } else {
        if (parts.length) parts.push(pendingOr ? 'OR' : 'AND');
        parts.push(expr);
      }
      pendingOr = false;
      continue;
    }
    const word = m[3];
    if (word === 'OR' || word === '||') { pendingOr = true; continue; }
    if (word === 'AND' || word === '&&') { pendingOr = false; continue; }
    const neg = word.startsWith('-') && word.length > 1;
    const clean = (neg ? word.slice(1) : word).replace(/["*^():]/gu, '').trim();
    if (!clean) continue;
    const expr = `"${clean}"`;
    if (neg) {
      if (parts.length) parts.push('NOT', expr);
    } else {
      if (parts.length) parts.push(pendingOr ? 'OR' : 'AND');
      parts.push(expr);
    }
    pendingOr = false;
  }
  return parts.join(' ');
}

function escapeLike(value) {
  return String(value ?? '').replace(/[\\%_]/gu, '\\$&');
}

function requireReadingEntry(db, id, { columns = '*', version } = {}) {
  const row = db.prepare(`SELECT ${columns} FROM reading_entries WHERE id = ?`).get(String(id || ''));
  if (!row) throw new WorkbenchError(404, 'RSS article not found.');
  if (version && row.version !== version) throw new WorkbenchError(409, 'RSS article changed.');
  return row;
}

function readingTransaction(db, write) {
  db.exec('SAVEPOINT reading_write');
  try {
    const result = write();
    db.exec('RELEASE reading_write');
    return result;
  } catch (error) {
    if (db.isTransaction) db.exec('ROLLBACK TO reading_write; RELEASE reading_write');
    throw error;
  }
}

function isSpeechWAV(bytes) {
  if (bytes.length < 44 || bytes.toString('ascii',0,4) !== 'RIFF' || bytes.toString('ascii',8,12) !== 'WAVE') return false;
  let pcm = false;
  for (let i=12; i+8<=bytes.length;) {
    const name = bytes.toString('ascii',i,i+4);
    const length = bytes.readUInt32LE(i+4);
    const start = i+8;
    if (length > bytes.length-start) return false;
    if (name === 'fmt ' && length >= 16) {
      pcm = bytes.readUInt16LE(start) === 1 && bytes.readUInt16LE(start+2) === 1 &&
        bytes.readUInt32LE(start+4) === 16000 && bytes.readUInt16LE(start+14) === 16;
    }
    if (name === 'data') return pcm && length > 0 && length % 2 === 0;
    i = start + length + (length % 2);
  }
  return false;
}

function feedInterval(value) {
  if (!Number.isInteger(value) || !(value === -1 || value === 0 || (value >= 5 && value <= 1440))) {
    throw new WorkbenchError(400, 'Choose a valid subscription refresh interval.');
  }
  return value;
}

function isSupportedAudioBytes(bytes) {
  if (!Buffer.isBuffer(bytes) || bytes.length < 12) return false;
  if (bytes.subarray(0, 4).toString('ascii') === 'RIFF' && bytes.subarray(8, 12).toString('ascii') === 'WAVE') return 'wav';
  if (bytes.subarray(0, 3).toString('ascii') === 'ID3' || (bytes[0] === 0xff && (bytes[1] & 0xe0) === 0xe0)) return 'mp3';
  if (bytes.subarray(4, 8).toString('ascii') === 'ftyp') {
    const brand = bytes.subarray(8, 12).toString('ascii').toLowerCase();
    if (['m4a ', 'm4b ', 'mp41', 'mp42', 'isom', 'iso5', 'iso6', 'dash', 'qt  ', '3gp4'].includes(brand)) return 'm4a';
  }
  if (bytes.subarray(0, 4).toString('ascii') === 'OggS') return 'ogg';
  if (bytes.subarray(0, 4).toString('ascii') === 'fLaC') return 'flac';
  if (bytes[0] === 0x1a && bytes[1] === 0x45 && bytes[2] === 0xdf && bytes[3] === 0xa3) return 'webm';
  return '';
}

function srtToPlainText(srt) {
  const lines = String(srt || '').replace(/\r\n?/gu, '\n').split('\n');
  const out = [];
  for (const raw of lines) {
    const line = raw.trim();
    if (!line) continue;
    if (/^\d+$/u.test(line)) continue;
    if (/^\d{2}:\d{2}:\d{2}[,.]\d{3}\s*-->\s*\d{2}:\d{2}:\d{2}[,.]\d{3}/u.test(line)) continue;
    out.push(line);
  }
  return out.join('\n');
}

function redactCredentialQueryParams(rawURL) {
  try {
    const u = new URL(rawURL);
    let redacted = Boolean(u.username || u.password || u.hash);
    u.username = '';
    u.password = '';
    u.hash = '';
    for (const key of [...u.searchParams.keys()]) {
      if (/(?:token|key|secret|auth|password|pass|pwd|credential|signatur[e]?)/iu.test(key)) {
        u.searchParams.set(key, 'REDACTED');
        redacted = true;
      }
    }
    return redacted ? u.href : rawURL;
  } catch {
    return '';
  }
}

export class ReadingStore {
  constructor({ database, aiService = null, tools = {}, externalSyncConfig = null, allowLoopbackForTest = false }) {
    this.database = database;
    this.tools = tools || {};
    this.aiService = aiService;
    this.externalSyncConfig = externalSyncConfig || null;
    this.allowLoopbackForTest = Boolean(allowLoopbackForTest);
  }

  ensureDB() {
    if (!this.database) throw new WorkbenchError(503, 'Reading requires a configured database.');
    return this.database.db;
  }

  syncFTS(entry, ftsStatements = null) {
    const db = this.ensureDB();
    const delFTS = ftsStatements?.delFTS ?? db.prepare('DELETE FROM reading_fts WHERE id = ?');
    const insFTS = ftsStatements?.insFTS ?? db.prepare('INSERT INTO reading_fts (id, title, author, tags, body) VALUES (?, ?, ?, ?, ?)');
    delFTS.run(entry.id);
    const tags = JSON.parse(entry.tags_json || '[]').join(' ');
    insFTS.run(entry.id, entry.title || '', entry.author || '', tags, entry.body || '');
  }

  async discoverFeed({ url }) {
    const parsed = await assertSafeRemoteURL(url, { allowHttp: true, allowLoopbackForTest: this.allowLoopbackForTest });
    const fetched = await safeRemoteFetch(parsed.href, {
      allowHttp: true,
      accept: 'application/rss+xml,application/atom+xml,application/feed+json,text/html;q=0.9,*/*;q=0.5',
      allowLoopbackForTest: this.allowLoopbackForTest
    });
    const text = new TextDecoder('utf-8', { fatal: false }).decode(fetched.bytes);
    const ct = fetched.contentType.toLowerCase();
    const looksDirectFeed = /rss|atom|xml|feed\+json/iu.test(ct) || /^\s*(?:<\?xml|<rss\b|<feed\b|<rdf:RDF\b|\{[\s\S]*"items"\s*:)/iu.test(text.slice(0, 512));
    if (looksDirectFeed) {
      const parsedFeed = parseFeedDocument(text, fetched.url, ct);
      return { feeds: [{ url: fetched.url, title: parsedFeed.feedTitle, type: ct || 'application/rss+xml' }] };
    }
    const discovered = [];
    const seen = new Set();
    for (const m of text.matchAll(/<link\b([^>]*)>/giu)) {
      const attrs = m[1];
      const rel = extractAttr(attrs, 'rel').toLowerCase();
      const type = extractAttr(attrs, 'type').toLowerCase();
      const href = extractAttr(attrs, 'href');
      if (!rel.split(/\s+/u).includes('alternate') || !href) continue;
      if (!/rss|atom|feed\+json|json/iu.test(type)) continue;
      try {
        const resolved = new URL(href, fetched.url).href;
        if (!/^https?:\/\//iu.test(resolved) || seen.has(resolved)) continue;
        seen.add(resolved);
        discovered.push({ url: resolved, title: extractAttr(attrs, 'title') || resolved, type });
      } catch {}
    }
    return { feeds: discovered };
  }

  async addFeed({ url, folder = '', title = '', refreshMinutes = 0, discover = false }) {
    const db = this.ensureDB();
    let targetURL = url;
    let discoveredTitle = '';
    if (discover) {
      try {
        const found = await this.discoverFeed({ url });
        if (found.feeds.length) {
          targetURL = found.feeds[0].url;
          discoveredTitle = found.feeds[0].title || '';
        }
      } catch {}
    }
    const parsed = await assertSafeRemoteURL(targetURL, { allowHttp: true, allowLoopbackForTest: this.allowLoopbackForTest });
    const cleanURL = parsed.href;
    const existing = db.prepare('SELECT id, title, url FROM reading_feeds WHERE url = ?').get(cleanURL);
    if (existing) return existing;
    const id = randomUUID();
    const feedTitle = String(title || '').trim() || discoveredTitle || parsed.hostname;
    db.prepare('INSERT INTO reading_feeds (id, url, title, folder, last_refreshed_at, created_at, refresh_minutes) VALUES (?, ?, ?, ?, NULL, ?, ?)')
      .run(id, cleanURL, feedTitle.slice(0, 200), String(folder || '').trim(), new Date().toISOString(), feedInterval(refreshMinutes));
    return { id, title: feedTitle.slice(0, 200), url: cleanURL };
  }

  async updateFeed({ feedID, url, title, folder, refreshMinutes, pinned, muted }) {
    const db = this.ensureDB();
    const feed = db.prepare('SELECT id, url, title, folder, pinned, muted FROM reading_feeds WHERE id = ?').get(String(feedID || ''));
    if (!feed) throw new WorkbenchError(404, 'Feed not found.');
    const hasURL = url !== undefined && url !== null;
    const hasTitle = title !== undefined && title !== null;
    const hasFolder = folder !== undefined && folder !== null;
    const hasPinned = typeof pinned === 'boolean';
    const hasMuted = typeof muted === 'boolean';
    if (!hasURL && !hasTitle && !hasFolder && refreshMinutes === undefined && !hasPinned && !hasMuted) {
      throw new WorkbenchError(400, 'No feed updates provided.');
    }
    let nextURL = feed.url;
    if (hasURL) {
      const parsed = await assertSafeRemoteURL(url, { allowHttp: true, allowLoopbackForTest: this.allowLoopbackForTest });
      nextURL = parsed.href;
    }
    const nextTitle = hasTitle ? (String(title).trim().slice(0, 200) || feed.title) : feed.title;
    const nextFolder = hasFolder ? String(folder).trim().slice(0, 80) : feed.folder;
    const nextPinned = hasPinned ? (pinned ? 1 : 0) : (feed.pinned || 0);
    const nextMuted = hasMuted ? (muted ? 1 : 0) : (feed.muted || 0);
    db.prepare(`UPDATE reading_feeds SET etag = CASE WHEN url = ? THEN etag ELSE '' END,
      last_modified = CASE WHEN url = ? THEN last_modified ELSE '' END,
      url = ?, title = ?, folder = ?, refresh_minutes = COALESCE(?,refresh_minutes), pinned = ?, muted = ? WHERE id = ?`)
      .run(nextURL, nextURL, nextURL, nextTitle, nextFolder, refreshMinutes === undefined ? null : feedInterval(refreshMinutes), nextPinned, nextMuted, feed.id);
    return { ok: true, id: feed.id, url: nextURL, title: nextTitle, folder: nextFolder, pinned: Boolean(nextPinned), muted: Boolean(nextMuted) };
  }

  removeFeed({ feedID, confirmed }) {
    if (!confirmed) throw new WorkbenchError(400, 'Confirm removing the subscription.');
    const db = this.ensureDB();
    const targetFeedID = String(feedID || '');
    const selectEntries = db.prepare('SELECT id FROM reading_entries WHERE feed_id = ?');
    const delFTS = db.prepare('DELETE FROM reading_fts WHERE id = ?');
    const delHighlights = db.prepare('DELETE FROM reading_highlights WHERE entry_id = ?');
    const delEntries = db.prepare('DELETE FROM reading_entries WHERE feed_id = ?');
    const delFeed = db.prepare('DELETE FROM reading_feeds WHERE id = ?');
    return readingTransaction(db, () => {
      const entries = selectEntries.all(targetFeedID);
      for (const e of entries) {
        delFTS.run(e.id);
        delHighlights.run(e.id);
      }
      delEntries.run(targetFeedID);
      const info = delFeed.run(targetFeedID);
      if (!info.changes) throw new WorkbenchError(404, 'Feed not found.');
      return { ok: true };
    });
  }

  async refreshFeeds({ feedID = null } = {}, signal, scheduledMinutes = 0) {
    const db = this.ensureDB();
    const feeds = feedID
      ? db.prepare('SELECT * FROM reading_feeds WHERE id = ?').all(String(feedID))
      : scheduledMinutes ? db.prepare(`SELECT * FROM reading_feeds WHERE refresh_minutes >= 0 AND
          (COALESCE(last_attempt_at,last_refreshed_at) IS NULL OR unixepoch(COALESCE(last_attempt_at,last_refreshed_at)) + 60 * COALESCE(NULLIF(refresh_minutes, 0), ?) <= unixepoch())
          ORDER BY created_at ASC`).all(scheduledMinutes)
        : db.prepare('SELECT * FROM reading_feeds ORDER BY created_at ASC').all();
    if (feedID && !feeds.length) throw new WorkbenchError(404, 'Feed not found.');

    const updateFeedMetaStmt = db.prepare('UPDATE reading_feeds SET title = ?, last_refreshed_at = ?, etag = ?, last_modified = ?, last_error = \'\', last_error_at = NULL WHERE id = ?');
    const updateFeedNotModStmt = db.prepare(`UPDATE reading_feeds SET last_refreshed_at = ?, last_error = '', last_error_at = NULL,
      etag = COALESCE(NULLIF(?, ''), etag), last_modified = COALESCE(NULLIF(?, ''), last_modified) WHERE id = ? AND url = ?`);
    const updateFeedErrorStmt = db.prepare('UPDATE reading_feeds SET last_error = ?, last_error_at = ? WHERE id = ?');
    const activeRules = db.prepare('SELECT * FROM reading_rules WHERE enabled = 1 ORDER BY created_at ASC').all();
    const selectExistingStmt = db.prepare('SELECT id, source_kind, version FROM reading_entries WHERE feed_id = ? AND guid = ?');
    const insertEntryStmt = db.prepare(`
      INSERT INTO reading_entries (
        id, feed_id, guid, title, author, tags_json, summary, body, markup,
        original_url, source_kind, audio_json, published_at, read, starred, version, created_at, updated_at
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
    `);
    const updateEntryStmt = db.prepare(`
      UPDATE reading_entries
      SET title = ?, author = ?, tags_json = ?, summary = ?, body = ?, markup = ?, version = ?, updated_at = ?
      WHERE id = ?
    `);
    const selectByIDStmt = db.prepare('SELECT * FROM reading_entries WHERE id = ?');
    const ftsStatements = {
      delFTS: db.prepare('DELETE FROM reading_fts WHERE id = ?'),
      insFTS: db.prepare('INSERT INTO reading_fts (id, title, author, tags, body) VALUES (?, ?, ?, ?, ?)')
    };

    let added = 0;
    let updated = 0;
    let failed = 0;

    const markAttempt = db.prepare(`UPDATE reading_feeds SET last_attempt_at=? WHERE id=? AND url=?
      AND (?=0 OR refresh_minutes>=0)`);
    for (const feed of feeds) {
      signal?.throwIfAborted();
      if (!markAttempt.run(new Date().toISOString(), feed.id, feed.url, scheduledMinutes).changes) continue;
      try {
        const condHeaders = {};
        if (feed.etag) condHeaders['If-None-Match'] = feed.etag;
        if (feed.last_modified) condHeaders['If-Modified-Since'] = feed.last_modified;
        const fetched = await safeRemoteFetch(feed.url, {
          signal,
          allowHttp: true,
          allowNotModified: true,
          headers: Object.keys(condHeaders).length ? condHeaders : null,
          accept: 'application/rss+xml,application/atom+xml,application/feed+json,application/xml,text/xml;q=0.9,*/*;q=0.5',
          allowLoopbackForTest: this.allowLoopbackForTest
        });
        const nowISO = new Date().toISOString();
        if (fetched.notModified) {
          updateFeedNotModStmt.run(nowISO, fetched.etag, fetched.lastModified, feed.id, feed.url);
          continue;
        }
        const rawText = new TextDecoder('utf-8', { fatal: false }).decode(fetched.bytes);
        const parsed = parseFeedDocument(rawText, feed.url, fetched.contentType);
        const resolvedFeedTitle = (parsed.feedTitle && parsed.feedTitle !== feed.url ? parsed.feedTitle : feed.title).slice(0, 200);
        const batchCounts = readingTransaction(db, () => {
          if (signal?.aborted || !db.prepare('SELECT 1 FROM reading_feeds WHERE id = ? AND url = ?').get(feed.id, feed.url)) {
            return { batchAdded: 0, batchUpdated: 0 };
          }
          let batchAdded = 0;
          let batchUpdated = 0;
          updateFeedMetaStmt.run(resolvedFeedTitle, nowISO, fetched.etag || '', fetched.lastModified || '', feed.id);

          for (const item of parsed.entries.slice(0, 200)) {
            const existing = selectExistingStmt.get(feed.id, item.guid);
            const version = sha256(JSON.stringify([item.title, item.body, item.markup])).slice(0, 32);
            if (!existing) {
              const id = randomUUID();
              const ruleResult = activeRules.length
                ? applyRulesToEntry(activeRules, { feed_id: feed.id, title: item.title, body: item.body, author: item.author, tags: item.tags, read: 0, starred: 0 }, resolvedFeedTitle)
                : { read: 0, starred: 0, tags: item.tags };
              const row = {
                id,
                feed_id: feed.id,
                guid: item.guid,
                title: item.title.slice(0, 400),
                author: item.author.slice(0, 200),
                tags_json: JSON.stringify(ruleResult.tags.slice(0, 24)),
                summary: item.summary,
                body: item.body,
                markup: item.markup,
                original_url: item.original,
                source_kind: item.sourceKind,
                audio_json: JSON.stringify(item.audio),
                published_at: item.publishedAt,
                read: ruleResult.read,
                starred: ruleResult.starred,
                version,
                created_at: nowISO,
                updated_at: nowISO
              };
              insertEntryStmt.run(
                row.id, row.feed_id, row.guid, row.title, row.author, row.tags_json,
                row.summary, row.body, row.markup, row.original_url, row.source_kind,
                row.audio_json, row.published_at, row.read, row.starred, row.version, row.created_at, row.updated_at
              );
              this.syncFTS(row, ftsStatements);
              batchAdded++;
            } else if (existing.source_kind !== 'cached' && existing.version !== version) {
              updateEntryStmt.run(
                item.title.slice(0, 400), item.author.slice(0, 200), JSON.stringify(item.tags.slice(0, 24)),
                item.summary, item.body, item.markup, version, nowISO, existing.id
              );
              this.syncFTS(selectByIDStmt.get(existing.id), ftsStatements);
              batchUpdated++;
            }
          }
          return { batchAdded, batchUpdated };
        });
        added += batchCounts.batchAdded;
        updated += batchCounts.batchUpdated;
      } catch (err) {
        failed++;
        try {
          updateFeedErrorStmt.run(String(err?.message || 'Refresh failed').slice(0, 300), new Date().toISOString(), feed.id);
        } catch {}
      }
    }

    return {
      added,
      updated,
      failed,
      message: `已刷新 ${feeds.length} 个订阅：新增 ${added} 篇，更新 ${updated} 篇${failed ? `（${failed} 个失败）` : ''}。`
    };
  }

  async importOPML({ xml, confirmed }) {
    if (!confirmed) throw new WorkbenchError(400, 'Confirm OPML import.');
    const raw = String(xml || '');
    if (!raw.trim() || Buffer.byteLength(raw, 'utf8') > 262_144) {
      throw new WorkbenchError(400, 'OPML file is empty or exceeds 256 KiB.');
    }
    let imported = 0;
    const folderStack = [];
    const tokens = raw.matchAll(/<(\/?)outline\b([^>]*?)(\/?)>/giu);
    for (const match of tokens) {
      const closing = match[1] === '/';
      const attrs = match[2] || '';
      const selfClose = match[3] === '/';
      if (closing) {
        if (folderStack.length) folderStack.pop();
        continue;
      }
      const xmlUrl = extractAttr(attrs, 'xmlUrl');
      const title = extractAttr(attrs, 'title') || extractAttr(attrs, 'text');
      const currentFolder = folderStack.filter(Boolean).join('/');
      if (xmlUrl) {
        try {
          await this.addFeed({ url: xmlUrl, title, folder: currentFolder });
          imported++;
        } catch {
          // Skip invalid or SSRF-blocked URLs cleanly.
        }
        if (!selfClose) folderStack.push('');
      } else if (!selfClose) {
        folderStack.push(title);
      }
    }
    return { imported };
  }

  exportOPML() {
    const db = this.ensureDB();
    const feeds = db.prepare('SELECT title, url, folder FROM reading_feeds ORDER BY folder ASC, title ASC').all();
    const byFolder = new Map();
    for (const f of feeds) {
      const key = f.folder || '';
      if (!byFolder.has(key)) byFolder.set(key, []);
      byFolder.get(key).push(f);
    }
    const bodyLines = [];
    for (const [folder, items] of byFolder) {
      if (folder) bodyLines.push(`    <outline text="${escapeXML(folder)}" title="${escapeXML(folder)}">`);
      const indent = folder ? '      ' : '    ';
      for (const f of items) {
        const safeURL = redactCredentialQueryParams(f.url);
        const title = /^https?:\/\//iu.test(f.title) ? redactCredentialQueryParams(f.title) : f.title;
        bodyLines.push(`${indent}<outline type="rss" text="${escapeXML(title)}" title="${escapeXML(title)}" xmlUrl="${escapeXML(safeURL)}"/>`);
      }
      if (folder) bodyLines.push('    </outline>');
    }
    const xml = `<?xml version="1.0" encoding="UTF-8"?>\n<opml version="2.0">\n  <head><title>RepoPress Subscriptions</title></head>\n  <body>\n${bodyLines.join('\n')}\n  </body>\n</opml>\n`;
    return { xml };
  }

  list({ query = '', offset = 0, scope = 'all', author = '', tag = '', dateRange = 'all', includeUnreadCount = false } = {}) {
    const db = this.ensureDB();
    const feeds = db.prepare('SELECT id, title, folder, url, refresh_minutes, pinned, muted, last_error, last_error_at FROM reading_feeds ORDER BY pinned DESC, title ASC').all();
    const feedTitleByID = new Map(feeds.map(f => [f.id, f.title]));
    const mutedFeedIDs = new Set(feeds.filter(f => f.muted).map(f => f.id));
    const unreadByFeed = new Map(
      db.prepare('SELECT feed_id, COUNT(*) AS cnt FROM reading_entries WHERE read = 0 GROUP BY feed_id')
        .all().map(r => [r.feed_id, Number(r.cnt) || 0])
    );
    const agg = db.prepare(`
      SELECT COUNT(*) AS all_count,
             SUM(CASE WHEN read = 0 THEN 1 ELSE 0 END) AS unread_count,
             SUM(CASE WHEN starred = 1 THEN 1 ELSE 0 END) AS starred_count
      FROM reading_entries
    `).get() || {};
    let mutedUnread = 0;
    for (const mid of mutedFeedIDs) mutedUnread += unreadByFeed.get(mid) || 0;
    const counts = {
      all: Number(agg.all_count) || 0,
      unread: Math.max(0, (Number(agg.unread_count) || 0) - mutedUnread),
      starred: Number(agg.starred_count) || 0
    };
    const serializedFeeds = feeds.map(f => ({
      id: f.id,
      title: f.title,
      folder: f.folder || '',
      refreshMinutes: f.refresh_minutes,
      pinned: Boolean(f.pinned),
      muted: Boolean(f.muted),
      ...(f.last_error ? { lastError: f.last_error, lastErrorAt: f.last_error_at || '' } : {}),
      unreadCount: f.muted ? 0 : (unreadByFeed.get(f.id) || 0),
      ...(f.url && /^https?:\/\//i.test(f.url) ? { url: f.url } : {})
    }));
    const folders = [...new Set(feeds.map(f => f.folder).filter(Boolean))].sort();
    const customSmartRows = db.prepare('SELECT id, name, filter_json FROM reading_smart_views ORDER BY created_at DESC').all();
    const smartViews = [
      { id: 'unread-week', name: '近 7 天未读', builtin: true },
      { id: 'with-audio', name: '含音频播客', builtin: true },
      ...customSmartRows.map(v => ({ id: v.id, name: v.name, filter: JSON.parse(v.filter_json || '{}'), builtin: false }))
    ];

    const listCols = 'id, feed_id, title, author, tags_json, summary, audio_json, published_at, read, starred';
    const { source, order, conditions, whereParams, authors, tags } = this.#readingQuery(
      { query, scope, author, tag, dateRange }, feeds, customSmartRows, true);
    const start = Number.isSafeInteger(Number(offset)) ? Math.max(0, Number(offset)) : 0;
    const rows = db.prepare(`SELECT ${listCols} FROM ${source}${conditions} ORDER BY ${order} LIMIT ? OFFSET ?`)
      .all(...whereParams, PAGE_SIZE + 1, start);
    const page = rows.slice(0, PAGE_SIZE);
    const unread = includeUnreadCount === true
      ? db.prepare(`SELECT COUNT(*) AS count FROM ${source}${conditions}${conditions ? ' AND' : ' WHERE'} read = 0`).get(...whereParams).count
      : undefined;
    return {
      ...(unread !== undefined ? { filteredUnreadCount: unread } : {}),
      items: page.map(e => ({
        id: e.id,
        feedID: e.feed_id,
        feedTitle: feedTitleByID.get(e.feed_id) || '',
        author: e.author || '',
        title: e.title,
        summary: e.summary,
        read: Boolean(e.read),
        starred: Boolean(e.starred),
        date: e.published_at,
        publishedAt: e.published_at
      })),
      pageSize: PAGE_SIZE,
      more: rows.length > PAGE_SIZE,
      feeds: serializedFeeds,
      folders,
      smartViews,
      counts,
      authors,
      tags
    };
  }

  #readingQuery({ query = '', scope = 'all', author = '', tag = '', dateRange = 'all' }, feeds, customSmartRows, facets) {
    const db = this.ensureDB();
    const q = String(query || '').trim();

    const whereClauses = [];
    const whereParams = [];
    if (scope === 'unread') {
      whereClauses.push('read = 0');
    } else if (scope === 'starred') {
      whereClauses.push('starred = 1');
    } else if (scope.startsWith('folder:')) {
      const folderFeedIDs = feeds.filter(f => f.folder === scope.slice(7)).map(f => f.id);
      if (!folderFeedIDs.length) {
        whereClauses.push('0');
      }
      whereClauses.push(`feed_id IN (${folderFeedIDs.map(() => '?').join(',')})`);
      whereParams.push(...folderFeedIDs);
    } else if (scope === 'smart:unread-week') {
      const cutoffISO = new Date(Date.now() - 7 * 24 * 60 * 60_000).toISOString();
      whereClauses.push('read = 0 AND published_at >= ?');
      whereParams.push(cutoffISO);
    } else if (scope === 'smart:with-audio') {
      whereClauses.push("audio_json != '[]' AND audio_json != ''");
    } else if (scope.startsWith('smart:')) {
      const customID = scope.slice(6);
      const custom = customSmartRows.find(v => v.id === customID);
      if (!custom) throw new WorkbenchError(400, 'Unknown reading scope.');
      const f = JSON.parse(custom.filter_json || '{}');
      if (f.unreadOnly) whereClauses.push('read = 0');
      if (f.starredOnly) whereClauses.push('starred = 1');
      if (f.keyword) {
        const kw = `%${escapeLike(f.keyword)}%`;
        whereClauses.push("(title LIKE ? ESCAPE '\\' OR body LIKE ? ESCAPE '\\')");
        whereParams.push(kw, kw);
      }
      if (f.days > 0) {
        whereClauses.push('julianday(published_at) >= julianday(?)');
        whereParams.push(new Date(Date.now() - Number(f.days) * 86400000).toISOString());
      }
    } else if (scope && scope !== 'all') {
      if (!feeds.some(f => f.id === scope)) throw new WorkbenchError(400, 'Unknown reading scope.');
      whereClauses.push('feed_id = ?');
      whereParams.push(scope);
    }

    let source = 'reading_entries';
    let order = 'published_at DESC, id';
    if (q) {
      const ftsQuery = sanitizeFTSQuery(q);
      const indexed = ftsQuery && db.prepare('SELECT 1 FROM reading_fts WHERE reading_fts MATCH ? LIMIT 1').get(ftsQuery);
      if (indexed) {
        source += ' JOIN (SELECT id AS match_id, rank AS relevance FROM reading_fts WHERE reading_fts MATCH ?) ON match_id = reading_entries.id';
        whereParams.unshift(ftsQuery);
        order = 'relevance, published_at DESC, id';
      } else {
        const like = `%${escapeLike(q)}%`;
        whereClauses.push("(title LIKE ? ESCAPE '\\' OR body LIKE ? ESCAPE '\\' OR author LIKE ? ESCAPE '\\')");
        whereParams.push(like, like, like);
      }
    }

    const conditions = () => whereClauses.length ? ' WHERE ' + whereClauses.join(' AND ') : '';
    const authors = facets ? db.prepare(`SELECT DISTINCT author FROM ${source}${conditions()} ORDER BY author`)
      .all(...whereParams).map(row => row.author).filter(Boolean) : [];
    const tags = facets ? db.prepare(`SELECT DISTINCT value FROM ${source}, json_each(tags_json)${conditions()} ORDER BY value`)
      .all(...whereParams).map(row => row.value) : [];

    if (author) {
      whereClauses.push('author = ?');
      whereParams.push(author);
    }
    if (tag) {
      whereClauses.push('EXISTS (SELECT 1 FROM json_each(tags_json) WHERE value = ?)');
      whereParams.push(tag);
    }
    if (dateRange && dateRange !== 'all') {
      const days = dateRange === 'today' ? 1 : dateRange === 'lastSevenDays' ? 7 : 30;
      whereClauses.push('julianday(published_at) >= julianday(?)');
      whereParams.push(new Date(Date.now() - days * 86400000).toISOString());
    }
    return { source, order, conditions: conditions(), whereParams, authors, tags };
  }

  markAllRead(filters = {}) {
    const db = this.ensureDB();
    const feeds = db.prepare('SELECT id, folder FROM reading_feeds').all();
    const smart = db.prepare('SELECT id, filter_json FROM reading_smart_views').all();
    const { source, conditions, whereParams } = this.#readingQuery(filters, feeds, smart, false);
    const queue = this.externalSyncConfig?.pushStates === true
      ? ", pending_external_read = CASE WHEN external_account <> '' THEN 1 END" : '';
    const info = db.prepare(`UPDATE reading_entries SET read = 1 ${queue} WHERE read = 0 AND id IN (SELECT id FROM ${source}${conditions})`).run(...whereParams);
    return { marked: Number(info.changes) || 0 };
  }

  openFullEntry({ id }) {
    const db = this.ensureDB();
    const row = requireReadingEntry(db, id, { columns: 'id, title, author, body, original_url' });
    return {
      id: row.id,
      title: row.title,
      author: row.author,
      body: row.body || '',
      original: row.original_url || ''
    };
  }

  openEntry({ id, offset = 0 }) {
    const db = this.ensureDB();
    const row = requireReadingEntry(db, id);
    const feed = db.prepare('SELECT title FROM reading_feeds WHERE id = ?').get(row.feed_id);
    const start = Math.max(0, Number(offset) || 0);
    const fullBody = row.body || '';
    const slice = fullBody.length > CHUNK_SIZE || start > 0 ? fullBody.slice(start, start + CHUNK_SIZE) : fullBody;
    const next = start + slice.length < fullBody.length ? start + slice.length : null;
    const annotations = db.prepare(
      'SELECT id, version, quote, note, color, locator, tags_json FROM reading_highlights WHERE entry_id = ? ORDER BY created_at ASC'
    ).all(row.id).map(a => ({
      id: a.id, version: a.version, quote: a.quote, note: a.note, color: a.color, locator: a.locator,
      tags: JSON.parse(a.tags_json || '[]')
    }));
    let aiSummary = null;
    if (row.ai_summary_json) {
      try { aiSummary = JSON.parse(row.ai_summary_json); } catch {}
    }
    return {
      id: row.id,
      title: row.title,
      author: row.author,
      feedTitle: feed?.title || '',
      date: row.published_at,
      original: row.original_url,
      sourceKind: row.source_kind,
      canRevertFullText: Boolean(row.source_kind === 'cached' && (row.original_body || row.original_markup)),
      body: slice,
      transcriptionAvailable: Boolean(this.tools.whisperModel),
      localTranslationAvailable: Boolean(this.tools.translationURL),
      aiTranslationAvailable: Boolean(this.aiService?.getStatus()?.enabled),
      aiSummary,
      readProgress: Number(row.read_progress) || 0,
      audioPosition: Number(row.audio_position) || 0,
      markup: row.markup,
      next,
      read: Boolean(row.read),
      starred: Boolean(row.starred),
      version: row.version,
      annotations,
      audio: JSON.parse(row.audio_json || '[]')
    };
  }

  updateState({ id, read, starred }) {
    const db = this.ensureDB();
    const row = requireReadingEntry(db, id, { columns: 'id, read, starred' });
    const nextRead = typeof read === 'boolean' ? (read ? 1 : 0) : row.read;
    const nextStar = typeof starred === 'boolean' ? (starred ? 1 : 0) : row.starred;
    const push = this.externalSyncConfig?.pushStates === true ? 1 : 0;
    db.prepare(`UPDATE reading_entries SET
      pending_external_read = CASE WHEN ? AND external_account <> '' AND read <> ? THEN ? ELSE pending_external_read END,
      pending_external_starred = CASE WHEN ? AND external_account <> '' AND starred <> ? THEN ? ELSE pending_external_starred END,
      read = ?, starred = ? WHERE id = ?`).run(push, nextRead, nextRead, push, nextStar, nextStar, nextRead, nextStar, row.id);
    return { id: row.id, read: Boolean(nextRead), starred: Boolean(nextStar) };
  }

  async extractFullText({ id, version }) {
    const db = this.ensureDB();
    const row = requireReadingEntry(db, id, { version });
    if (!row.original_url) throw new WorkbenchError(400, 'This article has no original URL.');

    const fetched = await safeRemoteFetch(row.original_url, {
      allowHttp: true,
      allowLoopbackForTest: this.allowLoopbackForTest
    });
    const html = new TextDecoder('utf-8', { fatal: false }).decode(fetched.bytes);
    const extracted = extractReadableHTML(html, { baseURL: fetched.url });
    const markup = extracted.markup || html;
    const body = extracted.body || htmlToPlain(markup);
    const nowISO = new Date().toISOString();
    const nextVersion = sha256(JSON.stringify([row.title, body, markup])).slice(0, 32);
    const keepOrigSummary = row.original_summary || row.summary || '';
    const keepOrigBody = row.original_body || row.body || '';
    const keepOrigMarkup = row.original_markup || row.markup || '';
    db.prepare(`
      UPDATE reading_entries
      SET body = ?, markup = ?, source_kind = 'cached', version = ?, updated_at = ?,
          original_summary = ?, original_body = ?, original_markup = ?
      WHERE id = ?
    `).run(body, markup, nextVersion, nowISO, keepOrigSummary, keepOrigBody, keepOrigMarkup, row.id);
    this.syncFTS(db.prepare('SELECT * FROM reading_entries WHERE id = ?').get(row.id));
    return { ok: true, version: nextVersion };
  }

  revertFullText({ id }) {
    const db = this.ensureDB();
    const row = requireReadingEntry(db, id);
    if (!row.original_body && !row.original_markup) {
      throw new WorkbenchError(400, 'No original feed summary is preserved for this article.');
    }
    const body = row.original_body || htmlToPlain(row.original_markup);
    const markup = row.original_markup || body;
    const nowISO = new Date().toISOString();
    const nextVersion = sha256(JSON.stringify([row.title, body, markup])).slice(0, 32);
    db.prepare(`UPDATE reading_entries SET body = ?, markup = ?, source_kind = 'summary', version = ?, updated_at = ? WHERE id = ?`)
      .run(body, markup, nextVersion, nowISO, row.id);
    this.syncFTS(db.prepare('SELECT * FROM reading_entries WHERE id = ?').get(row.id));
    return { ok: true, version: nextVersion };
  }

  saveProgress({ id, readProgress, audioPosition, autoMarkRead = false }) {
    const db = this.ensureDB();
    const row = requireReadingEntry(db, id, { columns: 'id, read, read_progress, audio_position' });
    const nextProgress = Number.isFinite(Number(readProgress))
      ? Math.max(0, Math.min(1, Number(readProgress)))
      : (Number(row.read_progress) || 0);
    const nextAudio = Number.isFinite(Number(audioPosition))
      ? Math.max(0, Number(audioPosition))
      : (Number(row.audio_position) || 0);
    const nextRead = (autoMarkRead && nextProgress >= 0.995) ? 1 : row.read;
    db.prepare(`UPDATE reading_entries SET read_progress = ?, audio_position = ?,
      pending_external_read = CASE WHEN ? AND external_account <> '' AND read <> ? THEN ? ELSE pending_external_read END,
      read = ? WHERE id = ?`).run(nextProgress, nextAudio, this.externalSyncConfig?.pushStates === true ? 1 : 0, nextRead, nextRead, nextRead, row.id);
    return { id: row.id, readProgress: nextProgress, audioPosition: nextAudio, read: Boolean(nextRead) };
  }

  async fetchArticleImage({ url }) {
    return fetchCachedRSSImage(this.ensureDB(), { url, allowLoopbackForTest: this.allowLoopbackForTest });
  }

  addHighlight({ id, version, start, quote, note = '', color = 'amber', tags = [] }) {
    const db = this.ensureDB();
    const row = requireReadingEntry(db, id, { columns: 'id, version', version });
    const q = String(quote || '').trim();
    if (!q) throw new WorkbenchError(400, 'Select a passage to highlight.');
    const safeColor = ALLOWED_COLORS.has(color) ? color : 'amber';
    const cleanTags = Array.isArray(tags) ? tags.map(t => String(t || '').trim()).filter(Boolean).slice(0, 12) : [];
    const locator = Number.isInteger(start) && start >= 0 ? `UTF-16 ${start}+${q.length}` : '';
    const hid = randomUUID();
    db.prepare('INSERT INTO reading_highlights (id, entry_id, version, quote, note, color, locator, tags_json, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)')
      .run(hid, row.id, row.version, q.slice(0, 20_000), String(note || '').slice(0, 20_000), safeColor, locator, JSON.stringify(cleanTags), new Date().toISOString());
    return { ok: true, id: hid };
  }

  editHighlight({ id, mark, note, color, tags }) {
    const db = this.ensureDB();
    const existing = db.prepare('SELECT id, note, color, tags_json FROM reading_highlights WHERE id = ? AND entry_id = ?')
      .get(String(mark || ''), String(id || ''));
    if (!existing) throw new WorkbenchError(404, 'Highlight not found.');
    const nextNote = note !== undefined ? String(note || '').slice(0, 20_000) : existing.note;
    const nextColor = color !== undefined && ALLOWED_COLORS.has(color) ? color : existing.color;
    const nextTagsJSON = Array.isArray(tags)
      ? JSON.stringify(tags.map(t => String(t || '').trim()).filter(Boolean).slice(0, 12))
      : existing.tags_json;
    db.prepare('UPDATE reading_highlights SET note = ?, color = ?, tags_json = ? WHERE id = ? AND entry_id = ?')
      .run(nextNote, nextColor, nextTagsJSON, existing.id, String(id || ''));
    return { ok: true };
  }

  exportHighlights({ entryID = '', color = '', createDraft = false } = {}, { markdownStore = null } = {}) {
    const db = this.ensureDB();
    const clauses = [];
    const params = [];
    if (entryID) { clauses.push('h.entry_id = ?'); params.push(String(entryID)); }
    if (color && ALLOWED_COLORS.has(color)) { clauses.push('h.color = ?'); params.push(color); }
    const where = clauses.length ? `WHERE ${clauses.join(' AND ')}` : '';
    const rows = db.prepare(`
      SELECT h.*, e.title AS entry_title, e.original_url, f.title AS feed_title
      FROM reading_highlights h
      JOIN reading_entries e ON e.id = h.entry_id
      LEFT JOIN reading_feeds f ON f.id = e.feed_id
      ${where}
      ORDER BY h.created_at DESC LIMIT 300
    `).all(...params);
    if (!rows.length) throw new WorkbenchError(404, 'No highlights matched the selected filter.');
    const byEntry = new Map();
    for (const r of rows) {
      if (!byEntry.has(r.entry_id)) {
        byEntry.set(r.entry_id, { title: r.entry_title, url: r.original_url, feed: r.feed_title || '', marks: [] });
      }
      byEntry.get(r.entry_id).marks.push(r);
    }
    const sections = ['# 阅读高亮汇总', ''];
    for (const group of byEntry.values()) {
      sections.push(group.url ? `## [${group.title}](${group.url})` : `## ${group.title}`);
      if (group.feed) sections.push(`*来源：${group.feed}*`);
      sections.push('');
      for (const m of group.marks) {
        const tags = JSON.parse(m.tags_json || '[]');
        const tagLine = tags.length ? `（标签：${tags.join('、')}）` : '';
        sections.push(`> ${m.quote.replace(/\n/gu, '\n> ')}`);
        if (m.note) sections.push(`\n批注${tagLine}：${m.note}`);
        else if (tagLine) sections.push(`\n${tagLine}`);
        sections.push('');
      }
    }
    const markdown = sections.join('\n').trim() + '\n';
    let draft = null;
    if (createDraft && markdownStore) {
      const created = markdownStore.create(`阅读高亮汇总 ${new Date().toISOString().slice(0, 10)}`, randomUUID(), { localDraft: false });
      draft = markdownStore.save({ id: created.id, version: created.version, body: markdown, siteDraft: true });
    }
    return { count: rows.length, markdown, ...(draft ? { draftID: draft.id, draftTitle: draft.title } : {}) };
  }

  removeHighlight({ id, mark }) {
    const db = this.ensureDB();
    const info = db.prepare('DELETE FROM reading_highlights WHERE id = ? AND entry_id = ?').run(String(mark || ''), String(id || ''));
    if (!info.changes) throw new WorkbenchError(404, 'Highlight not found.');
    return { ok: true };
  }

  citeToArticle({ id, quote, target, targetVersion }, { markdownStore }) {
    const db = this.ensureDB();
    const row = requireReadingEntry(db, id);
    const doc = markdownStore.open(target);
    if (targetVersion && doc.version !== targetVersion) throw new WorkbenchError(409, 'Target article changed.');
    const excerpt = String(quote || '').trim();
    if (!excerpt) throw new WorkbenchError(400, 'Select a passage to cite.');
    const citeLine = row.original_url
      ? `\n\n> ${excerpt.replace(/\n/gu, '\n> ')}\n>\n> — [${row.title}](${row.original_url})\n`
      : `\n\n> ${excerpt.replace(/\n/gu, '\n> ')}\n>\n> — ${row.title}\n`;
    markdownStore.save({ id: doc.id, version: doc.version, body: doc.body + citeLine });
    return { ok: true, backlink: true };
  }

  async transcribeBuffer(bytes, ext) {
    const readyWAV = ext === 'wav' && isSpeechWAV(bytes);
    let dir;
    try {
      dir = await mkdtemp(join(tmpdir(), 'repopress-audio-'));
      const wavFile = join(dir, 'audio.wav');
      const out = join(dir, 'text');
      if (readyWAV) {
        await writeFile(wavFile, bytes, { mode: 0o600 });
      } else {
        const srcFile = join(dir, `source.${ext}`);
        await writeFile(srcFile, bytes, { mode: 0o600 });
        try {
          await execFileAsync(this.tools.ffmpeg || 'ffmpeg', [
            '-nostdin', '-protocol_whitelist', 'file', '-y', '-i', srcFile, '-vn', '-ar', '16000', '-ac', '1', '-c:a', 'pcm_s16le', wavFile
          ], { timeout: 120_000, maxBuffer: 1024 * 1024, env: { PATH: process.env.PATH } });
        } catch {
          throw new WorkbenchError(422, 'Transcoding non-16kHz WAV audio requires ffmpeg on the server.');
        }
      }
      await execFileAsync(this.tools.whisperCLI || 'whisper-cli', ['-m', this.tools.whisperModel, '-f', wavFile, '-l', 'auto', '-t', '2', '-osrt', '-of', out],
        { timeout: 240000, maxBuffer: 1024 * 1024, env: { PATH: process.env.PATH } });
      const markdown = (await readFile(out + '.srt', 'utf8')).trim();
      if (!markdown) throw Error();
      return { markdown, plainText: srtToPlainText(markdown) || markdown };
    } catch (err) {
      if (err instanceof WorkbenchError) throw err;
      throw new WorkbenchError(422, 'Check the whisper.cpp model, installation and audio input.');
    } finally {
      if (dir) await rm(dir, { recursive: true, force: true });
    }
  }

  async transcribeVoiceNote({ data, confirmed }) {
    if (!this.tools.whisperModel) {
      throw new WorkbenchError(422, 'Configure tools.whisperModel on the host to enable voice transcription.');
    }
    if (confirmed !== true) {
      throw new WorkbenchError(400, 'Confirm local audio transcription first.');
    }
    if (this.transcribing) throw new WorkbenchError(409, 'Another transcription is running.');
    const bytes = Buffer.from(typeof data === 'string' ? data : '', 'base64');
    if (!bytes.length || bytes.length > 6 * 1024 * 1024) {
      throw new WorkbenchError(422, 'Record or select an audio clip up to 6 MiB.');
    }
    const ext = isSupportedAudioBytes(bytes);
    if (!ext) {
      throw new WorkbenchError(422, 'Select a WAV, MP3, M4A, OGG, FLAC, or WebM audio clip up to 6 MiB.');
    }
    this.transcribing = true;
    try {
      return await this.transcribeBuffer(bytes, ext);
    } finally {
      this.transcribing = false;
    }
  }

  async transcribe({ id, data, audioURL = '', confirmed }) {
    const entry = requireReadingEntry(this.ensureDB(), id);
    if (!this.tools.whisperModel || confirmed !== true) throw new WorkbenchError(422, 'Configure and confirm local transcription first.');
    if (this.transcribing) throw new WorkbenchError(409, 'Another transcription is running.');

    this.transcribing = true;
    try {
      let bytes;
      let ext = 'wav';
      if (audioURL) {
        const allowedAudio = JSON.parse(entry.audio_json || '[]');
        if (!allowedAudio.includes(audioURL)) {
          throw new WorkbenchError(403, 'Audio URL does not belong to this podcast episode.');
        }
        const fetched = await safeRemoteFetch(audioURL, {
          allowHttp: false,
          maxBytes: 32 * 1024 * 1024,
          timeoutMs: 60_000,
          accept: 'audio/*,*/*;q=0.5',
          allowLoopbackForTest: this.allowLoopbackForTest
        });
        bytes = fetched.bytes;
        ext = isSupportedAudioBytes(bytes);
        if (!ext) throw new WorkbenchError(422, 'Podcast enclosure is not a supported audio format.');
      } else {
        bytes = Buffer.from(typeof data === 'string' ? data : '', 'base64');
        if (!bytes.length || bytes.length > 6 * 1024 * 1024) {
          throw new WorkbenchError(422, 'Select an audio file up to 6 MiB.');
        }
        ext = isSupportedAudioBytes(bytes);
        if (!ext) throw new WorkbenchError(422, 'Select a WAV, MP3, M4A, OGG, FLAC, or WebM audio file up to 6 MiB.');
      }

      const { markdown } = await this.transcribeBuffer(bytes, ext);
      return { markdown };
    } finally {
      this.transcribing = false;
    }
  }

  async summarizeEntry({ id, confirmed = false }) {
    if (!confirmed) throw new WorkbenchError(400, 'Confirm sending this article to the configured AI service.');
    if (!this.aiService?.isConfigured()) throw new WorkbenchError(503, 'AI summary requires an AI profile configured on the host.');
    const db = this.ensureDB();
    const row = requireReadingEntry(db, id);
    const prompt = [
      'Summarize the following RSS article into JSON with keys: "thesis" (one sentence), "bullets" (array of 3 concise points), and "tags" (array of 3-5 keywords). Return valid JSON only.',
      `Title: ${row.title}`,
      (row.body || row.summary || '').slice(0, 16_000)
    ].join('\n\n');
    const raw = await this.aiService.summarizeJSON(prompt);
    let parsed;
    try {
      const jsonMatch = /\{[\s\S]*\}/u.exec(raw);
      parsed = JSON.parse(jsonMatch ? jsonMatch[0] : raw);
    } catch {
      parsed = { thesis: raw.slice(0, 300), bullets: [], tags: [] };
    }
    const summary = {
      thesis: String(parsed.thesis || '').slice(0, 400),
      bullets: Array.isArray(parsed.bullets) ? parsed.bullets.map(b => String(b || '').trim()).filter(Boolean).slice(0, 5) : [],
      tags: Array.isArray(parsed.tags) ? parsed.tags.map(t => String(t || '').trim()).filter(Boolean).slice(0, 6) : [],
      generatedAt: new Date().toISOString()
    };
    db.prepare('UPDATE reading_entries SET ai_summary_json = ? WHERE id = ?').run(JSON.stringify(summary), row.id);
    return summary;
  }

  async composeDigest({ scope = 'unread', days = 7, maxItems = 15, useAI = false, confirmed = false, createDraft = false } = {}, { markdownStore = null } = {}) {
    const db = this.ensureDB();
    const cappedDays = Math.max(1, Math.min(Number(days) || 7, 90));
    const cappedItems = Math.max(1, Math.min(Number(maxItems) || 15, 50));
    const cutoff = new Date(Date.now() - cappedDays * 86400000).toISOString();
    const clauses = ['e.published_at >= ?'];
    const params = [cutoff];
    if (scope === 'unread') clauses.push('e.read = 0');
    else if (scope === 'starred') clauses.push('e.starred = 1');
    const rows = db.prepare(`
      SELECT e.id, e.title, e.author, e.summary, e.original_url, e.published_at, f.title AS feed_title
      FROM reading_entries e LEFT JOIN reading_feeds f ON f.id = e.feed_id
      WHERE ${clauses.join(' AND ')}
      ORDER BY e.published_at DESC LIMIT ?
    `).all(...params, cappedItems);
    if (!rows.length) throw new WorkbenchError(404, 'No RSS articles found in the selected range.');
    const lines = [`# 订阅精选简报（近 ${cappedDays} 天）`, ''];
    for (const r of rows) {
      const link = r.original_url ? `[${r.title}](${r.original_url})` : r.title;
      lines.push(`- **${link}**（${r.feed_title || '订阅'}）：${(r.summary || '').slice(0, 180)}`);
    }
    let markdown = lines.join('\n') + '\n';
    if (useAI) {
      if (!confirmed) throw new WorkbenchError(400, 'Confirm sending articles to the AI service.');
      if (!this.aiService?.isConfigured()) throw new WorkbenchError(503, 'AI digest requires an AI profile configured on the host.');
      const synthesized = await this.aiService.summarizeJSON(
        `Synthesize these ${rows.length} RSS articles into a structured Markdown newsletter digest grouped by theme, preserving all Markdown links:\n\n${markdown}`
      );
      if (synthesized && synthesized.trim()) markdown = synthesized.trim() + '\n';
    }
    let draft = null;
    if (createDraft && markdownStore) {
      const created = markdownStore.create(`订阅精选简报 ${new Date().toISOString().slice(0, 10)}`, randomUUID(), { localDraft: false });
      draft = markdownStore.save({ id: created.id, version: created.version, body: markdown, siteDraft: true });
    }
    return { count: rows.length, markdown, ...(draft ? { draftID: draft.id, draftTitle: draft.title } : {}) };
  }

  listRules() {
    const db = this.ensureDB();
    return {
      rules: db.prepare('SELECT * FROM reading_rules ORDER BY created_at DESC').all().map(r => ({
        id: r.id, name: r.name, enabled: Boolean(r.enabled), feedID: r.feed_id,
        field: r.field, operator: r.operator, pattern: r.pattern, action: r.action, actionValue: r.action_value
      }))
    };
  }

  saveRule(payload = {}) {
    const db = this.ensureDB();
    const rule = validateRuleInput(payload);
    db.prepare(`INSERT OR REPLACE INTO reading_rules
      (id, name, enabled, feed_id, field, operator, pattern, action, action_value, created_at)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`).run(
      rule.id, rule.name, rule.enabled, rule.feedID, rule.field, rule.operator, rule.pattern,
      rule.action, rule.actionValue, new Date().toISOString()
    );
    return { rule: { ...rule, enabled: Boolean(rule.enabled) } };
  }

  removeRule({ id } = {}) {
    const db = this.ensureDB();
    db.prepare('DELETE FROM reading_rules WHERE id = ?').run(String(id || ''));
    return { ok: true };
  }

  saveSmartView({ id, name, filter = {} } = {}) {
    const db = this.ensureDB();
    const cleanName = String(name || '').trim().slice(0, 80);
    if (!cleanName) throw new WorkbenchError(400, 'Enter a smart view name.');
    const viewID = id ? String(id).trim() : randomUUID();
    const safeFilter = {
      unreadOnly: Boolean(filter.unreadOnly),
      starredOnly: Boolean(filter.starredOnly),
      keyword: String(filter.keyword || '').trim().slice(0, 100),
      days: Number.isInteger(Number(filter.days)) && Number(filter.days) > 0 ? Math.min(365, Number(filter.days)) : 0
    };
    db.prepare('INSERT OR REPLACE INTO reading_smart_views (id, name, filter_json, created_at) VALUES (?, ?, ?, ?)')
      .run(viewID, cleanName, JSON.stringify(safeFilter), new Date().toISOString());
    return { id: viewID, name: cleanName, filter: safeFilter };
  }

  removeSmartView({ id } = {}) {
    const db = this.ensureDB();
    db.prepare('DELETE FROM reading_smart_views WHERE id = ?').run(String(id || ''));
    return { ok: true };
  }

  pruneOldEntries({ retainDays = 60, confirmed = false } = {}) {
    if (!confirmed) throw new WorkbenchError(400, 'Confirm pruning old read RSS entries.');
    const days = Math.max(7, Math.min(Number(retainDays) || 60, 3650));
    const cutoff = new Date(Date.now() - days * 86400000).toISOString();
    const db = this.ensureDB();
    const victims = db.prepare(`
      SELECT e.id FROM reading_entries e
      WHERE e.read = 1 AND e.starred = 0 AND e.published_at < ?
        AND NOT EXISTS (SELECT 1 FROM reading_highlights h WHERE h.entry_id = e.id)
    `).all(cutoff);
    if (!victims.length) return { pruned: 0 };
    const delEntry = db.prepare('DELETE FROM reading_entries WHERE id = ?');
    const delFTS = db.prepare('DELETE FROM reading_fts WHERE id = ?');
    return readingTransaction(db, () => {
      for (const v of victims) { delEntry.run(v.id); delFTS.run(v.id); }
      return { pruned: victims.length };
    });
  }

  async syncExternal(payload = {}) {
    if (this.syncingExternal) throw new WorkbenchError(409, 'External RSS synchronization is already running.');
    this.syncingExternal = true;
    try { return await syncExternalRSS(this, payload); }
    finally { this.syncingExternal = false; }
  }

  async translate({ id, version, target = 'zh-Hans', engine = 'ai', confirmed = false, offset = 0 }) {
    if (engine === 'apple') {
      throw new WorkbenchError(422, 'Apple on-device translation is only available on macOS. Choose AI translation instead.');
    }
    if (engine !== 'local' && !confirmed) throw new WorkbenchError(400, 'Confirm sending this article to the configured AI translation service.');
    if (engine !== 'local' && !this.aiService?.isConfigured()) {
      throw new WorkbenchError(503, 'AI translation requires an AI profile configured on the Linux host.');
    }
    const db = this.ensureDB();
    const row = requireReadingEntry(db, id, { version });
    const start = Math.max(0, Number(offset) || 0);
    const slice = (row.body || '').slice(start, start + TRANSLATE_CHUNK);
    let text;
    if (engine === 'local') {
      try {
        const url = new URL(this.tools.translationURL);
        if (!['http:', 'https:'].includes(url.protocol) || !['127.0.0.1','[::1]'].includes(url.hostname)) throw Error();
        const response = await fetch(url,{ method:'POST', redirect:'error', signal:AbortSignal.timeout(45000),
          headers:{'Content-Type':'application/json'},body:JSON.stringify({q:slice,source:'auto',target:target==='zh-Hans'?'zh':target==='zh-Hant'?'zt':target,format:'text'}) });
        if (!response.ok) { await response.body?.cancel(); throw Error(); }
        let size = 0;
        const chunks = [];
        for await (const chunk of response.body) { size += chunk.length; if (size > 131072) throw Error(); chunks.push(chunk); }
        text = JSON.parse(Buffer.concat(chunks)).translatedText;
        if (typeof text !== 'string' || !text.trim()) throw Error();
      } catch { throw new WorkbenchError(503,'Check the local LibreTranslate endpoint and installed language pair.'); }
    } else text = await this.aiService.translateText(slice, target);
    const next = start + slice.length < (row.body || '').length ? start + slice.length : null;
    return { text, next, truncated: next !== null };
  }
}
