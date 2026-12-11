import { execFile } from 'node:child_process';
import { createHash, randomBytes, randomUUID } from 'node:crypto';
import {
  lstatSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, renameSync, rmSync, writeFileSync
} from 'node:fs';
import { tmpdir } from 'node:os';
import { basename, dirname, extname, join, resolve } from 'node:path';
import { promisify } from 'node:util';
import { assertBoundedRasterDimensions, detectImageMagic, probeRasterDimensions } from './media-store.mjs';
import {
  createZipBuffer, extractBibliography, extractMHTML, extractRTFText, extractReadableHTML, extractZipEntries
} from './document-extractors.mjs';
import { fileURLToPath } from 'node:url';
import { computeLineDiff } from './editor-helpers.mjs';
import { WorkbenchError } from './errors.mjs';
import { safeRemoteFetch } from './ssrf-fetch.mjs';

const execFileAsync = promisify(execFile);
const PAGE_SIZE = 30;
const CHUNK_SIZE = 32_768;
const MAX_IMPORT_BYTES = 6 * 1024 * 1024;
const MAX_NOTE_BYTES = 1024 * 1024;
const MAX_PACKAGE_BYTES = 512 * 1024 * 1024;
const MAX_ATTACHMENT_BYTES = 128 * 1024 * 1024;
const WEB_NOTE_ZIP_LIMITS = { maxEntries: 2048, maxTotalBytes: 24 * 1024 * 1024, maxEntryBytes: 8 * 1024 * 1024 };
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/iu;
const FILE_KINDS = new Map(Object.entries({
  '.pdf': 'pdf', '.md': 'markdown', '.markdown': 'markdown', '.mdx': 'markdown',
  '.txt': 'text', '.text': 'text', '.rtf': 'text',
  '.html': 'webpage', '.htm': 'webpage', '.mhtml': 'webpage', '.mht': 'webpage',
  '.docx': 'article', '.bib': 'article', '.bibtex': 'article', '.ris': 'article',
  '.epub': 'book',
  '.png': 'image', '.jpg': 'image', '.jpeg': 'image', '.webp': 'image', '.heic': 'image', '.heif': 'image'
}));

const KIND_NAMES = {
  note: '笔记',
  webpage: '网页',
  markdown: 'Markdown',
  text: '文本',
  pdf: 'PDF',
  image: '图片',
  book: '书籍',
  article: '文章',
  rss: '订阅归档'
};
const VALID_CORPUS_ROLES = new Set(['personal', 'aiSearchable', 'core']);

function resolveCorpusRole(row) {
  if (Boolean(row.allow_remote_ai) && Boolean(row.pinned)) return 'core';
  if (Boolean(row.allow_remote_ai)) return 'aiSearchable';
  return 'personal';
}

function sliceSafeUTF16(text, start, maxLength) {
  let from = Math.max(0, Math.min(text.length, start));
  if (from > 0 && from < text.length) {
    const code = text.charCodeAt(from);
    if (code >= 0xDC00 && code <= 0xDFFF) from += 1;
  }
  let end = Math.min(text.length, from + maxLength);
  if (end > from && end < text.length) {
    const code = text.charCodeAt(end - 1);
    if (code >= 0xD800 && code <= 0xDBFF) end -= 1;
  }
  return { slice: text.slice(from, end), next: end < text.length ? end : null };
}

function buildFolderGraph(db, activeRows = null) {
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
    while (queue.length) {
      const current = queue.shift();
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
    for (const folder of childrenByParent.get(parentKey) || []) {
      if (visited.has(folder.id)) continue;
      visited.add(folder.id);
      const descendants = descendantIDsFor(folder.id);
      let documentCount = 0;
      for (const descID of descendants) documentCount += directCounts.get(descID) || 0;
      flattened.push({
        id: folder.id,
        name: folder.name,
        parentID: folder.parent_id || '',
        depth,
        displayPath: displayPathFor(folder.id),
        defaultCorpusRole: folder.default_corpus_role || '',
        effectiveDefaultCorpusRole: effectiveRoleFor(folder.id),
        documentCount
      });
      walk(folder.id, depth + 1);
    }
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

function sha256Hex(value) {
  return createHash('sha256').update(value).digest('hex');
}

function extractHTMLText(html) {
  const titleMatch = /<title[^>]*>([\s\S]*?)<\/title>/iu.exec(html);
  const title = titleMatch ? titleMatch[1].replace(/\s+/gu, ' ').trim() : '';
  const cleaned = html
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
  return { title, body: cleaned };
}

function sanitizeFTSQuery(raw) {
  const tokens = String(raw || '')
    .trim()
    .split(/\s+/u)
    .map(t => t.replace(/["*^():]/gu, '').trim())
    .filter(Boolean);
  if (!tokens.length) return '';
  return tokens.map(t => `"${t}"`).join(' AND ');
}

function escapeLike(value) {
  return String(value ?? '').replace(/[\\%_]/gu, '\\$&');
}

function timeBucket(isoDate) {
  const ts = Date.parse(isoDate);
  if (!Number.isFinite(ts)) return 'earlier';
  const diffDays = (Date.now() - ts) / (24 * 60 * 60_000);
  if (diffDays <= 1) return 'today';
  if (diffDays <= 7) return 'thisWeek';
  if (diffDays <= 30) return 'thisMonth';
  return 'earlier';
}

function matchesRule(row, ruleID) {
  const colon = ruleID.indexOf(':');
  if (colon < 0) return false;
  const kind = ruleID.slice(0, colon);
  const val = ruleID.slice(colon + 1);
  if (kind === 'author') return (row.author || '') === val;
  if (kind === 'domain') return (row.domain || '') === val;
  if (kind === 'tag') {
    const tags = JSON.parse(row.tags_json || '[]');
    return tags.includes(val);
  }
  if (kind === 'time') return timeBucket(row.created_at) === val;
  if (kind === 'ai') return String(Boolean(row.allow_remote_ai)) === val;
  return false;
}

function metadataListSQL(fields, where, indexes, scoped, hasRules) {
  const ordered = scoped ? indexes?.folderRecent : indexes?.recent;
  const index = !scoped && ordered ? 'idx_library_metadata_search_recent' : 'idx_library_metadata_search';
  const source = `FROM library_items INDEXED BY ${index} WHERE ${where}`;
  const active = 'FROM library_items INDEXED BY idx_library_items_active';
  const page = PAGE_SIZE + 1;
  let denseFilter;
  if (ordered) {
    // Only a tie at the end of the sample, or a later page, can have additional hits.
    denseFilter = `updated_at <= (SELECT max(stamp) FROM hits) AND
      (rowid IN (SELECT rid FROM hits) OR (updated_at <= (SELECT min(stamp) FROM hits) AND ${where}))`;
  } else {
    const membership = `rowid IN (SELECT rowid ${source})`;
    denseFilter = membership;
    if (!hasRules) {
      // The old index has no timestamps. Stream a chronological page only if at most
      // one page of nonmatches precedes its end. Otherwise use index-only membership.
      const recentRows = limit => `FROM (SELECT rowid AS rid ${active}
        WHERE deleted_at IS NULL ORDER BY updated_at DESC, rowid LIMIT ${limit}) AS recent
        CROSS JOIN library_items ON library_items.rowid = recent.rid`;
      const startsWithMisses = `NOT EXISTS (SELECT 1 ${recentRows(4)} WHERE ${where})`;
      const window = `(:offset + :rowLimit + ${page})`;
      const tooManyMisses = `EXISTS (SELECT 1 ${recentRows(window)} WHERE NOT (${where}) LIMIT 1 OFFSET ${page})`;
      denseFilter = `CASE WHEN ${startsWithMisses} OR ${tooManyMisses}
        THEN ${membership} ELSE CASE WHEN ${where} THEN 1 ELSE 0 END END`;
    }
  }
  // An incomplete sample contains every match. Sorting at most one page of rowids
  // avoids both a wide-table scan for a rare match and a full sort for timestamp ties.
  return `WITH hits AS MATERIALIZED (
      SELECT rowid AS rid${ordered ? ', updated_at AS stamp' : ''} ${source}
      ${ordered ? 'ORDER BY updated_at DESC' : ''} LIMIT ${page}
    ), hit_count AS (SELECT count(*) AS n FROM hits)
    SELECT ${fields}, library_items.rowid AS ordinal FROM hits
      CROSS JOIN library_items ON library_items.rowid = hits.rid WHERE (SELECT n FROM hit_count) < ${page}
    UNION ALL
    SELECT ${fields}, library_items.rowid AS ordinal ${active}
      WHERE (SELECT n FROM hit_count) = ${page} AND deleted_at IS NULL AND ${denseFilter}
    ORDER BY updated_at DESC, ordinal ASC`;
}

function libraryTransaction(db, write) {
  db.exec('SAVEPOINT library_write');
  try {
    const result = write();
    db.exec('RELEASE library_write');
    return result;
  } catch (error) {
    if (db.isTransaction) db.exec('ROLLBACK TO library_write; RELEASE library_write');
    throw error;
  }
}

function findImportMatch(db, item) {
  const fields = 'id, version, body = ? AND (? IS NULL OR original_html = ?) AND ' +
    '(? IS NULL OR EXISTS (SELECT 1 FROM library_item_media WHERE item_id = library_items.id AND data = ?)) AS same_body';
  const data = item.media?.data ?? null;
  const html = item.originalHTML ?? null;
  const values = [item.body, html, html, data, data];
  const bySource = item.sourceURL && db.prepare(`
    SELECT ${fields} FROM library_items WHERE source_url = ? AND deleted_at IS NULL
  `).get(...values, item.sourceURL);
  if (item.kind === 'webpage') {
    if (item.sourceURL) return bySource;
    return db.prepare(`SELECT ${fields} FROM library_items WHERE title = ? AND kind = 'webpage'
      AND source_url = '' AND deleted_at IS NULL`).get(...values, item.title);
  }
  return bySource || db.prepare(`
    SELECT ${fields} FROM library_items WHERE title = ? AND kind = ? AND deleted_at IS NULL
  `).get(...values, item.title, item.kind);
}

function packageDate(value) {
  return typeof value === 'string' && /^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(?:\.[0-9]{1,9})?(?:Z|[+-][0-9]{2}:[0-9]{2})$/u.test(value) &&
    Number.isFinite(Date.parse(value)) && !value.startsWith('0000-');
}

function sameNoteDate(left, right) {
  // Apple emits nine fractional digits and Node emits three. Keep submillisecond differences.
  const remainder = date => (date.match(/\.(\d+)/u)?.[1] || '').padEnd(9, '0').slice(3);
  return Date.parse(left) === Date.parse(right) && remainder(left) === remainder(right);
}

const MAX_LIBRARY_TICKETS = 16;

function pruneLibraryTicketMap(map, maxEntries = MAX_LIBRARY_TICKETS) {
  const now = Date.now();
  for (const [k, v] of map) {
    if (!v || v.expiresAt <= now) map.delete(k);
  }
  while (map.size >= maxEntries) {
    const oldest = map.keys().next().value;
    if (oldest === undefined) break;
    map.delete(oldest);
  }
}

export class LibraryStore {
  constructor({ database, tools = {}, allowLoopbackForTest = false }) {
    this.database = database;
    this.tools = tools || {};
    this.allowLoopbackForTest = Boolean(allowLoopbackForTest);
    this._importTickets = new Map();
    this._sourceTickets = new Map();
    this._rpnotesTickets = new Map();
    this._listStatements = new Map();
    this._hasArchivedStmt = null;
    this._pdftotextChecked = undefined;
  }

  rankedFullTextIDs(query, limit = 120) {
    const db = this.ensureDB();
    const ftsQuery = sanitizeFTSQuery(query);
    if (!ftsQuery) return [];
    try {
      return db.prepare(`SELECT f.id FROM library_fts f
        JOIN library_items i ON i.id = f.id
        WHERE library_fts MATCH ? AND i.deleted_at IS NULL
          AND NOT EXISTS (SELECT 1 FROM library_archived_notes a WHERE a.item_id = i.id)
        ORDER BY bm25(library_fts) LIMIT ?`).all(ftsQuery, limit).map(row => row.id);
    } catch {
      return [];
    }
  }

  ensureDB() {
    if (!this.database) throw new WorkbenchError(503, 'Library requires a configured database.');
    return this.database.db;
  }

  syncFTS(item, ftsStatements = null) {
    const db = this.ensureDB();
    const delFTS = ftsStatements?.delFTS ?? db.prepare('DELETE FROM library_fts WHERE id = ?');
    delFTS.run(item.id);
    if (!item.deleted_at) {
      const insFTS = ftsStatements?.insFTS ?? db.prepare('INSERT INTO library_fts (id, title, summary, tags, body) VALUES (?, ?, ?, ?, ?)');
      const tagsText = JSON.parse(item.tags_json || '[]').join(' ');
      insFTS.run(item.id, item.title || '', item.summary || '', tagsText, item.body || '');
    }
  }

  async detectPDFToText() {
    if (this._pdftotextChecked !== undefined) return this._pdftotextChecked;
    const pref = String(this.tools.pdftotext ?? 'auto').toLowerCase();
    if (pref === 'none' || pref === 'false' || pref === 'disabled') {
      this._pdftotextChecked = null;
      return null;
    }
    const bin = pref === 'auto' ? 'pdftotext' : this.tools.pdftotext;
    try {
      await execFileAsync(bin, ['-v'], { shell: false, timeout: 3000 });
      this._pdftotextChecked = bin;
      return bin;
    } catch {
      this._pdftotextChecked = null;
      return null;
    }
  }

  async runTesseractBuffer(bytes) {
    if (this.ocrBusy) throw new WorkbenchError(409, 'Image recognition is busy. Try again shortly.');
    const proc = execFileAsync(this.tools.tesseract || 'tesseract', ['stdin', 'stdout', '-l', this.tools.ocrLanguages || 'eng+chi_sim'], {
      timeout: 60000, maxBuffer: 1024 * 1024, env: { PATH: process.env.PATH, OMP_THREAD_LIMIT: '2' }
    });
    proc.child.stdin.on('error', () => {});
    proc.child.stdin.end(bytes);
    this.ocrBusy = true;
    try {
      const text = (await proc).stdout.trim();
      return { text, status: text ? 'ok' : 'empty' };
    } catch (error) {
      return { text: '', status: error?.code === 'ENOENT' ? 'unavailable' : 'failed' };
    } finally {
      this.ocrBusy = false;
    }
  }

  async extractPDFText(bytes) {
    const bin = await this.detectPDFToText();
    if (!bin) {
      throw new WorkbenchError(422, 'PDF text extraction requires pdftotext (poppler-utils) on the Linux host.');
    }
    const work = mkdtempSync(join(tmpdir(), 'repopress-pdf-'));
    try {
      const inPath = join(work, 'input.pdf');
      const outPath = join(work, 'output.txt');
      writeFileSync(inPath, bytes, { mode: 0o600 });
      await execFileAsync(bin, ['-enc', 'UTF-8', inPath, outPath], { shell: false, timeout: 30_000 });
      const raw = readFileSync(outPath, 'utf8');
      // Poppler terminates each page with a form feed, including a blank page.
      const pages = raw.replace(/\f$/u, '').split('\f').map(page => page.trim());
      const nonSpaceLen = pages.join('').replace(/\s+/gu, '').length;
      let usedOCR = false;
      if (nonSpaceLen < 40 || pages.slice(0, 20).some(page => !page)) {
        try {
          const prefix = join(work, 'page');
          await execFileAsync(this.tools.pdftoppm || 'pdftoppm', ['-png', '-scale-to', '2000', '-f', '1', '-l', '20', inPath, prefix], {
            shell: false, timeout: 60_000, env: { PATH: process.env.PATH }
          });
          for (const file of readdirSync(work)) {
            const match = /^page-(\d+)\.png$/u.exec(file);
            if (!match) continue;
            const index = Number(match[1]) - 1;
            if (index < 0 || index >= 20 || (nonSpaceLen >= 40 && pages[index])) continue;
            const { text, status } = await this.runTesseractBuffer(readFileSync(join(work, file)));
            if (status === 'unavailable') break;
            if (text.length > (pages[index]?.length || 0)) { pages[index] = text; usedOCR = true; }
          }
        } catch {
          // Keep embedded text and its original page numbers if optional OCR is unavailable.
        }
      }
      const body = pages.map((page, index) => page ? `[第 ${index + 1} 页]\n${page}` : '').filter(Boolean).join('\n\n');
      return { body, ocrStatus: usedOCR ? 'pdf-ocr' : (body ? '' : 'empty') };
    } finally {
      rmSync(work, { recursive: true, force: true });
    }
  }

  async transcodeHEICForLibrary(bytes) {
    const work = mkdtempSync(join(tmpdir(), 'repopress-lib-heic-'));
    try {
      const inPath = join(work, 'in.heic');
      const outPath = join(work, 'out.jpg');
      writeFileSync(inPath, bytes, { mode: 0o600 });
      const candidates = [
        ['magick', ['-limit', 'memory', '128MiB', '-limit', 'area', '64MP', inPath, '-quality', '88', outPath]],
        ['ffmpeg', ['-y', '-i', inPath, '-frames:v', '1', '-q:v', '3', outPath]]
      ];
      for (const [bin, args] of candidates) {
        try {
          await execFileAsync(bin, args, { shell: false, timeout: 25_000, env: { PATH: process.env.PATH } });
          const out = readFileSync(outPath);
          const magic = detectImageMagic(out);
          if (magic?.mimeType === 'image/jpeg' && out.length <= MAX_IMPORT_BYTES) {
            return { bytes: out, mimeType: 'image/jpeg', ext: '.jpg' };
          }
        } catch {}
      }
      throw new WorkbenchError(422, 'HEIC/HEIF import requires ImageMagick (magick) or ffmpeg on the server.');
    } finally {
      rmSync(work, { recursive: true, force: true });
    }
  }

  async readUploadedDocument(name, data, expectedKind) {
    const ext = extname(String(name)).toLowerCase();
    const kind = FILE_KINDS.get(ext);
    if (!kind || (expectedKind && kind !== expectedKind)) {
      throw new WorkbenchError(422, 'Select a supported file of the same document type.');
    }
    const bytes = Buffer.from(String(data).replace(/\s+/gu, ''), 'base64');
    if (!bytes.length || bytes.length > MAX_IMPORT_BYTES) throw new WorkbenchError(413, 'Select a nonempty file up to 6 MiB.');
    const stemTitle = basename(String(name), extname(String(name)));
    if (kind === 'pdf') {
      const pdf = await this.extractPDFText(bytes);
      return { kind, body: pdf.body, title: stemTitle, sourceURL: '', ocrStatus: pdf.ocrStatus };
    }
    if (kind === 'image') {
      const image = detectImageMagic(bytes);
      const isHEIC = (ext === '.heic' || ext === '.heif') && image?.mimeType === 'image/heic';
      if (!isHEIC && (!image || image.ext !== (ext === '.jpeg' ? '.jpg' : ext))) {
        throw new WorkbenchError(422, 'Image type does not match its extension.');
      }
      assertBoundedRasterDimensions(bytes, image.mimeType);
      const dims = probeRasterDimensions(bytes, image.mimeType);
      let ocrBytes = bytes;
      if (isHEIC) {
        try { ocrBytes = (await this.transcodeHEICForLibrary(bytes)).bytes; }
        catch { ocrBytes = null; }
      }
      const ocr = ocrBytes ? await this.runTesseractBuffer(ocrBytes) : { status: 'unavailable', text: '' };
      return {
        kind,
        body: ocr.text,
        title: stemTitle,
        sourceURL: '',
        ocrStatus: ocr.status,
        media: {
          mimeType: image.mimeType,
          width: dims?.width ?? null,
          height: dims?.height ?? null,
          data: bytes
        }
      };
    }
    if (ext === '.docx' || ext === '.epub') {
      const extractor = fileURLToPath(new URL('./document_text.py', import.meta.url));
      const proc = execFileAsync('python3', ['-I', '-B', extractor, '--json', ext], {
        env: { PATH: process.env.PATH }, timeout: 15000, maxBuffer: 4 * 1024 * 1024
      });
      // A failed launch or early parser exit can close stdin before all bytes are written.
      proc.child.stdin.on('error', () => {});
      proc.child.stdin.end(bytes);
      let parsed;
      try {
        parsed = JSON.parse((await proc).stdout);
      } catch (error) {
        throw new WorkbenchError(422, error.code === 'ENOENT' ? 'Word and EPUB import requires Python 3 on the server.'
          : 'Unable to extract readable text from this Word or EPUB file. Check its format, size and encryption.');
      }
      return {
        kind,
        body: parsed.body || '',
        title: parsed.title || stemTitle,
        author: parsed.author || '',
        summary: parsed.summary || '',
        language: parsed.language || '',
        sourceURL: ''
      };
    }
    if (ext === '.mhtml' || ext === '.mht') {
      const mhtml = extractMHTML(bytes);
      return {
        kind: 'webpage',
        body: mhtml.body,
        title: mhtml.title || stemTitle,
        author: mhtml.author || '',
        summary: mhtml.summary || '',
        language: mhtml.language || '',
        sourceURL: mhtml.sourceURL || '',
        originalHTML: mhtml.originalHTML || ''
      };
    }
    if (ext === '.rtf') {
      const body = extractRTFText(bytes);
      if (!body) throw new WorkbenchError(422, 'No readable text found in RTF document.');
      return { kind: 'text', body, title: stemTitle, sourceURL: '' };
    }
    if (ext === '.bib' || ext === '.bibtex' || ext === '.ris') {
      const raw = new TextDecoder('utf-8', { fatal: false }).decode(bytes);
      const bib = extractBibliography(raw, ext);
      return {
        kind: 'article',
        body: bib.body,
        title: bib.title || stemTitle,
        author: bib.author || '',
        summary: bib.summary || '',
        tags: bib.tags || [],
        sourceURL: bib.sourceURL || ''
      };
    }
    let body;
    try { body = new TextDecoder('utf-8', { fatal: true }).decode(bytes); }
    catch { throw new WorkbenchError(422, 'Select a UTF-8 text document.'); }
    if (kind === 'webpage') {
      const extracted = extractReadableHTML(body);
      return {
        kind,
        body: extracted.body,
        title: stemTitle,
        author: extracted.author || '',
        summary: extracted.summary || '',
        language: extracted.language || '',
        sourceURL: '',
        originalHTML: extracted.originalHTML || ''
      };
    }
    return { kind, body, title: stemTitle, sourceURL: '' };
  }

  writeRevision(writeItem) {
    const db = this.ensureDB();
    return libraryTransaction(db, () => {
      const row = writeItem(randomBytes(16).toString('hex'), new Date().toISOString());
      if (!row) throw new WorkbenchError(409, 'Library item changed.');
      db.prepare('INSERT INTO library_revisions (id, item_id, body, created_at) VALUES (?, ?, ?, ?)')
        .run(row.version, row.id, row.body, row.updated_at);
      this.syncFTS(row);
      return row;
    });
  }

  insertItem({ kind, title, summary = '', body = '', folder = '', tags = [], author = '', sourceURL = '', allowRemoteAI = false, pinned = false, language = '', originalHTML = '', ocrStatus = '', media = null, id = randomUUID(), createdAt, updatedAt }, { preserveTitle = false } = {}) {
    const db = this.ensureDB();
    const cleanTitle = preserveTitle ? title : (String(title || '').trim() || '未命名资料');
    const cleanBody = String(body || '');
    let domain = '';
    if (sourceURL) {
      try { domain = new URL(sourceURL).hostname; } catch {}
    }
    return this.writeRevision((version, now) => {
      const row = db.prepare(`
        INSERT INTO library_items (
          id, kind, title, summary, body, folder, tags_json, author, source_url,
          domain, allow_remote_ai, pinned, language, original_html, ocr_status,
          version, bytes, created_at, updated_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) RETURNING *
      `).get(id, kind, cleanTitle, String(summary || cleanBody.slice(0, 200)), cleanBody,
        String(folder || ''), JSON.stringify(Array.isArray(tags) ? tags.map(String) : []),
        String(author || ''), String(sourceURL || ''), domain, allowRemoteAI ? 1 : 0, pinned ? 1 : 0,
        String(language || ''), String(originalHTML || ''), String(ocrStatus || ''),
        version, Buffer.byteLength(cleanBody, 'utf8'), createdAt ?? now, updatedAt ?? now);
      if (row && media?.data) {
        db.prepare(`INSERT OR REPLACE INTO library_item_media (item_id, mime_type, width, height, data, created_at)
          VALUES (?, ?, ?, ?, ?, ?)`).run(row.id, media.mimeType, media.width ?? null, media.height ?? null, media.data, now);
      }
      return row;
    });
  }

  updateBody(id, expectedVersion, title, body, summary = body.slice(0, 200)) {
    const db = this.ensureDB();
    return this.writeRevision((version, now) => db.prepare(`
      UPDATE library_items SET title = ?, summary = ?, body = ?, version = ?, bytes = ?, updated_at = ?
      WHERE id = ? AND version = ? AND deleted_at IS NULL RETURNING *
    `).get(title, summary, body, version, Buffer.byteLength(body, 'utf8'), now, id, expectedVersion));
  }

  collections() {
    const db = this.ensureDB();
    const activeRows = db.prepare(`
      SELECT folder, author, domain, tags_json, created_at, allow_remote_ai, pinned
      FROM library_items
      WHERE deleted_at IS NULL
        AND NOT EXISTS (SELECT 1 FROM library_archived_notes a WHERE a.item_id = library_items.id)
    `).all();
    const archivedCount = Number(db.prepare(`
      SELECT COUNT(*) AS cnt FROM library_archived_notes a
      JOIN library_items i ON i.id = a.item_id WHERE i.deleted_at IS NULL
    `).get()?.cnt || 0);
    const ruleCounts = new Map();
    const bump = rule => ruleCounts.set(rule, (ruleCounts.get(rule) || 0) + 1);
    const counts = { all: activeRows.length, unfiled: 0, core: 0, aiSearchable: 0, personal: 0, archived: archivedCount };

    for (const row of activeRows) {
      if (!row.folder) counts.unfiled += 1;
      counts[resolveCorpusRole(row)] += 1;
      if (row.author) bump(`author:${row.author}`);
      if (row.domain) bump(`domain:${row.domain}`);
      for (const tag of JSON.parse(row.tags_json || '[]')) bump(`tag:${tag}`);
      bump(`time:${timeBucket(row.created_at)}`);
      bump(`ai:${Boolean(row.allow_remote_ai)}`);
    }

    const saved = db.prepare('SELECT id, name, mode, rules_json FROM library_collections ORDER BY created_at DESC').all()
      .map(c => ({ id: c.id, name: c.name, mode: c.mode, rules: JSON.parse(c.rules_json || '[]') }));
    const rules = [...ruleCounts.entries()]
      .map(([id, count]) => ({ id, count }))
      .sort((a, b) => b.count - a.count || a.id.localeCompare(b.id));
    const { flattened: folders } = buildFolderGraph(db, activeRows);
    return { folders, collections: saved, rules, counts };
  }

  createFolder({ name = '', parentID = '', defaultCorpusRole = '' } = {}) {
    const db = this.ensureDB();
    const cleanName = String(name || '').trim().replace(/[\r\n\t]+/gu, ' ');
    if (!cleanName || cleanName.length > 80) {
      throw new WorkbenchError(400, '文件夹名称不能为空，且最多使用 80 个字符。');
    }
    const cleanParent = String(parentID || '').trim();
    if (cleanParent) {
      const parent = db.prepare('SELECT id FROM library_folders WHERE id = ?').get(cleanParent);
      if (!parent) throw new WorkbenchError(409, '找不到目标文件夹。');
    }
    const cleanRole = String(defaultCorpusRole || '').trim();
    if (cleanRole && !VALID_CORPUS_ROLES.has(cleanRole)) {
      throw new WorkbenchError(400, '无效的 AI 语料角色。');
    }
    const duplicate = db.prepare('SELECT id FROM library_folders WHERE name = ? COLLATE NOCASE').get(cleanName);
    if (duplicate) throw new WorkbenchError(409, '已经存在同名资料文件夹。');
    const id = randomUUID();
    const now = new Date().toISOString();
    db.prepare(`
      INSERT INTO library_folders (id, name, parent_id, default_corpus_role, created_at, updated_at)
      VALUES (?, ?, ?, ?, ?, ?)
    `).run(id, cleanName, cleanParent || null, cleanRole, now, now);
    return { folder: { id, name: cleanName, parentID: cleanParent, defaultCorpusRole: cleanRole } };
  }

  updateFolder({
    id, name, parentID, updateParent = false,
    defaultCorpusRole, updateDefaultCorpusRole = false, applyRoleToExisting = false
  } = {}) {
    const db = this.ensureDB();
    const folderID = String(id || '').trim();
    const existing = db.prepare('SELECT * FROM library_folders WHERE id = ?').get(folderID);
    if (!existing) throw new WorkbenchError(409, '找不到目标文件夹。');
    const nextName = name !== undefined && String(name).trim()
      ? String(name).trim().replace(/[\r\n\t]+/gu, ' ')
      : existing.name;
    if (!nextName || nextName.length > 80) {
      throw new WorkbenchError(400, '文件夹名称不能为空，且最多使用 80 个字符。');
    }
    if (nextName.toLowerCase() !== existing.name.toLowerCase()) {
      const duplicate = db.prepare('SELECT id FROM library_folders WHERE name = ? COLLATE NOCASE AND id != ?').get(nextName, folderID);
      if (duplicate) throw new WorkbenchError(409, '已经存在同名资料文件夹。');
    }
    const shouldUpdateParent = updateParent || parentID !== undefined;
    const nextParent = shouldUpdateParent ? String(parentID || '').trim() : (existing.parent_id || '');
    if (shouldUpdateParent && nextParent) {
      if (nextParent === folderID) throw new WorkbenchError(400, '不能将文件夹移动到自身或其子文件夹下。');
      const graph = buildFolderGraph(db);
      if (!graph.byID.has(nextParent)) throw new WorkbenchError(409, '找不到目标文件夹。');
      if (graph.descendantIDsFor(folderID).has(nextParent)) {
        throw new WorkbenchError(400, '不能将文件夹移动到自身或其子文件夹下。');
      }
    }
    const shouldUpdateRole = updateDefaultCorpusRole || defaultCorpusRole !== undefined;
    const nextRole = shouldUpdateRole ? String(defaultCorpusRole || '').trim() : (existing.default_corpus_role || '');
    if (nextRole && !VALID_CORPUS_ROLES.has(nextRole)) {
      throw new WorkbenchError(400, '无效的 AI 语料角色。');
    }
    const now = new Date().toISOString();
    libraryTransaction(db, () => {
      db.prepare(`
        UPDATE library_folders SET name = ?, parent_id = ?, default_corpus_role = ?, updated_at = ?
        WHERE id = ?
      `).run(nextName, nextParent || null, nextRole, now, folderID);
      if (applyRoleToExisting && nextRole) {
        const descendants = [...buildFolderGraph(db).descendantIDsFor(folderID)];
        const allowAI = nextRole === 'personal' ? 0 : 1;
        const pinned = nextRole === 'core' ? 1 : 0;
        const stmt = db.prepare(
          'UPDATE library_items SET allow_remote_ai = ?, pinned = ?, updated_at = ? WHERE folder = ? AND deleted_at IS NULL'
        );
        for (const descID of descendants) stmt.run(allowAI, pinned, now, descID);
      }
    });
    return { folder: { id: folderID, name: nextName, parentID: nextParent, defaultCorpusRole: nextRole } };
  }

  deleteFolder({ id, confirmed = false } = {}) {
    if (confirmed !== true) throw new WorkbenchError(400, '请确认删除该文件夹。');
    const db = this.ensureDB();
    const folderID = String(id || '').trim();
    const existing = db.prepare('SELECT * FROM library_folders WHERE id = ?').get(folderID);
    if (!existing) throw new WorkbenchError(409, '找不到目标文件夹。');
    const nextParent = existing.parent_id || '';
    const now = new Date().toISOString();
    libraryTransaction(db, () => {
      db.prepare('UPDATE library_folders SET parent_id = ?, updated_at = ? WHERE parent_id = ?')
        .run(nextParent || null, now, folderID);
      db.prepare('UPDATE library_items SET folder = ?, updated_at = ? WHERE folder = ?')
        .run(nextParent, now, folderID);
      db.prepare('DELETE FROM library_folders WHERE id = ?').run(folderID);
    });
    return { ok: true };
  }

  updateDocuments({ id, ids, folderID, updateFolder = false, corpusRole, title, summary, tags, author, language, sourceURL, kind, addTags, removeTags } = {}) {
    const db = this.ensureDB();
    const targetIDs = Array.isArray(ids) && ids.length
      ? [...new Set(ids.map(v => String(v || '').trim()).filter(Boolean))]
      : (id ? [String(id).trim()] : []);
    if (!targetIDs.length || targetIDs.length > 500) {
      throw new WorkbenchError(400, '请选择需要更新的资料。');
    }
    const shouldUpdateFolder = updateFolder || folderID !== undefined;
    const cleanFolder = shouldUpdateFolder ? String(folderID || '').trim() : null;
    if (shouldUpdateFolder && cleanFolder) {
      const folderRow = db.prepare('SELECT id FROM library_folders WHERE id = ?').get(cleanFolder);
      if (!folderRow) {
        const legacyExists = db.prepare('SELECT 1 FROM library_items WHERE folder = ? LIMIT 1').get(cleanFolder);
        if (!legacyExists) throw new WorkbenchError(409, '找不到目标文件夹。');
      }
    }
    const cleanRole = corpusRole !== undefined && String(corpusRole).trim()
      ? String(corpusRole).trim()
      : '';
    if (cleanRole && !VALID_CORPUS_ROLES.has(cleanRole)) {
      throw new WorkbenchError(400, '无效的 AI 语料角色。');
    }
    const cleanAddTags = Array.isArray(addTags)
      ? addTags.map(t => String(t || '').trim()).filter(Boolean)
      : [];
    const cleanRemoveTags = Array.isArray(removeTags)
      ? removeTags.map(t => String(t || '').trim()).filter(Boolean)
      : [];
    const hasTagMutation = cleanAddTags.length > 0 || cleanRemoveTags.length > 0;
    const hasSingleMeta = title !== undefined || summary !== undefined || tags !== undefined ||
      author !== undefined || language !== undefined || sourceURL !== undefined || kind !== undefined;
    if (!shouldUpdateFolder && !cleanRole && !hasSingleMeta && !hasTagMutation) {
      throw new WorkbenchError(400, '没有可保存的资料更改。');
    }
    const now = new Date().toISOString();
    let updatedCount = 0;
    libraryTransaction(db, () => {
      for (const itemID of targetIDs) {
        const row = db.prepare('SELECT * FROM library_items WHERE id = ? AND deleted_at IS NULL').get(itemID);
        if (!row) throw new WorkbenchError(409, '找不到目标资料，或它已被删除。');
        let nextFolder = row.folder;
        let nextAllowAI = row.allow_remote_ai;
        let nextPinned = row.pinned;
        let nextTitle = row.title;
        let nextSummary = row.summary;
        let nextAuthor = row.author || '';
        let nextLanguage = row.language || '';
        let nextSourceURL = row.source_url || '';
        let nextDomain = row.domain || '';
        let nextKind = row.kind;
        let nextTags = JSON.parse(row.tags_json || '[]');
        let tagsChanged = false;
        if (shouldUpdateFolder) nextFolder = cleanFolder || '';
        if (cleanRole) {
          nextAllowAI = cleanRole === 'personal' ? 0 : 1;
          nextPinned = cleanRole === 'core' ? 1 : 0;
        }
        if (targetIDs.length === 1 && hasSingleMeta) {
          if (title !== undefined) {
            const trimmed = String(title || '').trim();
            if (!trimmed || trimmed.length > 300) throw new WorkbenchError(400, '标题不能为空，且最多 300 字。');
            nextTitle = trimmed;
          }
          if (summary !== undefined) nextSummary = String(summary || '').trim().slice(0, 2000);
          if (author !== undefined) nextAuthor = String(author || '').trim().slice(0, 300);
          if (language !== undefined) nextLanguage = String(language || '').trim().slice(0, 32);
          if (sourceURL !== undefined) {
            const rawURL = String(sourceURL || '').trim();
            if (!rawURL) {
              nextSourceURL = '';
              nextDomain = '';
            } else {
              let parsedURL;
              try { parsedURL = new URL(rawURL); } catch { throw new WorkbenchError(400, '来源网址格式无效。'); }
              if (!['http:', 'https:'].includes(parsedURL.protocol) || parsedURL.username || parsedURL.password) {
                throw new WorkbenchError(400, '来源网址必须是 HTTP/HTTPS 且不含凭据。');
              }
              nextSourceURL = parsedURL.href;
              nextDomain = parsedURL.hostname;
            }
          }
          if (kind !== undefined && row.kind !== 'note' && row.kind !== 'image') {
            const cleanKind = String(kind || '').trim();
            if (cleanKind && Object.prototype.hasOwnProperty.call(KIND_NAMES, cleanKind) && cleanKind !== 'note' && cleanKind !== 'image') {
              nextKind = cleanKind;
            }
          }
          if (Array.isArray(tags)) {
            nextTags = tags.map(t => String(t || '').trim()).filter(Boolean);
            tagsChanged = true;
          }
        }
        if (cleanRemoveTags.length) {
          const removeSet = new Set(cleanRemoveTags.map(t => t.toLowerCase()));
          const filtered = nextTags.filter(t => !removeSet.has(String(t).toLowerCase()));
          if (filtered.length !== nextTags.length) {
            nextTags = filtered;
            tagsChanged = true;
          }
        }
        if (cleanAddTags.length) {
          const existingLower = new Set(nextTags.map(t => String(t).toLowerCase()));
          for (const tag of cleanAddTags) {
            const lower = tag.toLowerCase();
            if (!existingLower.has(lower)) {
              existingLower.add(lower);
              nextTags.push(tag);
              tagsChanged = true;
            }
          }
        }
        const nextTagsJSON = JSON.stringify(nextTags);
        const updatedRow = db.prepare(`
          UPDATE library_items
          SET folder = ?, allow_remote_ai = ?, pinned = ?, title = ?, summary = ?,
              author = ?, language = ?, source_url = ?, domain = ?, kind = ?,
              tags_json = ?, updated_at = ?
          WHERE id = ? AND deleted_at IS NULL RETURNING *
        `).get(nextFolder, nextAllowAI, nextPinned, nextTitle, nextSummary,
          nextAuthor, nextLanguage, nextSourceURL, nextDomain, nextKind, nextTagsJSON, now, itemID);
        if (updatedRow) {
          if ((targetIDs.length === 1 && hasSingleMeta) || tagsChanged) this.syncFTS(updatedRow);
          updatedCount += 1;
        }
      }
    });
    return { updated: updatedCount };
  }

  saveCollection({ name, mode = 'all', rules = [] }) {
    const db = this.ensureDB();
    const cleanName = String(name || '').trim();
    if (!cleanName || cleanName.length > 80) throw new WorkbenchError(400, 'Enter a collection name up to 80 characters.');
    if (!['all', 'any'].includes(mode)) throw new WorkbenchError(400, 'Collection mode must be all or any.');
    const ruleList = Array.isArray(rules) ? rules.map(String).filter(Boolean) : [];
    if (!ruleList.length) throw new WorkbenchError(400, 'Select at least one rule for the smart collection.');
    const id = randomUUID();
    db.prepare('INSERT INTO library_collections (id, name, mode, rules_json, created_at) VALUES (?, ?, ?, ?, ?)')
      .run(id, cleanName, mode, JSON.stringify(ruleList), new Date().toISOString());
    return { id, name: cleanName, mode, rules: ruleList };
  }

  removeCollection({ id }) {
    const db = this.ensureDB();
    db.prepare('DELETE FROM library_collections WHERE id = ?').run(String(id || ''));
    return { ok: true };
  }

  list({ query = '', offset = 0, scope = 'all', mode = 'metadata', collection = '', kind = '', sort = 'updatedDesc' } = {}, semanticIDs = null) {
    const db = this.ensureDB();
    const q = String(query || '').trim();
    const cleanKind = String(kind || '').trim();
    const cleanSort = String(sort || 'updatedDesc').trim();
    let skip = Math.max(0, Math.trunc(Number(offset) || 0));
    let folderGraph = null;
    const ensureFolderGraph = () => {
      if (!folderGraph) folderGraph = buildFolderGraph(db);
      return folderGraph;
    };
    const args = {};
    const conditions = ['library_items.deleted_at IS NULL'];
    const isArchivedScope = scope === 'archived';
    let hasArchivedNotes = isArchivedScope;
    if (!hasArchivedNotes) {
      if (!this._hasArchivedStmt) this._hasArchivedStmt = db.prepare('SELECT 1 FROM library_archived_notes LIMIT 1');
      hasArchivedNotes = Boolean(this._hasArchivedStmt.get());
    }
    let from = 'library_items INDEXED BY idx_library_items_active';
    let order = cleanSort === 'importedDesc'
      ? 'created_at DESC, library_items.rowid ASC'
      : cleanSort === 'titleAsc'
        ? 'title COLLATE NOCASE ASC, library_items.rowid ASC'
        : 'updated_at DESC, library_items.rowid ASC';
    let ranked = semanticIDs || [];
    if (semanticIDs && !ranked.length) return { items: [], pageSize: PAGE_SIZE, more: false };
    if (q && mode === 'related' && !semanticIDs) {
      const ftsQuery = sanitizeFTSQuery(q);
      if (ftsQuery) {
        try {
          ranked = db.prepare('SELECT id FROM library_fts WHERE library_fts MATCH ? ORDER BY bm25(library_fts) LIMIT 200')
            .all(ftsQuery).map(row => row.id);
        } catch {}
      }
    }
    let usesExtendedFilter = Boolean((cleanKind && cleanKind !== 'all') || cleanSort !== 'updatedDesc' || isArchivedScope);
    if (isArchivedScope) {
      conditions.push('EXISTS (SELECT 1 FROM library_archived_notes a WHERE a.item_id = library_items.id)');
    } else if (hasArchivedNotes) {
      usesExtendedFilter = true;
      conditions.push('NOT EXISTS (SELECT 1 FROM library_archived_notes a WHERE a.item_id = library_items.id)');
    }
    if (ranked.length) {
      from = 'json_each(:ranked) AS ranked CROSS JOIN library_items ON library_items.id = ranked.value';
      args.ranked = JSON.stringify(ranked);
      order = 'ranked.key';
    } else if (q) {
      const fields = ['title', 'summary', 'tags_json'];
      if (mode === 'related') fields.push('body');
      conditions.push(`(${fields.map(field => `library_items.${field} LIKE :pattern`).join(' OR ')})`);
      args.pattern = `%${q}%`;
    }
    if (scope && scope !== 'all' && !isArchivedScope) {
      if (typeof scope === 'string' && scope.startsWith('role:')) {
        const role = scope.slice('role:'.length);
        if (!VALID_CORPUS_ROLES.has(role)) throw new WorkbenchError(400, 'Invalid corpus role scope.');
        usesExtendedFilter = true;
        if (role === 'core') conditions.push('library_items.allow_remote_ai = 1 AND library_items.pinned = 1');
        else if (role === 'aiSearchable') conditions.push('library_items.allow_remote_ai = 1 AND library_items.pinned = 0');
        else conditions.push('library_items.allow_remote_ai = 0');
      } else if (scope === 'unfiled') {
        conditions.push('library_items.folder = :folder');
        args.folder = '';
      } else if (typeof scope === 'string' && UUID_RE.test(scope)) {
        const graph = ensureFolderGraph();
        if (graph.byID.has(scope)) {
          const descendants = [...graph.descendantIDsFor(scope)];
          if (descendants.length === 1) {
            conditions.push('library_items.folder = :folder');
            args.folder = descendants[0];
          } else {
            usesExtendedFilter = true;
            conditions.push('library_items.folder IN (SELECT value FROM json_each(:folders))');
            args.folders = JSON.stringify(descendants);
          }
        } else {
          conditions.push('library_items.folder = :folder');
          args.folder = scope;
        }
      } else {
        conditions.push('library_items.folder = :folder');
        args.folder = typeof scope === 'string' ? scope : null;
      }
    }
    if (cleanKind && cleanKind !== 'all') {
      conditions.push('library_items.kind = :kind');
      args.kind = cleanKind;
    }
    const saved = collection && db.prepare('SELECT mode, rules_json FROM library_collections WHERE id = ?').get(collection);
    const rules = saved ? JSON.parse(saved.rules_json || '[]') : [];
    const includeRelatedSnippet = Boolean(q && (mode === 'related' || semanticIDs));
    const fields = 'library_items.id, title, kind, summary, folder, tags_json, allow_remote_ai, pinned, updated_at' +
      (includeRelatedSnippet ? ', body' : '') +
      (rules.length ? ', author, domain, created_at' : '');
    const where = conditions.join(' AND ');
    const metadataSearch = Boolean(q && mode !== 'related' && !semanticIDs && !usesExtendedFilter);
    let querySQL = metadataSearch
      ? metadataListSQL(fields, where, this.database.metadataIndexes, args.folder !== undefined, rules.length > 0)
      : `SELECT ${fields} FROM ${from} WHERE ${where} ORDER BY ${order}`;
    if (!metadataSearch && cleanSort !== 'updatedDesc' && !ranked.length) {
      querySQL = `SELECT ${fields} FROM library_items WHERE ${where} ORDER BY ${order}`;
    }
    querySQL += ' LIMIT :rowLimit';
    args.rowLimit = rules.length ? -1 : PAGE_SIZE + 1;
    if (!rules.length) {
      querySQL += ' OFFSET :offset';
      args.offset = Math.min(skip, Number.MAX_SAFE_INTEGER);
      skip = 0;
    }
    let statement = this._listStatements.get(querySQL);
    if (!statement) {
      statement = db.prepare(querySQL);
      if (metadataSearch) statement.setReadBigInts(true);
      this._listStatements.set(querySQL, statement);
    }
    const rows = rules.length ? statement.iterate(args) : statement.all(args);
    const items = [];
    for (const row of rows) {
      if (rules.length) {
        const match = rule => matchesRule(row, rule);
        if (!(saved.mode === 'any' ? rules.some(match) : rules.every(match))) continue;
      }
      if (skip > 0) {
        skip--;
        continue;
      }
      if (items.length === PAGE_SIZE) return { items, pageSize: PAGE_SIZE, more: true };
      const folderID = row.folder || '';
      const item = {
        id: row.id, title: row.title, kind: row.kind, kindName: KIND_NAMES[row.kind] || row.kind,
        summary: row.summary, folderID,
        folderPath: folderID ? ensureFolderGraph().displayPathFor(folderID) : '',
        corpusRole: resolveCorpusRole(row),
        pinned: Boolean(row.pinned),
        allowsRemoteAI: Boolean(row.allow_remote_ai),
        tags: JSON.parse(row.tags_json || '[]'),
        updatedAt: row.updated_at
      };
      if (includeRelatedSnippet) {
        const bodyText = String(row.body || '').replace(/\s+/gu, ' ').trim();
        const lowerQuery = q.toLowerCase();
        const hitIndex = bodyText.toLowerCase().indexOf(lowerQuery);
        item.snippet = hitIndex >= 0
          ? bodyText.slice(Math.max(0, hitIndex - 40), hitIndex + 140)
          : bodyText.slice(0, 160);
        const signals = [];
        if (String(row.title || '').toLowerCase().includes(lowerQuery)) signals.push('title');
        if (semanticIDs) signals.push('semantic');
        if (hitIndex >= 0 || (!semanticIDs && ranked.length)) signals.push('fullText');
        item.signals = signals;
      }
      items.push(item);
    }
    return { items, pageSize: PAGE_SIZE, more: false };
  }

  formatDocument(row, { offset = 0, includeReference = true } = {}) {
    const db = this.ensureDB();
    const start = Math.max(0, Number(offset) || 0);
    const fullBody = row.body || '';
    const sliced = includeReference && fullBody.length > CHUNK_SIZE
      ? sliceSafeUTF16(fullBody, start, CHUNK_SIZE)
      : (start > 0 ? sliceSafeUTF16(fullBody, start, CHUNK_SIZE) : { slice: fullBody, next: null });
    const folderGraph = buildFolderGraph(db);
    const annotations = db.prepare(
      'SELECT id, version, quote, note, locator FROM library_annotations WHERE item_id = ? ORDER BY created_at ASC'
    ).all(row.id);
    const backlinks = db.prepare(
      'SELECT article_id AS id, article_title AS title, site_id AS siteID FROM library_backlinks WHERE item_id = ? ORDER BY created_at DESC'
    ).all(row.id);
    const isArchived = Boolean(db.prepare('SELECT 1 FROM library_archived_notes WHERE item_id = ?').get(row.id));
    const attachments = row.kind === 'note'
      ? db.prepare('SELECT id, file_name AS fileName, mime_type AS mimeType, length(data) AS bytes, sha256 FROM library_note_attachments WHERE item_id = ? ORDER BY rowid ASC').all(row.id)
      : [];
    let imageDataURL = '';
    let imageDimensions = null;
    if (row.kind === 'image') {
      const media = db.prepare('SELECT mime_type, width, height, data FROM library_item_media WHERE item_id = ?').get(row.id);
      if (media?.data) {
        imageDataURL = `data:${media.mime_type};base64,${Buffer.from(media.data).toString('base64')}`;
        if (media.width && media.height) imageDimensions = { width: media.width, height: media.height };
      }
    }
    return {
      id: row.id,
      kind: row.kind,
      kindName: KIND_NAMES[row.kind] || row.kind,
      editable: row.kind === 'note',
      isArchived,
      title: row.title,
      summary: row.summary,
      body: sliced.slice,
      next: sliced.next,
      version: row.version,
      folder: row.folder,
      folderID: row.folder || '',
      folderPath: folderGraph.displayPathFor(row.folder || ''),
      corpusRole: resolveCorpusRole(row),
      pinned: Boolean(row.pinned),
      allowsRemoteAI: Boolean(row.allow_remote_ai),
      tags: JSON.parse(row.tags_json || '[]'),
      authors: row.author ? [row.author] : [],
      language: row.language || '',
      ocrStatus: row.ocr_status || '',
      hasOriginalHTML: Boolean(row.original_html),
      sourceURL: /^https?:\/\//i.test(row.source_url || '') ? row.source_url : '',
      updatedAt: row.updated_at,
      ...(imageDataURL ? { imageDataURL } : {}),
      ...(imageDimensions ? { imageDimensions } : {}),
      attachments,
      annotations,
      backlinks
    };
  }

  openItem({ id, offset = 0 }, { reference = false } = {}) {
    const db = this.ensureDB();
    const row = db.prepare('SELECT * FROM library_items WHERE id = ? AND deleted_at IS NULL').get(String(id || ''));
    if (!row) throw new WorkbenchError(404, 'Library item not found.');
    return this.formatDocument(row, { offset, includeReference: reference || row.kind !== 'note' });
  }

  createNote({ title = '', body = '', folder = '', folderID = '', tags = [] }) {
    if (typeof body !== 'string' || Buffer.byteLength(body, 'utf8') > MAX_NOTE_BYTES) {
      throw new WorkbenchError(413, 'Note exceeds 1 MiB.');
    }
    const db = this.ensureDB();
    const explicitFolderID = String(folderID || '').trim();
    const resolvedFolder = explicitFolderID || String(folder || '').trim();
    let allowRemoteAI = false;
    let pinned = false;
    if (resolvedFolder) {
      const graph = buildFolderGraph(db);
      if (graph.byID.has(resolvedFolder)) {
        const inheritedRole = graph.effectiveRoleFor(resolvedFolder);
        if (inheritedRole === 'core') {
          allowRemoteAI = true;
          pinned = true;
        } else if (inheritedRole === 'aiSearchable') {
          allowRemoteAI = true;
        }
      } else if (explicitFolderID) {
        throw new WorkbenchError(409, '找不到目标文件夹。');
      }
    }
    const cleanTags = Array.isArray(tags) ? tags.map(t => String(t || '').trim()).filter(Boolean) : [];
    const row = this.insertItem({
      kind: 'note',
      title: String(title || '').trim() || '无标题笔记',
      body,
      folder: resolvedFolder,
      tags: cleanTags,
      allowRemoteAI,
      pinned
    });
    return this.formatDocument(row, { includeReference: false });
  }

  saveNote({ id, version, title = '', body = '' }) {
    const db = this.ensureDB();
    const existing = db.prepare('SELECT * FROM library_items WHERE id = ? AND deleted_at IS NULL').get(String(id || ''));
    if (!existing || existing.kind !== 'note') throw new WorkbenchError(404, 'Note not found.');
    if (existing.version !== version) throw new WorkbenchError(409, 'This note changed. Reload or save as a new note.');
    if (typeof body !== 'string' || Buffer.byteLength(body, 'utf8') > MAX_NOTE_BYTES) {
      throw new WorkbenchError(413, 'Note exceeds 1 MiB.');
    }
    const cleanTitle = String(title || '').trim() || '无标题笔记';
    const updated = this.updateBody(existing.id, version, cleanTitle, body);
    return this.formatDocument(updated, { includeReference: false });
  }

  setNoteArchived({ id, archived = true } = {}) {
    const db = this.ensureDB();
    const row = db.prepare('SELECT id, kind FROM library_items WHERE id = ? AND deleted_at IS NULL').get(String(id || ''));
    if (!row || row.kind !== 'note') throw new WorkbenchError(404, 'Note not found.');
    if (archived) {
      db.prepare('INSERT OR IGNORE INTO library_archived_notes (item_id) VALUES (?)').run(row.id);
    } else {
      db.prepare('DELETE FROM library_archived_notes WHERE item_id = ?').run(row.id);
    }
    return { id: row.id, isArchived: Boolean(archived) };
  }

  listArchivedNotes({ query = '' } = {}) {
    return this.list({ query, scope: 'archived' });
  }

  addNoteAttachment({ id, name, mimeType = 'application/octet-stream', data } = {}) {
    const db = this.ensureDB();
    const row = db.prepare('SELECT id, kind FROM library_items WHERE id = ? AND deleted_at IS NULL').get(String(id || ''));
    if (!row || row.kind !== 'note') throw new WorkbenchError(404, 'Note not found.');
    const count = Number(db.prepare('SELECT COUNT(*) AS cnt FROM library_note_attachments WHERE item_id = ?').get(row.id)?.cnt || 0);
    if (count >= 100) throw new WorkbenchError(400, 'A note can have at most 100 attachments.');
    const fileName = basename(String(name || '').trim()).replace(/[\r\n\u0000]/gu, '');
    if (!fileName || fileName.length > 255) throw new WorkbenchError(400, 'Enter a valid attachment file name.');
    const cleaned = String(data || '').replace(/\s+/gu, '');
    if (!cleaned || !/^[A-Za-z0-9+/]*={0,2}$/u.test(cleaned)) throw new WorkbenchError(400, 'Invalid base64 attachment data.');
    const bytes = Buffer.from(cleaned, 'base64');
    if (!bytes.length || bytes.length > MAX_IMPORT_BYTES) throw new WorkbenchError(413, 'Attachment must be nonempty and up to 6 MiB.');
    const attID = randomUUID();
    const safeMime = String(mimeType || 'application/octet-stream').trim().slice(0, 128) || 'application/octet-stream';
    const digest = sha256Hex(bytes);
    db.prepare('INSERT INTO library_note_attachments (id, item_id, file_name, mime_type, sha256, data) VALUES (?, ?, ?, ?, ?, ?)')
      .run(attID, row.id, fileName, safeMime, digest, bytes);
    db.prepare('UPDATE library_items SET updated_at = ? WHERE id = ?').run(new Date().toISOString(), row.id);
    return { id: attID, fileName, mimeType: safeMime, bytes: bytes.length, sha256: digest };
  }

  removeNoteAttachment({ id, attachmentID } = {}) {
    const db = this.ensureDB();
    const info = db.prepare('DELETE FROM library_note_attachments WHERE id = ? AND item_id = ?')
      .run(String(attachmentID || ''), String(id || ''));
    if (!info.changes) throw new WorkbenchError(404, 'Attachment not found.');
    db.prepare('UPDATE library_items SET updated_at = ? WHERE id = ?').run(new Date().toISOString(), String(id || ''));
    return { ok: true };
  }

  downloadNoteAttachment({ id, attachmentID } = {}) {
    const db = this.ensureDB();
    const row = db.prepare('SELECT id, file_name, mime_type, sha256, data FROM library_note_attachments WHERE id = ? AND item_id = ?')
      .get(String(attachmentID || ''), String(id || ''));
    if (!row) throw new WorkbenchError(404, 'Attachment not found.');
    return {
      id: row.id,
      fileName: row.file_name,
      mimeType: row.mime_type,
      sha256: row.sha256,
      bytes: row.data.byteLength,
      data: Buffer.from(row.data).toString('base64')
    };
  }

  recycle({ items = [] }) {
    const db = this.ensureDB();
    const nowISO = new Date().toISOString();
    const markDeleted = db.prepare('UPDATE library_items SET deleted_at = ? WHERE id = ? AND deleted_at IS NULL');
    const delFTS = db.prepare('DELETE FROM library_fts WHERE id = ?');
    return libraryTransaction(db, () => {
      let count = 0;
      for (const entry of items) {
        const id = String(entry?.id || '');
        const info = markDeleted.run(nowISO, id);
        if (info.changes > 0) {
          delFTS.run(id);
          count++;
        }
      }
      return { count };
    });
  }

  recycleBin({ query = '' } = {}) {
    const db = this.ensureDB();
    const q = String(query || '').trim();
    const rows = db.prepare(`
      SELECT id, title, kind, version, deleted_at, bytes
        + COALESCE((SELECT length(data) FROM library_item_media WHERE item_id = i.id), 0)
        + COALESCE((SELECT sum(length(data)) FROM library_note_attachments WHERE item_id = i.id), 0)
        + length(CAST(original_html AS BLOB)) AS bytes
      FROM library_items i WHERE deleted_at IS NOT NULL
      ${q ? "AND title LIKE ? ESCAPE '\\'" : ''} ORDER BY deleted_at DESC
    `).all(...(q ? [`%${escapeLike(q)}%`] : []));
    let totalBytes = 0;
    const items = rows.map(r => {
      totalBytes += Number(r.bytes) || 0;
      return {
        id: r.id,
        title: r.title,
        kind: r.kind,
        kindName: KIND_NAMES[r.kind] || r.kind,
        version: r.version,
        deletedAt: r.deleted_at,
        bytes: r.bytes
      };
    });
    return { items, totalBytes };
  }

  emptyRecycleBin({ confirmed = false } = {}) {
    if (!confirmed) throw new WorkbenchError(400, 'Confirm emptying the recycle bin.');
    const { items } = this.recycleBin();
    if (!items.length) return { count: 0 };
    return this.recycleDelete({ items, confirmed: true });
  }

  recycleRestore({ items = [] }) {
    const db = this.ensureDB();
    const clearDeleted = db.prepare('UPDATE library_items SET deleted_at = NULL WHERE id = ? AND deleted_at IS NOT NULL');
    const selectItem = db.prepare('SELECT * FROM library_items WHERE id = ?');
    const ftsStatements = {
      delFTS: db.prepare('DELETE FROM library_fts WHERE id = ?'),
      insFTS: db.prepare('INSERT INTO library_fts (id, title, summary, tags, body) VALUES (?, ?, ?, ?, ?)')
    };
    return libraryTransaction(db, () => {
      let count = 0;
      for (const entry of items) {
        const id = String(entry?.id || '');
        const info = clearDeleted.run(id);
        if (info.changes > 0) {
          const row = selectItem.get(id);
          if (row) this.syncFTS(row, ftsStatements);
          count++;
        }
      }
      return { count };
    });
  }

  recycleDelete({ items = [], confirmed = false }) {
    if (!confirmed) throw new WorkbenchError(400, 'Confirm permanent deletion.');
    const db = this.ensureDB();
    const delItem = db.prepare('DELETE FROM library_items WHERE id = ? AND deleted_at IS NOT NULL');
    const delFTS = db.prepare('DELETE FROM library_fts WHERE id = ?');
    const delRevisions = db.prepare('DELETE FROM library_revisions WHERE item_id = ?');
    const delAnnotations = db.prepare('DELETE FROM library_annotations WHERE item_id = ?');
    const delBacklinks = db.prepare('DELETE FROM library_backlinks WHERE item_id = ?');
    return libraryTransaction(db, () => {
      let count = 0;
      for (const entry of items) {
        const id = String(entry?.id || '');
        const info = delItem.run(id);
        if (info.changes > 0) {
          delFTS.run(id);
          delRevisions.run(id);
          delAnnotations.run(id);
          delBacklinks.run(id);
          count++;
        }
      }
      return { count };
    });
  }

  async importPreview(payload = {}, { readingStore = null } = {}) {
    const db = this.ensureDB();
    let item;
    if (payload.rssArticleID && readingStore) {
      const rssDoc = typeof readingStore.openFullEntry === 'function'
        ? readingStore.openFullEntry({ id: payload.rssArticleID })
        : readingStore.openEntry({ id: payload.rssArticleID });
      item = {
        kind: 'rss',
        title: rssDoc.title,
        body: rssDoc.body,
        sourceURL: rssDoc.original || '',
        author: rssDoc.author || ''
      };
    } else if (payload.url) {
      const fetched = await safeRemoteFetch(payload.url, {
        allowHttp: false,
        maxBytes: MAX_IMPORT_BYTES,
        allowLoopbackForTest: this.allowLoopbackForTest
      });
      const rawText = new TextDecoder('utf-8', { fatal: false }).decode(fetched.bytes);
      const isHTML = /html/iu.test(fetched.contentType) || /<html/iu.test(rawText.slice(0, 512));
      const extracted = isHTML
        ? extractReadableHTML(rawText, { baseURL: fetched.url })
        : { title: basename(new URL(fetched.url).pathname) || fetched.url, body: rawText, author: '', summary: '', language: '', originalHTML: '' };
      item = {
        kind: 'webpage',
        title: extracted.title || fetched.url,
        body: extracted.body,
        author: extracted.author || '',
        summary: extracted.summary || '',
        language: extracted.language || '',
        originalHTML: extracted.originalHTML || '',
        sourceURL: fetched.url
      };
    } else if (payload.name && payload.data) {
      item = await this.readUploadedDocument(payload.name, payload.data);
    } else {
      throw new WorkbenchError(400, 'Specify a public HTTPS URL, a supported file, or an RSS article.');
    }

    const existing = findImportMatch(db, item);
    const status = existing ? (existing.same_body ? 'duplicate' : 'update') : 'new';
    const ticket = randomUUID();
    pruneLibraryTicketMap(this._importTickets);
    this._importTickets.set(ticket, {
      expiresAt: Date.now() + 10 * 60_000,
      item,
      existingID: existing?.id,
      existingVersion: existing?.version,
      status
    });
    return {
      ticket,
      new: status === 'new' ? 1 : 0,
      updated: status === 'update' ? 1 : 0,
      duplicates: status === 'duplicate' ? 1 : 0,
      titles: [item.title]
    };
  }

  importConfirm({ ticket, folderID = '' }) {
    const pending = this._importTickets.get(ticket);
    this._importTickets.delete(ticket);
    if (!pending || pending.expiresAt <= Date.now()) {
      throw new WorkbenchError(410, 'Import preview expired. Preview again before confirming.');
    }
    const db = this.ensureDB();
    const cleanFolder = String(folderID || '').trim();
    let inheritedRole = '';
    if (cleanFolder) {
      const graph = buildFolderGraph(db);
      if (!graph.byID.has(cleanFolder)) throw new WorkbenchError(409, '找不到目标文件夹。');
      inheritedRole = graph.effectiveRoleFor(cleanFolder);
    }
    return libraryTransaction(db, () => {
      const match = findImportMatch(db, pending.item);
      if (match?.id !== pending.existingID || match?.version !== pending.existingVersion) {
        throw new WorkbenchError(409, 'Library item changed. Preview the import again.');
      }
      if (pending.status === 'duplicate') return { inserted: 0, updated: 0, skipped: 1 };
      if (match) {
        this.updateBody(match.id, match.version, pending.item.title, pending.item.body, pending.item.summary || pending.item.body.slice(0, 200));
        if (pending.item.originalHTML !== undefined || pending.item.ocrStatus !== undefined) {
          db.prepare('UPDATE library_items SET original_html = COALESCE(?, original_html), ocr_status = COALESCE(?, ocr_status) WHERE id = ?')
            .run(pending.item.originalHTML ?? null, pending.item.ocrStatus ?? null, match.id);
        }
        if (pending.item.media?.data) {
          db.prepare(`INSERT OR REPLACE INTO library_item_media (item_id, mime_type, width, height, data, created_at)
            VALUES (?, ?, ?, ?, ?, ?)`).run(match.id, pending.item.media.mimeType, pending.item.media.width ?? null,
              pending.item.media.height ?? null, pending.item.media.data, new Date().toISOString());
        }
        if (cleanFolder) {
          db.prepare('UPDATE library_items SET folder = ?, updated_at = ? WHERE id = ?')
            .run(cleanFolder, new Date().toISOString(), match.id);
        }
        return { inserted: 0, updated: 1, skipped: 0 };
      }
      const nextItem = cleanFolder
        ? {
          ...pending.item,
          folder: cleanFolder,
          allowRemoteAI: inheritedRole === 'core' || inheritedRole === 'aiSearchable',
          pinned: inheritedRole === 'core'
        }
        : pending.item;
      this.insertItem(nextItem);
      return { inserted: 1, updated: 0, skipped: 0 };
    });
  }

  async sourceCheck({ id, version, name, data }) {
    const db = this.ensureDB();
    const row = db.prepare('SELECT * FROM library_items WHERE id = ? AND deleted_at IS NULL').get(String(id || ''));
    if (!row) throw new WorkbenchError(404, 'Library item not found.');
    if (version && row.version !== version) throw new WorkbenchError(409, 'Library item changed.');

    let nextBody = '';
    let nextMedia = null;
    let originalHTML = null;
    let ocrStatus = null;
    if (row.kind === 'webpage' && row.source_url) {
      const fetched = await safeRemoteFetch(row.source_url, { allowHttp: false, allowLoopbackForTest: this.allowLoopbackForTest });
      const raw = new TextDecoder('utf-8', { fatal: false }).decode(fetched.bytes);
      const extracted = extractReadableHTML(raw, { baseURL: fetched.url });
      nextBody = extracted.body;
      originalHTML = extracted.originalHTML;
    } else if (data && name) {
      const extracted = await this.readUploadedDocument(name, data, row.kind);
      nextBody = extracted.body;
      nextMedia = extracted.media || null;
      originalHTML = extracted.originalHTML ?? null;
      ocrStatus = extracted.ocrStatus ?? null;
    } else {
      throw new WorkbenchError(400, 'Select an updated file to compare.');
    }

    const changed = nextBody !== row.body || (originalHTML !== null && originalHTML !== row.original_html) ||
      (nextMedia !== null && !db.prepare('SELECT 1 FROM library_item_media WHERE item_id = ? AND data = ?').get(row.id, nextMedia.data));
    const ticket = randomUUID();
    pruneLibraryTicketMap(this._sourceTickets);
    this._sourceTickets.set(ticket, { id: row.id, version: row.version, body: nextBody, media: nextMedia, originalHTML, ocrStatus, expiresAt: Date.now() + 10 * 60_000 });
    return {
      changed,
      ticket,
      previous: row.body.slice(0, 400),
      current: nextBody.slice(0, 400)
    };
  }

  sourceApply({ id, version, ticket, confirmed }) {
    if (!confirmed) throw new WorkbenchError(400, 'Confirm saving the new revision.');
    const db = this.ensureDB();
    const pending = this._sourceTickets.get(ticket);
    this._sourceTickets.delete(ticket);
    if (!pending || pending.expiresAt <= Date.now() || pending.id !== id) {
      throw new WorkbenchError(410, 'Source comparison expired.');
    }
    const row = db.prepare('SELECT * FROM library_items WHERE id = ? AND deleted_at IS NULL').get(id);
    if (!row || (version && row.version !== version)) throw new WorkbenchError(409, 'Library item changed.');
    return libraryTransaction(db, () => {
      const updated = this.updateBody(row.id, pending.version, row.title, pending.body);
      db.prepare('UPDATE library_items SET original_html = COALESCE(?, original_html), ocr_status = COALESCE(?, ocr_status) WHERE id = ?')
        .run(pending.originalHTML, pending.ocrStatus, row.id);
      if (pending.media?.data) {
        db.prepare(`INSERT OR REPLACE INTO library_item_media (item_id, mime_type, width, height, data, created_at)
          VALUES (?, ?, ?, ?, ?, ?)`).run(row.id, pending.media.mimeType, pending.media.width ?? null,
            pending.media.height ?? null, pending.media.data, new Date().toISOString());
      }
      return { ok: true, version: updated.version };
    });
  }

  history({ id }) {
    const db = this.ensureDB();
    const row = db.prepare('SELECT id, version FROM library_items WHERE id = ? AND deleted_at IS NULL').get(String(id || ''));
    if (!row) throw new WorkbenchError(404, 'Library item not found.');
    const items = db.prepare('SELECT id, created_at AS date FROM library_revisions WHERE item_id = ? ORDER BY created_at DESC LIMIT 50').all(row.id);
    return { version: row.version, items };
  }

  compare({ id, revision }) {
    const db = this.ensureDB();
    const row = db.prepare('SELECT body FROM library_items WHERE id = ? AND deleted_at IS NULL').get(String(id || ''));
    const rev = db.prepare('SELECT body FROM library_revisions WHERE id = ? AND item_id = ?').get(String(revision || ''), String(id || ''));
    if (!row || !rev) throw new WorkbenchError(404, 'Revision not found.');
    const diff = computeLineDiff(rev.body, row.body);
    return { added: diff.added, removed: diff.removed, previous: rev.body.slice(0, 400), current: row.body.slice(0, 400) };
  }

  restore({ id, version, revision, confirmed }) {
    if (!confirmed) throw new WorkbenchError(400, 'Confirm restoring this revision.');
    const db = this.ensureDB();
    const row = db.prepare('SELECT * FROM library_items WHERE id = ? AND deleted_at IS NULL').get(String(id || ''));
    const rev = db.prepare('SELECT body FROM library_revisions WHERE id = ? AND item_id = ?').get(String(revision || ''), String(id || ''));
    if (!row || !rev) throw new WorkbenchError(404, 'Revision not found.');
    if (version && row.version !== version) throw new WorkbenchError(409, 'Library item changed.');
    const updated = this.updateBody(row.id, row.version, row.title, rev.body, row.summary);
    return { ok: true, version: updated.version };
  }

  addAnnotation({ id, version, start, quote, note = '' }) {
    const db = this.ensureDB();
    const row = db.prepare('SELECT id, version FROM library_items WHERE id = ? AND deleted_at IS NULL').get(String(id || ''));
    if (!row) throw new WorkbenchError(404, 'Library item not found.');
    if (version && row.version !== version) throw new WorkbenchError(409, 'Library item changed.');
    const q = String(quote || '').trim();
    if (!q) throw new WorkbenchError(400, 'Select a passage to annotate.');
    const locator = Number.isInteger(start) && start >= 0 ? `UTF-16 ${start}+${q.length}` : '';
    const annID = randomUUID();
    db.prepare('INSERT INTO library_annotations (id, item_id, version, quote, note, locator, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)')
      .run(annID, row.id, row.version, q.slice(0, 4000), String(note || '').slice(0, 4000), locator, new Date().toISOString());
    return { ok: true, id: annID };
  }

  editAnnotation({ id, mark, note = '' }) {
    const db = this.ensureDB();
    const info = db.prepare('UPDATE library_annotations SET note = ? WHERE id = ? AND item_id = ?')
      .run(String(note || '').slice(0, 4000), String(mark || ''), String(id || ''));
    if (!info.changes) throw new WorkbenchError(404, 'Annotation not found.');
    return { ok: true };
  }

  removeAnnotation({ id, mark }) {
    const db = this.ensureDB();
    const info = db.prepare('DELETE FROM library_annotations WHERE id = ? AND item_id = ?').run(String(mark || ''), String(id || ''));
    if (!info.changes) throw new WorkbenchError(404, 'Annotation not found.');
    return { ok: true };
  }

  recordBacklink({ siteID, articleID, articleTitle, documentID, revisionID = '', quotedExcerpt = '' }) {
    const db = this.ensureDB();
    const item = db.prepare('SELECT id FROM library_items WHERE id = ? AND deleted_at IS NULL').get(String(documentID || ''));
    if (!item) return { ok: false };
    db.prepare(`
      INSERT OR REPLACE INTO library_backlinks (
        id, item_id, site_id, article_id, article_title, revision_id, quoted_excerpt, created_at
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
    `).run(
      randomUUID(), item.id, String(siteID || ''), String(articleID || ''),
      String(articleTitle || ''), String(revisionID || ''), String(quotedExcerpt || '').slice(0, 1000),
      new Date().toISOString()
    );
    return { ok: true };
  }

  citeToArticle({ id, quote, target, targetVersion }, { markdownStore }) {
    const db = this.ensureDB();
    const item = db.prepare('SELECT * FROM library_items WHERE id = ? AND deleted_at IS NULL').get(String(id || ''));
    if (!item) throw new WorkbenchError(404, 'Library item not found.');
    const doc = markdownStore.open(target);
    if (targetVersion && doc.version !== targetVersion) throw new WorkbenchError(409, 'Target article changed.');
    const excerpt = String(quote || '').trim();
    if (!excerpt) throw new WorkbenchError(400, 'Select a passage to cite.');
    let safeSourceURL = '';
    if (item.source_url) {
      try {
        const parsed = new URL(item.source_url);
        if (parsed.protocol === 'http:' || parsed.protocol === 'https:') safeSourceURL = parsed.href;
      } catch {}
    }
    const citeLine = safeSourceURL
      ? `\n\n> ${excerpt.replace(/\n/gu, '\n> ')}\n>\n> — [${item.title}](${safeSourceURL})\n`
      : `\n\n> ${excerpt.replace(/\n/gu, '\n> ')}\n>\n> — ${item.title}\n`;
    markdownStore.save({ id: doc.id, version: doc.version, body: doc.body + citeLine });
    this.recordBacklink({
      siteID: markdownStore.siteID,
      articleID: doc.id,
      articleTitle: doc.title,
      documentID: item.id,
      revisionID: item.version,
      quotedExcerpt: excerpt
    });
    return { ok: true, backlink: true };
  }

  relatedItems({ id, limit = 6 } = {}) {
    const db = this.ensureDB();
    const targetID = String(id || '').trim();
    const row = db.prepare('SELECT * FROM library_items WHERE id = ? AND deleted_at IS NULL').get(targetID);
    if (!row) throw new WorkbenchError(404, 'Library item not found.');
    const cappedLimit = Math.max(1, Math.min(Number(limit) || 6, 12));
    const targetTags = new Set(JSON.parse(row.tags_json || '[]').map(t => String(t).toLowerCase()));
    const keywords = [];
    const seenKW = new Set();
    const collectKW = text => {
      for (const part of String(text || '').split(/[\s,，。！？；：、（）()【】\[\]"'“”‘’/\\\-_]+/u)) {
        const cleaned = part.trim();
        if (cleaned.length < 2) continue;
        const lower = cleaned.toLowerCase();
        if (seenKW.has(lower)) continue;
        seenKW.add(lower);
        keywords.push(cleaned);
        if (keywords.length >= 12) return;
      }
    };
    collectKW(row.title);
    for (const tag of targetTags) collectKW(tag);
    collectKW(row.summary);

    const notArchived = 'NOT EXISTS (SELECT 1 FROM library_archived_notes a WHERE a.item_id = i.id)';
    const candidates = new Map();
    if (keywords.length) {
      const ftsOr = keywords
        .slice(0, 6)
        .map(t => t.replace(/["*^():]/gu, '').trim())
        .filter(Boolean)
        .map(t => `"${t}"`)
        .join(' OR ');
      if (ftsOr) {
        try {
          const hits = db.prepare(`
            SELECT i.id, i.title, i.kind, i.summary, i.folder, i.tags_json, i.updated_at
            FROM library_fts f
            JOIN library_items i ON i.id = f.id
            WHERE library_fts MATCH ? AND i.deleted_at IS NULL AND i.id != ? AND ${notArchived}
            ORDER BY bm25(library_fts) ASC
            LIMIT 24
          `).all(ftsOr, targetID);
          hits.forEach((hit, index) => {
            candidates.set(hit.id, { row: hit, score: 20 - index * 0.5 });
          });
        } catch {}
      }
    }

    const recent = db.prepare(`
      SELECT i.id, i.title, i.kind, i.summary, i.folder, i.tags_json, i.updated_at
      FROM library_items i
      WHERE i.deleted_at IS NULL AND i.id != ? AND ${notArchived}
      ORDER BY i.updated_at DESC
      LIMIT 120
    `).all(targetID);
    for (const item of recent) {
      let score = candidates.get(item.id)?.score || 0;
      const itemTags = JSON.parse(item.tags_json || '[]');
      for (const tag of itemTags) {
        if (targetTags.has(String(tag).toLowerCase())) score += 6;
      }
      if (row.folder && item.folder === row.folder) score += 2.5;
      const hay = `${item.title}\n${item.summary}`.toLowerCase();
      for (const kw of keywords) {
        if (hay.includes(kw.toLowerCase())) score += 2;
      }
      if (score > 0) {
        candidates.set(item.id, { row: item, score });
      }
    }

    const folderGraph = buildFolderGraph(db);
    const ranked = [...candidates.values()]
      .sort((a, b) => b.score - a.score || b.row.updated_at.localeCompare(a.row.updated_at))
      .slice(0, cappedLimit);
    return {
      items: ranked.map(({ row: item }) => ({
        id: item.id,
        title: item.title,
        kind: item.kind,
        kindName: KIND_NAMES[item.kind] || item.kind,
        folderPath: item.folder ? folderGraph.displayPathFor(item.folder) : '',
        snippet: sliceSafeUTF16(String(item.summary || '').trim(), 0, 140).slice
      }))
    };
  }

  convertToDraft({ id } = {}, { markdownStore } = {}) {
    if (!markdownStore) throw new WorkbenchError(503, 'Writing workspace is unavailable.');
    const db = this.ensureDB();
    const item = db.prepare('SELECT * FROM library_items WHERE id = ? AND deleted_at IS NULL').get(String(id || ''));
    if (!item) throw new WorkbenchError(404, 'Library item not found.');
    const rawBody = String(item.body || '').trim();
    const cappedBody = rawBody.length > 120_000
      ? `${sliceSafeUTF16(rawBody, 0, 120_000).slice}\n\n...`
      : rawBody;
    let safeSourceURL = '';
    if (item.source_url) {
      try {
        const parsed = new URL(item.source_url);
        if (parsed.protocol === 'http:' || parsed.protocol === 'https:') safeSourceURL = parsed.href;
      } catch {}
    }
    const sourceFooter = safeSourceURL ? `\n\n---\n\n来源：[${item.title}](${safeSourceURL})\n` : '';
    const finalBody = cappedBody ? `${cappedBody}${sourceFooter}` : `${item.summary || ''}${sourceFooter}`;
    const created = markdownStore.create(item.title || '无标题草稿', randomUUID(), { localDraft: false });
    const tags = JSON.parse(item.tags_json || '[]');
    const savePayload = markdownStore.structured
      ? {
        id: created.id,
        version: created.version,
        title: item.title || created.title,
        summary: item.summary || '',
        tags,
        body: finalBody,
        siteDraft: true
      }
      : {
        id: created.id,
        version: created.version,
        body: `# ${item.title || created.title}\n\n${finalBody}`
      };
    const saved = markdownStore.save(savePayload);
    this.recordBacklink({
      siteID: markdownStore.siteID,
      articleID: saved.id,
      articleTitle: saved.title || item.title,
      documentID: item.id,
      revisionID: item.version,
      quotedExcerpt: sliceSafeUTF16(String(item.summary || rawBody).trim(), 0, 240).slice
    });
    return {
      id: saved.id,
      title: saved.title || item.title,
      version: saved.version
    };
  }

  completionCandidates(query = '') {
    const db = this.ensureDB();
    const q = String(query || '').trim();
    const notArchived = 'NOT EXISTS (SELECT 1 FROM library_archived_notes a WHERE a.item_id = library_items.id)';
    const rows = q
      ? db.prepare(`
        SELECT id, title, domain, source_url, version, summary
        FROM library_items
        WHERE deleted_at IS NULL AND ${notArchived} AND title != '' AND (title LIKE ? ESCAPE '\\' OR domain LIKE ? ESCAPE '\\')
        ORDER BY CASE WHEN LOWER(title) = LOWER(?) THEN 0 ELSE 1 END, updated_at DESC
        LIMIT 12
      `).all(`%${escapeLike(q)}%`, `%${escapeLike(q)}%`, q)
      : db.prepare(`
        SELECT id, title, domain, source_url, version, summary
        FROM library_items
        WHERE deleted_at IS NULL AND ${notArchived} AND title != ''
        ORDER BY updated_at DESC
        LIMIT 12
      `).all();
    return rows.map(r => ({
      id: r.id,
      title: r.title,
      sourceName: r.domain || '资料库',
      sourceURL: r.source_url || '',
      revisionID: r.version,
      excerpt: r.summary || ''
    }));
  }

  // --- .rpnotes v1 (docs/notes-interchange-v1.md) ---
  exportRPNotesPackage(targetDir, noteIDs = null) {
    const outDir = resolve(targetDir);
    const parent = dirname(outDir);
    if (outDir === parent) throw new WorkbenchError(400, 'Choose a note package output directory.');
    mkdirSync(parent, { recursive: true, mode: 0o700 });
    const work = mkdtempSync(join(parent, '.rpnotes-export-'));
    const staged = join(work, 'new');
    const backup = join(work, 'previous');
    const receipt = 'rpnotes-export:' + outDir;
    const checkPrevious = dir => {
      if (!readdirSync(dir).length) return;
      const expected = this.database.getState(receipt);
      const manifest = join(dir, 'manifest.json');
      const stat = lstatSync(manifest, { throwIfNoEntry: false });
      if (!expected || !stat?.isFile() || stat.size > 8 * 1024 * 1024 || sha256Hex(readFileSync(manifest)) !== expected) {
        throw new WorkbenchError(409, 'Choose an empty directory or an unchanged export from this library.');
      }
      this.readNotePackage(dir, { validateOnly: true });
    };
    let previousMoved = false;
    try {
      const count = libraryTransaction(this.ensureDB(), () => this.writeNotePackage(staged, noteIDs));
      this.readNotePackage(staged, { validateOnly: true });
      const previous = lstatSync(outDir, { throwIfNoEntry: false });
      if (previous) {
        if (!previous.isDirectory() || previous.isSymbolicLink()) throw new WorkbenchError(422, 'Output must be a note package directory.');
        checkPrevious(outDir);
        renameSync(outDir, backup);
        previousMoved = true;
        // Recheck the actual directory moved before it can be retired.
        const moved = lstatSync(backup);
        if (moved.dev !== previous.dev || moved.ino !== previous.ino || !moved.isDirectory()) {
          throw new WorkbenchError(409, 'Output directory changed during export.');
        }
        checkPrevious(backup);
      }
      const fingerprint = sha256Hex(readFileSync(join(staged, 'manifest.json')));
      renameSync(staged, outDir);
      this.database.setState(receipt, fingerprint);
      previousMoved = false;
      return { path: outDir, count };
    } catch (error) {
      if (previousMoved) {
        if (lstatSync(outDir, { throwIfNoEntry: false })) throw new Error(`Previous output retained at ${backup}`, { cause: error });
        renameSync(backup, outDir);
        previousMoved = false;
      }
      throw error;
    } finally {
      if (!previousMoved) rmSync(work, { recursive: true, force: true });
    }
  }

  writeNotePackage(outDir, noteIDs) {
    const db = this.ensureDB();
    mkdirSync(join(outDir, 'notes'), { recursive: true, mode: 0o700 });
    mkdirSync(join(outDir, 'attachments'), { mode: 0o700 });
    const selected = Array.isArray(noteIDs) && noteIDs.length ? new Set(noteIDs) : null;
    const rows = db.prepare(`
      SELECT library_items.*, archived.item_id AS archived FROM library_items
      LEFT JOIN library_archived_notes AS archived ON archived.item_id = library_items.id
      WHERE kind = 'note' AND deleted_at IS NULL ORDER BY updated_at DESC
    `).iterate();
    const attachments = db.prepare('SELECT * FROM library_note_attachments WHERE item_id = ? ORDER BY id');
    const manifestNotes = [];
    for (const row of rows) {
      if (selected && !selected.has(row.id)) continue;
      const noteID = UUID_RE.test(row.id) ? row.id.toLowerCase() : randomUUID();
      const bodyBytes = Buffer.from(row.body || '', 'utf8');
      const bodyPath = `notes/${noteID}.md`;
      writeFileSync(join(outDir, bodyPath), bodyBytes, { mode: 0o600 });
      const entry = {
        id: noteID,
        title: row.title || '',
        tags: JSON.parse(row.tags_json || '[]'),
        createdAt: row.created_at,
        updatedAt: row.updated_at,
        isArchived: Boolean(row.archived),
        bodyPath,
        bodySHA256: sha256Hex(bodyBytes),
        attachments: []
      };
      for (const attachment of attachments.iterate(row.id)) {
        if (!UUID_RE.test(attachment.id)) throw new WorkbenchError(422, 'Invalid stored attachment ID.');
        const path = `attachments/${noteID}/${attachment.id}`;
        mkdirSync(join(outDir, 'attachments', noteID), { recursive: true, mode: 0o700 });
        writeFileSync(join(outDir, path), attachment.data, { mode: 0o600 });
        entry.attachments.push({
          id: attachment.id, fileName: attachment.file_name, mimeType: attachment.mime_type,
          byteCount: attachment.data.byteLength, path, sha256: attachment.sha256
        });
      }
      if (row.source_url) {
        entry.sourceURL = row.source_url;
      }
      manifestNotes.push(entry);
    }
    const manifest = {
      format: 'com.repopress.notes',
      version: 1,
      createdAt: new Date().toISOString(),
      notes: manifestNotes
    };
    writeFileSync(join(outDir, 'manifest.json'), JSON.stringify(manifest, null, 2) + '\n', { mode: 0o600 });
    return manifestNotes.length;
  }

  readNotePackage(root, { validateOnly = false } = {}) {
    const rootStat = lstatSync(root);
    if (!rootStat.isDirectory() || rootStat.isSymbolicLink()) {
      throw new WorkbenchError(400, 'The .rpnotes package must be a directory.');
    }

    // Collect every file inside the package and reject symlinks or undeclared files (strict v1 spec!)
    const actualFiles = new Set();
    const attachmentDirs = new Set();
    const topDirectories = new Set();
    let packageBytes = 0;
    const walk = (dir, relPrefix) => {
      for (const name of readdirSync(dir)) {
        const full = join(dir, name);
        const st = lstatSync(full);
        if (st.isSymbolicLink()) throw new WorkbenchError(422, `Symbolic link rejected in .rpnotes package: ${name}`);
        const rel = relPrefix ? `${relPrefix}/${name}` : name;
        if (st.isDirectory()) {
          if (relPrefix === 'attachments' && UUID_RE.test(name)) attachmentDirs.add(name);
          else if (rel !== 'notes' && rel !== 'attachments') throw new WorkbenchError(422, `Undeclared directory: ${rel}`);
          if (!relPrefix) topDirectories.add(rel);
          walk(full, rel);
        }
        else if (st.isFile()) {
          packageBytes += st.size;
          if (packageBytes > MAX_PACKAGE_BYTES) throw new WorkbenchError(422, 'Note package exceeds 512 MiB.');
          actualFiles.add(rel);
        } else throw new WorkbenchError(422, `Unexpected file type: ${rel}`);
      }
    };
    walk(root, '');

    if (!topDirectories.has('notes')) throw new WorkbenchError(422, 'Missing notes directory.');
    if (!actualFiles.has('manifest.json')) {
      throw new WorkbenchError(422, 'Missing manifest.json in .rpnotes package.');
    }
    const readPart = (path, limit) => {
      const file = join(root, path);
      if (lstatSync(file).size > limit) throw new WorkbenchError(422, `File exceeds size limit: ${path}`);
      const bytes = readFileSync(file);
      if (bytes.length > limit) throw new WorkbenchError(422, `File exceeds size limit: ${path}`);
      return bytes;
    };
    const manifest = JSON.parse(readPart('manifest.json', 8 * 1024 * 1024).toString('utf8'));
    if (manifest?.format !== 'com.repopress.notes' || manifest?.version !== 1 || !Array.isArray(manifest.notes)) {
      throw new WorkbenchError(422, 'Unsupported .rpnotes manifest format or version.');
    }

    const declaredFiles = new Set(['manifest.json']);
    if (!packageDate(manifest.createdAt) || manifest.notes.length > 10_000) throw new WorkbenchError(422, 'Invalid package date or note count.');
    const seenIDs = new Set();
    const attachmentIDs = new Set();
    const validatedNotes = [];

    for (const entry of manifest.notes) {
      if (!entry || typeof entry.id !== 'string' || !UUID_RE.test(entry.id)) {
        throw new WorkbenchError(422, 'Invalid or missing note UUID in .rpnotes manifest.');
      }
      if (typeof entry.title !== 'string' || Buffer.byteLength(entry.title) > 8 * 1024 ||
          !Array.isArray(entry.tags) || entry.tags.length > 100 ||
          !entry.tags.every(t => typeof t === 'string' && Buffer.byteLength(t) <= 1024) ||
          typeof entry.isArchived !== 'boolean' || !Array.isArray(entry.attachments) || entry.attachments.length > 100 ||
          !packageDate(entry.createdAt) || !packageDate(entry.updatedAt)) {
        throw new WorkbenchError(422, 'Invalid note metadata in .rpnotes manifest.');
      }
      const id = entry.id.toLowerCase();
      if (seenIDs.has(id)) throw new WorkbenchError(422, `Duplicate note ID in .rpnotes manifest: ${id}`);
      seenIDs.add(id);

      const expectedBodyPath = `notes/${id}.md`;
      if (entry.bodyPath !== expectedBodyPath || !actualFiles.has(expectedBodyPath)) {
        throw new WorkbenchError(422, `Missing or invalid bodyPath for note ${id}.`);
      }
      declaredFiles.add(expectedBodyPath);

      const bodyBytes = readPart(expectedBodyPath, 8 * 1024 * 1024);
      if (sha256Hex(bodyBytes) !== String(entry.bodySHA256 || '').toLowerCase()) {
        throw new WorkbenchError(422, `SHA-256 checksum mismatch for note ${id}.`);
      }
      const bodyText = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(bodyBytes);

      const attachments = [];
      if (entry.attachments.length) attachmentDirs.delete(id);
      for (const att of entry.attachments) {
        const attachmentID = typeof att?.id === 'string' && att.id.toLowerCase();
        if (!attachmentID || !UUID_RE.test(attachmentID) || attachmentIDs.size >= 10_000 || attachmentIDs.has(attachmentID) ||
            att.path !== `attachments/${id}/${attachmentID}` || !actualFiles.has(att.path)) {
          throw new WorkbenchError(422, 'Invalid or repeated attachment in .rpnotes manifest.');
        }
        if (typeof att.fileName !== 'string' || !att.fileName || Buffer.byteLength(att.fileName) > 4096 ||
            typeof att.mimeType !== 'string' || !att.mimeType || Buffer.byteLength(att.mimeType) > 1024) {
          throw new WorkbenchError(422, 'Missing attachment metadata.');
        }
        const data = readPart(att.path, MAX_ATTACHMENT_BYTES);
        const sha256 = sha256Hex(data);
        if (att.byteCount !== data.length || sha256 !== String(att.sha256 || '').toLowerCase()) {
          throw new WorkbenchError(422, `Attachment size or SHA-256 mismatch: ${att.path}`);
        }
        if (!validateOnly) attachments.push({ id: attachmentID, fileName: att.fileName, mimeType: att.mimeType, sha256, data });
        declaredFiles.add(att.path);
        attachmentIDs.add(attachmentID);
      }

      if (entry.sourceURL !== undefined && entry.sourceURL !== null && entry.sourceURL !== '') {
        const url = URL.parse(entry.sourceURL);
        if (!url || !['https:', 'http:'].includes(url.protocol) || !url.hostname || url.username || url.password) {
          throw new WorkbenchError(422, `Invalid sourceURL for note ${id}.`);
        }
      }

      if (!validateOnly) validatedNotes.push({
        id,
        title: entry.title, tags: entry.tags,
        sourceURL: entry.sourceURL ? String(entry.sourceURL) : '',
        createdAt: entry.createdAt, updatedAt: entry.updatedAt, isArchived: entry.isArchived === true,
        attachments, body: bodyText
      });
    }

    if (attachmentDirs.size) throw new WorkbenchError(422, 'Undeclared attachment directory.');
    for (const rel of actualFiles) {
      if (!declaredFiles.has(rel)) {
        throw new WorkbenchError(422, `Undeclared file rejected in .rpnotes package: ${rel}`);
      }
    }

    return validatedNotes;
  }

  importRPNotesPackage(packageDir) {
    const db = this.ensureDB();
    const validatedNotes = this.readNotePackage(resolve(packageDir));
    return libraryTransaction(db, () => {
      let inserted = 0;
      let skipped = 0;
      let conflictsKeptAsCopy = 0;
      for (const note of validatedNotes) {
        const existing = db.prepare(`
          SELECT library_items.*, archived.item_id AS archived FROM library_items
          LEFT JOIN library_archived_notes AS archived ON archived.item_id = library_items.id WHERE library_items.id = ?
        `).get(note.id);
        const title = note.title;
        if (existing?.kind === 'note' && !existing.deleted_at && existing.body === note.body &&
            existing.title === title && existing.source_url === note.sourceURL &&
            JSON.stringify(note.tags) === existing.tags_json && Boolean(existing.archived) === note.isArchived &&
            sameNoteDate(existing.created_at, note.createdAt) && sameNoteDate(existing.updated_at, note.updatedAt)) {
          const stored = db.prepare('SELECT id, file_name, mime_type, sha256 FROM library_note_attachments WHERE item_id = ?').all(note.id);
          const byID = new Map(stored.map(row => [row.id, row]));
          if (stored.length === note.attachments.length && note.attachments.every(a => {
            const row = byID.get(a.id);
            return row?.sha256 === a.sha256 && row.file_name === a.fileName && row.mime_type === a.mimeType;
          })) {
            skipped++;
            continue;
          }
        }
        const saved = this.insertItem({
          ...note, kind: 'note', id: existing ? randomUUID() : note.id,
          title: existing ? `${title || '无标题笔记'} (导入副本)` : title
        }, { preserveTitle: true });
        if (note.isArchived) db.prepare('INSERT INTO library_archived_notes (item_id) VALUES (?)').run(saved.id);
        for (const a of note.attachments) {
          const taken = db.prepare('SELECT 1 FROM library_note_attachments WHERE id = ?').get(a.id);
          db.prepare('INSERT INTO library_note_attachments (id, item_id, file_name, mime_type, sha256, data) VALUES (?, ?, ?, ?, ?, ?)')
            .run(taken ? randomUUID() : a.id, saved.id, a.fileName, a.mimeType, a.sha256, a.data);
        }
        if (existing) conflictsKeptAsCopy++;
        else inserted++;
      }
      return { inserted, skipped, conflictsKeptAsCopy };
    });
  }

  getOriginalHTML({ id } = {}) {
    const db = this.ensureDB();
    const row = db.prepare('SELECT id, title, original_html, source_url FROM library_items WHERE id = ? AND deleted_at IS NULL')
      .get(String(id || ''));
    if (!row) throw new WorkbenchError(404, 'Library item not found.');
    if (!row.original_html) throw new WorkbenchError(404, 'No archived original HTML for this item.');
    return { id: row.id, title: row.title, sourceURL: row.source_url || '', html: row.original_html };
  }

  recleanWebpage({ id, version } = {}) {
    const db = this.ensureDB();
    const row = db.prepare('SELECT * FROM library_items WHERE id = ? AND deleted_at IS NULL').get(String(id || ''));
    if (!row) throw new WorkbenchError(404, 'Library item not found.');
    if (version && row.version !== version) throw new WorkbenchError(409, 'Library item changed.');
    if (!row.original_html) throw new WorkbenchError(400, 'No archived original HTML available to re-clean.');
    const extracted = extractReadableHTML(row.original_html, { baseURL: row.source_url || '' });
    const updated = this.updateBody(row.id, row.version, row.title, extracted.body, extracted.summary || row.summary);
    return this.formatDocument(updated, { includeReference: false });
  }

  exportRPNotesZip({ noteIDs = null } = {}) {
    const work = mkdtempSync(join(tmpdir(), 'repopress-rpnotes-zip-'));
    try {
      const pkgDir = join(work, 'export.rpnotes');
      const count = libraryTransaction(this.ensureDB(), () => this.writeNotePackage(pkgDir, noteIDs));
      this.readNotePackage(pkgDir, { validateOnly: true });
      const entries = [];
      let totalBytes = 0;
      const walk = (dir, prefix) => {
        for (const name of readdirSync(dir)) {
          const full = join(dir, name);
          const rel = prefix ? `${prefix}/${name}` : name;
          const st = lstatSync(full);
          if (st.isDirectory()) walk(full, rel);
          else if (st.isFile()) {
            totalBytes += st.size;
            if (st.size > WEB_NOTE_ZIP_LIMITS.maxEntryBytes || totalBytes > WEB_NOTE_ZIP_LIMITS.maxTotalBytes || entries.length >= WEB_NOTE_ZIP_LIMITS.maxEntries) {
              throw new WorkbenchError(413, 'Too many or too large notes for a web archive. Select fewer notes or export on the host.');
            }
            entries.push({ name: `export.rpnotes/${rel}`, data: readFileSync(full) });
          }
        }
      };
      walk(pkgDir, '');
      const zip = createZipBuffer(entries, WEB_NOTE_ZIP_LIMITS);
      if (zip.length > MAX_IMPORT_BYTES) throw new WorkbenchError(413, 'Web note archive exceeds 6 MiB. Select fewer notes or export on the host.');
      const stamp = new Date().toISOString().slice(0, 10);
      return {
        filename: `repopress-notes-${stamp}.rpnotes.zip`,
        mimeType: 'application/zip',
        count,
        bytes: zip.length,
        data: zip.toString('base64')
      };
    } finally {
      rmSync(work, { recursive: true, force: true });
    }
  }

  importRPNotesZipPreview({ data } = {}) {
    const cleaned = String(data || '').replace(/\s+/gu, '');
    if (!cleaned || !/^[A-Za-z0-9+/]*={0,2}$/u.test(cleaned)) {
      throw new WorkbenchError(400, 'Invalid base64 .rpnotes ZIP archive.');
    }
    const zipBuf = Buffer.from(cleaned, 'base64');
    if (!zipBuf.length || zipBuf.length > MAX_IMPORT_BYTES) {
      throw new WorkbenchError(413, 'ZIP archive must be nonempty and up to 6 MiB.');
    }
    const entries = extractZipEntries(zipBuf, WEB_NOTE_ZIP_LIMITS);
    // Support either flat manifest.json or single top-level *.rpnotes/ folder
    let stripPrefix = '';
    if (!entries.has('manifest.json')) {
      const topDirs = new Set([...entries.keys()].map(k => k.split('/')[0]));
      if (topDirs.size === 1) {
        const prefix = [...topDirs][0] + '/';
        if (entries.has(prefix + 'manifest.json')) stripPrefix = prefix;
      }
    }
    const work = mkdtempSync(join(tmpdir(), 'repopress-rpnotes-in-'));
    try {
      const pkgDir = join(work, 'pkg');
      mkdirSync(join(pkgDir, 'notes'), { recursive: true, mode: 0o700 });
      for (const [entryPath, buf] of entries) {
        if (stripPrefix && !entryPath.startsWith(stripPrefix)) {
          throw new WorkbenchError(422, `Undeclared file outside .rpnotes folder: ${entryPath}`);
        }
        const rel = stripPrefix ? entryPath.slice(stripPrefix.length) : entryPath;
        if (!rel || rel.startsWith('__MACOSX/')) continue;
        const target = join(pkgDir, rel);
        mkdirSync(dirname(target), { recursive: true, mode: 0o700 });
        writeFileSync(target, buf, { mode: 0o600 });
      }
      const validatedNotes = this.readNotePackage(pkgDir);
      const db = this.ensureDB();
      let newCount = 0;
      let identicalCount = 0;
      let conflictCount = 0;
      const previewStates = new Map();
      const conflictingTitles = [];
      const titles = [];
      for (const note of validatedNotes) {
        titles.push(note.title || '无标题笔记');
        const existing = db.prepare(`
          SELECT library_items.*, archived.item_id AS archived FROM library_items
          LEFT JOIN library_archived_notes AS archived ON archived.item_id = library_items.id WHERE library_items.id = ?
        `).get(note.id);
        if (!existing) {
          newCount++;
          continue;
        }
        const stored = db.prepare('SELECT id, file_name, mime_type, sha256 FROM library_note_attachments WHERE item_id = ?').all(note.id);
        previewStates.set(note.id, JSON.stringify([existing.version, existing.updated_at, existing.deleted_at, existing.archived, stored]));
        const byID = new Map(stored.map(row => [row.id, row]));
        const same = existing.kind === 'note' && !existing.deleted_at && existing.body === note.body &&
          existing.title === note.title && existing.source_url === note.sourceURL &&
          JSON.stringify(note.tags) === existing.tags_json && Boolean(existing.archived) === note.isArchived &&
          sameNoteDate(existing.created_at, note.createdAt) && sameNoteDate(existing.updated_at, note.updatedAt) &&
          stored.length === note.attachments.length && note.attachments.every(a => {
            const row = byID.get(a.id);
            return row?.sha256 === a.sha256 && row.file_name === a.fileName && row.mime_type === a.mimeType;
          });
        if (same) identicalCount++;
        else {
          conflictCount++;
          conflictingTitles.push(note.title || '无标题笔记');
        }
      }
      const ticket = randomUUID();
      pruneLibraryTicketMap(this._rpnotesTickets);
      this._rpnotesTickets.set(ticket, { notes: validatedNotes, previewStates, expiresAt: Date.now() + 10 * 60_000 });
      return {
        ticket,
        total: validatedNotes.length,
        newCount,
        identicalCount,
        conflictCount,
        conflictingTitles: conflictingTitles.slice(0, 20),
        titles: titles.slice(0, 20)
      };
    } finally {
      rmSync(work, { recursive: true, force: true });
    }
  }

  importRPNotesZipConfirm({ ticket, mode = 'copyWithNewID' } = {}) {
    if (!['copyWithNewID', 'rejectConflict', 'replaceExisting'].includes(mode)) {
      throw new WorkbenchError(400, 'Invalid import conflict resolution mode.');
    }
    const pending = this._rpnotesTickets.get(ticket);
    this._rpnotesTickets.delete(ticket);
    if (!pending || pending.expiresAt <= Date.now()) {
      throw new WorkbenchError(410, 'The .rpnotes import preview expired. Upload the archive again.');
    }
    const db = this.ensureDB();
    return libraryTransaction(db, () => {
      let inserted = 0;
      let skipped = 0;
      let replaced = 0;
      let conflictsKeptAsCopy = 0;
      for (const note of pending.notes) {
        const existing = db.prepare(`
          SELECT library_items.*, archived.item_id AS archived FROM library_items
          LEFT JOIN library_archived_notes AS archived ON archived.item_id = library_items.id WHERE library_items.id = ?
        `).get(note.id);
        const stored = existing ? db.prepare('SELECT id, file_name, mime_type, sha256 FROM library_note_attachments WHERE item_id = ?').all(note.id) : [];
        const currentState = existing && JSON.stringify([existing.version, existing.updated_at, existing.deleted_at, existing.archived, stored]);
        if (mode === 'replaceExisting' && currentState !== pending.previewStates.get(note.id)) {
          throw new WorkbenchError(409, 'Local note changed since preview. Preview the archive again before replacing.');
        }
        if (existing?.kind === 'note' && !existing.deleted_at && existing.body === note.body &&
            existing.title === note.title && existing.source_url === note.sourceURL &&
            JSON.stringify(note.tags) === existing.tags_json && Boolean(existing.archived) === note.isArchived &&
            sameNoteDate(existing.created_at, note.createdAt) && sameNoteDate(existing.updated_at, note.updatedAt)) {
          const byID = new Map(stored.map(row => [row.id, row]));
          if (stored.length === note.attachments.length && note.attachments.every(a => {
            const row = byID.get(a.id);
            return row?.sha256 === a.sha256 && row.file_name === a.fileName && row.mime_type === a.mimeType;
          })) {
            skipped++;
            continue;
          }
        }
        if (existing && mode === 'rejectConflict') {
          throw new WorkbenchError(409, `Import cancelled due to conflicting note: ${note.title || note.id}`);
        }
        if (existing && existing.kind === 'note' && !existing.deleted_at && mode === 'replaceExisting') {
          this.updateBody(existing.id, existing.version, note.title, note.body);
          let domain = '';
          try { domain = new URL(note.sourceURL).hostname; } catch {}
          const updated = db.prepare('UPDATE library_items SET tags_json = ?, source_url = ?, domain = ?, created_at = ?, updated_at = ? WHERE id = ? RETURNING *')
            .get(JSON.stringify(note.tags), note.sourceURL, domain, note.createdAt, note.updatedAt, existing.id);
          this.syncFTS(updated);
          if (note.isArchived) db.prepare('INSERT OR IGNORE INTO library_archived_notes (item_id) VALUES (?)').run(existing.id);
          else db.prepare('DELETE FROM library_archived_notes WHERE item_id = ?').run(existing.id);
          db.prepare('DELETE FROM library_note_attachments WHERE item_id = ?').run(existing.id);
          for (const a of note.attachments) {
            const taken = db.prepare('SELECT 1 FROM library_note_attachments WHERE id = ?').get(a.id);
            db.prepare('INSERT INTO library_note_attachments (id, item_id, file_name, mime_type, sha256, data) VALUES (?, ?, ?, ?, ?, ?)')
              .run(taken ? randomUUID() : a.id, existing.id, a.fileName, a.mimeType, a.sha256, a.data);
          }
          replaced++;
          continue;
        }
        const saved = this.insertItem({
          ...note, kind: 'note', id: existing ? randomUUID() : note.id,
          title: existing ? `${note.title || '无标题笔记'} (导入副本)` : note.title
        }, { preserveTitle: true });
        if (note.isArchived) db.prepare('INSERT OR IGNORE INTO library_archived_notes (item_id) VALUES (?)').run(saved.id);
        for (const a of note.attachments) {
          const taken = db.prepare('SELECT 1 FROM library_note_attachments WHERE id = ?').get(a.id);
          db.prepare('INSERT INTO library_note_attachments (id, item_id, file_name, mime_type, sha256, data) VALUES (?, ?, ?, ?, ?, ?)')
            .run(taken ? randomUUID() : a.id, saved.id, a.fileName, a.mimeType, a.sha256, a.data);
        }
        if (existing) conflictsKeptAsCopy++;
        else inserted++;
      }
      return { inserted, skipped, replaced, conflictsKeptAsCopy };
    });
  }

  contextForAI({ query = '', policy = 'off', maximumCitations = 6, maximumCharacters = 4800 } = {}) {
    const rawPolicy = String(policy || 'off').trim();
    const normalizedPolicy = rawPolicy === '' || rawPolicy === 'off'
      ? 'off'
      : (rawPolicy === 'auto' || rawPolicy === 'automatic'
        ? 'automatic'
        : (rawPolicy === 'pinnedOnly' || rawPolicy === 'core' ? 'pinnedOnly' : null));
    if (!normalizedPolicy) throw new WorkbenchError(400, 'Invalid knowledge policy.');
    if (normalizedPolicy === 'off') return { citations: [], promptText: '' };

    const db = this.ensureDB();
    const trimmedQuery = String(query || '').trim();
    if (!trimmedQuery && normalizedPolicy !== 'pinnedOnly') return { citations: [], promptText: '' };
    const limit = Math.max(1, Math.min(Number(maximumCitations) || 6, 10));
    const maxChars = Math.max(400, Math.min(Number(maximumCharacters) || 4800, 12000));
    const pinnedClause = normalizedPolicy === 'pinnedOnly' ? 'AND i.pinned = 1' : '';
    const activeGuard = `i.deleted_at IS NULL AND i.allow_remote_ai = 1 ${pinnedClause}
      AND NOT EXISTS (SELECT 1 FROM library_archived_notes a WHERE a.item_id = i.id)`;

    const byID = new Map();
    const addRows = rows => {
      for (const row of rows) {
        if (!byID.has(row.id)) byID.set(row.id, row);
      }
    };

    const ftsQuery = sanitizeFTSQuery(trimmedQuery);
    if (ftsQuery) {
      try {
        addRows(db.prepare(`
          SELECT i.id, i.title, i.summary, i.body, i.author, i.folder, i.source_url, i.pinned, i.updated_at
          FROM library_fts f
          JOIN library_items i ON i.id = f.id
          WHERE library_fts MATCH ? AND ${activeGuard}
          ORDER BY bm25(library_fts) ASC, i.pinned DESC, i.updated_at DESC
          LIMIT ?
        `).all(ftsQuery, limit * 3));
      } catch {
        // Fall through to substring matching when FTS syntax cannot parse query tokens.
      }
    }

    const searchTerms = [];
    const seenTerms = new Set();
    const pushTerm = term => {
      const cleaned = term.trim();
      if (cleaned.length < 2) return;
      const key = cleaned.toLowerCase();
      if (seenTerms.has(key)) return;
      seenTerms.add(key);
      searchTerms.push(cleaned);
    };
    for (const part of trimmedQuery.split(/[\s,，。！？；：、（）()【】\[\]"'“”‘’]+/u)) {
      if (!part) continue;
      pushTerm(part);
      if (/[\p{Script=Han}]/u.test(part) && part.length > 4) {
        for (let i = 0; i <= part.length - 2 && searchTerms.length < 16; i += 2) {
          pushTerm(part.slice(i, i + 2));
        }
      }
    }

    if (byID.size < limit && searchTerms.length) {
      const candidateRows = db.prepare(`
        SELECT i.id, i.title, i.summary, i.body, i.author, i.folder, i.source_url, i.pinned, i.updated_at
        FROM library_items i
        WHERE ${activeGuard}
        ORDER BY i.pinned DESC, i.updated_at DESC
        LIMIT 200
      `).all();
      const scored = [];
      for (const row of candidateRows) {
        if (byID.has(row.id)) continue;
        const haystack = `${row.title}\n${row.summary}\n${row.body}`.toLowerCase();
        let score = 0;
        for (const term of searchTerms) {
          const lower = term.toLowerCase();
          if (row.title.toLowerCase().includes(lower)) score += 3;
          else if (haystack.includes(lower)) score += 1;
        }
        if (score > 0) scored.push({ row, score: score + (row.pinned ? 0.5 : 0) });
      }
      scored.sort((a, b) => b.score - a.score || b.row.updated_at.localeCompare(a.row.updated_at));
      addRows(scored.slice(0, limit * 2).map(entry => entry.row));
    }

    if (byID.size === 0 && normalizedPolicy === 'pinnedOnly') {
      addRows(db.prepare(`
        SELECT i.id, i.title, i.summary, i.body, i.author, i.folder, i.source_url, i.pinned, i.updated_at
        FROM library_items i
        WHERE ${activeGuard}
        ORDER BY i.updated_at DESC
        LIMIT ?
      `).all(limit));
    }

    const extractExcerpt = (row, perCitationBudget) => {
      const source = String(row.body || row.summary || '').trim();
      if (!source) return '';
      if (source.length <= perCitationBudget) return source;
      const lower = source.toLowerCase();
      let hitPos = -1;
      for (const term of searchTerms) {
        const idx = lower.indexOf(term.toLowerCase());
        if (idx >= 0) { hitPos = idx; break; }
      }
      if (hitPos < 0) return sliceSafeUTF16(source, 0, perCitationBudget).slice + '…';
      const start = Math.max(0, hitPos - Math.floor(perCitationBudget / 3));
      const slice = sliceSafeUTF16(source, start, perCitationBudget).slice.trim();
      return (start > 0 ? '…' : '') + slice + (start + perCitationBudget < source.length ? '…' : '');
    };

    const citations = [];
    const promptBlocks = [];
    let usedChars = 0;
    for (const row of byID.values()) {
      if (citations.length >= limit) break;
      const remaining = maxChars - usedChars;
      if (remaining < 160) break;
      const citationID = `K${citations.length + 1}`;
      const authorText = String(row.author || '').trim() || '未记录';
      const locatorText = String(row.folder || '').trim() || '未记录';
      const header = `[${citationID}]\n标题：${row.title}\n作者：${authorText}\n位置：${locatorText}\n内容：`;
      const excerptBudget = Math.min(900, remaining - header.length - 4);
      if (excerptBudget < 60) break;
      const excerpt = extractExcerpt(row, excerptBudget);
      if (!excerpt) continue;
      let safeURL = '';
      if (row.source_url) {
        try {
          const parsed = new URL(row.source_url);
          if (parsed.protocol === 'http:' || parsed.protocol === 'https:') safeURL = parsed.href;
        } catch {}
      }
      citations.push({
        id: citationID,
        documentID: row.id,
        title: row.title,
        locator: String(row.folder || '').trim(),
        excerpt: sliceSafeUTF16(excerpt, 0, 320).slice,
        ...(safeURL ? { sourceURL: safeURL } : {})
      });
      const block = `${header}${excerpt}`;
      promptBlocks.push(block);
      usedChars += block.length + 2;
    }
    return { citations, promptText: promptBlocks.join('\n\n') };
  }
}
