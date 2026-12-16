import { historyKey, moveHistory, recycleLocator, rollbackTarget } from './article-history.mjs';
import { createHash, randomUUID } from 'node:crypto';
import {
  closeSync, constants, fchmodSync, fsyncSync, fstatSync, linkSync, lstatSync, mkdirSync, opendirSync,
  open, openSync, readFileSync, readSync, realpathSync, renameSync, unlinkSync, writeFileSync
} from 'node:fs';
import { createRequire } from 'node:module';
import { hostname } from 'node:os';
import { getSystemErrorName } from 'node:util';
import { basename, dirname, extname, join, resolve, sep } from 'node:path';
import { computeLineDiff, extractMarkdownImages, matchingArticles } from './editor-helpers.mjs';
import { WorkbenchError } from './errors.mjs';
import {
  buildArticleFrontMatter, buildSEO, parseMarkdownDocument, quickExtractTitle, serializeMarkdownDocument
} from './front-matter.mjs';

export { WorkbenchError };
export const maximumReplaceTargets = 200;
export const maximumMarkdownBytes = 1024 * 1024;
const maximumFiles = 1000;
const maximumDeferredHeaderBytes = 1024;
const rescanCompletion = Symbol('changed completion inventory');
const maximumCompletionCacheBytes = 2 * 1024 * 1024;
const maximumEntries = 5000;
const maximumDepth = 12;
const maximumSearchBytes = 16 * maximumMarkdownBytes;
const utf8 = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true });
const bom = '\uFEFF';
const UUID_RE = /^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$/u;

const BUILTIN_TEMPLATES = [
  { id: 'post', title: '标准文章', body: '## 引言\n\n\n## 正文\n\n\n## 总结\n\n' },
  { id: 'note', title: '简短笔记', body: '## 要点\n\n- \n' },
  { id: 'tutorial', title: '技术教程', body: '## 背景\n\n\n## 步骤\n\n1. \n\n## 验证\n\n' }
];

function conflict() {
  return new WorkbenchError(409, 'The file changed. Reopen it and compare your browser copy before saving.');
}

function changedRoot() {
  return new WorkbenchError(503, 'The content directory changed. Restart the workbench to confirm its location.');
}

function missing() {
  return new WorkbenchError(404, 'This Markdown file is no longer available.');
}

function digest(bytes) {
  return createHash('sha256').update(bytes).digest('hex');
}

function eligibleName(name) {
  return name.length > 0 && !name.startsWith('.') && !/[\\\x00-\x1f\x7f]/u.test(name);
}

function hasMarkdownExtension(name) {
  return extname(name).toLowerCase() === '.md';
}

export function fileID(relative) {
  return Buffer.from(relative).toString('base64url');
}

function relativePath(id) {
  if (typeof id !== 'string' || id.length > 4096 || !/^[\w-]+$/u.test(id)) throw missing();
  let path;
  try { path = utf8.decode(Buffer.from(id, 'base64url')); } catch { throw missing(); }
  const components = path.split('/');
  if (fileID(path) !== id || components.length > maximumDepth + 1 ||
      !components.every(eligibleName) || !hasMarkdownExtension(components.at(-1))) throw missing();
  return components;
}

function revision(info, bytes) {
  return digest(Buffer.concat([
    Buffer.from(`${info.dev}:${info.ino}:${info.mode}:${info.mtimeNs}:${info.ctimeNs}:`),
    bytes
  ]));
}

function unchanged(first, last) {
  return first.dev === last.dev && first.ino === last.ino && first.size === last.size &&
    first.mtimeNs === last.mtimeNs && first.ctimeNs === last.ctimeNs;
}

function completionStamp(info) {
  return `${info.dev}:${info.ino}:${info.mode}:${info.size}:${info.mtimeNs}:${info.ctimeNs}`;
}

// A literal fragment lies within the path or a single source field. Slashes, quotes
// and line breaks delimit fragments. Escapes and contextual Greek case require parsing.
function excludesLinkFragment(text, relative, fragment) {
  return !text.includes('\\') && !text.includes('Σ') && !relative.includes('Σ') &&
    !text.toLowerCase().includes(fragment) && !relative.toLowerCase().includes(fragment);
}

// Only the workbench installation supplies native code. An empty site or data
// directory needs no index or build artifacts of its own.
let readAttributeChunk;
function directoryAttributeReader() {
  if (process.platform !== 'darwin' || process.permission) return null;
  if (readAttributeChunk === undefined) {
    try {
      readAttributeChunk = createRequire(import.meta.url)(`./native/.build/${process.arch}/directory-attributes.node`);
    } catch (error) {
      if (!['MODULE_NOT_FOUND', 'ERR_DLOPEN_FAILED', 'ERR_DLOPEN_DISABLED'].includes(error.code)) throw error;
      readAttributeChunk = null;
    }
  }
  return readAttributeChunk;
}

function directoryAttributes(path, readChunk) {
  // readdir owns tie order. getattrlistbulk needs a separate directory cursor.
  let fd;
  try { fd = openSync(path, constants.O_RDONLY | constants.O_DIRECTORY | inventoryNoFollow); }
  catch { return null; }
  try {
    const entries = new Map();
    let count = 0;
    for (;;) {
      const chunk = readChunk(fd);
      if (!chunk) return null;
      const [names, words] = chunk;
      if (!names.length) return entries;
      count += names.length;
      if (count > maximumEntries) return null;
      names.forEach((name, i) => {
        // readdir decodes invalid UTF-8 as U+FFFD. Resolve ambiguous names by path.
        if (!hasMarkdownExtension(name) || name.includes('\uFFFD')) return;
        if (entries.has(name)) { entries.set(name, null); return; }
        const at = i * 7;
        const mtimeNs = BigInt.asIntN(64, words[at + 5]);
        entries.set(name, {
          words, at, dev: words[at], ino: words[at + 1], mode: words[at + 2], nlink: words[at + 3],
          size: words[at + 4], mtimeNs, ctimeNs: BigInt.asIntN(64, words[at + 6]), mtimeMs: mtimeNs / 1000000n
        });
      });
    }
  } finally { closeSync(fd); }
}

function newestFirst(first, second) {
  // Ordinary ISO dates have fixed-width ASCII digits. Keep the original collation for signed years.
  if (first === second) return 0;
  if (first.length === 24 && second.length === 24) return first < second ? 1 : -1;
  return second.localeCompare(first);
}

function compareTitles(first, second) {
  if (first === second) return 0;
  // In default US English collation, the primary weights for space, ASCII digits
  // and unaccented letters have this order. ICU resolves case-only ties and all
  // titles or locales outside this alphabet.
  if (globalThis.navigator?.language === 'en-US' &&
      !/[^ A-Za-z0-9]/u.test(first) && !/[^ A-Za-z0-9]/u.test(second)) {
    const left = first.toLowerCase();
    const right = second.toLowerCase();
    if (left !== right) return left < right ? -1 : 1;
  }
  return first.localeCompare(second);
}

function compareArticleRows(first, second) {
  return newestFirst(first.updatedAt, second.updatedAt) || compareTitles(first.title, second.title);
}

function markdownInfo(descriptor) {
  const info = fstatSync(descriptor, { bigint: true });
  if (!info.isFile() || info.nlink !== 1n || info.size > BigInt(maximumMarkdownBytes)) throw missing();
  return info;
}

function withReadableMarkdown(path, operation, noFollow = constants.O_NOFOLLOW) {
  const descriptor = openSync(path, constants.O_RDONLY | constants.O_NONBLOCK | noFollow);
  try {
    return operation(descriptor, markdownInfo(descriptor));
  } finally {
    closeSync(descriptor);
  }
}

function readCheckedPrefix(descriptor, info, bytes) {
  const count = Math.min(Number(info.size), bytes.length);
  let offset = 0;
  while (offset < count) {
    const received = readSync(descriptor, bytes, offset, count - offset, null);
    if (!received) throw conflict();
    offset += received;
  }
  if (!unchanged(info, fstatSync(descriptor, { bigint: true }))) throw conflict();
  return count;
}

function readFile(path, limit) {
  return withReadableMarkdown(path, (descriptor, info) => {
    const bytes = Buffer.alloc(Math.min(Number(info.size), limit));
    readCheckedPrefix(descriptor, info, bytes);
    return { bytes, info };
  });
}

function filesystemError(errno, syscall, path) {
  const code = getSystemErrorName(errno);
  return Object.assign(new Error(`${code}: ${syscall} '${path}'`), { code, errno, syscall, path });
}

// A timestamp group is ranked in inventory order, independently of open completion order.
function openHeaderBatch(files, parallel) {
  const flags = constants.O_RDONLY | constants.O_NONBLOCK | inventoryNoFollow;
  if (!parallel) return files.map(file => {
    try { return { file, descriptor: openSync(file.path, flags) }; }
    catch (error) { return { file, error }; }
  });
  const nativeOpen = directoryAttributeReader()?.openBatch;
  if (nativeOpen) {
    return nativeOpen(files.map(file => file.path)).then(results => files.map((file, i) => {
      const descriptor = results[i];
      if (descriptor >= 0) return { file, descriptor };
      return { file, error: filesystemError(descriptor, 'open', file.path) };
    }));
  }
  return new Promise(resolve => {
    const results = new Array(files.length);
    let pending = files.length;
    files.forEach((file, i) => open(file.path, flags, (error, descriptor) => {
      results[i] = { file, error, descriptor };
      if (--pending === 0) resolve(results);
    }));
  });
}

function openMissingHeaders(batch, parallel, minimumAsync = 4) {
  const missing = batch.filter(({ file }) => file.updatedAt === undefined).map(({ file }) => file);
  return openHeaderBatch(missing, parallel && missing.length >= minimumAsync);
}

// Preserve timestamp boundaries for ranking even when a descriptor batch spans them.
function* completionBatches(groups, capacity, lookAhead) {
  let batch = [];
  for (const { files, updatedAt } of groups) {
    for (let i = 0; i < files.length; i++) {
      batch.push({ file: files[i], updatedAt, endsGroup: i === files.length - 1 });
      if (batch.length === capacity) {
        yield batch;
        batch = [];
      }
    }
    if (!lookAhead && batch.length) {
      yield batch;
      batch = [];
    }
  }
  if (batch.length) yield batch;
}

function closeHeaders(headers) {
  for (const { descriptor, error } of headers) if (!error) closeSync(descriptor);
}

function skipChangedFile(error) {
  if (error.status !== 404 && error.status !== 409 && !['ENOENT', 'ENOTDIR', 'ELOOP'].includes(error.code)) throw error;
}

function visibleBody(bytes) {
  let text;
  try { text = utf8.decode(bytes); } catch {
    throw new WorkbenchError(422, 'Only valid UTF-8 Markdown can be edited.');
  }
  return text.replace(/^\uFEFF/u, '').replace(/\r\n?/gu, '\n');
}

function encodedEdit(original, body) {
  const old = utf8.decode(original);
  const oldBreaks = old.match(/\r\n|\n|\r/gu) ?? [];
  const style = new Set(oldBreaks);
  if (style.size > 1) {
    throw new WorkbenchError(422, 'This file mixes line endings. Normalize it in a text editor before saving.');
  }
  const ending = oldBreaks[0] ?? '\n';
  const prefix = old.startsWith(bom) ? bom : '';
  return Buffer.from(prefix + body.replace(/\r\n?|\n/gu, ending));
}

function writeFileAtomically(path, bytes, { previous, mode, parentDescriptor }) {
  const directory = dirname(path);
  const temporary = join(directory, `.repopress-${randomUUID()}.tmp`);
  const descriptor = openSync(temporary, 'wx', mode !== undefined ? 0o600 : 0o644);
  try {
    try {
      writeFileSync(descriptor, bytes);
      if (mode !== undefined) fchmodSync(descriptor, Number(mode & 0o777n));
      fsyncSync(descriptor);
    } finally {
      closeSync(descriptor);
    }
    if (previous) {
      const latest = readFile(path, maximumMarkdownBytes);
      if (revision(latest.info, latest.bytes) !== previous) throw conflict();
      renameSync(temporary, path);
    } else {
      linkSync(temporary, path);
    }
  } finally {
    try { unlinkSync(temporary); } catch (error) { if (error.code !== 'ENOENT') throw error; }
  }
  if (parentDescriptor !== undefined) {
    fsyncSync(parentDescriptor);
  } else {
    const parent = openSync(directory, directoryOpenFlags);
    try { fsyncSync(parent); } finally { closeSync(parent); }
  }
}

const directoryOpenFlags = constants.O_RDONLY | constants.O_DIRECTORY | constants.O_NOFOLLOW;
const usesDescriptorPaths = process.platform === 'linux';
// Darwin's <sys/fcntl.h> defines O_NOFOLLOW_ANY for an open that rejects symlinks in every component.
const inventoryNoFollow = process.platform === 'darwin' ? 0x20000000 : constants.O_NOFOLLOW;

function withOpenDirectory(path, operation) {
  const descriptor = openSync(path, directoryOpenFlags);
  try {
    return operation(`/proc/self/fd/${descriptor}`, descriptor);
  } finally {
    closeSync(descriptor);
  }
}

function slugifySegment(value) {
  return String(value || '')
    .normalize('NFKD')
    .toLowerCase()
    .replace(/[^a-z0-9-]+/gu, '-')
    .replace(/-+/gu, '-')
    .replace(/^-|-$/gu, '')
    .slice(0, 64) || 'article';
}

function routeForFile(relative, slug) {
  const slash = relative.lastIndexOf('/');
  const folder = relative.slice(0, slash + 1);
  const stem = relative.slice(slash + 1, -3); // All callers have a validated .md path.
  const custom = slug?.trim();
  const leaf = custom ? custom.replace(/^\/+|\/+$/gu, '') : (stem === 'index' ? '' : stem);
  return '/' + (leaf ? folder + leaf : folder.slice(0, -1));
}

function isLocalDraftID(id) {
  return typeof id === 'string' && /^local:[0-9a-f-]{36}$/u.test(id);
}

// Textareas use LF and UTF-16 offsets, including on hosts that store CRLF files.
function validWritingCaret(body, caret) {
  if (!Number.isSafeInteger(caret) || caret < 0) return false;
  const text = body.replace(/\r\n?/gu, '\n');
  return caret <= text.length && !(text.charCodeAt(caret) >= 0xdc00 && text.charCodeAt(caret) <= 0xdfff);
}

function localDraftVersion(row) {
  return digest(Buffer.from(JSON.stringify([
    row.title, row.summary, row.slug, row.date, row.tags_json, row.categories_json,
    row.authors_json, row.cover_attachment_id, row.body, row.updated_at
  ])));
}

function sanitizeStringArray(value, previous = []) {
  if (!Array.isArray(value) || value.some(item => typeof item !== 'string')) {
    throw new WorkbenchError(422, '标签、分类和作者必须是文本列表。');
  }
  // Existing sites can exceed the creation limit. A body-only save must
  // preserve the original order, spelling and even leading whitespace.
  if (value.length === previous.length && value.every((item, i) => item === previous[i])) return previous;
  const next = value.map(item => item.trim()).filter(Boolean);
  if (next.length > 64 && next.length >= previous.length) {
    throw new WorkbenchError(422, '标签、分类和作者每项最多 64 个。请减少条目后再保存。');
  }
  return next;
}

function validateTextValue(value, label, maxLen = 4096) {
  if (value === undefined || value === null) return '';
  if (typeof value !== 'string' || !value.isWellFormed() || value.includes('\0') || value.length > maxLen) {
    throw new WorkbenchError(400, `${label} is invalid.`);
  }
  return value;
}

const snapshotLabels = {
  title: '标题', summary: '摘要', slug: '网址别名', date: '日期', tags: '标签',
  categories: '分类', authors: '作者', coverAttachmentID: '封面', isPrivate: '私密状态', siteDraft: '草稿状态'
};

// Historical snapshots use NULL for fields not captured by that version.
function computeBodyHunks(currentBody, restoredBody) {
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

function applySelectedBodyHunks(currentBody, restoredBody, selectedIndices) {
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

function snapshotMetadata(snap) {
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

export class MarkdownStore {
  #completionIndex = new Map();
  #publicationHashes = new Map();
  #usedCompletionIndex = false;

  constructor(contentDirectory, siteName, options = {}) {
    this.root = realpathSync(resolve(contentDirectory));
    const info = lstatSync(this.root, { bigint: true });
    if (!info.isDirectory()) throw new Error('The content path must be an existing directory.');
    this.rootIdentity = { dev: info.dev, ino: info.ino };
    this.siteName = siteName ?? basename(this.root);
    this.recoveryScope = digest(JSON.stringify([
      'RepoPress standalone', hostname(), this.root, String(info.dev), String(info.ino)
    ]));
    const scope = this.recoveryScope;
    this.siteID = options.siteID || `${scope.slice(0, 8)}-${scope.slice(8, 12)}-4${scope.slice(13, 16)}-8${scope.slice(17, 20)}-${scope.slice(20, 32)}`;
    this.siteUrl = options.siteUrl || '';
    this.frontMatterFormat = options.frontMatterFormat || 'yaml';
    this.structured = Boolean(options.structured);
    this.database = options.database || null;
    this.ssg = options.ssg || 'plain';
    this.repoPath = options.repoPath || null;
    this.mediaStore = options.mediaStore || null;
  }

  setMediaStore(mediaStore) {
    this.mediaStore = mediaStore || null;
  }

  collectArticleAttachments(relative, figures, coverAttachmentID) {
    const attachments = [];
    const seen = new Set();
    const resolvedPaths = new Set();
    const addEntry = (rawRef, alt = '', caption = '') => {
      const ref = String(rawRef || '').trim();
      if (!ref || /^[a-z][a-z0-9+.-]*:|^\/\//iu.test(ref)) return;
      const cleanRef = ref.split('#')[0].split('?')[0];
      if (!cleanRef || seen.has(cleanRef)) return;
      const resolved = this.mediaStore ? this.mediaStore.resolveImageReference(cleanRef, relative) : null;
      if (resolved && resolvedPaths.has(resolved)) return;
      if (resolved) resolvedPaths.add(resolved);
      seen.add(cleanRef);
      attachments.push({
        id: cleanRef,
        fileName: basename(resolved || cleanRef),
        relativePath: cleanRef,
        repositoryPath: resolved || '',
        alt: alt || '',
        caption: caption || ''
      });
    };
    for (const fig of figures) addEntry(fig.source, fig.alt, fig.caption);
    if (coverAttachmentID) addEntry(coverAttachmentID);
    const leaf = basename(relative).toLowerCase();
    if (leaf === 'index.md' || leaf === '_index.md') {
      try {
        const bundleDir = dirname(join(this.root, relative));
        const handle = opendirSync(bundleDir);
        try {
          let scanned = 0;
          for (let entry = handle.readSync(); entry && ++scanned <= maximumEntries; entry = handle.readSync()) {
            if (!eligibleName(entry.name) || !entry.isFile()) continue;
            const ext = extname(entry.name).toLowerCase();
            if (!['.png', '.jpg', '.jpeg', '.webp', '.svg', '.heic', '.heif', '.avif'].includes(ext)) continue;
            const name = encodeURIComponent(entry.name).replace(/[()]/gu, c => c === '(' ? '%28' : '%29');
            addEntry(`./${name}`);
          }
        } finally {
          handle.closeSync();
        }
      } catch {}
    }
    return attachments;
  }

  #verifyRootIdentity(current) {
    if (!current.isDirectory() || current.dev !== this.rootIdentity.dev || current.ino !== this.rootIdentity.ino) {
      throw changedRoot();
    }
  }

  checkRoot() {
    this.#verifyRootIdentity(lstatSync(this.root, { bigint: true }));
    if (realpathSync(this.root) !== this.root) throw changedRoot();
  }

  withRoot(operation) {
    this.checkRoot();
    if (!usesDescriptorPaths) return operation(this.root);
    return withOpenDirectory(this.root, (path, descriptor) => {
      this.#verifyRootIdentity(fstatSync(descriptor, { bigint: true }));
      return operation(path, descriptor);
    });
  }

  checkNewArticle(relative, content) {
    if (Buffer.byteLength(content) > maximumMarkdownBytes) {
      throw new WorkbenchError(413, 'The Markdown file exceeds 1 MiB including front matter.');
    }
    const paths = this.paths();
    if (paths.length >= maximumFiles && !paths.includes(relative)) {
      throw new WorkbenchError(413, 'Article capacity reached. Move articles before adding more.');
    }
  }

  paths() {
    const files = [];
    this.withRoot(root => this.#forEachMarkdownFile(root, relative => files.push(relative)));
    return files;
  }

  #forEachMarkdownFile(root, visit, readChunk) {

    let visited = 0;
    const walk = (directoryPath, relative, depth) => {
      const prefix = directoryPath.endsWith(sep) ? directoryPath : directoryPath + sep;
      const directory = opendirSync(directoryPath, { bufferSize: 128 });
      let attributes;
      try {
        for (let entry = directory.readSync(); entry; entry = directory.readSync()) {
          if (++visited > maximumEntries) {
            throw new WorkbenchError(413, 'This directory is too large. Choose a smaller article directory.');
          }
          if (!eligibleName(entry.name)) continue;
          const path = relative ? `${relative}/${entry.name}` : entry.name;
          if (path.length > 1024 && Buffer.byteLength(path) > 3072) continue; // At most three UTF-8 bytes per UTF-16 unit.
          if (entry.isDirectory() && depth < maximumDepth) {
            const childPath = prefix + entry.name;
            if (usesDescriptorPaths) {
              try {
                withOpenDirectory(childPath, anchored => walk(anchored, path, depth + 1));
              } catch (error) {
                if (!['ENOENT', 'ENOTDIR', 'ELOOP'].includes(error.code)) throw error;
              }
            } else if (lstatSync(childPath, { throwIfNoEntry: false })?.isDirectory()) {
              walk(childPath, path, depth + 1);
            }
          } else if (entry.isFile() && hasMarkdownExtension(entry.name)) {
            if (readChunk && attributes === undefined) attributes = directoryAttributes(directoryPath, readChunk);
            visit(path, prefix + entry.name, attributes?.get(entry.name));
          }
        }
      } finally {
        directory.closeSync();
      }
    };
    walk(root, '', 0);
  }

  withFile(id, operation, { createParents = false } = {}) {
    const components = relativePath(id);
    try {
      return this.withRoot((root, fd) => this.#withFileAtRoot(root, fd, components, operation, createParents));
    } catch (error) {
      if (['ENOENT', 'ENOTDIR', 'ELOOP'].includes(error.code)) throw missing();
      throw error;
    }
  }

  #withFileAtRoot(root, fd, components, operation, createParents = false) {
    const relative = components.join('/');
    const walk = (parent, descriptor, index) => {
      const path = join(parent, components[index]);
      if (index === components.length - 1) return operation(path, relative, descriptor);
      if (createParents) {
        try { lstatSync(path); } catch (err) { if (err.code === 'ENOENT') mkdirSync(path); else throw err; }
      }
      if (usesDescriptorPaths) {
        return withOpenDirectory(path, (child, fd) => walk(child, fd, index + 1));
      }
      if (!lstatSync(path).isDirectory()) throw missing();
      return walk(path, undefined, index + 1);
    };
    return walk(root, fd, 0);
  }

  read(id, limit = maximumMarkdownBytes) {
    return this.withFile(id, (path, relative) => ({ relative, ...readFile(path, limit) }));
  }

  parseFile(file) {
    const raw = visibleBody(file.bytes);
    return parseMarkdownDocument(raw, file.relative, {
      defaultFormat: this.frontMatterFormat,
      structured: this.structured
    });
  }

  row(file, id, bodyText, groupDate) {
    const folder = file.relative.includes('/') ? file.relative.slice(0, file.relative.lastIndexOf('/')) : '';
    const updatedAt = groupDate ?? new Date(Number(file.info.mtimeMs)).toISOString();
    if (!this.structured) {
      return {
        id,
        title: quickExtractTitle(bodyText, basename(file.relative, extname(file.relative))),
        summary: '',
        folder,
        updatedAt
      };
    }
    if (bodyText.charCodeAt(0) === 0xfeff) bodyText = bodyText.slice(1);
    if (bodyText.includes('\r')) bodyText = bodyText.replace(/\r\n?/gu, '\n');
    const parsed = parseMarkdownDocument(bodyText, file.relative, {
      defaultFormat: this.frontMatterFormat,
      structured: true,
      metadataOnly: true,
      linkOnly: groupDate !== undefined
    });
    const route = routeForFile(file.relative, parsed.meta.slug);
    if (groupDate) return { id, title: parsed.meta.title, route, folder, updatedAt };
    return {
      id,
      title: parsed.meta.title,
      summary: parsed.meta.summary,
      folder,
      route,
      date: parsed.meta.date || '',
      updatedAt,
      siteDraft: parsed.structured ? parsed.meta.siteDraft : undefined,
      isPrivate: Boolean(parsed.meta.isPrivate),
      localDraft: false,
      tags: parsed.meta.tags,
      categories: parsed.meta.categories
    };
  }

  localDraftRow(row) {
    const tags = JSON.parse(row.tags_json || '[]');
    const categories = JSON.parse(row.categories_json || '[]');
    return {
      id: row.id,
      title: row.title,
      summary: row.summary || '',
      folder: '',
      route: '',
      date: row.date || '',
      updatedAt: row.updated_at,
      siteDraft: undefined,
      localDraft: true,
      tags,
      categories
    };
  }

  localDraftDocument(row) {
    const tags = JSON.parse(row.tags_json || '[]');
    const categories = JSON.parse(row.categories_json || '[]');
    const authors = JSON.parse(row.authors_json || '[]');
    const meta = {
      title: row.title,
      summary: row.summary || '',
      slug: row.slug ?? '',
      date: row.date || '',
      tags,
      categories,
      authors,
      coverAttachmentID: row.cover_attachment_id || '',
      siteDraft: undefined
    };
    return {
      id: row.id,
      title: meta.title,
      summary: meta.summary,
      slug: meta.slug,
      date: meta.date,
      tags,
      categories,
      authors,
      coverAttachmentID: meta.coverAttachmentID,
      siteDraft: undefined,
      isLocalDraft: true,
      localDraft: true,
      folder: '',
      route: '',
      updatedAt: row.updated_at,
      body: row.body,
      version: row.version,
      filePending: false,
      attachments: [],
      figures: [],
      seo: buildSEO(meta, row.body, '', this.siteUrl)
    };
  }

  localDraftCount() {
    if (!this.database) return 0;
    const row = this.database.db.prepare('SELECT COUNT(*) AS count FROM local_drafts WHERE site_id = ?').get(this.siteID);
    return Number(row?.count || 0);
  }

  // Only the explicit browser save route advances the marker, never batch edits
  // or history restores. A failed checkpoint must not turn a saved file into a retry.
  recordWritingHandoff(saved, caret, deviceID, deviceName) {
    if (!this.database || saved.isPrivate || saved.sourceOnly || !validWritingCaret(saved.body, caret)) return;
    try {
      this.database.setState(`writing-handoff:${this.siteID}`, JSON.stringify({
        scope: this.recoveryScope, id: saved.id, version: saved.version, caret,
        savedAt: new Date().toISOString(), deviceID, deviceName
      }));
    } catch { /* The next successful save can refresh this optional hint. */ }
  }

  writingHandoff(drafts) {
    if (!this.database) return;
    try {
      const raw = this.database.getState(`writing-handoff:${this.siteID}`);
      if (!raw) return;
      const { scope, id, version, caret, savedAt, deviceID, deviceName } = JSON.parse(raw);
      if (scope !== this.recoveryScope || typeof deviceName !== 'string' || deviceName.length > 40 ||
          typeof deviceID !== 'string' || !/^[0-9A-F]{8}$/u.test(deviceID) ||
          typeof savedAt !== 'string' || !Number.isFinite(Date.parse(savedAt))) return;
      const item = drafts.find(draft => draft.id === id);
      if (!item || item.isPrivate) return;
      // List rows only contain a header prefix. Recheck the full source and
      // revision for this one article, without loading media or running SEO.
      let body;
      if (item.localDraft) {
        const row = this.database.db.prepare(
          'SELECT body, version FROM local_drafts WHERE id = ? AND site_id = ?'
        ).get(id, this.siteID);
        if (!row || row.version !== version) return;
        body = row.body;
      } else {
        const file = this.read(id);
        if (revision(file.info, file.bytes) !== version) return;
        const parsed = this.parseFile(file);
        if (!parsed.structured || parsed.meta.isPrivate) return;
        body = parsed.body;
      }
      if (validWritingCaret(body, caret)) return { id, version, caret, savedAt, deviceID, deviceName };
    } catch { /* A stale or unreadable checkpoint must not prevent listing articles. */ }
  }

  get #headerLimit() { return this.structured ? 16384 : 8192; }

  // Increment the snapshot version when title or route extraction semantics change.
  get #completionCacheKey() { return `completion-headers:${this.siteID}`; }

  #savedCompletionHeaders() {
    if (this.#usedCompletionIndex || !this.structured || !this.database?.persistent) return;
    try {
      const raw = this.database.getState(this.#completionCacheKey);
      if (!raw || raw.length > maximumCompletionCacheBytes) return;
      const saved = JSON.parse(raw);
      if (saved.version === 1 && saved.root === this.recoveryScope && saved.format === this.frontMatterFormat &&
          Array.isArray(saved.entries) && saved.entries.length <= maximumFiles) return new Map(saved.entries);
    } catch { /* A cache miss falls back to checked Markdown reads. */ }
  }

  checkpointCompletionIndex() {
    if (!this.#usedCompletionIndex || !this.structured || !this.database?.persistent) return;
    try {
      const entries = [];
      let bytes = 256; // Envelope and separators.
      for (const [relative, row] of this.#completionIndex) {
        if (row.deferredText !== undefined) this.#parseCompletionHeader(row, row.deferredText);
        const entry = [relative, [completionStamp(row.info), row.title, row.route]];
        bytes += Buffer.byteLength(JSON.stringify(entry)) + 1;
        if (bytes > maximumCompletionCacheBytes) break;
        entries.push(entry);
      }
      this.database.setState(this.#completionCacheKey, entries.length ? JSON.stringify({
        version: 1, root: this.recoveryScope, format: this.frontMatterFormat, entries
      }) : null);
    } catch { /* An optional checkpoint must not prevent the database from closing. */ }
  }

  // List reads normally stop at the metadata prefix. Compare the entire file
  // with Git's blob ID and reuse the digest only while its fingerprint matches.
  #writingState(id, file, siteDraft, publication) {
    if (typeof siteDraft !== 'boolean') return {};
    if (siteDraft) return { publicationStage: 'draft' };
    if (!publication) return {};
    const expected = publication.blobs.get(id);
    if (!expected) return { articleState: 'ready', publicationStage: 'ready' };
    const stamp = completionStamp(file.info);
    let cached = this.#publicationHashes.get(id);
    if (cached?.stamp !== stamp || cached.hash.length !== expected.length) {
      const full = file.bytes.length === Number(file.info.size) ? file : this.read(id);
      if (!unchanged(file.info, full.info)) throw conflict();
      const hash = createHash(expected.length === 64 ? 'sha256' : 'sha1')
        .update('blob ' + full.bytes.length + '\0').update(full.bytes).digest('hex');
      cached = { stamp, hash };
      this.#publicationHashes.set(id, cached);
    }
    if (cached.hash !== expected) return { articleState: 'ready', publicationStage: 'pendingChanges' };
    return { articleState: 'pushed', publicationStage: publication.deployed ? 'deployed' : 'pushed' };
  }

  reviewStamp(id) {
    const file = this.#completionIndex.get(Buffer.from(id, 'base64url').toString('utf8'));
    return file && completionStamp(file.info);
  }

  #readArticleRow(relative, index, publication) {
    const id = fileID(relative);
    let file = this.read(id, this.#headerLimit);
    let item = this.row(file, id, file.bytes.toString('utf8'));
    // A prefix can end before the closing front matter fence.
    if (this.structured && item.siteDraft === undefined && file.bytes.length < Number(file.info.size)) {
      file = this.read(id);
      item = this.row(file, id, file.bytes.toString('utf8'));
    }
    if (publication) Object.assign(item, this.#writingState(id, file, item.siteDraft, publication));
    const { title, route, folder, updatedAt } = item;
    index.set(relative, { relative, info: file.info, title, route, folder, updatedAt });
    return item;
  }

  #parseCompletionHeader(file, text) {
    const row = this.row(file, undefined, text, file.updatedAt);
    file.title = row.title;
    file.route = row.route;
    file.folder = row.folder;
    file.deferredText = undefined;
    file.excludedFragment = undefined;
  }

  #cacheCompletionHeader(descriptor, info, file, index, updatedAt, scratch, fragment) {
    if (!unchanged(file.info, info)) throw conflict();
    const length = readCheckedPrefix(descriptor, info, scratch);
    file.info = info;
    this.#storeCompletionHeader(file, index, updatedAt, scratch, length, fragment);
  }

  #storeCompletionHeader(file, index, updatedAt, scratch, length, fragment) {
    const text = scratch.toString('utf8', 0, length);
    file.updatedAt = updatedAt;
    file.path = undefined;
    if (fragment && length <= maximumDeferredHeaderBytes && excludesLinkFragment(text, file.relative, fragment)) {
      file.deferredText = text;
      file.excludedFragment = fragment;
    } else {
      this.#parseCompletionHeader(file, text);
    }
    index.set(file.relative, file);
  }

  #readCompletionHeader(root, fd, file, index, updatedAt, scratch, fragment, pinned) {
    const load = (descriptor, info) => this.#cacheCompletionHeader(descriptor, info, file, index, updatedAt, scratch, fragment);
    if (pinned) {
      if (pinned.error) throw pinned.error;
      const info = file.info;
      const readHeader = info.words && directoryAttributeReader()?.readHeader;
      if (readHeader) {
        const length = readHeader(pinned.descriptor, info.words, info.at, scratch);
        if (length === null) throw conflict();
        if (length < 0) throw filesystemError(length, 'read', file.path);
        info.words = undefined; // Keep the fingerprint, release the bulk chunk from the index.
        this.#storeCompletionHeader(file, index, updatedAt, scratch, length, fragment);
      } else {
        load(pinned.descriptor, markdownInfo(pinned.descriptor));
      }
    } else if (process.platform === 'darwin') {
      // The batch exhausted the descriptor budget. Open and verify one file at a time.
      withReadableMarkdown(file.path, (descriptor, info) => {
        this.#verifyRootIdentity(lstatSync(root, { bigint: true }));
        load(descriptor, info);
      }, inventoryNoFollow);
    } else if (usesDescriptorPaths) {
      this.#withFileAtRoot(root, fd, file.relative.split('/'), path => withReadableMarkdown(path, load));
    } else {
      this.#readArticleRow(file.relative, index);
      Object.assign(file, index.get(file.relative));
    }
  }

  *#rankedCompletionRows(root, fd, lowercaseQuery, parallel, limit, readChunk) {
    const next = new Map();
    const inventory = [];
    const fragment = typeof lowercaseQuery === 'string' && lowercaseQuery.length <= 128 && lowercaseQuery.isWellFormed()
      ? /[^/'"\\\r\n]+/u.exec(lowercaseQuery)?.[0]
      : undefined;
    let needsHeaders = false;
    const saved = this.#savedCompletionHeaders();
    const lookAhead = parallel && process.platform === 'darwin' && Boolean(fragment) && !this.#usedCompletionIndex && !saved;
    this.#forEachMarkdownFile(root, (relative, path, attributes) => {
      const info = attributes ?? lstatSync(path, { bigint: true, throwIfNoEntry: false });
      if ((!attributes && !info?.isFile()) || info.nlink !== 1n || info.size > BigInt(maximumMarkdownBytes)) return;
      let row = this.#completionIndex.get(relative);
      if (row && (info.mode !== row.info.mode || !unchanged(info, row.info))) row = undefined;
      if (!row && saved) {
        const header = saved.get(relative);
        if (Array.isArray(header) && header[0] === completionStamp(info) &&
            typeof header[1] === 'string' && typeof header[2] === 'string') {
          if (attributes) attributes.words = undefined;
          row = {
            relative, info, title: header[1], route: header[2],
            folder: relative.slice(0, Math.max(0, relative.lastIndexOf('/'))),
            updatedAt: new Date(Number(info.mtimeMs)).toISOString()
          };
        }
      }
      if (row) next.set(relative, row);
      if (!row || (row.deferredText !== undefined && row.excludedFragment !== fragment)) needsHeaders = true;
      inventory.push(row ?? { relative, info, path });
    }, readChunk);
    this.#completionIndex = next;
    this.#usedCompletionIndex = true;
    if (!needsHeaders) {
      yield* Array.from(matchingArticles(next.values(), lowercaseQuery)).sort(compareArticleRows);
      return;
    }
    // Complete the inventory (including its limits) before reading headers. Millisecond
    // ties must be ranked together by title, with directory order breaking exact ties.
    const groups = Map.groupBy(inventory, file => file.info.mtimeMs);
    const orderedGroups = Array.from(groups, ([time, files]) => ({
      updatedAt: new Date(Number(time)).toISOString(), files
    })).sort((a, b) => newestFirst(a.updatedAt, b.updatedAt));
    let remaining = parallel ? limit : Infinity;
    let firstUnread = 0;
    if (next.size) {
      for (const { files } of orderedGroups) {
        if (files.some(file => file.updatedAt === undefined ||
            (file.deferredText !== undefined && file.excludedFragment !== fragment))) break;
        const rows = Array.from(matchingArticles(files, lowercaseQuery)).sort((a, b) => compareTitles(a.title, b.title));
        yield* rows;
        remaining -= rows.length;
        if (remaining <= 0) return;
        firstUnread++;
      }
    }
    const scratch = Buffer.allocUnsafe(this.#headerLimit);
    const pending = firstUnread ? orderedGroups.slice(firstUnread) : orderedGroups;
    const batches = completionBatches(pending, parallel ? 24 : 32, lookAhead);
    let group = [];
    yield* this.#rankOpenedBatches(root, batches, parallel, lookAhead, remaining, (batch, opened, needed) => {
      const output = [];
      let nextHeader = 0;
      for (const { file, updatedAt, endsGroup } of batch) {
        if (file.updatedAt === undefined) {
          try {
            this.#readCompletionHeader(root, fd, file, next, updatedAt, scratch, fragment, opened[nextHeader++]);
          } catch (error) {
            skipChangedFile(error);
            if (readChunk || (parallel && process.platform === 'darwin')) throw rescanCompletion;
          }
        } else if (file.deferredText !== undefined && file.excludedFragment !== fragment) {
          if (fragment && excludesLinkFragment(file.deferredText, file.relative, fragment)) file.excludedFragment = fragment;
          else this.#parseCompletionHeader(file, file.deferredText);
        }
        if (file.updatedAt === updatedAt && file.title !== undefined) group.push(file);
        if (endsGroup) {
          output.push(...Array.from(matchingArticles(group, lowercaseQuery)).sort((a, b) => compareTitles(a.title, b.title)));
          group = [];
          if (output.length >= needed) break;
        }
      }
      return output;
    });
  }

  *#rankOpenedBatches(root, batches, parallel, lookAhead, remaining, rankBatch) {
    let pinBatches = process.platform === 'darwin';
    let prefetched;
    const selected = [];
    try {
      let step = batches.next();
      while (!step.done) {
        const batch = step.value;
        let opened = [];
        let output;
        try {
          if (pinBatches) {
            const opening = prefetched ?? openMissingHeaders(batch, parallel);
            prefetched = undefined;
            opened = opening instanceof Promise ? yield opening : opening;
            if (opened.some(({ error }) => error?.code === 'EMFILE' || error?.code === 'ENFILE')) {
              closeHeaders(opened);
              opened = [];
              pinBatches = false;
            } else if (opened.length) {
              this.#verifyRootIdentity(lstatSync(root, { bigint: true }));
            }
          }
          step = batches.next();
          // Start the next opens on the filesystem thread pool before reading these descriptors.
          if (lookAhead && pinBatches && !step.done) prefetched = openMissingHeaders(step.value, true, 1);
          output = rankBatch(batch, opened, remaining);
        } finally {
          closeHeaders(opened);
        }
        // The caller can stop iterating on its last match. Hold pipeline results until
        // all speculative opens have settled and closed, including on a failed read.
        if (lookAhead) selected.push(...output);
        else yield* output;
        remaining -= output.length;
        if (remaining <= 0) break;
      }
    } finally {
      if (prefetched) closeHeaders(prefetched instanceof Promise ? yield prefetched : prefetched);
    }
    yield* selected;
  }

  #currentCompletion(root, fd, entry) {
    const verify = (_, info) => unchanged(info, entry.info);
    try {
      if (process.platform === 'darwin') {
        return withReadableMarkdown(join(root, entry.relative), verify, inventoryNoFollow);
      }
      if (usesDescriptorPaths) {
        return this.#withFileAtRoot(root, fd, entry.relative.split('/'), path => withReadableMarkdown(path, verify));
      }
      return this.withFile(fileID(entry.relative), path => withReadableMarkdown(path, verify));
    } catch (error) {
      skipChangedFile(error);
      return false;
    }
  }

  completionArticles(lowercaseQuery = '', limit = Infinity, parallel = false) {
    if (limit <= 0) return [];
    const scan = (parallel, readChunk) => this.withRoot((root, fd) => {
      const selected = [];
      const rows = this.#rankedCompletionRows(root, fd, lowercaseQuery, parallel, limit, readChunk);
      const collect = opened => {
        for (let step = rows.next(opened); !step.done; step = rows.next()) {
          const entry = step.value;
          if (entry instanceof Promise) return entry.then(collect);
          if (parallel || this.#currentCompletion(root, fd, entry)) selected.push(entry);
          else if (readChunk) throw rescanCompletion;
          if (selected.length >= limit) break;
        }
        // Reopen selected paths together after the last possible async batch. A moved
        // candidate can change the cutoff, so rebuild the ranking on a fresh inventory.
        if (parallel && !selected.every(entry => this.#currentCompletion(root, fd, entry))) throw rescanCompletion;
        this.checkRoot();
        return selected.map(({ title, route, folder }) => ({ title, route, folder }));
      };
      return collect();
    });
    const retryChanged = error => {
      if (error !== rescanCompletion) throw error;
      // Reconcile a changed or inconsistent bulk record against current path metadata.
      return scan(false, null);
    };
    try {
      const result = scan(parallel, directoryAttributeReader());
      return result instanceof Promise ? result.catch(retryChanged) : result;
    } catch (error) { return retryChanged(error); }
  }

  list({ includeLocal = false, publication } = {}) {
    const tagSet = new Set();
    const categorySet = new Set();
    const index = new Map();
    const drafts = this.paths().flatMap(relative => {
      try {
        const item = this.#readArticleRow(relative, index, publication);
        for (const t of item.tags || []) tagSet.add(t);
        for (const c of item.categories || []) categorySet.add(c);
        return [item];
      } catch (error) {
        if (error.status === 404 || error.status === 409) return [];
        throw error;
      }
    });
    this.#completionIndex = index;
    this.#usedCompletionIndex = true;
    for (const id of this.#publicationHashes.keys()) {
      if (!index.has(Buffer.from(id, 'base64url').toString('utf8'))) this.#publicationHashes.delete(id);
    }

    if (includeLocal && this.structured && this.database) {
      const rows = this.database.db.prepare(
        'SELECT * FROM local_drafts WHERE site_id = ? ORDER BY updated_at DESC'
      ).all(this.siteID);
      for (const row of rows) {
        const item = this.localDraftRow(row);
        for (const t of item.tags || []) tagSet.add(t);
        for (const c of item.categories || []) categorySet.add(c);
        drafts.push(item);
      }
    }

    drafts.sort(compareArticleRows);
    return {
      drafts,
      siteID: this.siteID,
      siteName: this.siteName,
      recoveryScope: this.recoveryScope,
      areas: ['writing'],
      templates: this.structured ? this.listTemplates({ kind: 'template' }).templates.map(({ id, title, custom }) => ({ id, title, ...(custom ? { custom: true } : {}) })) : [],
      tags: [...tagSet].sort((a, b) => a.localeCompare(b)),
      categories: [...categorySet].sort((a, b) => a.localeCompare(b))
    };
  }

  open(id, { localDraft = false, publication } = {}) {
    if ((localDraft || isLocalDraftID(id)) && this.database) {
      const row = this.database.db.prepare('SELECT * FROM local_drafts WHERE id = ? AND site_id = ?').get(id, this.siteID);
      if (row) return this.localDraftDocument(row);
      if (isLocalDraftID(id)) throw missing();
    }
    const file = this.read(id);
    return this.document(file, id, publication);
  }

  document(file, id, publication) {
    const rawBody = visibleBody(file.bytes);
    const ver = revision(file.info, file.bytes);
    if (!this.structured) {
      return { ...this.row(file, id, rawBody), body: rawBody, version: ver };
    }
    const parsed = parseMarkdownDocument(rawBody, file.relative, {
      defaultFormat: this.frontMatterFormat,
      structured: true
    });
    const folder = file.relative.includes('/') ? file.relative.slice(0, file.relative.lastIndexOf('/')) : '';
    const route = routeForFile(file.relative, parsed.meta.slug);
    const updatedAt = new Date(Number(file.info.mtimeMs)).toISOString();
    const figures = extractMarkdownImages(parsed.body).map(({ rawPath, alt, caption }) =>
      ({ source: rawPath, alt, caption }));
    return {
      id,
      title: parsed.meta.title,
      summary: parsed.meta.summary,
      slug: parsed.structured ? parsed.meta.slug : null,
      date: parsed.meta.date,
      tags: parsed.meta.tags,
      categories: parsed.meta.categories,
      authors: parsed.meta.authors,
      aliases: parsed.meta.aliases || [],
      coverAttachmentID: parsed.meta.coverAttachmentID,
      siteDraft: parsed.structured ? parsed.meta.siteDraft : undefined,
      isPrivate: Boolean(parsed.meta.isPrivate),
      isLocalDraft: false,
      localDraft: false,
      folder,
      route,
      updatedAt,
      body: parsed.body,
      version: ver,
      filePending: false,
      ...this.#writingState(id, file, parsed.structured ? parsed.meta.siteDraft : undefined, publication),
      attachments: this.collectArticleAttachments(file.relative, figures, parsed.meta.coverAttachmentID),
      figures,
      seo: buildSEO(parsed.meta, parsed.body, route, this.siteUrl),
      sourceOnly: !parsed.structured,
      ...(parsed.rawFallback ? { fallbackReason: parsed.fallbackReason } : {})
    };
  }

  create(title, requestID = randomUUID(), { template = '', localDraft = false } = {}) {
    if (typeof title !== 'string' || !title.isWellFormed() || !title.trim() ||
        title.length > 500 || /[\r\n\u0000]/u.test(title)) {
      throw new WorkbenchError(400, 'Enter a title on a single line.');
    }
    const effectiveRequestID = requestID === undefined ? randomUUID() : requestID;
    if (typeof effectiveRequestID !== 'string' || !UUID_RE.test(effectiveRequestID)) {
      throw new WorkbenchError(400, 'The create request ID is invalid.');
    }

    let templateEntry = BUILTIN_TEMPLATES.find(t => t.id === template);
    if (!templateEntry && template && this.database) {
      const row = this.database.db.prepare(
        'SELECT id, title, body FROM writing_templates WHERE id = ? AND kind = ? AND (site_id = ? OR site_id = ?)'
      ).get(String(template), 'template', this.siteID, '');
      if (row) templateEntry = row;
    }
    const starterBody = templateEntry ? templateEntry.body : '';

    if (localDraft && this.structured && this.database) {
      const existing = this.database.db.prepare(
        'SELECT * FROM local_drafts WHERE site_id = ? AND request_id = ?'
      ).get(this.siteID, effectiveRequestID);
      if (existing) return this.localDraftDocument(existing);

      const id = `local:${randomUUID()}`;
      const nowISO = new Date().toISOString();
      const row = {
        id,
        site_id: this.siteID,
        title: title.trim(),
        summary: '',
        slug: slugifySegment(title),
        date: nowISO,
        tags_json: '[]',
        categories_json: '[]',
        authors_json: '[]',
        cover_attachment_id: '',
        body: starterBody,
        created_at: nowISO,
        updated_at: nowISO,
        request_id: effectiveRequestID
      };
      row.version = localDraftVersion(row);
      this.database.db.prepare(`
        INSERT INTO local_drafts (
          id, site_id, title, summary, slug, date, tags_json, categories_json,
          authors_json, cover_attachment_id, body, version, created_at, updated_at, request_id
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      `).run(
        row.id, row.site_id, row.title, row.summary, row.slug, row.date, row.tags_json,
        row.categories_json, row.authors_json, row.cover_attachment_id, row.body,
        row.version, row.created_at, row.updated_at, row.request_id
      );
      return this.localDraftDocument(row);
    }

    const stem = slugifySegment(title);
    const relative = `${stem}-${effectiveRequestID}.md`;
    const id = fileID(relative);
    const initialContent = this.structured
      ? buildArticleFrontMatter({ title: title.trim(), format: this.frontMatterFormat, draft: true }) + starterBody
      : `# ${title.trim()}\n\n`;
    return this.withFile(id, (path, _, parentDescriptor) => {
      try {
        this.checkNewArticle(relative, initialContent);
        writeFileAtomically(path, Buffer.from(initialContent), { parentDescriptor });
      } catch (error) {
        if (error.code !== 'EEXIST') throw error;
      }
      return this.document({ relative, ...readFile(path, maximumMarkdownBytes) }, id);
    });
  }

  recordEditActivity(articleID, title, oldBody, newBody) {
    if (!this.database || oldBody === newBody) return;
    const diff = computeLineDiff(oldBody, newBody, { includeLines: false });
    const now = new Date();
    const day = `${now.getFullYear()}-${String(now.getMonth() + 1).padStart(2, '0')}-${String(now.getDate()).padStart(2, '0')}`;
    this.database.db.prepare(`
      INSERT INTO edit_activity (site_id, article_id, title, day, added, removed, saved_at)
      VALUES (?, ?, ?, ?, ?, ?, ?)
    `).run(this.siteID, articleID, title || '', day, diff.added, diff.removed, now.toISOString());
  }

  save(payload, onFileWritten, publication) {
    const { id, body, version, localDraft } = payload || {};
    if (typeof body !== 'string' || !body.isWellFormed() || body.includes('\0') || typeof version !== 'string') {
      throw new WorkbenchError(400, 'The article text or revision is invalid.');
    }
    if (Buffer.byteLength(body) > maximumMarkdownBytes) {
      throw new WorkbenchError(413, 'The Markdown file exceeds 1 MiB.');
    }

    if ((localDraft || isLocalDraftID(id)) && this.database) {
      const existing = this.database.db.prepare('SELECT * FROM local_drafts WHERE id = ? AND site_id = ?').get(id, this.siteID);
      if (!existing) throw missing();
      if (existing.version !== version) throw conflict();

      const nextTitle = payload.title !== undefined ? validateTextValue(payload.title, 'Title', 500) : existing.title;
      const nextSummary = payload.summary !== undefined ? validateTextValue(payload.summary, 'Summary', 2000) : existing.summary;
      const nextSlug = payload.slug !== undefined ? validateTextValue(payload.slug, 'Slug', 200) : existing.slug;
      const nextDate = payload.date !== undefined ? validateTextValue(payload.date, 'Date', 64) : existing.date;
      const nextTags = payload.tags !== undefined ? sanitizeStringArray(payload.tags, JSON.parse(existing.tags_json || '[]')) : JSON.parse(existing.tags_json || '[]');
      const nextCats = payload.categories !== undefined ? sanitizeStringArray(payload.categories, JSON.parse(existing.categories_json || '[]')) : JSON.parse(existing.categories_json || '[]');
      const nextAuthors = payload.authors !== undefined ? sanitizeStringArray(payload.authors, JSON.parse(existing.authors_json || '[]')) : JSON.parse(existing.authors_json || '[]');
      const nextCover = payload.coverAttachmentID !== undefined ? validateTextValue(payload.coverAttachmentID, 'Cover', 256) : existing.cover_attachment_id;
      const nowISO = new Date().toISOString();

      const updated = {
        ...existing,
        title: nextTitle,
        summary: nextSummary,
        slug: nextSlug,
        date: nextDate,
        tags_json: JSON.stringify(nextTags),
        categories_json: JSON.stringify(nextCats),
        authors_json: JSON.stringify(nextAuthors),
        cover_attachment_id: nextCover,
        body,
        updated_at: nowISO
      };
      updated.version = localDraftVersion(updated);
      const db = this.database.db;
      db.exec('SAVEPOINT save_local_draft');
      try {
        const result = db.prepare(`
          UPDATE local_drafts
          SET title = ?, summary = ?, slug = ?, date = ?, tags_json = ?, categories_json = ?,
              authors_json = ?, cover_attachment_id = ?, body = ?, version = ?, updated_at = ?
          WHERE id = ? AND site_id = ? AND version = ?
        `).run(
          updated.title, updated.summary, updated.slug, updated.date, updated.tags_json,
          updated.categories_json, updated.authors_json, updated.cover_attachment_id,
          updated.body, updated.version, updated.updated_at, id, this.siteID, version
        );
        if (!result.changes) throw conflict();
        this.recordEditActivity(id, updated.title, existing.body, body);
        db.exec('RELEASE save_local_draft');
      } catch (error) {
        if (db.isTransaction) db.exec('ROLLBACK TO save_local_draft; RELEASE save_local_draft');
        throw error;
      }
      return this.localDraftDocument(updated);
    }

    return this.withFile(id, (path, relative, parentDescriptor) => {
      const file = { relative, ...readFile(path, maximumMarkdownBytes) };
      if (revision(file.info, file.bytes) !== version) throw conflict();

      const currentVisible = visibleBody(file.bytes);
      let targetText;
      let prevBodyForActivity = currentVisible;
      let nextTitleForActivity = '';

      if (!this.structured) {
        if (currentVisible === body) return this.document(file, id, publication);
        targetText = body;
      } else {
        const parsed = parseMarkdownDocument(currentVisible, relative, {
          defaultFormat: this.frontMatterFormat,
          structured: true
        });
        prevBodyForActivity = parsed.body;
        if (!parsed.structured) {
          if (currentVisible === body) return this.document(file, id, publication);
          targetText = body;
          nextTitleForActivity = parsed.meta.title;
        } else {
          const updates = {
            body,
            ...(payload.title !== undefined ? { title: validateTextValue(payload.title, 'Title', 500) } : {}),
            ...(payload.summary !== undefined ? { summary: validateTextValue(payload.summary, 'Summary', 2000) } : {}),
            ...(payload.slug !== undefined && payload.slug !== null ? { slug: validateTextValue(payload.slug, 'Slug', 200) } : {}),
            ...(payload.date !== undefined ? { date: validateTextValue(payload.date, 'Date', 64) } : {}),
            ...(payload.tags !== undefined ? { tags: sanitizeStringArray(payload.tags, parsed.meta.tags) } : {}),
            ...(payload.categories !== undefined ? { categories: sanitizeStringArray(payload.categories, parsed.meta.categories) } : {}),
            ...(payload.authors !== undefined ? { authors: sanitizeStringArray(payload.authors, parsed.meta.authors) } : {}),
            ...(payload.aliases !== undefined ? { aliases: sanitizeStringArray(payload.aliases, parsed.meta.aliases || []) } : {}),
            ...(payload.coverAttachmentID !== undefined ? { coverAttachmentID: validateTextValue(payload.coverAttachmentID, 'Cover', 256) } : {}),
            ...(typeof payload.siteDraft === 'boolean' ? { siteDraft: payload.siteDraft } : {}),
            ...(typeof payload.isPrivate === 'boolean' ? { isPrivate: payload.isPrivate } : {})
          };
          nextTitleForActivity = updates.title ?? parsed.meta.title;
          targetText = serializeMarkdownDocument(parsed, updates, { defaultFormat: this.frontMatterFormat });
          if (targetText === currentVisible) return this.document(file, id, publication);
        }
      }

      const encoded = encodedEdit(file.bytes, targetText);
      if (encoded.length > maximumMarkdownBytes) {
        throw new WorkbenchError(413, 'The Markdown file exceeds 1 MiB.');
      }
      writeFileAtomically(path, encoded, { previous: version, mode: file.info.mode, parentDescriptor });
      const written = { relative, ...readFile(path, maximumMarkdownBytes) };
      if (!written.bytes.equals(encoded)) throw conflict();
      onFileWritten?.({ id, bytes: file.bytes, mode: file.info.mode, version: revision(written.info, encoded) });
      const saved = this.document(written, id, publication);
      try { this.recordEditActivity(id, nextTitleForActivity, prevBodyForActivity, body); }
      catch (error) {
        if (onFileWritten) throw error;
        saved.activityRecordingFailed = true;
      }
      return saved;
    });
  }

  slugPreview(payload) {
    const doc = this.open(payload.id, { localDraft: Boolean(payload.localDraft) });
    if (doc.isLocalDraft) {
      return { from: doc.slug || '', to: String(payload.slug || '') };
    }
    const relative = relativePath(payload.id).join('/');
    return {
      from: routeForFile(relative, doc.slug),
      to: routeForFile(relative, String(payload.slug || ''))
    };
  }

  slugImpact({ id, slug }) {
    if (!id || isLocalDraftID(id)) {
      throw new WorkbenchError(400, 'Slug redirect impact is only available for site articles.');
    }
    const targetDoc = this.open(id);
    const relative = relativePath(id).join('/');
    const oldRoute = routeForFile(relative, targetDoc.slug);
    const nextSlug = typeof slug === 'string' ? slug.trim() : '';
    const newRoute = routeForFile(relative, nextSlug);
    const normOld = oldRoute.replace(/\/+$/u, '').toLowerCase();
    const oldStem = basename(relative, '.md').toLowerCase();
    const oldSlugNorm = (targetDoc.slug || '').trim().replace(/^\/+|\/+$/gu, '').toLowerCase();
    const newSlugLeaf = nextSlug.replace(/^\/+|\/+$/gu, '') || (oldStem === 'index' ? '' : oldStem);
    const existingAliases = Array.isArray(targetDoc.aliases) ? targetDoc.aliases : [];

    const maskCodeInBody = body => {
      const lines = String(body || '').split('\n');
      let fence = null;
      return lines.map(line => {
        const marker = /^[ \t]{0,3}(`{3,}|~{3,})(.*)$/u.exec(line);
        if (fence) {
          if (marker && marker[1][0] === fence[0] && marker[1].length >= fence.length && !marker[2].trim()) fence = null;
          return ' '.repeat(line.length);
        }
        if (marker) { fence = marker[1]; return ' '.repeat(line.length); }
        return line.replace(/(`+)([^`]*?)\1/gu, span => ' '.repeat(span.length));
      }).join('\n');
    };

    const impactedArticles = [];
    if (oldRoute !== newRoute) {
      for (const rel of this.paths()) {
        const sourceID = fileID(rel);
        if (sourceID === id) continue;
        let source;
        try { source = this.open(sourceID); } catch { continue; }
        const body = source.body || '';
        const prose = maskCodeInBody(body);
        const matches = [];
        for (const m of prose.matchAll(/(?<!!)\[([^\]]*)\]\(([^)\s]+)\)/gu)) {
          const fullHref = m[2];
          if (/^[a-z][a-z0-9+.-]*:|^\/\//iu.test(fullHref)) continue;
          const suffixIdx = fullHref.search(/[?#]/u);
          const rawPath = suffixIdx >= 0 ? fullHref.slice(0, suffixIdx) : fullHref;
          const suffix = suffixIdx >= 0 ? fullHref.slice(suffixIdx) : '';
          let decoded;
          try { decoded = decodeURIComponent(rawPath).replace(/\/+$/u, '').toLowerCase(); }
          catch { continue; }
          const resolved = decoded.startsWith('/')
            ? decoded
            : '/' + join(dirname(rel), decoded).replace(/\\/gu, '/').replace(/^\/+/u, '').replace(/\/+$/u, '');
          if (resolved === normOld) {
            const hrefStart = m.index + m[0].lastIndexOf('(') + 1;
            const trailingSlash = rawPath.endsWith('/') && newRoute !== '/' ? '/' : '';
            matches.push({
              kind: 'link',
              start: hrefStart,
              end: hrefStart + fullHref.length,
              raw: fullHref,
              replacement: newRoute + trailingSlash + suffix,
              excerpt: body.slice(Math.max(0, m.index - 24), m.index + m[0].length + 32).replace(/\s+/gu, ' ').trim()
            });
          }
        }
        for (const m of prose.matchAll(/\[\[([^\]|\n]+)(\|[^\]\n]+)?\]\]/gu)) {
          const rawTarget = m[1];
          const trimmed = rawTarget.trim();
          const suffixIdx = trimmed.search(/[?#]/u);
          const basePart = (suffixIdx >= 0 ? trimmed.slice(0, suffixIdx) : trimmed).replace(/\/+$/u, '').toLowerCase();
          const suffix = suffixIdx >= 0 ? trimmed.slice(suffixIdx) : '';
          const matchedOld = basePart === normOld || (oldSlugNorm && basePart === oldSlugNorm);
          if (matchedOld) {
            const targetStart = m.index + 2;
            const replacementCore = trimmed.startsWith('/') ? newRoute : (newSlugLeaf || newRoute);
            matches.push({
              kind: 'wikilink',
              start: targetStart,
              end: targetStart + rawTarget.length,
              raw: rawTarget,
              replacement: replacementCore + suffix,
              excerpt: body.slice(Math.max(0, m.index - 24), m.index + m[0].length + 32).replace(/\s+/gu, ' ').trim()
            });
          }
        }
        if (matches.length) {
          impactedArticles.push({
            id: sourceID,
            title: source.title || basename(rel, '.md'),
            relativePath: rel,
            version: source.version,
            matchCount: matches.length,
            matches
          });
        }
      }
    }

    return {
      id,
      title: targetDoc.title,
      version: targetDoc.version,
      oldSlug: targetDoc.slug || '',
      newSlug: nextSlug,
      oldRoute,
      newRoute,
      unchanged: oldRoute === newRoute,
      existingAliases,
      impactedArticles
    };
  }

  applySlugChange({ id, version, slug, addAlias = true, updateArticleIDs = [], confirmed = false }) {
    if (!confirmed) throw new WorkbenchError(400, 'Confirm applying the slug change.');
    const impact = this.slugImpact({ id, slug });
    const targetDoc = this.open(id);
    if (version && targetDoc.version !== version) throw conflict();
    if (impact.unchanged) {
      return { article: targetDoc, oldRoute: impact.oldRoute, newRoute: impact.newRoute, aliasAdded: false, updatedReferences: [] };
    }

    const nextAliases = [...(Array.isArray(targetDoc.aliases) ? targetDoc.aliases : [])];
    let aliasAdded = false;
    const canonicalOldAlias = impact.oldRoute.endsWith('/') ? impact.oldRoute : impact.oldRoute + '/';
    if (addAlias && impact.oldRoute && impact.oldRoute !== '/' &&
        !nextAliases.some(a => String(a).replace(/\/+$/u, '').toLowerCase() === impact.oldRoute.replace(/\/+$/u, '').toLowerCase())) {
      nextAliases.push(canonicalOldAlias);
      aliasAdded = true;
    }

    if (this.database) {
      this.createSnapshot({ id, version: targetDoc.version, localDraft: false, reason: '网址别名改名前自动备份' });
    }
    const updatedTarget = this.save({
      id,
      version: targetDoc.version,
      localDraft: false,
      title: targetDoc.title,
      summary: targetDoc.summary,
      slug: impact.newSlug,
      date: targetDoc.date,
      tags: targetDoc.tags,
      categories: targetDoc.categories,
      authors: targetDoc.authors,
      aliases: nextAliases,
      coverAttachmentID: targetDoc.coverAttachmentID,
      siteDraft: targetDoc.siteDraft,
      isPrivate: targetDoc.isPrivate,
      body: targetDoc.body
    });

    const wantedIDs = new Set(Array.isArray(updateArticleIDs) ? updateArticleIDs.map(String) : []);
    const updatedReferences = [];
    for (const item of impact.impactedArticles) {
      if (!wantedIDs.has(item.id)) continue;
      const sourceDoc = this.open(item.id);
      if (sourceDoc.version !== item.version) continue;
      const sorted = [...item.matches].sort((a, b) => b.start - a.start);
      let nextBody = sourceDoc.body;
      for (const m of sorted) {
        if (nextBody.slice(m.start, m.end) === m.raw) {
          nextBody = nextBody.slice(0, m.start) + m.replacement + nextBody.slice(m.end);
        }
      }
      if (nextBody !== sourceDoc.body) {
        if (this.database) {
          this.createSnapshot({ id: item.id, version: sourceDoc.version, localDraft: false, reason: '联动更新内链前自动备份' });
        }
        this.save({
          id: item.id,
          version: sourceDoc.version,
          localDraft: false,
          body: nextBody
        });
        updatedReferences.push({ id: item.id, title: item.title, replacements: sorted.length });
      }
    }

    return {
      article: updatedTarget,
      oldRoute: impact.oldRoute,
      newRoute: impact.newRoute,
      aliasAdded,
      aliases: nextAliases,
      updatedReferences
    };
  }

  exportMarkdown(payload) {
    const doc = this.open(payload.id, { localDraft: Boolean(payload.localDraft) });
    const filename = `${slugifySegment(payload.title || doc.title || 'article')}.md`;
    if (!this.structured || doc.sourceOnly) {
      return { markdown: typeof payload.body === 'string' ? payload.body : doc.body, filename };
    }
    if (doc.isLocalDraft) {
      const parsed = parseMarkdownDocument('', filename, { defaultFormat: this.frontMatterFormat, structured: true });
      const markdown = serializeMarkdownDocument(parsed, { ...doc, ...payload, siteDraft: true }, { defaultFormat: this.frontMatterFormat });
      return { markdown, filename };
    }
    const file = this.read(payload.id);
    const parsed = this.parseFile(file);
    const markdown = serializeMarkdownDocument(parsed, payload, { defaultFormat: this.frontMatterFormat });
    return { markdown, filename };
  }

  exportHTML(payload = {}, renderHTML) {
    const doc = this.open(payload.id, { localDraft: Boolean(payload.localDraft) });
    const title = typeof payload.title === 'string' && payload.title.trim() ? payload.title.trim() : (doc.title || 'Article');
    const summary = typeof payload.summary === 'string' ? payload.summary : (doc.summary || '');
    const body = typeof payload.body === 'string' ? payload.body : (doc.body || '');
    const filename = `${slugifySegment(title)}.html`;
    const relative = doc.isLocalDraft ? null : relativePath(doc.id).join('/');
    let remainingBytes = 32 * 1024 * 1024;
    const imageURL = ref => {
      const resolved = this.mediaStore?.resolveImageReference(ref, relative);
      if (!resolved) return ref;
      let image;
      try { image = this.mediaStore.readPreviewImage(resolved); } catch { return ref; }
      remainingBytes -= image.bytes.length;
      if (remainingBytes < 0) throw new WorkbenchError(413, 'Embedded article images exceed 32 MiB.');
      return `data:${image.mimeType};base64,${image.bytes.toString('base64')}`;
    };
    const html = typeof renderHTML === 'function' ? renderHTML({ title, summary, body, imageURL }) : body;
    return { html, filename };
  }

  listTemplates({ kind = '' } = {}) {
    const builtins = (!kind || kind === 'template')
      ? BUILTIN_TEMPLATES.map(t => ({ ...t, kind: 'template', key: t.id, detail: '', custom: false, global: true }))
      : [];
    if (!this.database) return { templates: builtins, snippets: [] };
    const rows = kind
      ? this.database.db.prepare(
        'SELECT * FROM writing_templates WHERE kind = ? AND (site_id = ? OR site_id = ?) ORDER BY updated_at DESC'
      ).all(kind, this.siteID, '')
      : this.database.db.prepare(
        'SELECT * FROM writing_templates WHERE site_id = ? OR site_id = ? ORDER BY kind ASC, updated_at DESC'
      ).all(this.siteID, '');
    const customTemplates = [];
    const snippets = [];
    for (const r of rows) {
      const item = {
        id: r.id,
        kind: r.kind,
        key: r.key,
        title: r.title,
        detail: r.detail,
        body: r.body,
        custom: true,
        global: r.site_id === '',
        updatedAt: r.updated_at
      };
      if (r.kind === 'snippet') snippets.push(item);
      else customTemplates.push(item);
    }
    return { templates: [...builtins, ...customTemplates], snippets };
  }

  listCustomSnippets() {
    if (!this.database) return [];
    const rows = this.database.db.prepare(
      'SELECT key, title, detail, body FROM writing_templates WHERE kind = ? AND (site_id = ? OR site_id = ?) ORDER BY title ASC'
    ).all('snippet', this.siteID, '');
    return rows.map(r => ({
      key: r.key || slugifySegment(r.title),
      title: r.title,
      detail: r.detail || '自定义片段',
      body: r.body
    }));
  }

  saveTemplate(payload = {}) {
    if (!this.database) throw new WorkbenchError(403, 'Templates require a configured database.');
    const kind = payload.kind === 'snippet' ? 'snippet' : 'template';
    const title = validateTextValue(payload.title, 'Title', 120).trim();
    if (!title) throw new WorkbenchError(400, 'Enter a template or snippet title.');
    const body = validateTextValue(payload.body ?? '', 'Body', 64 * 1024);
    const detail = validateTextValue(payload.detail ?? '', 'Detail', 240).trim();
    const rawKey = validateTextValue(payload.key ?? '', 'Key', 48).trim().toLowerCase().replace(/[^a-z0-9_-]+/gu, '');
    const key = rawKey || slugifySegment(title).slice(0, 32);
    const id = typeof payload.id === 'string' && payload.id.trim() ? payload.id.trim() : `tpl-${randomUUID().slice(0, 12)}`;
    if (BUILTIN_TEMPLATES.some(t => t.id === id)) {
      throw new WorkbenchError(400, 'Built-in templates cannot be overwritten.');
    }
    const siteScope = payload.global ? '' : this.siteID;
    const nowISO = new Date().toISOString();
    const existing = this.database.db.prepare('SELECT site_id FROM writing_templates WHERE id = ?').get(id);
    if (existing && existing.site_id !== this.siteID && existing.site_id !== '') {
      throw new WorkbenchError(404, 'Template not found.');
    }
    if (existing) {
      this.database.db.prepare(`
        UPDATE writing_templates
        SET site_id = ?, kind = ?, key = ?, title = ?, detail = ?, body = ?, updated_at = ?
        WHERE id = ?
      `).run(siteScope, kind, key, title, detail, body, nowISO, id);
    } else {
      this.database.db.prepare(`
        INSERT INTO writing_templates (id, site_id, kind, key, title, detail, body, created_at, updated_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
      `).run(id, siteScope, kind, key, title, detail, body, nowISO, nowISO);
    }
    return {
      ok: true,
      item: { id, kind, key, title, detail, body, custom: true, global: siteScope === '', updatedAt: nowISO }
    };
  }

  deleteTemplate({ id } = {}) {
    if (!this.database) throw new WorkbenchError(403, 'Templates require a configured database.');
    if (typeof id !== 'string' || !id.trim()) throw new WorkbenchError(400, 'Template ID is required.');
    if (BUILTIN_TEMPLATES.some(t => t.id === id)) {
      throw new WorkbenchError(400, 'Built-in templates cannot be deleted.');
    }
    const res = this.database.db.prepare(
      'DELETE FROM writing_templates WHERE id = ? AND (site_id = ? OR site_id = ?)'
    ).run(id, this.siteID, '');
    if (!res.changes) throw new WorkbenchError(404, 'Template not found.');
    return { ok: true };
  }

  articleBacklinks(id) {
    const targetDoc = this.open(id);
    const allDocs = [];
    const byRoute = new Map();
    const byTitle = new Map();
    const byStem = new Map();
    const byRel = new Map();
    for (const rel of this.paths()) {
      const aid = fileID(rel);
      let d;
      try { d = this.open(aid); } catch { continue; }
      const entry = {
        id: aid,
        title: d.title || basename(rel, '.md'),
        route: d.route || '',
        relative: rel,
        stem: basename(rel, '.md'),
        body: d.body || ''
      };
      allDocs.push(entry);
      if (entry.route) byRoute.set(entry.route.replace(/\/+$/u, '').toLowerCase(), entry);
      if (entry.title) byTitle.set(entry.title.trim().toLowerCase(), entry);
      byStem.set(entry.stem.toLowerCase(), entry);
      byRel.set(rel.toLowerCase(), entry);
    }

    const extractTargets = body => {
      // Preserve offsets when masking examples so excerpts still use the author's text.
      const lines = body.split('\n');
      let fence = null;
      const prose = lines.map(line => {
        const marker = /^[ \t]{0,3}(`{3,}|~{3,})(.*)$/u.exec(line);
        if (fence) {
          if (marker && marker[1][0] === fence[0] && marker[1].length >= fence.length && !marker[2].trim()) fence = null;
          return ' '.repeat(line.length);
        }
        if (marker) { fence = marker[1]; return ' '.repeat(line.length); }
        return line.replace(/(`+)([^`]*?)\1/gu, span => ' '.repeat(span.length));
      }).join('\n');
      const found = [];
      for (const m of prose.matchAll(/\[\[([^\]|\n]+)(?:\|([^\]\n]+))?\]\]/gu)) {
        found.push({ kind: 'wikilink', raw: m[1].trim(), context: body.slice(Math.max(0, m.index - 35), m.index + m[0].length + 45).replace(/\s+/gu, ' ').trim() });
      }
      for (const m of prose.matchAll(/(?<!!)\[[^\]]*\]\(([^)\s]+)\)/gu)) {
        const href = m[1].split('#')[0].split('?')[0].trim();
        if (!href || /^[a-z][a-z0-9+.-]*:|^\/\//iu.test(href)) continue;
        found.push({ kind: 'link', raw: href, context: body.slice(Math.max(0, m.index - 35), m.index + m[0].length + 45).replace(/\s+/gu, ' ').trim() });
      }
      return found;
    };

    const resolveTarget = (ref, relative) => {
      let norm;
      try { norm = decodeURIComponent(ref.raw.split(/[?#]/u, 1)[0]).toLowerCase().replace(/\/+$/u, ''); }
      catch { return null; }
      if (!norm) return null;
      const relativeTarget = join(dirname(relative), norm).replace(/\\/gu, '/');
      const localFile = byRel.get(relativeTarget) || byRel.get(relativeTarget + '.md');
      if (ref.kind === 'link') {
        if (norm.startsWith('/')) return byRoute.get(norm) || byRel.get(norm.slice(1));
        return localFile || byRoute.get('/' + relativeTarget);
      }
      return localFile || byRel.get(norm) || byTitle.get(norm) || byRoute.get(norm) || byStem.get(norm.replace(/\.md$/u, ''));
    };
    const incoming = [];
    const outgoing = [];
    for (const source of allDocs) {
      const seen = new Set();
      for (const ref of extractTargets(source.body)) {
        const target = resolveTarget(ref, source.relative);
        if (!target || target.id === source.id || seen.has(target.id)) continue;
        seen.add(target.id);
        const linked = source.id === id ? target : target.id === id ? source : null;
        if (linked) (source.id === id ? outgoing : incoming).push({
          id: linked.id, title: linked.title, route: linked.route, kind: ref.kind, excerpt: ref.context
        });
      }
    }

    return {
      id,
      title: targetDoc.title,
      route: targetDoc.route || '',
      incoming,
      outgoing
    };
  }

  transferToSite({ id, version, siteID, confirmed }) {
    if (!confirmed || siteID !== this.siteID || !this.structured || !this.database) {
      throw new WorkbenchError(400, 'Confirm transferring the local draft to the active site.');
    }
    const existing = this.database.db.prepare('SELECT * FROM local_drafts WHERE id = ? AND site_id = ?').get(id, this.siteID);
    if (!existing) throw missing();
    if (existing.version !== version) throw conflict();

    const parsed = parseMarkdownDocument('', 'draft.md', { defaultFormat: this.frontMatterFormat, structured: true });
    const fullText = serializeMarkdownDocument(parsed, {
      title: existing.title,
      summary: existing.summary,
      slug: existing.slug || '',
      date: existing.date || existing.created_at,
      tags: JSON.parse(existing.tags_json || '[]'),
      categories: JSON.parse(existing.categories_json || '[]'),
      authors: JSON.parse(existing.authors_json || '[]'),
      coverAttachmentID: existing.cover_attachment_id || '',
      siteDraft: true,
      body: existing.body
    }, { defaultFormat: this.frontMatterFormat });

    const stem = slugifySegment(existing.slug || existing.title);
    const transferKey = createHash('sha256').update(id).digest('hex').slice(0, 20);
    const relative = `${stem}-${transferKey}.md`;
    this.checkNewArticle(relative, fullText);
    const newID = fileID(relative);
    let wroteFile = false;
    const created = this.withFile(newID, (path, _, parentDescriptor) => {
      const bytes = Buffer.from(fullText);
      try { writeFileAtomically(path, bytes, { parentDescriptor }); wroteFile = true; }
      catch (error) {
        if (error.code !== 'EEXIST') throw error;
      }
      const file = readFile(path, maximumMarkdownBytes);
      if (!file.bytes.equals(bytes)) throw conflict();
      return this.document({ relative, ...file }, newID);
    });
    const db = this.database.db;
    try {
      db.exec('SAVEPOINT transfer_draft');
      moveHistory(db, this.siteID, id, newID, {
        version, nextVersion: created.version, hash: digest(Buffer.from(fullText))
      });
      const deleted = db.prepare('DELETE FROM local_drafts WHERE id = ? AND site_id = ? AND version = ?').run(id, this.siteID, version);
      if (!deleted.changes) throw conflict();
      db.exec('RELEASE transfer_draft');
    } catch (error) {
      if (db.isTransaction) db.exec('ROLLBACK TO transfer_draft; RELEASE transfer_draft');
      if (wroteFile) {
        this.withFile(newID, (path, _, parentDescriptor) => {
          const current = readFile(path, maximumMarkdownBytes);
          if (revision(current.info, current.bytes) !== created.version) throw conflict();
          unlinkSync(path);
          if (parentDescriptor !== undefined) fsyncSync(parentDescriptor);
        });
      }
      throw error;
    }
    return { ...created, previousID: id };
  }

  createSnapshot({ id, version, localDraft = false, reason = '手动快照' }) {
    if (!this.database) throw new WorkbenchError(403, 'Version history requires a configured database.');
    const doc = this.open(id, { localDraft });
    if (version && doc.version !== version) throw conflict();

    let rawMarkdown = null;
    if (!doc.isLocalDraft) {
      const file = this.read(id);
      rawMarkdown = visibleBody(file.bytes);
    }
    const snapID = randomUUID();
    const at = new Date().toISOString();
    this.database.db.prepare(`
      INSERT INTO article_snapshots (
        id, site_id, article_id, is_local_draft, reason, created_at,
        title, summary, slug, date, tags_json, categories_json, authors_json,
        site_draft, body, raw_markdown, cover_attachment_id, is_private
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
    `).run(
      snapID, this.siteID, historyKey(this.database.db, this.siteID, id, true), doc.isLocalDraft ? 1 : 0, String(reason).slice(0, 120), at,
      doc.title || '', doc.summary || '', doc.slug ?? null, doc.date || '',
      JSON.stringify(doc.tags || []), JSON.stringify(doc.categories || []), JSON.stringify(doc.authors || []),
      typeof doc.siteDraft === 'boolean' ? (doc.siteDraft ? 1 : 0) : null,
      doc.body, rawMarkdown, doc.coverAttachmentID || '', doc.isLocalDraft ? null : Number(Boolean(doc.isPrivate))
    );
    return { ok: true, id: snapID, at };
  }

  listVersions({ id, localDraft = false }) {
    if (!this.database) return { versions: [] };
    if (!isLocalDraftID(id)) relativePath(id);
    const isLocal = localDraft || isLocalDraftID(id);
    const rows = this.database.db.prepare(`
      SELECT id, created_at AS at, reason
      FROM article_snapshots
      WHERE site_id = ? AND article_id = ? AND is_local_draft = ?
      ORDER BY created_at DESC
      LIMIT 100
    `).all(this.siteID, historyKey(this.database.db, this.siteID, id), isLocal ? 1 : 0);
    return { versions: rows };
  }

  diffVersion({ id, version, snapshot, localDraft = false }) {
    if (!this.database) throw new WorkbenchError(404, 'Snapshot not found.');
    const doc = this.open(id, { localDraft });
    if (version && doc.version !== version) throw conflict();
    const snap = this.database.db.prepare(`
      SELECT * FROM article_snapshots WHERE id = ? AND site_id = ? AND article_id = ?
    `).get(snapshot, this.siteID, historyKey(this.database.db, this.siteID, id));
    if (!snap) throw new WorkbenchError(404, 'Snapshot not found.');

    const changes = [];
    const fieldChanges = [];
    for (const [key, restored] of Object.entries(snapshotMetadata(snap))) {
      const current = doc[key] ?? (Array.isArray(restored) ? [] : typeof restored === 'boolean' ? false : '');
      if (JSON.stringify(current) !== JSON.stringify(restored)) {
        changes.push({ label: snapshotLabels[key], current, restored });
        fieldChanges.push({ key, label: snapshotLabels[key], current, restored });
      }
    }
    const diff = computeLineDiff(snap.body, doc.body);
    const hunks = computeBodyHunks(doc.body, snap.body).slice(0, 64);
    return { added: diff.added, removed: diff.removed, fields: changes.map(item => item.label), changes, fieldChanges, lines: diff.lines, hunks };
  }

  partialRestoreVersion({ id, version, snapshot, localDraft = false, restoreFields = [], bodyMode = 'none', bodyHunkIndices = [] }) {
    if (!this.database) throw new WorkbenchError(404, 'Snapshot not found.');
    const doc = this.open(id, { localDraft });
    if (version && doc.version !== version) throw conflict();
    const snap = this.database.db.prepare(`
      SELECT * FROM article_snapshots WHERE id = ? AND site_id = ? AND article_id = ?
    `).get(snapshot, this.siteID, historyKey(this.database.db, this.siteID, id));
    if (!snap) throw new WorkbenchError(404, 'Snapshot not found.');

    const snapMeta = snapshotMetadata(snap);
    const allowedKeys = new Set(Object.keys(snapMeta));
    const fieldsToRestore = Array.isArray(restoreFields)
      ? restoreFields.filter(key => typeof key === 'string' && allowedKeys.has(key))
      : [];
    const normalizedBodyMode = ['none', 'all', 'selected'].includes(bodyMode) ? bodyMode : 'none';
    const selectedHunks = Array.isArray(bodyHunkIndices)
      ? bodyHunkIndices.map(n => Number(n)).filter(n => Number.isInteger(n) && n >= 0)
      : [];

    if (!fieldsToRestore.length && (normalizedBodyMode === 'none' || (normalizedBodyMode === 'selected' && !selectedHunks.length))) {
      throw new WorkbenchError(400, 'Select at least one metadata field or body section to restore.');
    }

    const nextMeta = {
      title: doc.title,
      summary: doc.summary,
      slug: doc.slug ?? '',
      date: doc.date,
      tags: doc.tags || [],
      categories: doc.categories || [],
      authors: doc.authors || [],
      coverAttachmentID: doc.coverAttachmentID || '',
      isPrivate: Boolean(doc.isPrivate),
      ...(typeof doc.siteDraft === 'boolean' ? { siteDraft: doc.siteDraft } : {})
    };
    for (const key of fieldsToRestore) {
      nextMeta[key] = snapMeta[key];
    }

    let nextBody = doc.body;
    if (normalizedBodyMode === 'all') nextBody = snap.body;
    else if (normalizedBodyMode === 'selected') nextBody = applySelectedBodyHunks(doc.body, snap.body, selectedHunks);

    this.createSnapshot({ id, version: doc.version, localDraft: doc.isLocalDraft, reason: '局部恢复前自动备份' });
    return this.save({
      id,
      version: doc.version,
      localDraft: doc.isLocalDraft,
      ...nextMeta,
      body: nextBody
    });
  }

  unpublishImpact({ id }) {
    if (!id || isLocalDraftID(id)) {
      return { id: id || '', affectedCount: 0, publishedCount: 0, incoming: [] };
    }
    const links = this.articleBacklinks(id);
    const incoming = [];
    for (const ref of links.incoming || []) {
      let sourceDraft = false;
      try {
        const opened = this.open(ref.id);
        sourceDraft = Boolean(opened.siteDraft);
      } catch {}
      incoming.push({
        id: ref.id,
        title: ref.title,
        route: ref.route,
        kind: ref.kind,
        excerpt: ref.excerpt,
        isPublished: !sourceDraft
      });
    }
    return {
      id,
      title: links.title,
      route: links.route,
      affectedCount: incoming.length,
      publishedCount: incoming.filter(item => item.isPublished).length,
      incoming
    };
  }

  restoreVersion({ id, version, snapshot, localDraft = false }) {
    if (!this.database) throw new WorkbenchError(404, 'Snapshot not found.');
    const doc = this.open(id, { localDraft });
    if (version && doc.version !== version) throw conflict();
    const snap = this.database.db.prepare(`
      SELECT * FROM article_snapshots WHERE id = ? AND site_id = ? AND article_id = ?
    `).get(snapshot, this.siteID, historyKey(this.database.db, this.siteID, id));
    if (!snap) throw new WorkbenchError(404, 'Snapshot not found.');

    this.createSnapshot({ id, version: doc.version, localDraft: doc.isLocalDraft, reason: '恢复前自动备份' });
    return this.save({
      id,
      version: doc.version,
      localDraft: doc.isLocalDraft,
      ...snapshotMetadata(snap),
      body: snap.body
    });
  }

  trashArticle({ id, version, confirmed }) {
    if (!confirmed) throw new WorkbenchError(400, 'Confirm moving the article to the recycle bin.');
    if (!this.database?.persistent || !this.database.trashDir) {
      throw new WorkbenchError(403, 'Recycle bin requires a persistent --data-dir.');
    }
    if (isLocalDraftID(id)) {
      throw new WorkbenchError(400, 'Local drafts cannot be moved to the site recycle bin.');
    }
    return this.withFile(id, (path, relative, parentDescriptor) => {
      const file = { relative, ...readFile(path, maximumMarkdownBytes) };
      const currentVer = revision(file.info, file.bytes);
      if (currentVer !== version) throw conflict();

      const parsed = this.parseFile(file);
      const trashFileName = `${randomUUID()}.md`;
      const trashPath = join(this.database.trashDir, trashFileName);
      const fd = openSync(trashPath, 'wx', 0o600);
      try {
        writeFileSync(fd, file.bytes);
        fsyncSync(fd);
      } finally {
        closeSync(fd);
      }
      const deletedAt = new Date().toISOString();
      // A restored path can later name an entirely different article.
      const recycleID = randomUUID();
      const db = this.database.db;
      db.exec('SAVEPOINT trash_article');
      let removed = false;
      try {
        db.prepare(`INSERT INTO recycle_bin (id, site_id, relative_path, title, version, deleted_at, trash_file, mode)
          VALUES (?, ?, ?, ?, ?, ?, ?, ?)`).run(recycleID, this.siteID, relative, parsed.meta.title,
          currentVer, deletedAt, trashFileName, Number(file.info.mode & 0o777n));
        moveHistory(db, this.siteID, id, recycleLocator(recycleID));
        const current = readFile(path, maximumMarkdownBytes);
        if (revision(current.info, current.bytes) !== currentVer) throw conflict();
        unlinkSync(path);
        removed = true;
        if (parentDescriptor !== undefined) fsyncSync(parentDescriptor);
        db.exec('RELEASE trash_article');
      } catch (error) {
        if (db.isTransaction) db.exec('ROLLBACK TO trash_article; RELEASE trash_article');
        if (removed) writeFileAtomically(path, file.bytes, { mode: file.info.mode, parentDescriptor });
        unlinkSync(trashPath);
        throw error;
      }
      return { ok: true };
    });
  }

  listRecycleBin() {
    if (!this.database?.persistent) return { items: [] };
    const rows = this.database.db.prepare(`
      SELECT id, title, version, deleted_at AS deletedAt, trash_file
      FROM recycle_bin
      WHERE site_id = ?
      ORDER BY deleted_at DESC
    `).all(this.siteID);
    return { items: rows.map(({ trash_file, ...row }) => ({
      ...row, supportsComparison: true, fileMissing: !lstatSync(join(this.database.trashDir, basename(trash_file)), { throwIfNoEntry: false })?.isFile()
    })) };
  }

  #recycledFile({ id, version }) {
    if (!this.database?.persistent || !this.database.trashDir) {
      throw new WorkbenchError(403, 'Recycle bin requires a persistent --data-dir.');
    }
    const row = this.database.db.prepare(
      'SELECT * FROM recycle_bin WHERE id = ? AND site_id = ?'
    ).get(id, this.siteID);
    if (!row) throw new WorkbenchError(404, 'This recycled article is no longer available.');
    if (version && row.version !== version) throw conflict();

    const trashPath = join(this.database.trashDir, basename(row.trash_file));
    let bytes;
    try { bytes = readFileSync(trashPath); } catch (error) {
      if (error.code === 'ENOENT') throw new WorkbenchError(409, 'Missing recycled file. Restore the matching data volume from a full backup.');
      throw error;
    }
    return { row, trashPath, bytes };
  }

  compareRecycled(payload) {
    const { row, bytes } = this.#recycledFile(payload);
    try {
      const current = this.read(fileID(row.relative_path));
      return { occupied: true, current: visibleBody(current.bytes), recycled: visibleBody(bytes) };
    } catch (error) {
      if (error.status === 404) return { occupied: false };
      throw error;
    }
  }

  restoreRecycled({ id, version, confirmed, asCopy = false }) {
    if (!confirmed) throw new WorkbenchError(400, 'Confirm restoring the article from the recycle bin.');
    const { row, trashPath, bytes } = this.#recycledFile({ id, version });
    const relative = asCopy === true
      ? join(dirname(row.relative_path), `restored-${randomUUID()}${extname(row.relative_path)}`)
      : row.relative_path;
    this.checkNewArticle(relative, bytes);
    const targetID = fileID(relative);
    this.withFile(targetID, (path, _, parentDescriptor) => {
      const db = this.database.db;
      db.exec('SAVEPOINT restore_article');
      let written = false;
      try {
        moveHistory(db, this.siteID, recycleLocator(id), targetID);
        if (!db.prepare('DELETE FROM recycle_bin WHERE id=? AND site_id=? AND version=?')
          .run(id, this.siteID, row.version).changes) throw conflict();
        writeFileAtomically(path, bytes, { mode: BigInt(row.mode || 0o644), parentDescriptor });
        written = true;
        db.exec('RELEASE restore_article');
      } catch (error) {
        if (db.isTransaction) db.exec('ROLLBACK TO restore_article; RELEASE restore_article');
        if (written && readFile(path, maximumMarkdownBytes).bytes.equals(bytes)) unlinkSync(path);
        if (error.code === 'EEXIST') {
          throw new WorkbenchError(409, 'A file already exists at the original article path.');
        }
        throw error;
      }
    }, { createParents: true });

    try { unlinkSync(trashPath); } catch {}
    return { ok: true, id: targetID };
  }

  replacementPlan({ query, replacement = '', targets = [], includeLocal = false, regex = false, caseSensitive = true, wholeWord = false }, confirm) {
    if (typeof query !== 'string' || !query.length || query.length > 512 || !query.isWellFormed()) {
      throw new WorkbenchError(400, 'Enter a search query up to 512 characters.');
    }
    if (typeof replacement !== 'string' || !replacement.isWellFormed() || replacement.includes('\0') || replacement.length > 4096) {
      throw new WorkbenchError(400, 'Replacement text is invalid.');
    }
    if (!Array.isArray(targets) || !targets.length || targets.length > maximumReplaceTargets) {
      throw new WorkbenchError(400, 'Select between 1 and 200 articles.');
    }
    const useRegex = Boolean(regex || !caseSensitive || wholeWord);
    let matcher = null;
    if (useRegex) {
      if (regex && query.length > 256) {
        throw new WorkbenchError(400, 'Regular expression query must be 256 characters or fewer.');
      }
      const source = regex ? query : query.replace(/[.*+?^${}()|[\]\\]/gu, '\\$&');
      const wrapped = wholeWord ? `\\b(?:${source})\\b` : source;
      const flags = caseSensitive ? 'gu' : 'giu';
      try {
        matcher = new RegExp(wrapped, flags);
      } catch {
        throw new WorkbenchError(400, 'Invalid regular expression.');
      }
    }
    const seen = new Set();
    const plan = [];
    const byteDelta = Buffer.byteLength(replacement) - Buffer.byteLength(query);
    for (const target of targets) {
      if (typeof target?.id !== 'string' || seen.has(target.id)) {
        throw new WorkbenchError(400, 'Select each article once.');
      }
      seen.add(target.id);
      const localDraft = isLocalDraftID(target.id);
      if (localDraft && !includeLocal) {
        if (confirm) throw missing();
        continue;
      }
      let doc;
      try {
        doc = this.open(target.id, { localDraft });
      } catch (error) {
        if (!confirm && [404, 409].includes(error.status)) continue;
        throw error;
      }
      if (confirm && doc.version !== target.version) throw conflict();
      let count = 0;
      let nextBody = doc.body;
      let sampleBefore = '';
      let sampleAfter = '';
      if (!useRegex) {
        for (let at = doc.body.indexOf(query); at >= 0; at = doc.body.indexOf(query, at + query.length)) {
          if (count === 0) {
            sampleBefore = doc.body.slice(Math.max(0, at - 25), at + query.length + 25).replace(/\n/gu, ' ');
          }
          count++;
        }
        if (!count) continue;
        if (Buffer.byteLength(doc.body) + count * byteDelta > maximumMarkdownBytes) {
          throw new WorkbenchError(413, 'The replaced Markdown file exceeds 1 MiB.');
        }
        if (confirm) nextBody = doc.body.replaceAll(query, () => replacement);
        else sampleAfter = sampleBefore.replace(query, () => replacement);
      } else {
        matcher.lastIndex = 0;
        let match;
        while ((match = matcher.exec(doc.body)) !== null) {
          if (count === 0) {
            sampleBefore = doc.body.slice(Math.max(0, match.index - 25), match.index + match[0].length + 25).replace(/\n/gu, ' ');
          }
          count++;
          if (count > 10_000) throw new WorkbenchError(400, 'Too many matches in a single article.');
          if (!match[0].length) matcher.lastIndex += doc.body.codePointAt(matcher.lastIndex) > 0xffff ? 2 : 1;
        }
        if (!count) continue;
        matcher.lastIndex = 0;
        nextBody = regex
          ? doc.body.replace(matcher, replacement)
          : doc.body.replace(matcher, () => replacement);
        if (Buffer.byteLength(nextBody) > maximumMarkdownBytes) {
          throw new WorkbenchError(413, 'The replaced Markdown file exceeds 1 MiB.');
        }
        if (!confirm) {
          matcher.lastIndex = 0;
          sampleAfter = regex
            ? sampleBefore.replace(matcher, replacement)
            : sampleBefore.replace(matcher, () => replacement);
        }
      }
      const item = { id: doc.id, title: doc.title, version: doc.version, count, sampleBefore, sampleAfter };
      if (confirm) {
        item.localDraft = localDraft;
        item.body = nextBody;
      }
      plan.push(item);
    }
    return plan;
  }

  replacePreview(payload) {
    return { items: this.replacementPlan(payload, false) };
  }

  replaceConfirm(payload) {
    const plan = this.replacementPlan(payload, true);
    return this.withAtomicArticleEdits(save => {
      const rollbackItems = [];
      for (const { id, title, version, localDraft, body, count } of plan) {
        let snapID = null;
        if (this.database) {
          const snap = this.createSnapshot({ id, version, localDraft, reason: '批量替换前自动备份' });
          snapID = snap.id;
        }
        const saved = save({ id, version, localDraft, body });
        rollbackItems.push({
          id, title, localDraft, snapshotID: snapID, previousVersion: version, newVersion: saved.version, count,
          ...(!localDraft && this.database ? { newContentHash: digest(this.read(id).bytes) } : {})
        });
      }
      let rollbackID = null;
      if (this.database && rollbackItems.length) {
        rollbackID = `rb-${randomUUID().slice(0, 12)}`;
        const summary = `${payload.regex ? '正则' : '文本'}替换 "${String(payload.query || '').slice(0, 40)}" -> "${String(payload.replacement || '').slice(0, 40)}" (${rollbackItems.length} 篇)`;
        this.database.db.prepare(`
          INSERT INTO replace_rollbacks (id, site_id, summary, items_json, created_at)
          VALUES (?, ?, ?, ?, ?)
        `).run(rollbackID, this.siteID, summary, JSON.stringify(rollbackItems), new Date().toISOString());
        this.database.logOperation({
          siteID: this.siteID,
          category: 'writing',
          action: 'batch-replace',
          summary,
          status: 'ok'
        });
      }
      return { updated: plan.length, rollbackID };
    });
  }

  // SQLite savepoints cover notes, snapshots and activity. Filesystem edits must
  // be compensated separately, and only while the revision we wrote is current.
  withAtomicArticleEdits(operation) {
    const written = [];
    const db = this.database?.db;
    db?.exec('SAVEPOINT atomic_article_edits');
    try {
      const result = operation(payload => this.save(payload, entry => written.push(entry)));
      db?.exec('RELEASE atomic_article_edits');
      return result;
    } catch (error) {
      const failures = [];
      for (const { id, bytes, mode, version } of written.reverse()) {
        try {
          this.withFile(id, (path, _, parentDescriptor) => {
            writeFileAtomically(path, bytes, { mode, previous: version, parentDescriptor });
          });
        } catch (failure) { failures.push(failure); }
      }
      if (db?.isTransaction) db.exec('ROLLBACK TO atomic_article_edits; RELEASE atomic_article_edits');
      if (failures.length) throw new WorkbenchError(409, 'Some articles changed externally during rollback. Reopen and compare before retrying.');
      throw error;
    }
  }

  listReplaceRollbacks() {
    if (!this.database) return { rollbacks: [] };
    const rows = this.database.db.prepare(
      'SELECT id, summary, items_json, created_at FROM replace_rollbacks WHERE site_id = ? ORDER BY created_at DESC LIMIT 20'
    ).all(this.siteID);
    return {
      rollbacks: rows.map(r => {
        let items = [];
        try { items = JSON.parse(r.items_json || '[]'); } catch {}
        return { id: r.id, summary: r.summary, count: items.length, createdAt: r.created_at };
      })
    };
  }

  replaceRollback({ rollbackID, force = false } = {}) {
    if (!this.database) throw new WorkbenchError(403, 'Rollback requires a configured database.');
    if (typeof rollbackID !== 'string' || !rollbackID.trim()) {
      throw new WorkbenchError(400, 'Rollback ID is required.');
    }
    const row = this.database.db.prepare(
      'SELECT * FROM replace_rollbacks WHERE id = ? AND site_id = ?'
    ).get(rollbackID, this.siteID);
    if (!row) throw new WorkbenchError(404, 'Rollback record not found.');
    const items = JSON.parse(row.items_json || '[]');
    const plan = [];
    const conflicts = [];
    for (const stored of items) {
      const item = rollbackTarget(this.database.db, this.siteID, stored);
      if (!item) {
        conflicts.push({ id: stored.id, title: stored.title, reasonCode: 'missing', reason: '文章已移入回收站' });
        continue;
      }
      let doc;
      try { doc = this.open(item.id, { localDraft: Boolean(item.localDraft) }); }
      catch (error) {
        if (error.status !== 404) throw error;
        conflicts.push({ id: item.id, title: item.title, reasonCode: 'missing', reason: '文件已不存在' });
        continue;
      }
      if (!force && doc.version !== item.newVersion &&
          (item.localDraft || !item.newContentHash || digest(this.read(item.id).bytes) !== item.newContentHash)) {
        conflicts.push({ id: item.id, title: item.title, reasonCode: 'changed', reason: '文件在批量替换后又被修改' });
        continue;
      }
      plan.push({ id: item.id, localDraft: item.localDraft, version: doc.version, body: item.body });
    }
    if (conflicts.length) return { ok: false, restored: 0, conflicts };
    return this.withAtomicArticleEdits(save => {
      for (const item of plan) {
        this.createSnapshot({ ...item, reason: '恢复前自动备份' });
        save(item);
      }
      this.database.db.prepare('DELETE FROM replace_rollbacks WHERE id = ? AND site_id = ?').run(rollbackID, this.siteID);
      this.database.logOperation({
        siteID: this.siteID, category: 'writing', action: 'batch-replace-rollback',
        summary: `回滚批量替换 ${rollbackID}：恢复 ${plan.length} 篇`, status: 'ok'
      });
      return { ok: true, restored: plan.length, conflicts };
    });
  }

  batchUpdateMetadata({
    scope = 'selected', ids = [], preview = false, expected,
    addTags = [],
    removeTags = [],
    renameTagFrom = '',
    renameTagTo = '',
    addCategories = [],
    removeCategories = []
  } = {}) {
    if (!this.structured) throw new WorkbenchError(403, 'Structured front matter is required for metadata maintenance.');
    if (!['selected', 'all'].includes(scope) || !Array.isArray(ids) ||
        ids.some(id => typeof id !== 'string' || !id.trim()) || (scope === 'all' && ids.length)) {
      throw new WorkbenchError(400, 'Choose a valid metadata edit scope.');
    }
    const idList = scope === 'all' ? this.paths().map(rel => fileID(rel)).sort() : [...new Set(ids)];
    if (!idList.length || idList.length > 200) {
      throw new WorkbenchError(400, 'Select between 1 and 200 articles.');
    }
    const toAddTags = sanitizeStringArray(addTags);
    const toRemoveTags = new Set(sanitizeStringArray(removeTags));
    const fromTag = String(renameTagFrom || '').trim();
    const toTag = String(renameTagTo || '').trim();
    const toAddCats = sanitizeStringArray(addCategories);
    const toRemoveCats = new Set(sanitizeStringArray(removeCategories));

    if (Boolean(fromTag) !== Boolean(toTag)) throw new WorkbenchError(400, 'Provide both tag names.');
    const plan = [];
    let skipped = 0;
    const revisions = [];
    for (const id of idList) {
      const localDraft = isLocalDraftID(id);
      let doc;
      try { doc = this.open(id, { localDraft }); } catch { skipped++; continue; }
      revisions.push([id, doc.version]);
      if (doc.sourceOnly) { skipped++; continue; }
      const nextTags = [];
      const seenTags = new Set();
      for (const raw of (doc.tags || [])) {
        const t = fromTag && raw === fromTag ? toTag : raw;
        if (toRemoveTags.has(t)) continue;
        if (!seenTags.has(t)) { seenTags.add(t); nextTags.push(t); }
      }
      for (const t of toAddTags) {
        if (!toRemoveTags.has(t) && !seenTags.has(t)) { seenTags.add(t); nextTags.push(t); }
      }

      const nextCats = [];
      const seenCats = new Set();
      for (const c of (doc.categories || [])) {
        if (toRemoveCats.has(c)) continue;
        if (!seenCats.has(c)) { seenCats.add(c); nextCats.push(c); }
      }
      for (const c of toAddCats) {
        if (!toRemoveCats.has(c) && !seenCats.has(c)) { seenCats.add(c); nextCats.push(c); }
      }

      // Run the same validation for preview and commit, before writing any article.
      const tags = fromTag || toAddTags.length || toRemoveTags.size
        ? sanitizeStringArray(nextTags, doc.tags) : doc.tags;
      const categories = toAddCats.length || toRemoveCats.size
        ? sanitizeStringArray(nextCats, doc.categories) : doc.categories;
      const tagsChanged = JSON.stringify(tags) !== JSON.stringify(doc.tags || []);
      const catsChanged = JSON.stringify(categories) !== JSON.stringify(doc.categories || []);
      if (!tagsChanged && !catsChanged) { skipped++; continue; }

      plan.push({ id, title: doc.title, version: doc.version, beforeTags: doc.tags, beforeCategories: doc.categories,
        tags, categories });
    }
    const fingerprint = digest(JSON.stringify([this.siteID, scope, idList, revisions, plan]));
    if (preview) return { updated: plan.length, skipped, items: plan, digest: fingerprint };
    if (expected !== undefined && expected !== fingerprint) throw conflict();
    return this.withAtomicArticleEdits(save => {
      for (const { id, version, tags, categories } of plan) {
        const localDraft = isLocalDraftID(id);
        const doc = this.open(id, { localDraft });
        if (doc.version !== version) throw conflict();
        if (this.database) {
          this.createSnapshot({ id, version, localDraft, reason: '批量维护标签/分类前自动备份' });
        }
        save({ id, version, localDraft, body: doc.body, tags, categories });
      }
      const updated = plan.length;
      this.database?.logOperation?.({
        siteID: this.siteID,
        category: 'writing',
        action: 'metadata-batch',
        summary: `批量更新 ${updated} 篇文章标签/分类`,
        status: 'ok'
      });
      return { ok: true, updated, skipped, items: plan };
    });
  }

  calendar(month) {
    if (typeof month !== 'string' || !/^\d{4}-(?:0[1-9]|1[0-2])$/u.test(month)) {
      throw new WorkbenchError(400, 'Specify a month in YYYY-MM format.');
    }
    const [yearNum, monthNum] = month.split('-').map(Number);
    const daysInMonth = new Date(yearNum, monthNum, 0).getDate();
    const byDay = new Map();
    for (let d = 1; d <= daysInMonth; d++) {
      const key = `${month}-${String(d).padStart(2, '0')}`;
      byDay.set(key, { day: key, articles: [], changes: [] });
    }

    const { drafts } = this.list({ includeLocal: false });
    for (const item of drafts) {
      const dateStr = (item.date || item.updatedAt || '').slice(0, 10);
      const bucket = byDay.get(dateStr);
      if (bucket) bucket.articles.push({ id: item.id, title: item.title });
    }

    if (this.database) {
      const rows = this.database.db.prepare(`
        SELECT day, article_id, MAX(title) AS title, COUNT(*) AS saves,
               SUM(added) AS added, SUM(removed) AS removed
        FROM edit_activity
        WHERE site_id = ? AND day LIKE ?
        GROUP BY day, article_id
      `).all(this.siteID, `${month}-%`);
      for (const row of rows) {
        const bucket = byDay.get(row.day);
        if (bucket) {
          bucket.changes.push({
            id: row.article_id,
            title: row.title,
            saves: Number(row.saves),
            added: Number(row.added),
            removed: Number(row.removed)
          });
        }
      }
    }

    return { days: [...byDay.values()] };
  }

  writingStats({ days = 180 } = {}) {
    const safeDays = Math.max(7, Math.min(365, Math.floor(Number(days) || 180)));
    const fmtLocalDay = dt => `${dt.getFullYear()}-${String(dt.getMonth() + 1).padStart(2, '0')}-${String(dt.getDate()).padStart(2, '0')}`;
    const today = new Date();
    today.setHours(12, 0, 0, 0);

    const byDay = new Map();
    const orderedDays = [];
    for (let offset = safeDays - 1; offset >= 0; offset -= 1) {
      const dt = new Date(today.getTime() - offset * 86_400_000);
      const day = fmtLocalDay(dt);
      const entry = { day, saves: 0, added: 0, removed: 0, articles: 0, score: 0, level: 0 };
      byDay.set(day, entry);
      orderedDays.push(entry);
    }
    const cutoffDay = orderedDays[0].day;

    const countWritingUnits = text => {
      const s = String(text || '').replace(/```[\s\S]*?```/gu, ' ').replace(/`[^`]*`/gu, ' ');
      const cjk = (s.match(/[\u3400-\u9fff\uf900-\ufaff]/gu) || []).length;
      const words = (s.replace(/[\u3400-\u9fff\uf900-\ufaff]/gu, ' ').match(/[A-Za-z0-9_'-]+/gu) || []).length;
      return cjk + words;
    };

    const goalPrefix = `wordGoal:${this.siteID}:`;
    const goalMap = new Map();
    if (this.database) {
      try {
        const goalRows = this.database.db.prepare(
          'SELECT key, value FROM runtime_state WHERE key LIKE ?'
        ).all(`${goalPrefix}%`);
        for (const r of goalRows) {
          const val = Number(r.value);
          if (Number.isInteger(val) && val > 0) goalMap.set(r.key.slice(goalPrefix.length), val);
        }
      } catch {}
    }

    let totalArticles = 0;
    let publishedCount = 0;
    let draftCount = 0;
    let totalWords = 0;
    let goalsSetCount = 0;
    let goalsMetCount = 0;
    const liveIDs = new Set();

    for (const rel of this.paths()) {
      const id = fileID(rel);
      let doc;
      try { doc = this.open(id); } catch { continue; }
      liveIDs.add(id);
      totalArticles += 1;
      if (doc.siteDraft) draftCount += 1;
      else publishedCount += 1;
      const words = countWritingUnits(doc.body);
      totalWords += words;
      const goal = goalMap.get(id);
      if (goal) {
        goalsSetCount += 1;
        if (words >= goal) goalsMetCount += 1;
      }
      const pubDay = (doc.date || '').slice(0, 10);
      const pubBucket = byDay.get(pubDay);
      if (pubBucket) pubBucket.articles += 1;
    }

    let localDraftCount = 0;
    if (this.database && this.structured) {
      const localRows = this.database.db.prepare(
        'SELECT id, body FROM local_drafts WHERE site_id = ?'
      ).all(this.siteID);
      localDraftCount = localRows.length;
      for (const r of localRows) {
        liveIDs.add(r.id);
        const words = countWritingUnits(r.body);
        totalWords += words;
        const goal = goalMap.get(r.id);
        if (goal) {
          goalsSetCount += 1;
          if (words >= goal) goalsMetCount += 1;
        }
      }
    }

    let totalSaves = 0;
    let totalAdded = 0;
    let totalRemoved = 0;
    const topArticles = [];
    if (this.database) {
      const dayRows = this.database.db.prepare(`
        SELECT day, COUNT(*) AS saves, COALESCE(SUM(added), 0) AS added, COALESCE(SUM(removed), 0) AS removed
        FROM edit_activity
        WHERE site_id = ? AND day >= ?
        GROUP BY day
      `).all(this.siteID, cutoffDay);
      for (const r of dayRows) {
        const bucket = byDay.get(r.day);
        if (!bucket) continue;
        bucket.saves = Number(r.saves) || 0;
        bucket.added = Number(r.added) || 0;
        bucket.removed = Number(r.removed) || 0;
        totalSaves += bucket.saves;
        totalAdded += bucket.added;
        totalRemoved += bucket.removed;
      }

      const artRows = this.database.db.prepare(`
        SELECT article_id, MAX(title) AS title, COUNT(*) AS saves,
               COALESCE(SUM(added), 0) AS added, COALESCE(SUM(removed), 0) AS removed,
               MAX(saved_at) AS last_saved_at
        FROM edit_activity
        WHERE site_id = ? AND day >= ?
        GROUP BY article_id
        ORDER BY saves DESC, added DESC, last_saved_at DESC
        LIMIT 12
      `).all(this.siteID, cutoffDay);
      for (const r of artRows) {
        if (topArticles.length >= 8) break;
        topArticles.push({
          id: r.article_id,
          title: r.title || r.article_id,
          saves: Number(r.saves) || 0,
          added: Number(r.added) || 0,
          removed: Number(r.removed) || 0,
          lastSavedAt: r.last_saved_at || '',
          exists: liveIDs.has(r.article_id)
        });
      }
    }

    let maxScore = 0;
    let activeDays = 0;
    for (const d of orderedDays) {
      d.score = d.added + d.removed + d.saves * 2 + d.articles * 5;
      if (d.score > 0) activeDays += 1;
      if (d.score > maxScore) maxScore = d.score;
    }
    for (const d of orderedDays) {
      if (d.score <= 0) d.level = 0;
      else if (maxScore <= 4) d.level = d.score >= maxScore ? 4 : 2;
      else {
        const ratio = d.score / maxScore;
        d.level = ratio >= 0.75 ? 4 : (ratio >= 0.45 ? 3 : (ratio >= 0.2 ? 2 : 1));
      }
    }

    let longestStreakDays = 0;
    let running = 0;
    for (const d of orderedDays) {
      if (d.saves > 0 || d.articles > 0) {
        running += 1;
        if (running > longestStreakDays) longestStreakDays = running;
      } else {
        running = 0;
      }
    }
    let currentStreakDays = 0;
    const lastIdx = orderedDays.length - 1;
    let cursor = lastIdx;
    if (cursor >= 0 && orderedDays[cursor].saves === 0 && orderedDays[cursor].articles === 0) {
      cursor -= 1;
    }
    while (cursor >= 0 && (orderedDays[cursor].saves > 0 || orderedDays[cursor].articles > 0)) {
      currentStreakDays += 1;
      cursor -= 1;
    }

    return {
      days: safeDays,
      summary: {
        totalArticles,
        publishedCount,
        draftCount,
        localDraftCount,
        totalWords,
        goalsSetCount,
        goalsMetCount,
        activeDays,
        currentStreakDays,
        longestStreakDays,
        totalSaves,
        totalAdded,
        totalRemoved
      },
      heatmap: orderedDays,
      topArticles
    };
  }

  createTranslation({ id, targetLanguage = 'en', localDraft = false }) {
    const lang = String(targetLanguage || '').trim().toLowerCase();
    if (!/^[a-z]{2,8}(?:-[a-z0-9]{2,8})?$/u.test(lang)) {
      throw new WorkbenchError(400, 'Specify a valid target language code.');
    }
    const source = this.open(id, { localDraft });
    const translatedTitle = `${source.title} (${lang})`;
    if (source.isLocalDraft) {
      const created = this.create(translatedTitle, randomUUID(), { localDraft: true });
      const saved = this.save({
        id: created.id,
        version: created.version,
        localDraft: true,
        summary: source.summary,
        tags: source.tags,
        categories: source.categories,
        authors: source.authors,
        body: source.body
      });
      return { draft: saved };
    }
    const rel = relativePath(id).join('/');
    const dir = rel.includes('/') ? rel.slice(0, rel.lastIndexOf('/')) : '';
    const stem = basename(rel, extname(rel));
    const candidateRel = `${dir ? `${dir}/` : ''}${stem}.${lang}-${randomUUID().slice(0, 6)}.md`;
    const newID = fileID(candidateRel);
    const parsed = parseMarkdownDocument('', candidateRel, { defaultFormat: this.frontMatterFormat, structured: true });
    const fullText = serializeMarkdownDocument(parsed, {
      title: translatedTitle,
      summary: source.summary,
      slug: source.slug ? `${source.slug}-${lang}` : '',
      date: source.date || new Date().toISOString(),
      tags: source.tags,
      categories: source.categories,
      authors: source.authors,
      siteDraft: true,
      body: source.body
    }, { defaultFormat: this.frontMatterFormat });
    this.checkNewArticle(candidateRel, fullText);
    const draft = this.withFile(newID, (path, _, parentDescriptor) => {
      writeFileAtomically(path, Buffer.from(fullText), { parentDescriptor });
      return this.document({ relative: candidateRel, ...readFile(path, maximumMarkdownBytes) }, newID);
    });
    return { draft };
  }

  search(query, { includeLocal = false } = {}) {
    if (typeof query !== 'string' || !query.trim() || query.length > 256) {
      throw new WorkbenchError(400, 'Enter a search term of up to 256 characters.');
    }
    const escaped = query.replace(/[.*+?^${}()|[\]\\]/gu, '\\$&');
    const pattern = new RegExp(escaped, 'iu');
    const hits = [];
    let total = 0;

    const inspectDoc = doc => {
      total += Buffer.byteLength(doc.body || '');
      if (total > maximumSearchBytes) {
        throw new WorkbenchError(413, 'There is too much Markdown for a workspace search. Choose a smaller directory.');
      }
      const fields = this.structured
        ? [
          ['title', doc.title || ''],
          ['summary', doc.summary || ''],
          ['tags', (doc.tags || []).join(' · ')],
          ['categories', (doc.categories || []).join(' · ')],
          ['slug', doc.slug || ''],
          ['body', doc.body || '']
        ]
        : [['title', doc.title || ''], ['body', doc.body || '']];
      for (const [field, text] of fields) {
        if (!text) continue;
        const match = pattern.exec(text);
        if (!match) continue;
        hits.push({
          id: doc.id,
          field,
          match: match[0],
          start: match.index,
          snippet: text.slice(Math.max(0, match.index - 45), match.index + match[0].length + 65)
        });
        break;
      }
    };

    for (const relative of this.paths()) {
      const id = fileID(relative);
      let doc;
      try { doc = this.open(id); } catch (error) {
        if ([404, 409, 422].includes(error.status)) continue;
        throw error;
      }
      inspectDoc(doc);
    }

    if (includeLocal && this.structured && this.database) {
      const rows = this.database.db.prepare('SELECT * FROM local_drafts WHERE site_id = ?').all(this.siteID);
      for (const row of rows) inspectDoc(this.localDraftDocument(row));
    }

    return { hits };
  }
}
