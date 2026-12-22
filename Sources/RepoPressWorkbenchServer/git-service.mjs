import { checkRemoteReceipts, recoverAbandonedReceipts, reviewedIndex } from './publication-recovery.mjs';
import { editorialPreflight, extractMarkdownImages } from './editor-helpers.mjs';
import { execFile } from 'node:child_process';
import { createHash, randomUUID } from 'node:crypto';
import {
  chmodSync, closeSync, constants, copyFileSync, existsSync, fstatSync, fsyncSync, lstatSync, mkdtempSync, openSync, readFileSync,
  readSync, realpathSync, renameSync, rmSync, unlinkSync, writeFileSync
} from 'node:fs';
import { dirname, extname, join, relative as pathRelative } from 'node:path';
import { tmpdir } from 'node:os';
import { promisify } from 'node:util';
import { safeRemoteFetch } from './ssrf-fetch.mjs';
import { WorkbenchError } from './errors.mjs';
import { parseMarkdownDocument, serializeMarkdownDocument } from './front-matter.mjs';
import { fileID } from './markdown-store.mjs';

const execFileAsync = promisify(execFile);
const PLAN_TTL_MS = 10 * 60_000;
const MAX_PATCH_CHARS = 8192;

function sha256(text) {
  return createHash('sha256').update(String(text ?? '')).digest('hex');
}

const SAFE_GIT_ENV_KEYS = [
  'PATH', 'HOME', 'USER', 'LOGNAME', 'LANG', 'TMPDIR', 'TEMP', 'TMP',
  'SSH_AUTH_SOCK', 'SSH_AGENT_PID', 'GIT_SSH', 'GIT_SSH_COMMAND',
  'GIT_CONFIG_GLOBAL', 'GIT_CONFIG_NOSYSTEM', 'GIT_AUTHOR_NAME',
  'GIT_AUTHOR_EMAIL', 'GIT_COMMITTER_NAME', 'GIT_COMMITTER_EMAIL',
  'SSL_CERT_FILE', 'SSL_CERT_DIR', 'HTTP_PROXY', 'HTTPS_PROXY', 'NO_PROXY',
  'http_proxy', 'https_proxy', 'no_proxy'
];

function buildSafeGitEnv(repoRoot) {
  const env = {
    GIT_TERMINAL_PROMPT: '0',
    GIT_CEILING_DIRECTORIES: dirname(repoRoot),
    LC_ALL: 'C'
  };
  for (const key of SAFE_GIT_ENV_KEYS) {
    if (process.env[key] !== undefined) env[key] = process.env[key];
  }
  return env;
}

function sanitizeGitErrorDetail(raw) {
  return String(raw || 'Git command failed.')
    .replace(/([a-zA-Z][a-zA-Z0-9+.-]*:\/\/)([^/\s@]+)@/gu, '$1***@')
    .trim()
    .slice(0, 600);
}

function parsePorcelainPath(rawPath) {
  let p = String(rawPath || '').replace(/^"|"$/gu, '');
  const arrowIdx = p.indexOf(' -> ');
  if (arrowIdx !== -1) {
    p = p.slice(arrowIdx + 4).replace(/^"|"$/gu, '');
  }
  return p;
}

function writeAtomically(filePath, text) {
  const dir = dirname(filePath);
  const tmp = join(dir, `.repopress-git-${randomUUID()}.tmp`);
  const fd = openSync(tmp, 'wx', 0o644);
  try {
    try {
      writeFileSync(fd, Buffer.from(text, 'utf8'));
      fsyncSync(fd);
    } finally {
      closeSync(fd);
    }
    renameSync(tmp, filePath);
  } finally {
    try { unlinkSync(tmp); } catch (e) { if (e.code !== 'ENOENT') throw e; }
  }
}

// Ignore only complete examples already present verbatim on both sides. A real
// conflict inside a code fence still needs to be resolved.
function sharedConflictExamples(ours, theirs) {
  const examples = [];
  const fences = /^(`{3,}|~{3,})[^\n]*\n[\s\S]*?^\1[ \t]*\r?$/gmu;
  let remaining = theirs ?? '';
  for (const [block] of (ours ?? '').matchAll(fences)) {
    if (!/^<{7,}/mu.test(block) || !remaining.includes(block)) continue;
    examples.push(block);
    remaining = remaining.replace(block, '');
  }
  return examples;
}

function maskExamples(text, examples) {
  for (const example of examples) text = text.replace(example, () => example.replace(/[^\n]/gu, ' '));
  return text;
}

function parseConflictBlocks(workingText, oursBody, theirsBody) {
  const blocks = [];
  const lines = String(workingText || '').split('\n');
  let idx = 0;
  const fence = /^(?:---|\+\+\+)$/u.test(lines[0]?.trim()) ? lines[0].trim() : null;
  const headerEnd = fence ? lines.findIndex((line, i) => i > 0 && line.trim() === fence) : -1;
  let blockNo = 0;
  while (idx < lines.length) {
    if (lines[idx].startsWith('<<<<<<<')) {
      const startLine = idx + 1;
      idx++;
      const localLines = [];
      const baseLines = [];
      const remoteLines = [];
      let section = 'local';
      while (idx < lines.length && !lines[idx].startsWith('>>>>>>>')) {
        if (lines[idx].startsWith('|||||||')) { section = 'base'; idx++; continue; }
        if (lines[idx].startsWith('=======')) { section = 'remote'; idx++; continue; }
        if (section === 'local') localLines.push(lines[idx]);
        else if (section === 'base') baseLines.push(lines[idx]);
        else remoteLines.push(lines[idx]);
        idx++;
      }
      const endLine = idx + 1;
      blockNo++;
      blocks.push({
        id: `block-${blockNo}`,
        label: `${startLine}–${endLine}`,
        metadata: startLine <= headerEnd,
        base: baseLines.join('\n'),
        local: localLines.join('\n'),
        remote: remoteLines.join('\n')
      });
    }
    idx++;
  }
  if (!blocks.length && oursBody !== theirsBody) {
    blocks.push({
      id: 'block-1',
      label: '1',
      base: '',
      local: oursBody ?? '',
      remote: theirsBody ?? ''
    });
  }
  return blocks;
}

export class GitService {
  constructor({ siteConfig, markdownStore, mediaStore, database, tools = {}, allowLoopbackForTest = false, onPublishEvent = null }) {
    this.siteConfig = siteConfig;
    this.allowLoopbackForTest = allowLoopbackForTest;
    this.markdownStore = markdownStore;
    this.mediaStore = mediaStore;
    this.database = database;
    this.gitBin = tools.git || 'git';
    this.onPublishEvent = onPublishEvent;
    this.repoRoot = siteConfig.repoPath ? realpathSync(siteConfig.repoPath) : null;
    this.statusState = {
      running: false,
      phase: '',
      message: '',
      deployChecking: false,
      deployMessage: ''
    };
    this.lastScan = null;
    this._mutexTail = Promise.resolve();
  }

  reconcilePublicationReceipts(receiptID = null) {
    return this.withMutex(() => this.reconcileUnderLock(receiptID));
  }

  async reconcileUnderLock(receiptID = null) {
    if (!this.database) return;
    recoverAbandonedReceipts(this.database.db, this.siteConfig.id);
    if (this.hasIsolatedGitRepo()) await checkRemoteReceipts(this, receiptID);
  }

  withMutex(fn) {
    const run = this._mutexTail.then(fn, fn);
    this._mutexTail = run.then(() => undefined, () => undefined);
    return run;
  }

  emitStatus(patch) {
    this.statusState = { ...this.statusState, ...patch };
    if (typeof this.onPublishEvent === 'function') {
      this.onPublishEvent(this.statusState);
    }
  }

  getStatus() {
    return { ...this.statusState };
  }

  // Reuse only a previously validated branch while the repository and HEAD
  // fingerprints are unchanged. Linked worktrees keep using Git's own resolver.
  async writingBranch() {
    const gitDir = join(this.repoRoot, '.git');
    const stamp = () => {
      const dir = lstatSync(gitDir, { bigint: true });
      if (!dir.isDirectory()) return null;
      const head = lstatSync(join(gitDir, 'HEAD'), { bigint: true });
      return head.isFile() ? [dir.dev, dir.ino, head.ino, head.size, head.mtimeNs, head.ctimeNs].join(':') : null;
    };
    const before = stamp();
    if (before && this.branchCache?.stamp === before) return this.branchCache.branch;
    const branch = await this.currentBranch({ requireAttached: true, timeout: 1500 });
    if (before && stamp() === before) this.branchCache = { stamp: before, branch };
    return branch;
  }

  // A push receipt covers the entire committed tree, even when the plan was
  // prepared for one file. Never infer a push from HEAD or a clean worktree.
  async writingPublication() {
    if (!this.database || !this.hasIsolatedGitRepo()) return null;
    const db = this.database.db;
    if (!db.prepare("SELECT 1 FROM publish_receipts WHERE site_id=? AND phase='pushed' LIMIT 1")
      .get(this.siteConfig.id)) return null;
    try {
      const branch = await this.writingBranch();
      const row = db.prepare(`SELECT r.commit_sha, f.verified_sha FROM publish_receipts r
        LEFT JOIN publish_followup f ON f.receipt_id=r.id
        WHERE r.site_id=? AND r.branch=? AND r.phase='pushed' ORDER BY r.rowid DESC LIMIT 1`)
        .get(this.siteConfig.id, branch);
      const commit = row?.commit_sha;
      if (!/^(?:[0-9a-f]{40}|[0-9a-f]{64})$/u.test(commit)) return null;
      if (this.pushedTree?.commit !== commit) {
        const root = pathRelative(this.repoRoot, this.markdownStore.root) || '.';
        const tree = await this.runGit(['--literal-pathspecs', 'ls-tree', '-r', '-z', commit, '--', root],
          { timeout: 4000, localOnly: true });
        const blobs = new Map();
        for (const line of tree.stdout.split('\0')) {
          const entry = /^100(?:644|755) blob ([0-9a-f]+)\t(.+\.md)$/iu.exec(line);
          if (!entry) continue;
          const id = this.articleIDFromRepoRelative(entry[2]);
          if (id) blobs.set(id, entry[1]);
        }
        this.pushedTree = { commit, blobs };
      }
      return { blobs: this.pushedTree.blobs, deployed: row.verified_sha === commit };
    } catch {
      // A detached branch, unavailable Git or missing objects must not block writing.
      return null;
    }
  }

  async reviewWritingList(rows, filter) {
    const cache = new Map();
    const context = [this.hasIsolatedGitRepo(), this.siteConfig.capabilities.allowGitPush].join(':');
    for (const [index, row] of rows.entries()) {
      if (row.localDraft || typeof row.siteDraft !== 'boolean') continue;
      if (index && index % 16 === 0) await new Promise(resolve => setImmediate(resolve));
      const stamp = this.markdownStore.reviewStamp(row.id);
      let entry = this.reviewCache?.get(row.id);
      if (!stamp || stamp !== entry?.stamp || context !== entry.context) {
        let doc;
        try { doc = this.markdownStore.open(row.id); } catch { /* Report unavailable article below. */ }
        const { errorCount, warningCount } = this.articleReview({ id: row.id }, doc);
        // Media can change independently of the Markdown file. Never cache its validation.
        entry = { stamp, context, errorCount, warningCount,
          reusable: Boolean(doc && !doc.coverAttachmentID && !doc.figures.length) };
      }
      if (entry.reusable && stamp) cache.set(row.id, entry);
      const { errorCount, warningCount } = entry;
      if (errorCount || (filter === 'attention' && warningCount)) row.reviewMatch = filter;
    }
    this.reviewCache = cache;
  }

  hasIsolatedGitRepo() {
    if (!this.repoRoot) return false;
    return existsSync(join(this.repoRoot, '.git'));
  }

  async runGit(args, { timeout = 60_000, allowFailure = false, indexFile, localOnly = false } = {}) {
    if (!this.hasIsolatedGitRepo()) {
      throw new WorkbenchError(400, 'This site does not have a local .git repository.');
    }
    const env = buildSafeGitEnv(this.repoRoot);
    if (localOnly) env.GIT_NO_LAZY_FETCH = '1';
    if (indexFile) env.GIT_INDEX_FILE = indexFile;
    // Neutralize dangerous repository-local .git/config execution hooks (fsmonitor,
    // hooksPath, ext:: protocol, pager, and untrusted core.sshCommand) while still
    // honoring explicit operator-supplied GIT_SSH / GIT_SSH_COMMAND env variables.
    const safetyArgs = [
      '-c', 'core.quotepath=false',
      '-c', 'core.fsmonitor=false',
      '-c', 'core.hooksPath=/dev/null',
      '-c', 'core.pager=cat',
      '-c', 'protocol.ext.allow=never'
    ];
    if (env.GIT_SSH === undefined && env.GIT_SSH_COMMAND === undefined) {
      safetyArgs.push('-c', 'core.sshCommand=ssh');
    }
    if (localOnly) {
      safetyArgs.push('-c', 'credential.helper=');
    }
    const fullArgs = [...safetyArgs, ...args];
    try {
      const { stdout, stderr } = await execFileAsync(this.gitBin, fullArgs, {
        cwd: this.repoRoot,
        shell: false,
        timeout,
        maxBuffer: 4 * 1024 * 1024,
        env
      });
      return { ok: true, stdout, stderr };
    } catch (error) {
      if (allowFailure) {
        return {
          ok: false,
          code: error.code,
          stdout: String(error.stdout || ''),
          stderr: sanitizeGitErrorDetail(error.stderr || error.message || '')
        };
      }
      throw new WorkbenchError(500, sanitizeGitErrorDetail(error.stderr || error.stdout || error.message));
    }
  }

  async assertRepoRootIntegrity(timeout) {
    if (!this.hasIsolatedGitRepo()) {
      throw new WorkbenchError(400, 'This site does not have a local .git repository.');
    }
    const top = await this.runGit(['rev-parse', '--show-toplevel'], { timeout });
    const resolvedTop = realpathSync(top.stdout.trim());
    if (resolvedTop !== this.repoRoot) {
      throw new WorkbenchError(403, 'Git repository root does not match the declared site directory.');
    }
  }

  async currentBranch({ requireAttached = false, timeout } = {}) {
    if (!this.hasIsolatedGitRepo()) return '';
    await this.assertRepoRootIntegrity(timeout);
    const res = await this.runGit(['symbolic-ref', '--short', 'HEAD'], { allowFailure: true, timeout });
    if (res.ok && res.stdout.trim()) return res.stdout.trim();
    if (requireAttached) {
      throw new WorkbenchError(409, 'Repository is in a detached HEAD state. Checkout a branch before publishing.');
    }
    const rev = await this.runGit(['rev-parse', '--short', 'HEAD'], { allowFailure: true });
    return rev.ok ? rev.stdout.trim() : 'main';
  }

  async hasOriginRemote() {
    const res = await this.runGit(['remote', 'get-url', 'origin'], { allowFailure: true });
    return res.ok && Boolean(res.stdout.trim());
  }

  articleRepoRelativePath(articleID) {
    if (!this.repoRoot) throw new WorkbenchError(400, 'Repository root is not configured.');
    const contentRel = Buffer.from(articleID, 'base64url').toString('utf8');
    const full = join(this.markdownStore.root, contentRel);
    const rel = pathRelative(this.repoRoot, full).replace(/\\/gu, '/');
    if (rel.startsWith('..') || rel.startsWith('/')) {
      throw new WorkbenchError(403, 'Article path escapes repository root.');
    }
    return rel;
  }

  articleIDFromRepoRelative(repoRel) {
    const full = join(this.repoRoot, repoRel);
    const relFromContent = pathRelative(this.markdownStore.root, full).replace(/\\/gu, '/');
    if (!relFromContent || relFromContent.startsWith('..') || extname(relFromContent).toLowerCase() !== '.md') {
      return null;
    }
    return fileID(relFromContent);
  }

  async preflightArticle(payload = {}) {
    let doc;
    if (payload.id) {
      try { doc = this.markdownStore.open(payload.id, { localDraft: Boolean(payload.localDraft) }); }
      catch { /* Surface the same article error as the writing list. */ }
    }
    return this.articleReview(payload, doc);
  }

  articleReview(payload, doc) {
    const issues = [];
    const draftID = payload.id || '';
    if (draftID && !doc) {
      issues.push({
        severity: 'error', source: 'article', field: 'body',
        title: '文章不可用', message: '无法读取当前文章，请刷新后重试。', draftID
      });
    }

    const title = payload.title ?? doc?.title ?? '';
    const summary = payload.summary ?? doc?.summary ?? '';
    const body = payload.body ?? doc?.body ?? '';
    const siteDraft = typeof payload.siteDraft === 'boolean' ? payload.siteDraft : doc?.siteDraft;
    const isLocalDraft = Boolean(payload.localDraft ?? doc?.isLocalDraft);

    if (!this.hasIsolatedGitRepo()) {
      issues.push({
        severity: 'error', source: 'site', field: 'repository',
        title: '未检测到 Git 仓库', message: '站点目录缺少 .git，无法通过 Git 发布。'
      });
    } else if (!this.siteConfig.capabilities.allowGitPush) {
      issues.push({
        severity: 'warning', source: 'site', field: 'repository',
        title: '服务端未放行 Git 推送', message: '请在服务端 workbench.json 中为此站点开启 capabilities.allowGitPush。'
      });
    }

    if (doc) {
      if (isLocalDraft) {
        issues.push({
          severity: 'error', source: 'article', field: 'draft', draftID,
          title: '仅本地草稿不能直接发布', message: '请先点击「加入当前站点」将其转为站点文章。'
        });
      }
      if (siteDraft === true) {
        issues.push({
          severity: 'error', source: 'article', field: 'draft', draftID,
          title: '文章仍标记为草稿', message: '取消「网站草稿」并保存后再准备发布。'
        });
      }
      if (!String(title).trim()) {
        issues.push({
          severity: 'error', source: 'article', field: 'title', draftID,
          title: '缺少文章标题', message: '请填写文章标题。'
        });
      } else if ([...String(title).trim()].length > 60) {
        issues.push({
          severity: 'warning', source: 'article', field: 'title', draftID,
          title: '标题偏长', message: '建议控制在 60 个字符以内以优化搜索展示。'
        });
      }
      if (!String(summary).trim()) {
        issues.push({
          severity: 'warning', source: 'article', field: 'summary', draftID,
          title: '缺少文章摘要', message: '建议补充摘要用于 SEO 与社交卡片预览。'
        });
      }
      if (!String(body).trim()) {
        issues.push({
          severity: 'error', source: 'article', field: 'body', draftID,
          title: '正文为空', message: '请填写正文内容后再发布。'
        });
      } else {
        issues.push(...editorialPreflight(String(body), draftID));
      }
      if (!isLocalDraft && this.mediaStore) {
        const rel = Buffer.from(draftID, 'base64url').toString('utf8');
        const images = extractMarkdownImages(body);
        const cover = payload.coverAttachmentID ?? doc.coverAttachmentID;
        if (cover) images.push({ rawPath: cover, cover: true });
        for (const image of images) {
          const rawSrc = image.rawPath;
          if (/^[a-z][a-z0-9+.-]*:|^\/\//iu.test(rawSrc)) continue;
          if (!this.mediaStore.resolveImageReference(rawSrc, rel)) {
            issues.push({
              severity: 'error', source: 'article', field: image.cover ? 'coverAttachmentID' : 'body', draftID,
              title: image.cover ? '封面图片不存在' : '存在失效图片引用', message: `未找到本地图片：${rawSrc}`,
              ...(!image.cover && { range: { location: image.location, length: image.fullMatch.length } })
            });
          }
        }
      }
    }

    const errorCount = issues.filter(i => i.severity === 'error').length;
    const warningCount = issues.filter(i => i.severity === 'warning').length;
    return {
      canPublish: errorCount === 0,
      errorCount,
      warningCount,
      issues
    };
  }

  async filePatchInfo(repoRel, statusCode, { indexFile, head } = {}) {
    const kindMap = { M: '修改', A: '新增', D: '删除', '??': '新增', R: '重命名' };
    const status = statusCode.trim() || 'M';
    const kindName = kindMap[status] || status;
    let patch = '';
    if (indexFile) {
      const args = ['--literal-pathspecs', 'diff', '--cached', '--no-ext-diff', '--no-textconv', '--no-renames',
        ...(head ? [head] : []), '--', repoRel];
      const result = await this.runGit(args, { indexFile, allowFailure: true });
      if (!result.ok && result.code !== 'ERR_CHILD_PROCESS_STDIO_MAXBUFFER') {
        throw new WorkbenchError(409, 'Unable to read the prepared patch.');
      }
      patch = result.stdout || '';
    } else if (status === '??') {
      try {
        const clean = String(repoRel || '').replace(/\\/gu, '/').replace(/^\/+|\/+$/gu, '');
        const parts = clean.split('/');
        if (!parts.length || parts.some(p => !p || p === '.' || p === '..' || p.includes('\0'))) {
          throw new Error('Invalid relative path');
        }
        let current = this.repoRoot;
        for (let i = 0; i < parts.length; i++) {
          current = join(current, parts[i]);
          const st = lstatSync(current);
          if (st.isSymbolicLink()) throw new Error('Symlink rejected');
          if (i < parts.length - 1 && !st.isDirectory()) throw new Error('Not a directory');
        }
        const fd = openSync(current, constants.O_RDONLY | (constants.O_NOFOLLOW || 0));
        try {
          const st = fstatSync(fd);
          if (!st.isFile() || st.nlink !== 1) throw new Error('Not a regular single-link file');
          const maxBytes = MAX_PATCH_CHARS * 4;
          const buf = Buffer.alloc(Math.min(st.size, maxBytes));
          let readTotal = 0;
          while (readTotal < buf.length) {
            const n = readSync(fd, buf, readTotal, buf.length - readTotal, readTotal);
            if (n === 0) break;
            readTotal += n;
          }
          const content = buf.subarray(0, readTotal).toString('utf8');
          patch = content.split('\n').slice(0, 80).map(l => `+${l}`).join('\n');
        } finally {
          closeSync(fd);
        }
      } catch {
        patch = '(binary or unreadable new file)';
      }
    } else {
      const diff = await this.runGit(['--literal-pathspecs', 'diff', '--no-ext-diff', '--no-textconv', 'HEAD', '--', repoRel], { allowFailure: true });
      patch = diff.stdout || '';
    }
    const truncated = patch.length > MAX_PATCH_CHARS;
    return {
      status,
      kindName,
      path: repoRel,
      patch: truncated ? patch.slice(0, MAX_PATCH_CHARS) : patch,
      truncated
    };
  }

  async outgoingCommits(head, remoteHead) {
    if (!head) return [];
    const range = remoteHead ? remoteHead + '..' + head : head;
    const log = await this.runGit(['log', range, '--name-only', '--pretty=format:COMMIT:%H']);
    const commits = [];
    let current = null;
    for (const rawLine of log.stdout.split('\n')) {
      const line = rawLine.trim();
      if (!line) continue;
      if (line.startsWith('COMMIT:')) {
        current = { commitSHA: line.slice(7), files: [] };
        commits.push(current);
      } else if (current) {
        current.files.push({ path: line });
      }
    }
    return commits;
  }

  async publishDestination(branch) {
    if (!(await this.hasOriginRemote())) return { url: '', remoteHead: '' };
    const urls = (await this.runGit(['remote', 'get-url', '--push', '--all', 'origin'])).stdout.trimEnd().split('\n');
    if (urls.length !== 1) throw new WorkbenchError(409, 'Review requires a single origin push URL.');
    const ref = 'refs/heads/' + branch;
    const remote = await this.runGit(['ls-remote', '--refs', '--', urls[0], ref]);
    return { url: urls[0], remoteHead: remote.stdout.split('\t')[0].trim() };
  }

  async withPublishSnapshot(files, action) {
    await this.assertRepoRootIntegrity();
    const branch = await this.currentBranch({ requireAttached: true });
    const { url, remoteHead } = await this.publishDestination(branch);
    const head = (await this.runGit(['rev-parse', '--verify', '--quiet', 'HEAD'], { allowFailure: true })).stdout.trim();
    if ((await this.runGit(['ls-files', '--unmerged'])).stdout) {
      throw new WorkbenchError(409, 'Resolve Git merge conflicts before publishing.');
    }
    const mergePath = (await this.runGit(['rev-parse', '--path-format=absolute', '--git-path', 'MERGE_HEAD'])).stdout.trim();
    const mergeHeads = existsSync(mergePath) ? readFileSync(mergePath, 'utf8').trim().split(/\s+/u) : [];
    if (files && mergeHeads.length) throw new WorkbenchError(409, 'Finish the current Git merge before publishing one article.');
    if (remoteHead) {
      const parents = [head, ...mergeHeads].filter(Boolean);
      const reachable = await Promise.all(parents.map(parent =>
        this.runGit(['merge-base', '--is-ancestor', remoteHead, parent], { allowFailure: true })));
      if (!reachable.some(result => result.ok)) throw new WorkbenchError(409, 'Fetch and integrate the destination branch before preparing publication.');
    }
    const dir = mkdtempSync(join(tmpdir(), 'repopress-publish-'));
    const indexFile = join(dir, 'review-index');
    try {
      await this.runGit(['read-tree', ...(head ? [head] : ['--empty'])], { indexFile });
      await this.runGit(['--literal-pathspecs', 'add', '-A', '--', ...(files || ['.'])], { indexFile });
      const tree = (await this.runGit(['write-tree'], { indexFile })).stdout.trim();
      const diff = await this.runGit(['diff', '--cached', '--name-only', '--no-renames', '-z', ...(head ? [head] : [])], { indexFile });
      const paths = diff.stdout.split('\0').filter(Boolean);
      const indexDigest = await reviewedIndex(this, files, mergeHeads, tree);
      const snapshot = { branch, head, tree, remoteHead, originDigest: sha256(url), mergeHeads, indexDigest };
      return await action({ snapshot, paths, indexFile, dir, url });
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  }

  requirePublishable(doc) {
    const review = this.articleReview({ id: doc.id }, doc);
    if (!review.canPublish) {
      throw new WorkbenchError(422, review.issues.filter(issue => issue.severity === 'error')
        .slice(0, 3).map(issue => issue.message).join(' '));
    }
    return review;
  }

  async prepareSinglePublish({ id, version, tabID = '' }) {
    return this.withMutex(async () => {
      const doc = this.markdownStore.open(id);
      if (doc.isLocalDraft || doc.siteDraft) throw new WorkbenchError(400, 'Mark the site article as ready before publishing.');
      if (doc.version !== version) throw new WorkbenchError(409, 'The article changed. Reload before preparing publish.');
      const review = this.requirePublishable(doc);
      const articlePath = this.articleRepoRelativePath(id);
      const files = new Set([articlePath]);
      if (this.mediaStore) {
        const relative = Buffer.from(id, 'base64url').toString('utf8');
        const images = extractMarkdownImages(doc.body).map(ref => ref.rawPath);
        if (doc.coverAttachmentID) images.push(doc.coverAttachmentID);
        for (const image of images) {
          const path = this.mediaStore.resolveImageReference(image, relative);
          if (path) files.add(path);
        }
      }
      return this.preparePublishPlan({ id, version, title: doc.title, articlePath, scope: [...files], tabID,
        warnings: review.issues.filter(issue => issue.severity === 'warning').map(issue => issue.message) });
    });
  }

  async preparePublishPlan({ id = '', version = '', title, articlePath = '', scope = null, tabID, warnings = [] }) {
    if (!this.database) throw new WorkbenchError(503, 'Publishing requires a configured database.');
    await this.reconcileUnderLock();
    return this.withPublishSnapshot(scope, async ({ snapshot, paths, indexFile, url }) => {
      const outgoing = url ? await this.outgoingCommits(snapshot.head, snapshot.remoteHead) : [];
      if (!url) warnings.push('仓库未配置 origin 远端，确认后仅会创建本地提交。');
      if (!paths.length && !outgoing.length) warnings.push('没有待提交的文件或待推送的提交。');
      const changedFiles = [];
      if (scope) {
        const dirty = (await this.runGit(['status', '--porcelain=v1', '-z', '--no-renames', '-uall'])).stdout.split('\0').filter(Boolean);
        const unrelated = dirty.filter(row => !scope.includes(row.slice(3))).length;
        if (unrelated) warnings.push(`仓库中另有 ${unrelated} 个未纳入本次单篇发布的改动文件。`);
        for (const path of paths) {
          const code = await this.runGit(['--literal-pathspecs', 'diff', '--cached', '--no-renames', '--name-status', '-z',
            ...(snapshot.head ? [snapshot.head] : []), '--', path], { indexFile });
          changedFiles.push(await this.filePatchInfo(path, code.stdout.split('\0')[0], { indexFile, head: snapshot.head }));
        }
      }
      const plan = randomUUID();
      const now = Date.now();
      const db = this.database.db;
      db.prepare('DELETE FROM publish_plans WHERE expires_at <= ?').run(now);
      db.prepare(`INSERT INTO publish_plans
        (id,site_id,article_id,article_version,title,branch,article_path,files_json,warnings_json,tab_id,created_at,expires_at)
        VALUES (?,?,?,?,?,?,?,?,?,?,?,?)`).run(plan, this.siteConfig.id, id, version, title, snapshot.branch,
          articlePath, JSON.stringify({ scope, snapshot }), JSON.stringify(warnings), tabID, new Date(now).toISOString(), now + PLAN_TTL_MS);
      return { plan, version, previousVersion: version, siteID: this.siteConfig.id, siteName: this.siteConfig.name,
        title, branch: snapshot.branch, path: articlePath, files: scope ? [...new Set([articlePath, ...paths])] : paths,
        changedFiles, outgoingCommits: outgoing, localOnly: !url, warnings };
    });
  }

  async confirmSinglePublish(payload) {
    return this.withMutex(() => this.confirmPublishPlan(payload, false));
  }

  async confirmPublishPlan({ id = '', version = '', plan, tabID = '', acknowledgeWarnings = false }, wholeSite) {
    if (!this.database) throw new WorkbenchError(503, 'Publishing requires a configured database.');
    const db = this.database.db;
    const row = db.prepare('SELECT * FROM publish_plans WHERE id = ? AND site_id = ?').get(plan || '', this.siteConfig.id);
    const saved = row && JSON.parse(row.files_json);
    if (!saved?.snapshot || row.expires_at <= Date.now()) throw new WorkbenchError(410, 'Prepare a new publish plan.');
    if (row.tab_id !== tabID) throw new WorkbenchError(403, 'Confirm in the same browser tab.');
    if (row.article_id !== id || row.article_version !== version || wholeSite !== (row.article_id === '')) {
      throw new WorkbenchError(409, 'The publish plan does not match this operation.');
    }
    if (JSON.parse(row.warnings_json).length && !acknowledgeWarnings) throw new WorkbenchError(400, 'Acknowledge publish warnings.');
    if (!wholeSite) {
      const doc = this.markdownStore.open(id);
      if (doc.version !== version) throw new WorkbenchError(409, 'The article changed. Prepare again.');
      this.requirePublishable(doc);
    }
    const { scope } = saved;
    return this.withPublishSnapshot(scope, async ({ snapshot, paths, indexFile, dir, url }) => {
      if (JSON.stringify(snapshot) !== JSON.stringify(saved.snapshot)) throw new WorkbenchError(409, 'The publish contents or destination changed. Prepare again.');
      if (!db.prepare('DELETE FROM publish_plans WHERE id = ? AND expires_at > ?').run(plan, Date.now()).changes) {
        throw new WorkbenchError(410, 'Prepare a new publish plan.');
      }
      const now = new Date().toISOString();
      db.prepare(`INSERT INTO publish_receipts (id, site_id, article_id, title, kind, phase, status, commit_sha, branch,
        files_json, needs_attention, error_message, created_at, updated_at, origin_digest) VALUES (?,?,?,?,?,'waiting',?,'',?,?,0,'',?,?,?)`)
        .run(plan, this.siteConfig.id, id || null, row.title, wholeSite ? '全站发布' : '单篇发布', '正在提交…',
          snapshot.branch, JSON.stringify(paths), now, now, snapshot.originDigest);
      let commit = snapshot.head;
      let hasLocalCommit = false;
      const report = (phase, status, detail = '') => {
        db.prepare('UPDATE publish_receipts SET phase=?,status=?,commit_sha=?,needs_attention=?,error_message=?,updated_at=? WHERE id=?')
          .run(phase, status, hasLocalCommit ? commit : '', detail ? 1 : 0, detail, new Date().toISOString(), plan);
        this.emitStatus({ running: false, phase, message: detail || status });
      };
      this.emitStatus({ running: true, phase: 'committing', message: '正在提交…' });
      try {
        if (paths.length || snapshot.mergeHeads.length) {
          const message = wholeSite ? `Publish site updates (${paths.length} files)` : 'Publish: ' + row.title.replace(/[\r\n]/gu, ' ').slice(0, 120);
          commit = await this.commitSnapshot({ snapshot, paths, scope, indexFile, dir, message });
        }
        if (!commit) throw new WorkbenchError(409, 'There are no changes to commit.');
        hasLocalCommit = true;
        // Persist the full SHA before any network request or follow-up operation.
        db.prepare(`UPDATE publish_receipts SET phase=?,status=?,commit_sha=?,needs_attention=?,updated_at=?
          WHERE id=? AND site_id=?`).run(url ? 'verificationRequired' : 'committedLocally',
          url ? '提交已创建，推送待核对' : '仅保存在本地仓库', commit, url ? 1 : 0,
          new Date().toISOString(), plan, this.siteConfig.id);
        if (snapshot.head && snapshot.head !== commit && !snapshot.mergeHeads.length) {
          db.prepare('INSERT OR IGNORE INTO publish_followup(receipt_id,reversible) VALUES (?,1)').run(plan);
        }
        if (url) {
          const branch = await this.currentBranch({ requireAttached: true });
          const head = (await this.runGit(['rev-parse', 'HEAD'])).stdout.trim();
          if (branch !== snapshot.branch || head !== commit) throw new WorkbenchError(409, 'The checked-out revision changed before push.');
          const current = await this.publishDestination(snapshot.branch);
          if (current.url !== url || current.remoteHead !== snapshot.remoteHead) throw new WorkbenchError(409, 'The push destination changed. Review again.');
          this.emitStatus({ running: true, phase: 'pushing', message: '正在推送…' });
          const push = await this.runGit(['push', '--', url, commit + ':refs/heads/' + snapshot.branch],
            { timeout: 120_000, allowFailure: true });
          if (!push.ok) throw new WorkbenchError(502, sanitizeGitErrorDetail(push.stderr || 'Git push failed.'));
        }
        const phase = url ? 'pushed' : 'committedLocally';
        report(phase, url ? 'Git 推送已确认' : '仅保存在本地仓库');
        return { published: Boolean(url), phase, commit, receiptID: plan, files: paths };
      } catch (error) {
        const detail = sanitizeGitErrorDetail(error.message).slice(0, 500);
        report(hasLocalCommit ? 'verificationRequired' : 'unknown', hasLocalCommit ? '提交已创建，推送待核对' : '提交待核对', detail);
        throw error;
      }
    });
  }

  async commitSnapshot({ snapshot, paths, scope, indexFile, dir, message }) {
    // Preserve unrelated staged changes. Keep Git clients out of the real index until the commit succeeds.
    const realIndex = (await this.runGit(['rev-parse', '--path-format=absolute', '--git-path', 'index'])).stdout.trim();
    const lock = realIndex + '.lock';
    const mode = existsSync(realIndex) ? lstatSync(realIndex).mode & 0o777 : undefined;
    try {
      closeSync(openSync(lock, 'wx', mode));
    } catch (error) {
      if (error.code === 'EEXIST') throw new WorkbenchError(409, 'Git is busy. Prepare the publication again.');
      throw error;
    }
    let installed = false;
    try {
      if (await reviewedIndex(this, scope, snapshot.mergeHeads, snapshot.tree) !== snapshot.indexDigest) {
        throw new WorkbenchError(409, '暂存区在预览后发生变化，请重新检查。');
      }
      const reconciled = join(dir, 'reconciled-index');
      if (scope && existsSync(realIndex)) copyFileSync(realIndex, reconciled);
      if (scope) {
        await this.runGit(['--literal-pathspecs', 'reset', '-q', snapshot.tree, '--', ...paths], { indexFile: reconciled });
      } else {
        await this.runGit(['read-tree', snapshot.tree], { indexFile: reconciled });
      }
      const branch = await this.currentBranch({ requireAttached: true });
      const before = (await this.runGit(['rev-parse', '--verify', '--quiet', 'HEAD'], { allowFailure: true })).stdout.trim();
      if (branch !== snapshot.branch || before !== snapshot.head) throw new WorkbenchError(409, 'The checked-out revision changed.');
      await this.runGit(['commit', '-m', message], { indexFile });
      const ref = 'refs/heads/' + branch;
      const committed = (await this.runGit(['show', '-s', '--format=%H%n%T%n%P', ref])).stdout.trimEnd().split('\n');
      if (committed[1] !== snapshot.tree || (committed[2] || '') !== [before, ...snapshot.mergeHeads].filter(Boolean).join(' ')) {
        throw new WorkbenchError(409, 'The committed revision differs from the review. Inspect the local commit.');
      }
      copyFileSync(reconciled, lock);
      if (mode !== undefined) chmodSync(lock, mode);
      renameSync(lock, realIndex);
      installed = true;
      return committed[0];
    } finally {
      if (!installed) unlinkSync(lock);
    }
  }

  getReceipt(receiptID) {
    if (!this.database) return { id: receiptID, phase: 'unknown', status: '' };
    const row = this.database.db.prepare(
      'SELECT id, phase, commit_sha, status, error_message FROM publish_receipts WHERE id = ? AND site_id = ?'
    ).get(receiptID, this.siteConfig.id);
    if (!row) return { id: receiptID, phase: 'unknown', status: '未找到记录' };
    return {
      id: row.id,
      phase: row.phase,
      commit: row.commit_sha ? row.commit_sha.slice(0, 8) : '',
      status: row.error_message ? `${row.status}：${row.error_message}` : row.status
    };
  }

  async checkDeployment(id) {
    const db = this.database.db;
    const receipt = db.prepare("SELECT commit_sha FROM publish_receipts WHERE site_id=? AND id=? AND phase='pushed'").get(this.siteConfig.id,id);
    if (!receipt || !this.siteConfig.deploymentReceiptURL) throw new WorkbenchError(409, 'A pushed receipt and configured deployment endpoint are required.');
    const response = await safeRemoteFetch(this.siteConfig.deploymentReceiptURL, { maxBytes: 4096, allowHttp: false, allowLoopbackForTest: this.allowLoopbackForTest });
    let commit;
    try { commit = JSON.parse(response.bytes.toString('utf8')).commit; } catch {}
    if (response.status !== 200 || !/^(?:[0-9a-f]{40}|[0-9a-f]{64})$/u.test(commit)) throw new WorkbenchError(422, 'Deployment endpoint must return a full Git commit.');
    db.prepare(`INSERT INTO publish_followup(receipt_id,verified_sha,checked_at) VALUES (?,?,?)
      ON CONFLICT(receipt_id) DO UPDATE SET verified_sha=excluded.verified_sha,checked_at=excluded.checked_at`).run(id,commit,new Date().toISOString());
    return { matches: commit === receipt.commit_sha };
  }

  async rollbackReceipt({ id, confirmed }) {
    if (confirmed !== true) throw new WorkbenchError(400, 'Confirm the rollback.');
    return this.withMutex(async () => {
      const db = this.database.db;
      const row = db.prepare(`SELECT r.branch,r.commit_sha FROM publish_receipts r JOIN publish_followup f ON r.id=f.receipt_id
        WHERE r.site_id=? AND r.id=? AND r.phase IN ('pushed','committedLocally') AND f.reversible=1 AND f.rollback_sha IS NULL`).get(this.siteConfig.id,id);
      if (!row || await this.currentBranch({ requireAttached:true }) !== row.branch ||
          (await this.runGit(['rev-parse','HEAD'])).stdout.trim() !== row.commit_sha ||
          (await this.runGit(['status','--porcelain=v1','--untracked-files=all'])).stdout) {
        throw new WorkbenchError(409,'Rollback requires the original branch, its unchanged tip, and a clean worktree.');
      }
      for (const marker of ['MERGE_HEAD','CHERRY_PICK_HEAD','REVERT_HEAD','rebase-apply','rebase-merge','sequencer']) {
        const path = (await this.runGit(['rev-parse','--path-format=absolute','--git-path',marker])).stdout.trim();
        if (existsSync(path)) throw new WorkbenchError(409,'Finish the active Git operation first.');
      }
      // A deleted tracked path may have been reused for an ignored local file.
      const deleted = (await this.runGit(['diff','--no-renames','--name-only','-z','--diff-filter=D',row.commit_sha+'^',row.commit_sha])).stdout;
      for (const path of deleted.split('\0').filter(Boolean)) {
        if (lstatSync(join(this.repoRoot,path),{throwIfNoEntry:false})) {
          throw new WorkbenchError(409,'A rollback path is already occupied by a local file.');
        }
      }
      await this.runGit(['revert','--no-edit',row.commit_sha]);
      const sha = (await this.runGit(['rev-parse','HEAD'])).stdout.trim();
      db.prepare('UPDATE publish_followup SET rollback_sha=? WHERE receipt_id=?').run(sha,id);
      return { commit:sha };
    });
  }

  listHistory(recordID = null) {
    if (!this.database) return { records: [], activities: [], tasks: [] };
    const rows = recordID
      ? this.database.db.prepare(
        'SELECT * FROM publish_receipts WHERE id = ? AND site_id = ?'
      ).all(recordID, this.siteConfig.id)
      : this.database.db.prepare(
        'SELECT * FROM publish_receipts WHERE site_id = ? ORDER BY created_at DESC LIMIT 50'
      ).all(this.siteConfig.id);
    const details = this.database.db.prepare('SELECT * FROM publish_followup WHERE receipt_id=?');
    const records = rows.map(row => {
      const extra = details.get(row.id);
      return {
        id: row.id,
        draftID: row.article_id?.startsWith('recycled:') ? null : row.article_id || null,
        title: row.title,
        kind: row.kind,
        status: row.error_message ? `${row.status} · ${row.error_message}` : row.status,
        commit: row.commit_sha ? row.commit_sha.slice(0, 8) : '',
        at: row.updated_at || row.created_at,
        needsAttention: Boolean(row.needs_attention),
        canCheck: Boolean(this.siteConfig.deploymentReceiptURL && row.phase === 'pushed'),
        deploymentMatches: extra?.verified_sha ? extra.verified_sha === row.commit_sha : null,
        checkedAt: extra?.checked_at, rollbackCommit: extra?.rollback_sha,
        canRollback: Boolean(row.commit_sha && ['pushed', 'committedLocally'].includes(row.phase)
          && extra?.reversible && !extra?.rollback_sha),
        diagnostics: []
      };
    });
    const tasks = records
      .filter(r => r.needsAttention && r.draftID)
      .map(r => ({ id: r.draftID, title: r.title, receiptID: r.id }));
    return { records, activities: records, tasks };
  }

  async scanRepository({ fetchRemote = true } = {}) {
    const gitReady = this.hasIsolatedGitRepo();
    const contentExists = existsSync(this.markdownStore.root);
    const assetsExists = this.mediaStore ? existsSync(this.mediaStore.resolveRepoRelative(this.mediaStore.defaultAssetRootRel())) : false;

    if (!gitReady) {
      this.lastScan = {
        at: new Date().toISOString(),
        git: false,
        content: contentExists,
        assets: assetsExists,
        status: '未检测到 Git 仓库',
        sync: '未连接远端',
        changes: 0,
        errors: 1,
        warnings: 0,
        issues: 1,
        files: []
      };
      return this.lastScan;
    }

    await this.assertRepoRootIntegrity();
    let sync = '已同步';
    if (fetchRemote && await this.hasOriginRemote()) {
      const fetched = await this.runGit(['fetch', '--no-recurse-submodules', 'origin'], { timeout: 30_000, allowFailure: true });
      if (!fetched.ok) sync = '远端拉取失败';
    } else if (!(await this.hasOriginRemote())) {
      sync = '未配置 origin';
    }

    const st = await this.runGit(['status', '--porcelain=v1', '-b', '-uall']);
    const lines = st.stdout.split('\n').filter(Boolean);
    const branchLine = lines[0]?.startsWith('## ') ? lines.shift() : '';
    if (branchLine.includes('ahead') && branchLine.includes('behind')) sync = '分支已分叉';
    else if (branchLine.includes('behind')) sync = '落后于远端';
    else if (branchLine.includes('ahead')) sync = '领先于远端';

    const files = [];
    let conflicts = 0;
    for (const line of lines) {
      const code = line.slice(0, 2);
      const repoRel = parsePorcelainPath(line.slice(3));
      if (['UU', 'AA', 'DD', 'AU', 'UA', 'DU', 'UD'].includes(code)) conflicts++;
      const articleID = this.articleIDFromRepoRelative(repoRel);
      files.push({
        side: 'local',
        status: code.trim() || 'M',
        path: repoRel,
        ...(articleID ? { id: articleID } : {})
      });
    }

    const errors = conflicts;
    const warnings = sync === '分支已分叉' || sync === '远端拉取失败' ? 1 : 0;
    this.lastScan = {
      at: new Date().toISOString(),
      git: true,
      content: contentExists,
      assets: assetsExists,
      status: errors ? `存在 ${errors} 个合并冲突` : (files.length ? `${files.length} 个本地变更` : '工作区干净'),
      sync,
      changes: files.length,
      errors,
      warnings,
      issues: errors + warnings,
      files: files.slice(0, 100)
    };
    return this.lastScan;
  }

  async publishAll({ plan, tabID = '', acknowledgeWarnings = false } = {}) {
    return this.withMutex(() => plan
      ? this.confirmPublishPlan({ plan, tabID, acknowledgeWarnings }, true)
      : this.preparePublishPlan({ title: this.siteConfig.name, tabID }));
  }

  async listConflicts() {
    if (!this.hasIsolatedGitRepo()) return { paths: [] };
    await this.assertRepoRootIntegrity();
    const res = await this.runGit(['diff', '--name-only', '--diff-filter=U']);
    const paths = res.stdout
      .split('\n')
      .map(s => s.trim())
      .filter(p => p && extname(p).toLowerCase() === '.md' && this.articleIDFromRepoRelative(p) !== null);
    return { paths };
  }

  async validateConflictPath(repoRel) {
    const { paths } = await this.listConflicts();
    if (!paths.includes(repoRel)) {
      throw new WorkbenchError(404, 'No eligible Markdown conflict exists at this path.');
    }
    const full = join(this.repoRoot, repoRel);
    const resolved = existsSync(full) ? realpathSync(full) : join(realpathSync(dirname(full)), repoRel.split('/').at(-1));
    if (!resolved.startsWith(`${this.repoRoot}/`)) {
      throw new WorkbenchError(403, 'Conflict path escapes repository root.');
    }
    return full;
  }

  async readStage(stage, repoRel) {
    const res = await this.runGit(['show', `:${stage}:${repoRel}`], { allowFailure: true });
    return res.ok ? res.stdout : null;
  }

  async openConflict({ path: repoRel }) {
    const full = await this.validateConflictPath(repoRel);
    const [base, ours, theirs] = await Promise.all([
      this.readStage(1, repoRel),
      this.readStage(2, repoRel),
      this.readStage(3, repoRel)
    ]);
    const final = existsSync(full) ? readFileSync(full, 'utf8') : (ours ?? theirs ?? '');
    const version = sha256(JSON.stringify([base, ours, theirs, final]));

    const examples = sharedConflictExamples(ours, theirs);
    let fields = null;
    let blocks = null;
    if (ours !== null && theirs !== null) {
      const pBase = base !== null ? parseMarkdownDocument(base.replace(/\r\n?/gu, '\n'), repoRel, { structured: true }) : null;
      const pOurs = parseMarkdownDocument(ours.replace(/\r\n?/gu, '\n'), repoRel, { structured: true });
      const pTheirs = parseMarkdownDocument(theirs.replace(/\r\n?/gu, '\n'), repoRel, { structured: true });
      if (pOurs.structured && pTheirs.structured) {
        fields = [];
        for (const [key, label] of [['title', '标题'], ['summary', '摘要'], ['slug', '网址别名'], ['date', '日期'], ['tags', '标签'], ['categories', '分类'], ['authors', '作者'], ['coverAttachmentID', '封面'], ['isPrivate', '私密状态'], ['siteDraft', '草稿状态']]) {
          const lv = JSON.stringify(pOurs.meta[key]);
          const rv = JSON.stringify(pTheirs.meta[key]);
          const baseline = JSON.stringify(pBase?.meta[key]);
          if (lv !== rv && (!pBase?.structured || (lv !== baseline && rv !== baseline))) {
            fields.push({
              id: key,
              label,
              base: pBase?.structured ? String(pBase.meta[key] ?? '') : '',
              local: Array.isArray(pOurs.meta[key]) ? pOurs.meta[key].join(', ') : String(pOurs.meta[key] ?? ''),
              remote: Array.isArray(pTheirs.meta[key]) ? pTheirs.meta[key].join(', ') : String(pTheirs.meta[key] ?? '')
            });
          }
        }
        blocks = parseConflictBlocks(maskExamples(final, examples), pOurs.body, pTheirs.body);
      }
    }

    return {
      path: repoRel,
      version,
      base,
      ours,
      theirs,
      final,
      fields,
      blocks,
      examples,
      canDelete: ours === null || theirs === null
    };
  }

  async composeConflict({ path: repoRel, version, fields: fieldChoices = {}, blocks: blockChoices = {} }) {
    const opened = await this.openConflict({ path: repoRel });
    if (opened.version !== version) {
      throw new WorkbenchError(409, 'The conflict changed on disk. Reopen the conflict before composing.');
    }
    if (opened.ours === null || opened.theirs === null) {
      throw new WorkbenchError(400, 'Structured composition requires both local and remote file versions.');
    }
    const pOurs = parseMarkdownDocument(opened.ours.replace(/\r\n?/gu, '\n'), repoRel, { structured: true });
    const pTheirs = parseMarkdownDocument(opened.theirs.replace(/\r\n?/gu, '\n'), repoRel, { structured: true });
    const updates = {};
    for (const [key, choice] of Object.entries(fieldChoices || {})) {
      if (choice === 'local') updates[key] = pOurs.meta[key];
      else if (choice === 'remote') updates[key] = pTheirs.meta[key];
    }

    // Compose conflict markers inside body
    const lines = opened.final.split('\n');
    const markers = maskExamples(opened.final, opened.examples).split('\n');
    const out = [];
    let idx = 0;
    let blockNo = 0;
    let hadMarkers = false;
    while (idx < lines.length) {
      if (markers[idx].startsWith('<<<<<<<')) {
        hadMarkers = true;
        blockNo++;
        idx++;
        const localLines = [];
        const remoteLines = [];
        let section = 'local';
        while (idx < lines.length && !lines[idx].startsWith('>>>>>>>')) {
          if (lines[idx].startsWith('|||||||')) { section = 'base'; idx++; continue; }
          if (lines[idx].startsWith('=======')) { section = 'remote'; idx++; continue; }
          if (section === 'local') localLines.push(lines[idx]);
          else if (section === 'remote') remoteLines.push(lines[idx]);
          idx++;
        }
        const block = opened.blocks?.[blockNo - 1];
        const choice = blockChoices?.[`block-${blockNo}`] || 'local';
        // Duplicating a header key makes the combined front matter invalid.
        const pick = block?.metadata && choice === 'both' ? 'local' : choice;
        if (pick === 'remote') out.push(...remoteLines);
        else if (pick === 'both') out.push(...localLines, ...remoteLines);
        else out.push(...localLines);
      } else {
        out.push(lines[idx]);
      }
      idx++;
    }

    let merged = pOurs;
    let composedBody;
    if (hadMarkers) {
      const mergedWhole = out.join('\n');
      const parsedMerged = parseMarkdownDocument(mergedWhole, repoRel, { structured: true });
      if (!parsedMerged.structured) throw new WorkbenchError(409, 'Resolve the front matter manually.');
      merged = parsedMerged;
      composedBody = parsedMerged.body;
    } else {
      const pick = blockChoices?.['block-1'] || 'local';
      composedBody = pick === 'remote'
        ? pTheirs.body
        : (pick === 'both' ? `${pOurs.body}\n\n${pTheirs.body}` : pOurs.body);
    }

    const text = serializeMarkdownDocument(merged, { ...updates, body: composedBody }, {
      defaultFormat: this.siteConfig.frontMatterFormat
    });
    return { text };
  }

  async resolveConflict({ path: repoRel, version, text, delete: shouldDelete = false }) {
    const opened = await this.openConflict({ path: repoRel });
    if (opened.version !== version) {
      throw new WorkbenchError(409, 'The conflict changed on disk. Reopen before staging.');
    }
    const full = await this.validateConflictPath(repoRel);
    if (shouldDelete) {
      if (!opened.canDelete) throw new WorkbenchError(400, 'This conflict cannot be resolved by deleting the file.');
      await this.runGit(['rm', '-f', '--', repoRel]);
      return { ok: true };
    }
    if (typeof text !== 'string' || !text.isWellFormed() || text.includes('\0')) {
      throw new WorkbenchError(400, 'Resolved conflict text is invalid.');
    }
    if (Buffer.byteLength(text) > 1024 * 1024) {
      throw new WorkbenchError(413, 'Resolved file exceeds 1 MiB.');
    }
    const normalizedExamples = opened.examples.map(example => example.replace(/\r\n?/gu, '\n'));
    if (/^(?:<{7,}|>{7,}|\|{7,})(?:[ \t]|\r?$)/mu.test(maskExamples(text.replace(/\r\n?/gu, '\n'), normalizedExamples))) {
      throw new WorkbenchError(409, 'Remove unresolved Git conflict markers before staging.');
    }
    writeAtomically(full, text);
    await this.runGit(['add', '--', repoRel]);
    return { ok: true };
  }

  async inspectGitConfigSafety() {
    if (!this.hasIsolatedGitRepo()) return [];
    const keys = await this.runGit(['config', '--local', '--no-includes', '--name-only', '--list']);
    const names = new Set(keys.stdout.toLowerCase().split('\n'));
    const warnings = [];
    if (names.has('core.hookspath')) {
      warnings.push({ title: '仓库配置了自定义 Git hooksPath', detail: '.git/config 中检测到 core.hooksPath，请确认钩子脚本来源可信。' });
    }
    if (names.has('core.fsmonitor')) {
      warnings.push({ title: '仓库启用了 Git fsmonitor', detail: '.git/config 中检测到 core.fsmonitor，请确认监控命令安全。' });
    }
    if (names.has('core.sshcommand')) {
      warnings.push({ title: '仓库覆盖了 core.sshCommand', detail: '.git/config 中检测到自定义 SSH 命令，请核对是否为你本人配置。' });
    }
    return warnings;
  }

  async operationStatus() {
    if (!this.hasIsolatedGitRepo()) {
      return { git: false, activeOperation: null, unmergedCount: 0, canContinue: false, canAbort: false };
    }
    await this.assertRepoRootIntegrity();
    const checkMarker = async name => {
      const p = (await this.runGit(['rev-parse', '--path-format=absolute', '--git-path', name], { allowFailure: true })).stdout.trim();
      return Boolean(p && existsSync(p));
    };
    let activeOperation = null;
    if (await checkMarker('rebase-merge') || await checkMarker('rebase-apply')) activeOperation = 'rebase';
    else if (await checkMarker('MERGE_HEAD')) activeOperation = 'merge';
    else if (await checkMarker('CHERRY_PICK_HEAD')) activeOperation = 'cherry-pick';
    else if (await checkMarker('REVERT_HEAD')) activeOperation = 'revert';

    const unmerged = (await this.runGit(['diff', '--name-only', '--diff-filter=U'], { allowFailure: true })).stdout
      .split('\n').map(s => s.trim()).filter(Boolean);
    return {
      git: true,
      activeOperation,
      unmergedCount: unmerged.length,
      unmergedPaths: unmerged.slice(0, 100),
      canContinue: Boolean(activeOperation && unmerged.length === 0),
      canAbort: Boolean(activeOperation)
    };
  }

  async listBranches() {
    if (!this.hasIsolatedGitRepo()) {
      return { git: false, current: '', detached: false, local: [], remote: [], ahead: 0, behind: 0 };
    }
    await this.assertRepoRootIntegrity();
    const headSym = await this.runGit(['symbolic-ref', '--short', 'HEAD'], { allowFailure: true });
    const detached = !headSym.ok || !headSym.stdout.trim();
    const current = detached
      ? (await this.runGit(['rev-parse', '--short', 'HEAD'], { allowFailure: true })).stdout.trim()
      : headSym.stdout.trim();
    const localOut = await this.runGit(['for-each-ref', '--format=%(refname:short)\t%(objectname:short)\t%(upstream:short)', 'refs/heads'], { allowFailure: true });
    const local = localOut.stdout.split('\n').filter(Boolean).map(line => {
      const [name, sha, upstream = ''] = line.split('\t');
      return { name, sha, upstream, current: !detached && name === current };
    });
    const remoteOut = await this.runGit(['for-each-ref', '--format=%(refname:short)\t%(objectname:short)', 'refs/remotes'], { allowFailure: true });
    const remote = remoteOut.stdout.split('\n').filter(Boolean)
      .map(line => {
        const [name, sha] = line.split('\t');
        return { name, sha };
      })
      .filter(r => !r.name.endsWith('/HEAD'));

    let ahead = 0;
    let behind = 0;
    if (!detached) {
      const counts = await this.runGit(['rev-list', '--left-right', '--count', '@{u}...HEAD'], { allowFailure: true });
      if (counts.ok) {
        const parts = counts.stdout.trim().split(/\s+/u).map(Number);
        if (parts.length === 2 && Number.isFinite(parts[0]) && Number.isFinite(parts[1])) {
          behind = parts[0];
          ahead = parts[1];
        }
      }
    }
    const op = await this.operationStatus();
    return { git: true, current, detached, local, remote, ahead, behind, operation: op };
  }

  async switchBranch({ branch, create = false } = {}) {
    const clean = String(branch || '').trim();
    if (!clean || clean.length > 120 || clean.startsWith('-') || clean.includes('..') ||
        clean.includes('@{') || /[\s~^:?*[\]\\\x00-\x1f\x7f]/u.test(clean) || clean.endsWith('/') || clean.endsWith('.lock')) {
      throw new WorkbenchError(400, 'Invalid Git branch name.');
    }
    return this.withMutex(async () => {
      await this.assertRepoRootIntegrity();
      const op = await this.operationStatus();
      if (op.activeOperation) throw new WorkbenchError(409, `Finish or abort the active Git ${op.activeOperation} first.`);
      const dirty = (await this.runGit(['status', '--porcelain=v1'])).stdout.trim();
      if (dirty) throw new WorkbenchError(409, 'Commit or clean working tree changes before switching branches.');
      const valid = await this.runGit(['check-ref-format', `refs/heads/${clean}`], { allowFailure: true });
      if (!valid.ok) throw new WorkbenchError(400, 'Invalid Git branch name.');
      if (!create) {
        const local = await this.runGit(['show-ref', '--verify', '--quiet', `refs/heads/${clean}`], { allowFailure: true });
        if (!local.ok) throw new WorkbenchError(404, 'Local branch not found.');
      }
      await this.runGit(['switch', ...(create ? ['-c'] : []), clean]);
      this.database?.logOperation?.({
        siteID: this.siteConfig.id, category: 'git', action: create ? 'branch-create' : 'branch-switch',
        summary: `${create ? '新建并切换到' : '切换到'}分支 ${clean}`
      });
      return this.listBranches();
    });
  }

  async safePull({ mode = 'ff-only', autoStash = false } = {}) {
    const pullMode = mode === 'rebase' ? 'rebase' : 'ff-only';
    return this.withMutex(async () => {
      await this.assertRepoRootIntegrity();
      const op = await this.operationStatus();
      if (op.activeOperation) throw new WorkbenchError(409, `Active Git ${op.activeOperation} must be completed or aborted first.`);
      const branch = await this.currentBranch({ requireAttached: true });
      const tracking = await this.runGit(['for-each-ref', '--format=%(upstream:remotename)', `refs/heads/${branch}`]);
      const remote = tracking.stdout.trim() || 'origin';
      const dirty = (await this.runGit(['status', '--porcelain=v1'])).stdout.trim();
      if (dirty && !autoStash) {
        throw new WorkbenchError(409, 'Working tree has uncommitted changes. Commit them or enable auto-stash before pulling.');
      }
      if (remote !== '.') await this.runGit(['fetch', '--no-recurse-submodules', '--', remote]);
      const upstream = await this.runGit(['rev-parse', '--verify', '@{u}^{commit}'], { allowFailure: true });
      const upstreamSHA = upstream.ok
        ? upstream.stdout.trim()
        : (await this.runGit(['rev-parse', '--verify', `refs/remotes/${remote}/${branch}^{commit}`])).stdout.trim();
      // Let Git own the autostash so that a later --continue or --abort can restore it, even after a restart.
      const integrate = await this.runGit([
        ...(pullMode === 'rebase' ? ['rebase'] : ['merge', '--ff-only']),
        autoStash ? '--autostash' : '--no-autostash', upstreamSHA
      ], { allowFailure: true });
      const operation = await this.operationStatus();
      const stashConflict = !operation.activeOperation && operation.unmergedCount > 0;
      const ok = integrate.ok && !stashConflict;
      const head = (await this.runGit(['rev-parse', '--short', 'HEAD'])).stdout.trim();
      this.database?.logOperation?.({
        siteID: this.siteConfig.id, category: 'git', action: `pull-${pullMode}`,
        summary: `从远端同步 ${branch} (${pullMode}) → ${head}`, status: ok ? 'ok' : 'warn'
      });
      return {
        ok, mode: pullMode, branch, head, operation, stashConflict,
        stashed: /Created autostash/iu.test(integrate.stdout + integrate.stderr),
        message: stashConflict ? '已拉取远端更新，但恢复暂存修改时发生冲突，请解决冲突。'
          : ok ? `已同步到最新提交 ${head}。` : sanitizeGitErrorDetail(integrate.stderr || integrate.stdout)
      };
    });
  }

  async continueOperation() {
    return this.withMutex(async () => {
      await this.assertRepoRootIntegrity();
      const op = await this.operationStatus();
      if (!op.activeOperation) throw new WorkbenchError(400, 'No active Git merge or rebase operation.');
      if (op.unmergedCount > 0) throw new WorkbenchError(409, 'Resolve and stage all conflicted files before continuing.');
      const args = op.activeOperation === 'rebase'
        ? ['-c', 'core.editor=true', 'rebase', '--continue']
        : op.activeOperation === 'merge'
          ? ['-c', 'core.editor=true', 'merge', '--continue']
          : op.activeOperation === 'cherry-pick'
            ? ['-c', 'core.editor=true', 'cherry-pick', '--continue']
            : ['-c', 'core.editor=true', 'revert', '--continue'];
      const res = await this.runGit(args, { allowFailure: true });
      const nextOp = await this.operationStatus();
      this.database?.logOperation?.({
        siteID: this.siteConfig.id, category: 'git', action: `${op.activeOperation}-continue`,
        summary: `继续 Git ${op.activeOperation}${res.ok ? '成功' : '需继续处理'}`,
        status: res.ok ? 'ok' : 'warn'
      });
      return { ok: res.ok && nextOp.unmergedCount === 0, message: sanitizeGitErrorDetail(res.stderr || res.stdout || ''), operation: nextOp };
    });
  }

  async abortOperation() {
    return this.withMutex(async () => {
      await this.assertRepoRootIntegrity();
      const op = await this.operationStatus();
      if (!op.activeOperation) throw new WorkbenchError(400, 'No active Git merge or rebase operation.');
      const args = [op.activeOperation, '--abort'];
      await this.runGit(args);
      const nextOp = await this.operationStatus();
      this.database?.logOperation?.({
        siteID: this.siteConfig.id, category: 'git', action: `${op.activeOperation}-abort`,
        summary: `中止 Git ${op.activeOperation}`
      });
      return { ok: true, operation: nextOp };
    });
  }

  async commitLog({ limit = 30 } = {}) {
    if (!this.hasIsolatedGitRepo()) return { commits: [] };
    await this.assertRepoRootIntegrity();
    const safeLimit = Math.max(1, Math.min(100, Math.floor(Number(limit) || 30)));
    const sep = '\x1f';
    const rec = '\x1e';
    const res = await this.runGit([
      'log', `-n${safeLimit}`, `--pretty=format:%H${sep}%h${sep}%an${sep}%aI${sep}%s${rec}`
    ], { allowFailure: true });
    if (!res.ok) return { commits: [] };
    const commits = res.stdout.split(rec).map(s => s.trim()).filter(Boolean).map(chunk => {
      const [sha, shortSha, author, date, subject] = chunk.split(sep);
      return { sha, shortSha, author, date, subject };
    });
    return { commits };
  }

  async fullDiff({ ref = '', path: filePath = '' } = {}) {
    if (!this.hasIsolatedGitRepo()) return { diff: '', truncated: false };
    await this.assertRepoRootIntegrity();
    const cleanRef = String(ref || '').trim();
    if (cleanRef && (cleanRef.startsWith('-') || !/^[A-Za-z0-9._/~^@-]{1,80}$/u.test(cleanRef))) {
      throw new WorkbenchError(400, 'Invalid Git revision.');
    }
    const cleanPath = String(filePath || '').trim();
    if (cleanPath && (cleanPath.startsWith('-') || cleanPath.includes('..') || cleanPath.includes('\0'))) {
      throw new WorkbenchError(400, 'Invalid file path.');
    }
    const args = cleanRef
      ? ['show', '--stat', '--patch', '--no-ext-diff', '--no-textconv', cleanRef]
      : ['diff', '--no-ext-diff', '--no-textconv', 'HEAD'];
    args.push('--', ...(cleanPath ? [cleanPath] : []));
    const res = await this.runGit(args, { allowFailure: true });
    const raw = res.stdout || '';
    const maxChars = 128 * 1024;
    const truncated = raw.length > maxChars;
    return {
      ref: cleanRef || 'WORKING_TREE',
      diff: truncated ? raw.slice(0, maxChars) : raw,
      truncated
    };
  }
}
