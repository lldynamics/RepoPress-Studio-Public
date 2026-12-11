import { execFile } from 'node:child_process';
import { createHash, randomUUID } from 'node:crypto';
import {
  closeSync, constants, createReadStream, existsSync, fstatSync, fsyncSync, linkSync, lstatSync, opendirSync,
  openSync, readSync, realpathSync, renameSync, statfsSync, unlinkSync, writeFileSync
} from 'node:fs';
import { basename, dirname, extname, join, relative as pathRelative } from 'node:path';
import { crc32 } from 'node:zlib';
import { promisify } from 'node:util';
import { zipEntryHeaders, zipDirectoryEnd, extractZipEntries, extractReadableHTML, htmlToMarkdown } from './document-extractors.mjs';
import { WorkbenchError } from './errors.mjs';
import { buildArticleFrontMatter, parseMarkdownDocument, quickExtractTitle, serializeMarkdownDocument } from './front-matter.mjs';
import { renderMarkdownPreview } from './markdown-preview.mjs';
import { fileID, maximumMarkdownBytes } from './markdown-store.mjs';

const execFileAsync = promisify(execFile);
const MAX_MIGRATION_BYTES = 6 * 1024 * 1024;
const SECRET_PATTERNS = [
  { name: 'Private Key Block', re: /-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----/u },
  { name: 'AWS Access Key', re: /\bAKIA[0-9A-Z]{16}\b/u },
  { name: 'GitHub Token', re: /\b(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{30,}\b/u },
  { name: 'API Secret Token', re: /\bsk-(?:proj-)?[A-Za-z0-9_-]{24,}\b/u }
];

function digest(value) {
  return createHash('sha256').update(value).digest('hex');
}

function pageFileID(rel) {
  return Buffer.from(rel).toString('base64url');
}

function safeReadTextFile(fullPath) {
  const fd = openSync(fullPath, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK);
  try {
    const info = fstatSync(fd, { bigint: true });
    if (!info.isFile() || info.nlink !== 1n || info.size > BigInt(maximumMarkdownBytes)) {
      throw new WorkbenchError(404, 'This site page is no longer available.');
    }
    const size = Number(info.size);
    const bytes = Buffer.alloc(size);
    let offset = 0;
    while (offset < size) {
      const n = readSync(fd, bytes, offset, size - offset, null);
      if (!n) break;
      offset += n;
    }
    const slice = bytes.subarray(0, offset);
    const source = new TextDecoder('utf-8', { fatal: true }).decode(slice);
    const version = digest(Buffer.concat([Buffer.from(`${info.dev}:${info.ino}:${info.mtimeNs}:`), slice]));
    return { source, version, info, bytes: slice };
  } finally {
    closeSync(fd);
  }
}

const SAFE_BUILD_ENV_KEYS = [
  'PATH', 'HOME', 'USER', 'LOGNAME', 'LANG', 'LC_ALL', 'TMPDIR', 'TEMP', 'TMP',
  'NODE_ENV', 'TZ', 'CI', 'SSL_CERT_FILE', 'SSL_CERT_DIR'
];
const MAX_MIGRATION_TICKETS = 16;

function buildSafeSubprocessEnv() {
  const env = {};
  for (const key of SAFE_BUILD_ENV_KEYS) {
    if (process.env[key] !== undefined) env[key] = process.env[key];
  }
  return env;
}

function pruneTicketMap(map, maxEntries = MAX_MIGRATION_TICKETS) {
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

function writePageAtomically(fullPath, text, { replace = false } = {}) {
  const dir = dirname(fullPath);
  const tmp = join(dir, `.repopress-page-${randomUUID()}.tmp`);
  const fd = openSync(tmp, 'wx', 0o644);
  try {
    try {
      writeFileSync(fd, Buffer.from(text, 'utf8'));
      fsyncSync(fd);
    } finally {
      closeSync(fd);
    }
    if (replace) renameSync(tmp, fullPath);
    else linkSync(tmp, fullPath);
  } finally {
    try { unlinkSync(tmp); } catch (e) { if (e.code !== 'ENOENT') throw e; }
  }
}

function decodeXMLText(raw) {
  return String(raw || '')
    .replace(/<!\[CDATA\[([\s\S]*?)\]\]>/gu, '$1')
    .replace(/&lt;/gu, '<')
    .replace(/&gt;/gu, '>')
    .replace(/&quot;/gu, '"')
    .replace(/&#39;/gu, "'")
    .replace(/&amp;/gu, '&')
    .trim();
}

function stripBasicHTML(html) {
  return String(html || '')
    .replace(/<br\s*\/?>/giu, '\n')
    .replace(/<\/(?:p|div|h[1-6]|li|blockquote)>/giu, '\n\n')
    .replace(/<[^>]+>/gu, '')
    .replace(/\n{3,}/gu, '\n\n')
    .trim();
}

function extractTag(block, names) {
  for (const name of names) {
    const escaped = name.replace(/[.*+?^${}()|[\]\\]/gu, '\\$&');
    const re = new RegExp(`<${escaped}(?:\\s[^>]*)?>([\\s\\S]*?)<\\/${escaped}>`, 'iu');
    const m = re.exec(block);
    if (m) return decodeXMLText(m[1]);
  }
  return '';
}

function parseMigrationDocument(name, bytes) {
  const ext = extname(String(name || '')).toLowerCase();

  if (ext === '.zip') {
    const entries = extractZipEntries(bytes, { maxEntries: 500, maxTotalBytes: 24 * 1024 * 1024 });
    const items = [];
    for (const [entryName, entryData] of entries) {
      const entryExt = extname(entryName).toLowerCase();
      if (!['.md', '.markdown', '.mdx'].includes(entryExt)) continue;
      let mdText;
      try { mdText = new TextDecoder('utf-8', { fatal: true }).decode(entryData); } catch { continue; }
      const parsed = parseMarkdownDocument(mdText.replace(/^\uFEFF/u, '').replace(/\r\n?/gu, '\n'), basename(entryName), { structured: true });
      items.push({
        isPrivate: parsed.meta.isPrivate,
        title: parsed.meta.title || basename(entryName, entryExt),
        slug: parsed.meta.slug || basename(entryName, entryExt),
        date: parsed.meta.date || '',
        summary: parsed.meta.summary || '',
        tags: parsed.meta.tags || [],
        originalURL: '',
        body: parsed.body
      });
    }
    if (!items.length) throw new WorkbenchError(422, 'No Markdown files found inside this ZIP archive.');
    return { source: `Markdown ZIP (${name})`, items };
  }

  const text = new TextDecoder('utf-8', { fatal: true }).decode(bytes);

  if (ext === '.html' || ext === '.htm') {
    const { title, summary, body } = extractReadableHTML(text);
    if (!body.trim()) throw new WorkbenchError(422, 'No article text found in the HTML file.');
    return { source: `HTML (${name})`, items: [{
      title: title || basename(name, ext), slug: '', date: '', summary, tags: [], originalURL: '', body
    }] };
  }

  if (ext === '.md' || ext === '.markdown' || ext === '.mdx') {
    const parsed = parseMarkdownDocument(text.replace(/^\uFEFF/u, '').replace(/\r\n?/gu, '\n'), name, { structured: true });
    return {
      source: `Markdown (${name})`,
      items: [{
        isPrivate: parsed.meta.isPrivate,
        title: parsed.meta.title || basename(name, ext),
        slug: parsed.meta.slug || basename(name, ext),
        date: parsed.meta.date || '',
        summary: parsed.meta.summary || '',
        tags: parsed.meta.tags || [],
        originalURL: '',
        body: parsed.body
      }]
    };
  }

  if (ext === '.json') {
    const parsed = JSON.parse(text);
    const list = Array.isArray(parsed)
      ? parsed
      : (Array.isArray(parsed?.posts) ? parsed.posts : (Array.isArray(parsed?.items) ? parsed.items : (Array.isArray(parsed?.articles) ? parsed.articles : [])));
    const items = list.slice(0, 500).map((entry, idx) => {
      const rawBody = String(entry?.markdown || entry?.body || entry?.content || entry?.html || '');
      const isHTML = !entry?.markdown && /<(?:p|div|h[1-6]|ul|ol|blockquote|pre)\b/iu.test(rawBody);
      return {
        title: String(entry?.title || `Imported Article ${idx + 1}`).trim(),
        slug: String(entry?.slug || '').trim(),
        date: String(entry?.date || entry?.publishedAt || entry?.created_at || '').trim(),
        summary: String(entry?.summary || entry?.description || '').trim(),
        tags: Array.isArray(entry?.tags) ? entry.tags.map(String) : [],
        originalURL: String(entry?.url || entry?.link || entry?.permalink || '').trim(),
        body: isHTML ? htmlToMarkdown(rawBody) : rawBody
      };
    });
    return { source: `JSON (${name})`, items };
  }

  // WXR / RSS / Atom XML
  const itemMatches = [...text.matchAll(/<(item|entry)\b[^>]*>([\s\S]*?)<\/\1>/giu)];
  if (!itemMatches.length) {
    throw new WorkbenchError(422, 'No importable articles found in this export file.');
  }
  const items = [];
  for (const match of itemMatches.slice(0, 500)) {
    const block = match[2];
    const postType = extractTag(block, ['wp:post_type']);
    if (postType && postType !== 'post' && postType !== 'page') continue;
    const title = extractTag(block, ['title']) || 'Untitled';
    const slug = extractTag(block, ['wp:post_name', 'id']);
    const originalURL = extractTag(block, ['link', 'guid']);
    const date = extractTag(block, ['wp:post_date_gmt', 'pubDate', 'published', 'updated']);
    const rawBody = extractTag(block, ['content:encoded', 'content', 'description', 'summary']);
    const summary = stripBasicHTML(extractTag(block, ['excerpt:encoded', 'summary'])).slice(0, 240);
    const tags = [...block.matchAll(/<category\b[^>]*>([\s\S]*?)<\/category>/giu)]
      .map(m => decodeXMLText(m[1]))
      .filter(Boolean)
      .slice(0, 24);
    const markdownBody = /<[a-z][^>]*>/iu.test(rawBody) ? htmlToMarkdown(rawBody) : rawBody.trim();
    items.push({
      title,
      slug: slug && !/^https?:/iu.test(slug) ? slug : '',
      date,
      summary,
      tags: [...new Set(tags)],
      originalURL: /^https?:\/\//iu.test(originalURL) ? originalURL : '',
      body: markdownBody
    });
  }
  return {
    source: text.includes('wp:post_type') ? `WordPress WXR (${name})` : `RSS / Atom (${name})`,
    items
  };
}

function slugify(value) {
  return String(value || '')
    .normalize('NFKD')
    .toLowerCase()
    .replace(/[^a-z0-9-]+/gu, '-')
    .replace(/-+/gu, '-')
    .replace(/^-|-$/gu, '')
    .slice(0, 64) || 'imported-article';
}

function measureDirBytes(rootDir, excluded = new Set()) {
  const maxEntries = 10_000;
  let bytes = 0;
  let files = 0;
  let visited = 0;
  const walk = (dir, depth) => {
    if (depth > 12 || visited > maxEntries || !existsSync(dir)) return;
    let handle;
    try { handle = opendirSync(dir); } catch { return; }
    try {
      for (let entry = handle.readSync(); entry; entry = handle.readSync()) {
        if (++visited > maxEntries) return;
        if (entry.name === '.git' || entry.name === 'node_modules') continue;
        const full = join(dir, entry.name);
        if (excluded.has(full)) continue;
        let st;
        try { st = lstatSync(full); } catch { continue; }
        if (st.isSymbolicLink()) continue;
        if (st.isDirectory()) walk(full, depth + 1);
        else if (st.isFile()) { bytes += st.size; files++; }
      }
    } finally {
      handle.closeSync();
    }
  };
  walk(rootDir, 0);
  return { bytes, files };
}

export class SiteService {
  constructor({ siteConfig, markdownStore, mediaStore, gitService, database = null, dataDir = null }) {
    this.siteConfig = siteConfig;
    this.markdownStore = markdownStore;
    this.mediaStore = mediaStore;
    this.gitService = gitService;
    this.database = database || markdownStore?.database || null;
    this.dataDir = dataDir || null;
    this.repoRoot = siteConfig.repoPath ? realpathSync(siteConfig.repoPath) : null;
    this.scope = digest(`site:${siteConfig.id}:${this.repoRoot || markdownStore.root}`).slice(0, 32);
    this._migrationTickets = new Map();
  }

  pagesDirectory() {
    if (!this.repoRoot) return null;
    // Parent of contentDir when contentDir is a subdir (e.g. content/posts -> content), else repoRoot.
    if (this.siteConfig.contentDir && this.siteConfig.contentDir.includes('/')) {
      const parentRel = dirname(this.siteConfig.contentDir);
      const candidate = join(this.repoRoot, parentRel);
      if (existsSync(candidate) && lstatSync(candidate).isDirectory()) return realpathSync(candidate);
    }
    return this.repoRoot;
  }

  listPages() {
    const dir = this.pagesDirectory();
    if (!dir) return [];
    const pages = [];
    const handle = opendirSync(dir);
    try {
      for (let entry = handle.readSync(); entry; entry = handle.readSync()) {
        if (entry.name.startsWith('.') || !entry.isFile() || extname(entry.name).toLowerCase() !== '.md') continue;
        const full = join(dir, entry.name);
        if (dirname(full) === this.markdownStore.root) continue;
        const st = lstatSync(full);
        if (st.isSymbolicLink() || st.nlink !== 1 || st.size > maximumMarkdownBytes) continue;
        try {
          const { source } = safeReadTextFile(full);
          const rel = pathRelative(this.repoRoot, full).replace(/\\/gu, '/');
          const parsed = parseMarkdownDocument(source.replace(/^\uFEFF/u, '').replace(/\r\n?/gu, '\n'), entry.name, { structured: true });
          const stem = basename(entry.name, '.md');
          const kind = stem === '_index' || stem === 'index' ? 'home' : 'standalone';
          const route = kind === 'home' ? '/' : `/${stem}`;
          pages.push({
            id: pageFileID(rel),
            title: parsed.meta.title || quickExtractTitle(source, stem),
            route,
            draft: Boolean(parsed.meta.siteDraft),
            kind
          });
        } catch {}
      }
    } finally {
      handle.closeSync();
    }
    pages.sort((a, b) => a.route.localeCompare(b.route));
    return pages;
  }

  resolvePagePath(id) {
    const dir = this.pagesDirectory();
    if (!dir || !this.repoRoot) throw new WorkbenchError(404, 'Site pages are unavailable.');
    let rel;
    try { rel = Buffer.from(String(id || ''), 'base64url').toString('utf8'); } catch {
      throw new WorkbenchError(404, 'Invalid page identifier.');
    }
    if (!rel || rel.includes('..') || rel.includes('\0') || rel.includes('\\') ||
        rel.startsWith('/') || basename(rel).startsWith('.') || extname(rel).toLowerCase() !== '.md') {
      throw new WorkbenchError(404, 'Invalid page identifier.');
    }
    const full = join(this.repoRoot, rel);
    if (dirname(full) !== dir) throw new WorkbenchError(403, 'Page path is outside the standalone pages directory.');
    return { full, rel };
  }

  openPage({ id, preview = false }) {
    const { full, rel } = this.resolvePagePath(id);
    const { source, version } = safeReadTextFile(full);
    const parsed = parseMarkdownDocument(source.replace(/^\uFEFF/u, '').replace(/\r\n?/gu, '\n'), basename(rel), { structured: true });
    const stem = basename(rel, '.md');
    const kind = stem === '_index' || stem === 'index' ? 'home' : 'standalone';
    const route = kind === 'home' ? '/' : `/${stem}`;
    const result = {
      id,
      title: parsed.meta.title || stem,
      kind,
      route,
      version,
      source
    };
    if (preview) {
      const rendered = renderMarkdownPreview(parsed.body, { sourceLines: false });
      result.html = rendered.html;
      result.figures = rendered.figures;
    }
    return result;
  }

  createPage({ title, filename, scope }) {
    if (scope && scope !== this.scope) throw new WorkbenchError(412, 'Site scope changed.');
    const dir = this.pagesDirectory();
    if (!dir || !this.repoRoot) throw new WorkbenchError(403, 'Creating standalone pages requires a site repository.');
    const cleanTitle = String(title || '').trim();
    if (!cleanTitle || cleanTitle.length > 240 || /[\r\n\u0000]/u.test(cleanTitle)) {
      throw new WorkbenchError(400, 'Enter a single-line page title.');
    }
    const cleanFile = String(filename || '').trim();
    if (!/^[A-Za-z0-9][A-Za-z0-9._-]{0,120}\.md$/u.test(cleanFile) || cleanFile.includes('..')) {
      throw new WorkbenchError(400, 'Use a simple .md filename (letters, numbers, hyphen, underscore).');
    }
    const full = join(dir, cleanFile);
    if (existsSync(full)) throw new WorkbenchError(409, 'A page with this filename already exists.');
    const content = buildArticleFrontMatter({
      title: cleanTitle,
      format: this.siteConfig.frontMatterFormat,
      draft: true
    });
    writePageAtomically(full, content, { replace: false });
    const rel = pathRelative(this.repoRoot, full).replace(/\\/gu, '/');
    const stem = basename(cleanFile, '.md');
    return {
      id: pageFileID(rel),
      title: cleanTitle,
      route: stem === '_index' || stem === 'index' ? '/' : `/${stem}`,
      draft: true,
      kind: stem === '_index' || stem === 'index' ? 'home' : 'standalone'
    };
  }

  savePage({ id, version, source }) {
    if (typeof source !== 'string' || !source.isWellFormed() || source.includes('\0') ||
        Buffer.byteLength(source) > maximumMarkdownBytes) {
      throw new WorkbenchError(400, 'Page source text is invalid or exceeds 1 MiB.');
    }
    const { full } = this.resolvePagePath(id);
    const current = safeReadTextFile(full);
    if (current.version !== version) {
      throw new WorkbenchError(409, 'This page changed on disk. Reload before saving.');
    }
    writePageAtomically(full, source, { replace: true });
    const updated = safeReadTextFile(full);
    return { ok: true, id, version: updated.version };
  }

  async overview({ sitesSummary, capabilities }) {
    const branch = this.gitService ? await this.gitService.currentBranch() : '';
    const pages = this.listPages();
    const canCreate = Boolean(this.pagesDirectory() && this.pagesDirectory() !== this.markdownStore.root);
    return {
      siteID: this.siteConfig.id,
      name: this.siteConfig.name,
      siteName: this.siteConfig.name,
      kind: this.siteConfig.ssg.toUpperCase(),
      branch,
      strategy: 'direct',
      provider: 'Git',
      polling: false,
      interval: 15,
      settingsVersion: 'server-config-readonly',
      scope: this.scope,
      canScan: Boolean(this.gitService?.hasIsolatedGitRepo()),
      canCreate,
      sites: sitesSummary,
      pages,
      scan: this.gitService?.lastScan || null,
      capabilities
    };
  }

  async healthReport() {
    const issues = [];
    let publicRisks = 0;
    let staleArticles = 0;
    const allPaths = this.markdownStore.paths();

    if (this.gitService && !this.gitService.hasIsolatedGitRepo()) {
      issues.push({
        severity: 'warning',
        category: 'repository',
        title: '站点未初始化 Git 仓库',
        detail: '当前站点目录缺少 .git，无法使用 Git 发布与冲突合并功能。'
      });
    } else if (this.gitService) {
      const { paths: conflicts } = await this.gitService.listConflicts();
      for (const p of conflicts) {
        issues.push({
          severity: 'error',
          category: 'repository',
          title: `存在未解决的 Git 合并冲突：${p}`,
          detail: '请在「Git 冲突」中解决并暂存后再发布。'
        });
      }
      const cfgWarnings = await this.gitService.inspectGitConfigSafety();
      for (const warn of cfgWarnings) {
        issues.push({
          severity: 'warning',
          category: 'repository',
          title: warn.title,
          detail: warn.detail
        });
      }
    }

    for (const rel of allPaths) {
      const id = fileID(rel);
      let doc;
      try { doc = this.markdownStore.open(id); } catch { continue; }

      if (!String(doc.title || '').trim()) {
        issues.push({
          severity: 'error', category: 'title', draftID: id, draftTitle: rel,
          title: '缺少文章标题', detail: `${rel} 未设置标题。`
        });
      } else if ([...doc.title].length > 60) {
        issues.push({
          severity: 'info', category: 'seo', draftID: id, draftTitle: doc.title,
          title: 'SEO 标题偏长', detail: `当前 ${[...doc.title].length} 字符，建议 ≤ 60 字符。`
        });
      }
      if (!String(doc.summary || '').trim()) {
        issues.push({
          severity: 'warning', category: 'summary', draftID: id, draftTitle: doc.title,
          title: '缺少文章摘要', detail: '补充摘要可改善搜索结果和分享卡片展示。'
        });
      }
      if (!String(doc.date || '').trim()) {
        issues.push({
          severity: 'warning', category: 'date', draftID: id, draftTitle: doc.title,
          title: '缺少发布日期', detail: '建议在文章信息中设置明确的发布日期。'
        });
      }

      // Check missing alt text on images
      const missingAltRe = /!\[\s*\]\(([^\s)]+)\)/gu;
      let altMatch;
      while ((altMatch = missingAltRe.exec(doc.body)) !== null) {
        issues.push({
          severity: 'warning', category: 'missingMediaAlt', draftID: id, draftTitle: doc.title,
          title: '图片缺少替代文字（alt）', detail: `图片 ${altMatch[1]} 未填写替代文字。`
        });
      }

      // Check potential secret exposure in public (non-draft) articles
      if (doc.siteDraft !== true) {
        for (const rule of SECRET_PATTERNS) {
          if (rule.re.test(doc.body)) {
            publicRisks++;
            issues.push({
              severity: 'error', category: 'publicRisk', draftID: id, draftTitle: doc.title,
              title: `疑似包含敏感凭据（${rule.name}）`,
              detail: '正式文章中检测到疑似私钥或 API Token，请在发布前清理或转为草稿。'
            });
          }
        }
      }

      if (doc.siteDraft === true) staleArticles++;
    }

    if (this.mediaStore) {
      const audit = this.mediaStore.auditMedia();
      for (const ref of audit.brokenReferences) {
        issues.push({
          severity: ref.isLink ? 'warning' : 'error',
          category: ref.isLink ? 'brokenInternalLink' : 'attachments',
          draftID: ref.draftID,
          draftTitle: ref.draftTitle,
          title: ref.isLink ? '站内链接失效' : '图片引用失效',
          detail: `${ref.rawPath}（第 ${ref.line} 行）`
        });
      }
    }

    const errorCount = issues.filter(i => i.severity === 'error').length;
    const warningCount = issues.filter(i => i.severity === 'warning').length;
    const infoCount = issues.filter(i => i.severity === 'info').length;
    const score = Math.max(0, Math.min(100, 100 - errorCount * 15 - warningCount * 5 - infoCount * 2));
    return {
      score,
      title: errorCount ? '需要处理错误' : (warningCount ? '存在优化建议' : '健康状态良好'),
      message: errorCount
        ? `发现 ${errorCount} 项错误与 ${warningCount} 项警告，建议优先修复阻断项。`
        : (warningCount ? `无阻断错误，有 ${warningCount} 项可优化提醒。` : '站点内容、链接与媒体状态均正常。'),
      errorCount,
      warningCount,
      counts: {
        drafts: allPaths.length,
        errors: errorCount,
        warnings: warningCount,
        publicRisks,
        staleArticles
      },
      repository: {
        status: this.gitService?.lastScan?.status || (this.gitService?.hasIsolatedGitRepo() ? '已识别 Git 仓库' : '未初始化 Git')
      },
      issues
    };
  }

  async runBuildPreflight() {
    const cmd = this.siteConfig.capabilities?.buildCommand;
    if (!Array.isArray(cmd) || !cmd.length || !this.repoRoot) {
      throw new WorkbenchError(403, 'Build check command is not configured for this site.');
    }
    const [bin, ...args] = cmd;
    try {
      const { stdout, stderr } = await execFileAsync(bin, args, {
        cwd: this.repoRoot,
        shell: false,
        timeout: 120_000,
        maxBuffer: 2 * 1024 * 1024,
        env: buildSafeSubprocessEnv()
      });
      const combined = `${stdout}\n${stderr}`.trim();
      return {
        status: 'passed',
        exitCode: 0,
        message: combined ? combined.slice(0, 1500) : `命令 ${cmd.join(' ')} 检查通过。`,
        output: combined.slice(0, 8000)
      };
    } catch (error) {
      const combined = `${error.stdout || ''}\n${error.stderr || error.message || ''}`.trim();
      return {
        status: 'failed',
        exitCode: typeof error.code === 'number' ? error.code : 1,
        message: combined ? combined.slice(0, 1500) : `命令 ${cmd.join(' ')} 执行失败。`,
        output: combined.slice(0, 8000)
      };
    }
  }

  previewMigration({ name, data }) {
    if (typeof data !== 'string' || !data.length) throw new WorkbenchError(400, 'Export file data is missing.');
    const cleaned = data.replace(/\s+/gu, '');
    if (!/^[A-Za-z0-9+/]*={0,2}$/u.test(cleaned)) throw new WorkbenchError(400, 'Invalid base64 export file.');
    const buf = Buffer.from(cleaned, 'base64');
    if (buf.length > MAX_MIGRATION_BYTES) throw new WorkbenchError(413, 'Export file exceeds 6 MiB.');

    const parsed = parseMigrationDocument(name || 'export.xml', buf);
    const existingBySlug = new Map();
    for (const rel of this.markdownStore.paths()) {
      const id = fileID(rel);
      try {
        const doc = this.markdownStore.open(id);
        const key = slugify(doc.slug || basename(rel, '.md'));
        existingBySlug.set(key, { id, rel, doc });
      } catch {}
    }

    const planned = [];
    let imageRefs = 0;
    for (let idx = 0; idx < parsed.items.length; idx++) {
      const item = parsed.items[idx];
      imageRefs += (item.body.match(/!\[[^\]]*\]\([^)]+\)/gu) || []).length;
      const key = slugify(item.slug || item.title);
      const existing = existingBySlug.get(key);
      let state = 'insert';
      let targetPath = `${key}.md`;
      if (existing) {
        targetPath = existing.rel;
        state = existing.doc.body.trim() === item.body.trim() && existing.doc.title === item.title && (!item.isPrivate || existing.doc.isPrivate) ? 'unchanged' : 'update';
      }
      planned.push({
        id: `mig-${idx + 1}`,
        title: item.title,
        path: targetPath,
        state,
        selectable: state === 'insert' || state === 'update',
        excerpt: item.body.slice(0, 280),
        _payload: item,
        _existingID: existing?.id || null,
        _existingVersion: existing?.doc.version
      });
    }

    const ticket = randomUUID();
    pruneTicketMap(this._migrationTickets);
    this._migrationTickets.set(ticket, {
      expiresAt: Date.now() + 10 * 60_000,
      items: planned
    });

    const redirectRows = [];
    for (const item of planned) {
      const orig = item._payload.originalURL;
      if (orig) {
        let oldPath = orig;
        try { oldPath = new URL(orig).pathname; } catch {}
        const newRoute = '/' + slugify(item._payload.slug || item._payload.title);
        if (oldPath && oldPath !== newRoute) {
          redirectRows.push(`"${oldPath.replace(/"/gu, '""')}","${newRoute.replace(/"/gu, '""')}"`);
        }
      }
    }
    const redirectTableCSV = redirectRows.length ? `from,to\n${redirectRows.join('\n')}\n` : '';

    return {
      ticket,
      source: parsed.source,
      images: imageRefs,
      redirects: redirectRows.length,
      redirectTableCSV,
      items: planned.map(({ _payload, _existingID, _existingVersion, ...pub }) => pub)
    };
  }

  confirmMigration({ ticket, ids }) {
    const plan = this._migrationTickets.get(ticket);
    this._migrationTickets.delete(ticket);
    if (!plan || plan.expiresAt <= Date.now()) {
      throw new WorkbenchError(410, 'The migration preview expired. Upload the export file again.');
    }
    const chosen = new Set(Array.isArray(ids) ? ids : []);
    if (!chosen.size) throw new WorkbenchError(400, 'Select at least one article to import.');

    for (const item of plan.items) {
      if (chosen.has(item.id) && item._existingID && this.markdownStore.open(item._existingID).version !== item._existingVersion) {
        throw new WorkbenchError(409, 'An article changed since the migration preview. Review the export again.');
      }
    }
    let inserted = 0;
    let updated = 0;
    for (const item of plan.items) {
      if (!chosen.has(item.id) || !item.selectable) continue;
      if (item.state === 'update' && item._existingID) {
        const current = this.markdownStore.open(item._existingID);
        this.markdownStore.save({
          id: current.id,
          version: item._existingVersion,
          ...(item._payload.isPrivate ? { isPrivate: true } : {}),
          title: item._payload.title,
          summary: item._payload.summary || current.summary,
          tags: item._payload.tags.length ? item._payload.tags : current.tags,
          date: item._payload.date || current.date,
          body: item._payload.body
        });
        updated++;
      } else {
        const created = this.markdownStore.create(item._payload.title, randomUUID());
        this.markdownStore.save({
          id: created.id,
          version: created.version,
          isPrivate: Boolean(item._payload.isPrivate),
          summary: item._payload.summary,
          slug: item._payload.slug || slugify(item._payload.title),
          date: item._payload.date || new Date().toISOString(),
          tags: item._payload.tags,
          siteDraft: true,
          body: item._payload.body
        });
        inserted++;
      }
    }
    return { inserted, updated };
  }

  storageReport() {
    const breakdown = [];
    const countedPaths = new Set();

    let mediaBytes = 0;
    let mediaCount = 0;
    if (this.mediaStore) {
      try {
        const scan = this.mediaStore.scanAssets();
        mediaCount = scan.images.length;
        for (const image of scan.images) {
          mediaBytes += image.bytes || 0;
          countedPaths.add(join(this.mediaStore.repoRoot, image.path));
        }
      } catch {}
    }
    if (this.database?.trashDir) countedPaths.add(this.database.trashDir);
    if (this.database?.persistent) {
      for (const suffix of ['', '-wal', '-shm']) countedPaths.add(this.database.path + suffix);
    }
    const contentStats = measureDirBytes(this.markdownStore.root, countedPaths);
    breakdown.push({ id: 'content', label: '站点文章目录', bytes: contentStats.bytes, files: contentStats.files });
    breakdown.push({ id: 'media', label: '站点图片资源', bytes: mediaBytes, files: mediaCount });

    let dbBytes = 0;
    let dbFiles = 0;
    let trashBytes = 0;
    let trashFiles = 0;
    if (this.database?.persistent && this.database.path && this.database.path !== ':memory:') {
      for (const suffix of ['', '-wal', '-shm']) {
        try {
          const st = lstatSync(this.database.path + suffix);
          if (st.isFile()) { dbBytes += st.size; dbFiles++; }
        } catch {}
      }
      if (this.database.trashDir) {
        const t = measureDirBytes(this.database.trashDir);
        trashBytes = t.bytes;
        trashFiles = t.files;
      }
    }
    breakdown.push({ id: 'database', label: '工作台数据库（资料库 / RSS / 历史）', bytes: dbBytes, files: dbFiles });
    breakdown.push({ id: 'trash', label: '回收站暂存', bytes: trashBytes, files: trashFiles });

    const totalManagedBytes = breakdown.reduce((sum, item) => sum + item.bytes, 0);
    const volumes = [];
    const checkedPaths = new Set();
    for (const [id, label, path] of [
      ['data', '数据目录所在卷', this.dataDir || (this.database?.trashDir ? dirname(this.database.trashDir) : null)],
      ['site', '站点仓库所在卷', this.repoRoot || this.markdownStore.root]
    ]) {
      if (!path || checkedPaths.has(path) || !existsSync(path)) continue;
      checkedPaths.add(path);
      try {
        const fsInfo = statfsSync(path);
        const totalBytes = Number(fsInfo.blocks) * Number(fsInfo.bsize);
        const availableBytes = Number(fsInfo.bavail) * Number(fsInfo.bsize);
        volumes.push({
          id,
          label,
          totalBytes,
          availableBytes,
          usedBytes: Math.max(0, totalBytes - availableBytes)
        });
      } catch {}
    }

    return {
      totalManagedBytes,
      breakdown,
      volumes
    };
  }

  async exportWorkspaceBackup(consume) {
    if (!this.database) throw new WorkbenchError(503, 'Workspace backup requires a configured database.');
    return this.database.withBackupSnapshot(async path => {
      let size = 0;
      let crc = 0;
      const hash = createHash('sha256');
      for await (const chunk of createReadStream(path)) {
        size += chunk.length;
        if (size > 512 * 1024 * 1024) throw new WorkbenchError(413, 'ZIP export exceeds size limit.');
        hash.update(chunk);
        crc = crc32(chunk, crc);
      }
      const sha256 = hash.digest('hex');
      const exportedAt = new Date().toISOString();
      const manifest = {
        format: 'repopress-workbench-backup-v1', exportedAt, siteID: this.siteConfig.id,
        siteName: this.siteConfig.name, ssg: this.siteConfig.ssg, excludesSecrets: true,
        files: [{ name: 'workbench.db', bytes: size, sha256 }]
      };
      const meta = Buffer.from(JSON.stringify(manifest, null, 2) + '\n');
      const metaName = Buffer.from('manifest.json');
      const dbName = Buffer.from('workbench.db');
      const first = zipEntryHeaders(metaName, 0, crc32(meta), meta.length, meta.length, 0);
      const offset = first.local.length + metaName.length + meta.length;
      const second = zipEntryHeaders(dbName, 0, crc, size, size, offset);
      const directory = Buffer.concat([first.central, metaName, second.central, dbName]);
      const centralOffset = offset + second.local.length + dbName.length + size;
      const end = zipDirectoryEnd(2, directory.length, centralOffset);
      const length = centralOffset + directory.length + end.length;
      const filename = `repopress-backup-${slugify(this.siteConfig.name)}-${exportedAt.slice(0, 10)}.zip`;
      async function* bytes() {
        yield Buffer.concat([first.local, metaName, meta, second.local, dbName]);
        yield* createReadStream(path);
        yield directory;
        yield end;
      }
      const result = await consume({ filename, size: length, mimeType: 'application/zip', sha256, exportedAt }, bytes());
      this.database.logOperation({ siteID: this.siteConfig.id, category: 'system', action: 'backup-export',
        summary: `导出在线数据库备份 ${filename} (${length} B)` });
      return result;
    });
  }
}
