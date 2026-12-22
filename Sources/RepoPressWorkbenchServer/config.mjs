import { createHash } from 'node:crypto';
import { closeSync, constants, existsSync, fstatSync, lstatSync, openSync, readFileSync, readSync, realpathSync } from 'node:fs';
import { hostname } from 'node:os';
import { basename, join, resolve } from 'node:path';

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/iu;
const KNOWN_SSG = new Set([
  'auto', 'zola', 'hugo', 'astro', 'jekyll', 'hexo', 'jinfang',
  'vitepress', 'nextjs', 'quartz', 'foam', 'docusaurus', 'mkdocs', 'plain'
]);

export function deterministicSiteID(seedParts) {
  const hash = createHash('sha256').update(JSON.stringify(seedParts)).digest('hex');
  return `${hash.slice(0, 8)}-${hash.slice(8, 12)}-4${hash.slice(13, 16)}-8${hash.slice(17, 20)}-${hash.slice(20, 32)}`;
}

export function normalizeOrigin(value, { allowHttp = false } = {}) {
  if (!value) return null;
  let url;
  try {
    url = new URL(value);
  } catch {
    throw new Error('Origin must be a valid URL.');
  }
  const allowedProtocol = url.protocol === 'https:' || (allowHttp && url.protocol === 'http:');
  if (!allowedProtocol || url.username || url.password || url.pathname !== '/' || url.search || url.hash) {
    const expected = allowHttp ? 'an HTTP or HTTPS origin' : 'an HTTPS origin';
    throw new Error(`Use ${expected} without a path, credentials, query or fragment.`);
  }
  return url.origin;
}

export function isLoopbackHost(host) {
  return host === '127.0.0.1' || host === '::1' || host === '[::1]' || host === 'localhost';
}

function assertSafeRelativeSubpath(relativePath, label) {
  if (typeof relativePath !== 'string' || !relativePath.trim()) {
    throw new Error(`${label} must be a non-empty relative path.`);
  }
  const cleaned = relativePath.replace(/\\/gu, '/').replace(/^\/+|\/+$/gu, '');
  if (!cleaned) return '.';
  const parts = cleaned.split('/');
  for (const part of parts) {
    if (!part || part === '.' || part === '..' || /[\x00-\x1f\x7f]/u.test(part)) {
      throw new Error(`${label} contains an invalid path component: ${relativePath}`);
    }
  }
  return parts.join('/');
}

function existingDirectory(dirPath, label) {
  if (typeof dirPath !== 'string' || !dirPath.trim()) {
    throw new Error(`${label} must be an existing directory.`);
  }
  const resolved = realpathSync(resolve(dirPath));
  const info = lstatSync(resolved, { bigint: true });
  if (!info.isDirectory()) {
    throw new Error(`${label} must be an existing directory.`);
  }
  return { path: resolved, dev: info.dev, ino: info.ino };
}

export function detectSSG(repoRoot) {
  const has = (...parts) => existsSync(join(repoRoot, ...parts));
  if (has('engine', 'dev.mjs')) {
    return {
      ssg: 'jinfang',
      contentDir: has('content', 'posts') ? 'content/posts' : has('content') ? 'content' : '.',
      assetDirs: [has('static', 'images') ? 'static/images' : has('static') ? 'static' : 'public'].filter(d => has(d)),
      frontMatterFormat: 'toml'
    };
  }
  let packages = {};
  if (has('package.json')) {
    try {
      const manifest = JSON.parse(safeHead(join(repoRoot, 'package.json'), 128 * 1024));
      packages = { ...manifest.devDependencies, ...manifest.dependencies };
    } catch {}
  }
  if (has('.vitepress') || has('docs', '.vitepress') || packages.vitepress) {
    return {
      ssg: 'vitepress',
      contentDir: has('docs') ? 'docs' : '.',
      assetDirs: ['docs/public/images', 'docs/public', 'public/images', 'public'].filter(d => has(d)),
      frontMatterFormat: 'yaml'
    };
  }
  if (has('docusaurus.config.ts') || has('docusaurus.config.js') || has('docusaurus.config.mjs') || has('docusaurus.config.cjs') || packages['@docusaurus/core']) {
    return {
      ssg: 'docusaurus',
      contentDir: has('blog') ? 'blog' : (has('docs') ? 'docs' : '.'),
      assetDirs: ['static/img', 'static/images', 'static'].filter(d => has(d)),
      frontMatterFormat: 'yaml'
    };
  }
  if (has('quartz.config.ts') || has('quartz.config.js') || has('quartz.layout.ts')) {
    return {
      ssg: 'quartz',
      contentDir: has('content') ? 'content' : '.',
      assetDirs: ['content/attachments', 'content/images', 'quartz/static'].filter(d => has(d)),
      frontMatterFormat: 'yaml'
    };
  }
  if (has('mkdocs.yml') || has('mkdocs.yaml')) {
    return {
      ssg: 'mkdocs',
      contentDir: has('docs') ? 'docs' : '.',
      assetDirs: ['docs/assets', 'docs/images', 'docs/img'].filter(d => has(d)),
      frontMatterFormat: 'yaml'
    };
  }
  if (has('next.config.mjs') || has('next.config.ts') || has('next.config.js') || has('next.config.cjs') ||
      packages.next || ['contentlayer', 'velite'].some(tool => ['ts', 'mts', 'js', 'mjs', 'cjs'].some(ext => has(`${tool}.config.${ext}`)))) {
    const contentDir = has('content', 'posts')
      ? 'content/posts'
      : has('content')
        ? 'content'
        : has('posts')
          ? 'posts'
          : has('src', 'content')
            ? 'src/content'
            : '.';
    return {
      ssg: 'nextjs',
      contentDir,
      assetDirs: ['public/images', 'public/img', 'public'].filter(d => has(d)),
      frontMatterFormat: 'yaml'
    };
  }
  if (has('.foam') || has('.vscode', 'foam.json')) {
    return {
      ssg: 'foam',
      contentDir: has('notes') ? 'notes' : '.',
      assetDirs: ['attachments', 'images', 'assets'].filter(d => has(d)),
      frontMatterFormat: 'yaml'
    };
  }
  if (has('config.toml') && !has('hugo.toml') && !has('hugo.yaml') && !has('hugo.json')) {
    const configText = safeHead(join(repoRoot, 'config.toml'));
    const looksZola = /\bbase_url\s*=/u.test(configText) || has('templates');
    if (looksZola) {
      return {
        ssg: 'zola',
        contentDir: has('content', 'posts') ? 'content/posts' : has('content', 'blog') ? 'content/blog' : has('content') ? 'content' : '.',
        assetDirs: [has('static', 'images') ? 'static/images' : 'static'].filter(d => has(d)),
        frontMatterFormat: 'toml'
      };
    }
  }
  if (has('hugo.toml') || has('hugo.yaml') || has('hugo.yml') || has('hugo.json') || has('config.toml') || has('config.yaml') || has('config.yml')) {
    const contentDir = has('content', 'posts') ? 'content/posts' : has('content', 'post') ? 'content/post' : has('content') ? 'content' : '.';
    return {
      ssg: 'hugo',
      contentDir,
      assetDirs: ['static/images', 'assets/images', 'static', 'assets'].filter(d => has(d)),
      frontMatterFormat: 'yaml'
    };
  }
  if (has('astro.config.mjs') || has('astro.config.ts') || has('astro.config.js') || has('astro.config.cjs')) {
    const contentDir = has('src', 'content', 'blog')
      ? 'src/content/blog'
      : has('src', 'content', 'posts')
        ? 'src/content/posts'
        : has('src', 'content')
          ? 'src/content'
          : '.';
    return {
      ssg: 'astro',
      contentDir,
      assetDirs: ['public/images', 'src/assets', 'public'].filter(d => has(d)),
      frontMatterFormat: 'yaml'
    };
  }
  if (has('_config.yml') && has('source', '_posts')) {
    return {
      ssg: 'hexo',
      contentDir: 'source/_posts',
      assetDirs: ['source/images', 'source/assets'].filter(d => has(d)),
      frontMatterFormat: 'yaml'
    };
  }
  if (has('_config.yml') || has('_posts')) {
    return {
      ssg: 'jekyll',
      contentDir: has('_posts') ? '_posts' : '.',
      assetDirs: ['assets/images', 'images', 'assets'].filter(d => has(d)),
      frontMatterFormat: 'yaml'
    };
  }
  return {
    ssg: 'plain',
    contentDir: has('posts') ? 'posts' : has('content') ? 'content' : '.',
    assetDirs: ['images', 'assets', 'static/images', 'public/images'].filter(d => has(d)),
    frontMatterFormat: 'yaml'
  };
}

function safeHead(filePath, limit = 4096) {
  let fd;
  try {
    fd = openSync(filePath, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK);
    const file = fstatSync(fd);
    if (!file.isFile()) return '';
    const buffer = Buffer.alloc(Math.min(limit, file.size));
    return buffer.toString('utf8', 0, readSync(fd, buffer, 0, buffer.length, 0));
  } catch {
    return '';
  } finally {
    if (fd !== undefined) closeSync(fd);
  }
}

function normalizeSite(rawSite, index, totalSites) {
  if (!rawSite || typeof rawSite !== 'object' || Array.isArray(rawSite)) {
    throw new Error(`Site entry #${index + 1} must be an object.`);
  }
  const hasRepo = typeof rawSite.repoPath === 'string' && rawSite.repoPath.trim().length > 0;
  const hasContentOnly = !hasRepo && typeof rawSite.contentPath === 'string' && rawSite.contentPath.trim().length > 0;
  if (!hasRepo && !hasContentOnly) {
    throw new Error(`Site entry #${index + 1} must specify repoPath or contentPath.`);
  }
  const rootInfo = existingDirectory(hasRepo ? rawSite.repoPath : rawSite.contentPath, `Site #${index + 1} path`);
  const detected = hasRepo ? detectSSG(rootInfo.path) : { ssg: 'plain', contentDir: '.', assetDirs: [], frontMatterFormat: 'yaml' };
  const ssg = typeof rawSite.ssg === 'string' && rawSite.ssg.trim() ? rawSite.ssg.trim().toLowerCase() : 'auto';
  if (!KNOWN_SSG.has(ssg)) {
    throw new Error(`Unsupported ssg type "${rawSite.ssg}" in site #${index + 1}.`);
  }
  const effectiveSSG = ssg === 'auto' ? detected.ssg : ssg;
  const contentDirRel = rawSite.contentDir !== undefined
    ? assertSafeRelativeSubpath(rawSite.contentDir, `Site #${index + 1} contentDir`)
    : detected.contentDir;
  const contentRootPath = contentDirRel === '.' ? rootInfo.path : join(rootInfo.path, contentDirRel);
  const contentInfo = existingDirectory(contentRootPath, `Site #${index + 1} content directory`);
  if (contentInfo.path !== rootInfo.path && !contentInfo.path.startsWith(`${rootInfo.path}/`)) {
    throw new Error(`Site #${index + 1} content directory escapes the repository root.`);
  }

  const assetDirs = Array.isArray(rawSite.assetDirs)
    ? rawSite.assetDirs.map(d => assertSafeRelativeSubpath(d, `Site #${index + 1} assetDir`))
    : detected.assetDirs;

  const siteName = typeof rawSite.name === 'string' && rawSite.name.trim()
    ? rawSite.name.trim()
    : basename(rootInfo.path);
  if (siteName.length > 120) {
    throw new Error(`Site #${index + 1} name must be at most 120 characters.`);
  }

  const id = rawSite.id
    ? String(rawSite.id).toLowerCase()
    : deterministicSiteID(['RepoPress site', hostname(), rootInfo.path, String(rootInfo.dev), String(rootInfo.ino)]);
  if (!UUID_RE.test(id)) {
    throw new Error(`Site #${index + 1} id must be a valid UUID.`);
  }

  const caps = rawSite.capabilities && typeof rawSite.capabilities === 'object' ? rawSite.capabilities : {};
  let buildCommand = null;
  if (caps.buildCommand !== undefined && caps.buildCommand !== null) {
    if (!Array.isArray(caps.buildCommand) || !caps.buildCommand.length ||
        !caps.buildCommand.every(arg => typeof arg === 'string' && arg.length > 0 && !arg.includes('\0'))) {
      throw new Error(`Site #${index + 1} capabilities.buildCommand must be a non-empty array of strings.`);
    }
    buildCommand = [...caps.buildCommand];
  }

  const frontMatterFormat = rawSite.frontMatterFormat === 'toml' || rawSite.frontMatterFormat === 'yaml'
    ? rawSite.frontMatterFormat
    : (effectiveSSG === 'zola' || effectiveSSG === 'jinfang' ? 'toml' : detected.frontMatterFormat);

  const hasGit = hasRepo && existsSync(join(rootInfo.path, '.git'));
  const url = typeof rawSite.url === 'string' ? rawSite.url.trim() : '';

  return {
    id,
    name: siteName,
    url,
    deploymentReceiptURL: rawSite.deploymentReceiptURL || '',
    repoPath: hasRepo ? rootInfo.path : null,
    contentPath: contentInfo.path,
    contentDir: contentDirRel,
    assetDirs,
    ssg: effectiveSSG,
    frontMatterFormat,
    hasGit,
    capabilities: {
      allowGitPush: Boolean(caps.allowGitPush && hasGit),
      allowPublishAll: Boolean(caps.allowPublishAll && hasGit),
      allowSiteSwitch: caps.allowSiteSwitch !== undefined ? Boolean(caps.allowSiteSwitch) : totalSites > 1,
      allowBuildCheck: Boolean(caps.allowBuildCheck && buildCommand),
      buildCommand
    }
  };
}

function normalizeListen(rawListen = {}) {
  const host = typeof rawListen.host === 'string' && rawListen.host.trim() ? rawListen.host.trim() : '127.0.0.1';
  const port = rawListen.port === undefined ? 18461 : Number(rawListen.port);
  if (!Number.isInteger(port) || port < 0 || port > 65535) {
    throw new Error('Specify a valid TCP port between 0 and 65535.');
  }
  const tlsRaw = rawListen.tls && typeof rawListen.tls === 'object' ? rawListen.tls : {};
  const certPath = typeof tlsRaw.certPath === 'string' && tlsRaw.certPath.trim() ? resolve(tlsRaw.certPath.trim()) : null;
  const keyPath = typeof tlsRaw.keyPath === 'string' && tlsRaw.keyPath.trim() ? resolve(tlsRaw.keyPath.trim()) : null;
  if (Boolean(certPath) !== Boolean(keyPath)) {
    throw new Error('Specify both tls.certPath and tls.keyPath to enable direct HTTPS.');
  }
  const allowPlainLanHttp = Boolean(rawListen.allowPlainLanHttp);
  if (allowPlainLanHttp && certPath) {
    throw new Error('Cannot enable allowPlainLanHttp together with direct TLS certificates.');
  }
  const origin = normalizeOrigin(rawListen.origin, { allowHttp: allowPlainLanHttp });
  if (allowPlainLanHttp && origin && !origin.startsWith('http://')) {
    throw new Error('allowPlainLanHttp expects an http:// origin or no origin override.');
  }
  if (!isLoopbackHost(host) && !certPath && !allowPlainLanHttp && !origin) {
    throw new Error('Listening on a non-loopback host without TLS or allowPlainLanHttp requires an HTTPS --origin.');
  }
  return {
    host,
    port,
    origin,
    tls: certPath ? { certPath, keyPath } : null,
    allowPlainLanHttp
  };
}

function normalizeModules(rawModules = {}) {
  return {
    library: rawModules.library !== false,
    reading: rawModules.reading !== false,
    images: rawModules.images !== false,
    site: rawModules.site !== false,
    ai: rawModules.ai !== false
  };
}

export function loadConfigFile(configPath, overrides = {}) {
  const fullPath = resolve(configPath);
  const raw = JSON.parse(readFileSync(fullPath, 'utf8'));
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) {
    throw new Error('Configuration file must contain a JSON object.');
  }
  if (raw.version !== undefined && raw.version !== 1) {
    throw new Error(`Unsupported configuration version: ${raw.version}`);
  }
  if (raw.edition !== undefined && !['linux', 'nas'].includes(raw.edition)) {
    throw new Error('Configuration edition must be linux or nas.');
  }
  if (!Array.isArray(raw.sites) || !raw.sites.length) {
    throw new Error('Configuration file must declare at least one site.');
  }
  const sites = raw.sites.map((site, idx) => normalizeSite(site, idx, raw.sites.length));
  const readingRefreshMinutes = raw.readingRefreshMinutes ?? 0;
  if (!Number.isInteger(readingRefreshMinutes) ||
      (readingRefreshMinutes !== 0 && (readingRefreshMinutes < 5 || readingRefreshMinutes > 1440))) {
    throw new Error('readingRefreshMinutes must be 0 or a whole number from 5 to 1440.');
  }
  let backupSchedule = null;
  if (raw.backupSchedule !== undefined && raw.backupSchedule !== null) {
    if (typeof raw.backupSchedule !== 'object' || Array.isArray(raw.backupSchedule)) {
      throw new Error('backupSchedule must be an object.');
    }
    const enabled = raw.backupSchedule.enabled === true;
    const intervalHours = raw.backupSchedule.intervalHours ?? 24;
    const maxRetained = raw.backupSchedule.maxRetained ?? 7;
    if (!Number.isInteger(intervalHours) || intervalHours < 1 || intervalHours > 168) {
      throw new Error('backupSchedule.intervalHours must be an integer from 1 to 168.');
    }
    if (!Number.isInteger(maxRetained) || maxRetained < 1 || maxRetained > 60) {
      throw new Error('backupSchedule.maxRetained must be an integer from 1 to 60.');
    }
    backupSchedule = { enabled, intervalHours, maxRetained };
  }
  const ids = new Set();
  for (const site of sites) {
    if (ids.has(site.id)) throw new Error(`Duplicate site id in configuration: ${site.id}`);
    ids.add(site.id);
  }
  const dataDir = overrides.dataDir ?? raw.dataDir;
  if (!dataDir || typeof dataDir !== 'string' || !dataDir.trim()) {
    throw new Error('Configuration must specify dataDir (or pass --data-dir).');
  }
  const resolvedDataDir = resolve(dataDir);
  const controlSocket = overrides.controlSocket !== undefined
    ? (overrides.controlSocket ? resolve(overrides.controlSocket) : null)
    : (raw.controlSocket === null ? null : resolve(raw.controlSocket || join(resolvedDataDir, 'workbench.sock')));
  const listen = normalizeListen({
    ...(raw.listen || {}),
    ...(overrides.host !== undefined ? { host: overrides.host } : {}),
    ...(overrides.port !== undefined ? { port: overrides.port } : {}),
    ...(overrides.origin !== undefined ? { origin: overrides.origin } : {}),
    ...(overrides.tls ? { tls: overrides.tls } : {}),
    ...(overrides.allowPlainLanHttp !== undefined ? { allowPlainLanHttp: overrides.allowPlainLanHttp } : {})
  });
  return {
    mode: 'full',
    edition: raw.edition ?? 'linux',
    allowWorkspaceBackup: raw.allowWorkspaceBackup === true,
    backupSchedule,
    readingRefreshMinutes,
    configPath: fullPath,
    dataDir: resolvedDataDir,
    controlSocket,
    listen,
    modules: normalizeModules(raw.modules),
    tools: raw.tools && typeof raw.tools === 'object' ? { ...raw.tools } : {},
    ai: raw.ai && typeof raw.ai === 'object' ? { ...raw.ai } : null,
    readingExternalSync: raw.readingExternalSync && typeof raw.readingExternalSync === 'object' ? { ...raw.readingExternalSync } : null,
    sites
  };
}

export function buildRepoConfig({
  repoPath,
  siteName,
  contentDir,
  dataDir,
  controlSocket,
  host,
  port,
  origin,
  tls,
  allowPlainLanHttp,
  allowGitPush = false,
  allowPublishAll = false
}) {
  const site = normalizeSite({
    name: siteName,
    repoPath,
    ...(contentDir ? { contentDir } : {}),
    capabilities: {
      allowGitPush,
      allowPublishAll,
      allowSiteSwitch: false
    }
  }, 0, 1);
  const resolvedDataDir = dataDir ? resolve(dataDir) : null;
  const resolvedSocket = controlSocket !== undefined
    ? (controlSocket ? resolve(controlSocket) : null)
    : (resolvedDataDir ? join(resolvedDataDir, 'workbench.sock') : null);
  return {
    mode: 'full',
    configPath: null,
    dataDir: resolvedDataDir,
    controlSocket: resolvedSocket,
    listen: normalizeListen({ host, port, origin, tls, allowPlainLanHttp }),
    modules: normalizeModules({}),
    tools: {},
    ai: null,
    sites: [site]
  };
}

export function buildLegacyContentConfig({ contentPath, siteName, port, origin }) {
  const info = existingDirectory(contentPath, 'Content directory');
  const resolvedName = siteName ?? basename(info.path);
  if (resolvedName.length > 120) {
    throw new Error('Site name must be at most 120 characters.');
  }
  const site = {
    id: deterministicSiteID(['RepoPress standalone', hostname(), info.path, String(info.dev), String(info.ino)]),
    name: resolvedName,
    url: '',
    repoPath: null,
    contentPath: info.path,
    contentDir: '.',
    assetDirs: [],
    ssg: 'plain',
    frontMatterFormat: 'yaml',
    hasGit: false,
    capabilities: {
      allowGitPush: false,
      allowPublishAll: false,
      allowSiteSwitch: false,
      allowBuildCheck: false,
      buildCommand: null
    }
  };
  return {
    mode: 'source-only',
    configPath: null,
    dataDir: null,
    controlSocket: null,
    listen: normalizeListen({ host: '127.0.0.1', port, origin, allowPlainLanHttp: false }),
    modules: { library: false, reading: false, images: false, site: false, ai: false },
    tools: {},
    ai: null,
    sites: [site]
  };
}
