import { createHash } from 'node:crypto';
import { readFileSync, statfsSync } from 'node:fs';
import { createServer as createHttpServer } from 'node:http';
import { createServer as createHttpsServer } from 'node:https';
import { pipeline } from 'node:stream/promises';
import { buffer } from 'node:stream/consumers';
import { promisify } from 'node:util';
import { gzip } from 'node:zlib';
import { AIService } from './ai-service.mjs';
import { AuthStore, buildClearDeviceCookieHeader } from './auth-store.mjs';
import { isLoopbackHost, normalizeOrigin } from './config.mjs';
import { startControlSocket } from './control-socket.mjs';
import { openWorkbenchDatabase } from './database.mjs';
import {
  analyzeMarkdownDiagnostics, buildCompletions, convertDelimitedTablePaste, editGFMTable,
  extractOutline, formatChineseTypography, tableContextAtCursor
} from './editor-helpers.mjs';
import { WorkbenchError } from './errors.mjs';
import { GitService } from './git-service.mjs';
import { LibraryStore } from './library-store.mjs';
import { renderMarkdownPreview, renderRichTextHTML, renderStandaloneHTML } from './markdown-preview.mjs';
import { MarkdownStore, maximumReplaceTargets } from './markdown-store.mjs';
import { backfillEmbeddings, semanticPage } from './semantic-search.mjs';
import { MediaStore } from './media-store.mjs';
import { assertCapability, computeCapabilities } from './policy.mjs';
import { ReadingStore } from './reading-store.mjs';
import { SiteService } from './site-service.mjs';
import { exportWorkspaceExchange, importWorkspaceExchange, previewWorkspaceExchange } from './workspace-exchange.mjs';

const loopback = '127.0.0.1';
const maximumRequestBytes = 9 * 1024 * 1024;
const maximumControlRequestBytes = 16 * 1024;
const maximumStandardRequestBytes = 2 * 1024 * 1024;
const UPLOAD_ROUTES = new Set([
  '/api/media/import',
  '/api/image',
  '/api/reading/transcript',
  '/api/library/import-preview',
  '/api/library/source-check',
  '/api/library/attachment-add',
  '/api/library/rpnotes-import-preview',
  '/api/library/voice-note',
  '/api/site/migration-preview',
  '/api/site/exchange-preview',
  '/api/site/exchange-import',
  '/api/ai/chat',
  '/api/ai/action'
]);
const MEDIA_ROUTES = new Map([
  ['/api/image', (store, payload) => store.uploadInlineImage(payload)],
  ['/api/attachment-preview', (store, payload) => store.previewAttachment(payload)],
  ['/api/media/list', store => store.listMedia()],
  ['/api/media/preview', (store, payload) => store.previewMedia(payload)],
  ['/api/media/import', (store, payload) => store.importMedia(payload)],
  ['/api/media/targets', (store, payload) => store.listTargets(payload)],
  ['/api/media/attach', (store, payload) => store.attachToArticle(payload)],
  ['/api/media/cover', (store, payload) => store.setCover(payload)],
  ['/api/media/gallery', (store, payload) => store.getGallery(payload)],
  ['/api/media/gallery-save', (store, payload) => store.saveGallery(payload)],
  ['/api/media/attachments', (store, payload) => store.listArticleAttachments(payload)],
  ['/api/media/process', (store, payload) => store.processAttachments(payload)],
  ['/api/media/repair-list', (store, payload) => store.listRepairs(payload)],
  ['/api/media/repair-preview', (store, payload) => store.previewRepair(payload)],
  ['/api/media/repair-confirm', (store, payload) => store.confirmRepair(payload)],
  ['/api/media/audit', (store, payload) => store.auditMedia(payload)],
  ['/api/media/optimize', (store, payload) => store.optimizeMedia(payload)],
  ['/api/media/recycle', (store, payload) => store.recycleMedia(payload)],
  ['/api/media/recycle-list', (store, payload) => store.listRecycleBin(payload)],
  ['/api/media/recycle-restore', (store, payload) => store.restoreMedia(payload)],
  ['/api/media/exif-check', (store, payload) => store.checkEXIF(payload)],
  ['/api/media/tools', store => store.getToolAvailability()]
]);
const SITE_HEADER_EXEMPT_ROUTES = new Set([
  '/api/events', '/api/list', '/api/areas', '/api/remember', '/api/logout',
  '/api/device', '/api/devices', '/api/device-revoke', '/api/site/switch', '/api/site/overview', '/api/site/summary', '/api/search-sites'
]);
const DRAFT_CHANGE_ROUTES = new Set([
  '/api/save', '/api/create', '/api/trash', '/api/recycle-restore',
  '/api/version-restore', '/api/version-partial-restore', '/api/slug-apply', '/api/replace-confirm', '/api/replace-rollback', '/api/metadata-batch', '/api/ai/batch-apply',
  '/api/transfer-to-site', '/api/create-translation',
  '/api/image', '/api/media/attach', '/api/media/cover', '/api/media/gallery-save',
  '/api/media/process', '/api/media/repair-confirm', '/api/media/optimize', '/api/media/recycle', '/api/media/recycle-restore',
  '/api/site/rollback', '/api/site/migration-confirm', '/api/site/exchange-import', '/api/site/conflict-resolve', '/api/site/branch-switch', '/api/site/pull', '/api/site/git-continue', '/api/site/git-abort',
  '/api/library/cite', '/api/library/convert-to-draft', '/api/reading/cite',
  '/api/reading/digest', '/api/reading/highlights-export'
]);
const SITE_CHANGE_ROUTES = new Set([
  '/api/site/switch', '/api/site/create', '/api/site/save', '/api/site/scan', '/api/site/conflict-resolve'
]);
const HEALTH_CHANGE_ROUTES = new Set([
  '/api/site/scan', '/api/site/preflight', '/api/site/conflict-resolve', '/api/site/health-suppress'
]);
const LIBRARY_CHANGE_ROUTES = new Set([
  '/api/library/create', '/api/library/save', '/api/library/import-confirm',
  '/api/library/recycle', '/api/library/recycle-restore', '/api/library/recycle-delete', '/api/library/recycle-empty',
  '/api/library/archive', '/api/library/attachment-add', '/api/library/attachment-remove',
  '/api/library/folder-create', '/api/library/folder-update', '/api/library/folder-delete',
  '/api/library/document-update', '/api/library/collection-save', '/api/library/collection-remove',
  '/api/library/source-apply', '/api/library/reclean', '/api/library/restore', '/api/library/convert-to-draft',
  '/api/library/rpnotes-import-confirm', '/api/library/voice-note'
]);
const maximumStreams = 32;
const MAIN_CSP = "default-src 'none'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'; frame-src 'self'; script-src 'self'; worker-src 'self'; style-src 'self'; img-src 'self' data: blob:; media-src https: blob:; connect-src 'self'; manifest-src 'self'";
const DIAGRAM_CSP = "sandbox allow-scripts; default-src 'none'; base-uri 'none'; form-action 'none'; frame-ancestors 'self'; script-src 'self'; style-src 'unsafe-inline'; img-src data:";

const baseHeaders = {
  'Cache-Control': 'no-store',
  'Content-Security-Policy': MAIN_CSP,
  'Referrer-Policy': 'no-referrer',
  'X-Content-Type-Options': 'nosniff',
  'X-Frame-Options': 'DENY'
};

const resources = new URL('../PersonalSitePublisherMac/Resources/', import.meta.url);
const javascript = 'text/javascript; charset=utf-8';
const htmlType = 'text/html; charset=utf-8';
const compressAsset = promisify(gzip);
const requestDecoder = new TextDecoder('utf-8', { fatal: true });

function prepareAsset(body, type, { diagram = false, serviceWorker = false } = {}) {
  const buf = Buffer.isBuffer(body) ? body : Buffer.from(body, 'utf8');
  const hash = createHash('sha256').update(buf).digest('hex').slice(0, 32);
  return {
    body: buf,
    type,
    etag: `"${hash}"`,
    compression: null,
    gzipEtag: `"${hash}-gzip"`,
    diagram,
    serviceWorker
  };
}

function buildServiceWorkerSource(cacheVersion, precachePaths) {
  return `'use strict';
const SHELL_CACHE = 'repopress-shell-${cacheVersion}';
const SHARE_CACHE = 'repopress-pending-share-v1';
const SHARE_KEY = '/_pending_share';
const PRECACHE = ${JSON.stringify(precachePaths)};

self.addEventListener('install', event => {
  event.waitUntil(
    caches.open(SHELL_CACHE).then(cache => cache.addAll(PRECACHE)).then(() => self.skipWaiting())
  );
});

self.addEventListener('activate', event => {
  event.waitUntil(
    caches.keys().then(keys => Promise.all(
      keys.filter(key => key.startsWith('repopress-shell-') && key !== SHELL_CACHE).map(key => caches.delete(key))
    )).then(() => self.clients.claim())
  );
});

function bytesToBase64(bytes) {
  let binary = '';
  const chunk = 0x8000;
  for (let i = 0; i < bytes.length; i += chunk) {
    binary += String.fromCharCode(...bytes.subarray(i, i + chunk));
  }
  return btoa(binary);
}

self.addEventListener('fetch', event => {
  const req = event.request;
  const url = new URL(req.url);
  if (url.origin !== self.location.origin) return;

  // Handle Web Share Target POST /capture locally in browser cache without unauthenticated server writes.
  if (req.method === 'POST' && url.pathname === '/capture') {
    event.respondWith((async () => {
      try {
        const form = await req.formData();
        const title = String(form.get('title') || '').slice(0, 200);
        const text = String(form.get('text') || '').slice(0, 20000);
        const sharedUrl = String(form.get('url') || '').slice(0, 2048);
        const rawFiles = form.getAll('files').filter(item => item && typeof item.arrayBuffer === 'function').slice(0, 4);
        const files = [];
        for (const file of rawFiles) {
          if (file.size <= 0 || file.size > 6 * 1024 * 1024) continue;
          const bytes = new Uint8Array(await file.arrayBuffer());
          files.push({
            name: String(file.name || 'shared-file').slice(0, 180),
            type: String(file.type || 'application/octet-stream').slice(0, 120),
            size: file.size,
            dataBase64: bytesToBase64(bytes)
          });
        }
        const cache = await caches.open(SHARE_CACHE);
        await cache.put(SHARE_KEY, new Response(JSON.stringify({
          title, text, url: sharedUrl, files, savedAt: Date.now()
        }), { headers: { 'Content-Type': 'application/json; charset=utf-8' } }));
      } catch {}
      return Response.redirect('/capture?shared=1', 303);
    })());
    return;
  }

  if (req.method !== 'GET') return;
  if (url.pathname.startsWith('/api/')) return;

  if (req.mode === 'navigate' || url.pathname === '/' || url.pathname === '/capture') {
    event.respondWith(
      fetch(req).then(res => {
        if (res && res.ok && url.pathname === '/') {
          const copy = res.clone();
          caches.open(SHELL_CACHE).then(cache => cache.put('/', copy)).catch(() => {});
        }
        return res;
      }).catch(async () => {
        const cached = await caches.match('/');
        return cached || new Response('Offline', { status: 503, headers: { 'Content-Type': 'text/plain; charset=utf-8' } });
      })
    );
    return;
  }

  if (PRECACHE.includes(url.pathname)) {
    event.respondWith(
      caches.open(SHELL_CACHE).then(async cache => {
        const cached = await cache.match(url.pathname);
        const networkPromise = fetch(req).then(res => {
          if (res && res.ok) cache.put(url.pathname, res.clone()).catch(() => {});
          return res;
        }).catch(() => cached);
        return cached || networkPromise;
      })
    );
  }
});
`;
}

function buildAssets({ mode = 'source-only', edition = 'linux' } = {}) {
  const page = readFileSync(new URL('workbench.html', resources), 'utf8');
  const scripts = Array.from(
    page.matchAll(/<script defer src="\/(workbench(?:-[a-z]+)?\.js|katex\.min\.js)"><\/script>/gu),
    match => match[1]
  );
  const result = new Map();
  const add = (path, body, type, opts) => result.set(path, prepareAsset(body, type, opts));

  for (const name of scripts) {
    if (name === 'workbench-locale.js') continue;
    const location = name === 'katex.min.js' ? `BlockPreview/${name}` : name;
    add(`/${name}`, readFileSync(new URL(location, resources)), javascript);
  }
  if (!result.has('/workbench.js') || !page.includes('<html lang="zh-Hans">') || !page.includes('</head>')) {
    throw new Error('The shared workbench shell is incomplete.');
  }

  const nas = edition === 'nas';
  const availableIcons = [];
  try {
    // The desktop ICNS already contains PNG renditions of the product icon.
    const icon = readFileSync(new URL('AppIcon.icns', resources));
    const pngChunks = new Map();
    for (let offset = 8; offset + 8 <= icon.length;) {
      const length = icon.readUInt32BE(offset + 4);
      if (length < 8 || offset + length > icon.length) throw new Error('Invalid bundled application icon.');
      const tag = icon.toString('ascii', offset, offset + 4);
      const size = { ic12: 64, ic07: 128, ic08: 256, ic09: 512 }[tag];
      if (size) pngChunks.set(size, icon.subarray(offset + 8, offset + length));
      offset += length;
    }
    if (pngChunks.has(64)) add('/favicon.png', pngChunks.get(64), 'image/png');
    for (const size of [128, 256, 512]) {
      const bytes = pngChunks.get(size);
      if (!bytes) continue;
      add(`/icon-${size}.png`, bytes, 'image/png');
      availableIcons.push(size);
    }
    if (pngChunks.has(256)) add('/apple-touch-icon.png', pngChunks.get(256), 'image/png');
  } catch (error) {
    if (nas) throw error;
  }
  const editionAttribute = nas ? ' data-workbench-edition="nas"' : '';
  const appTitle = nas ? 'RepoPress NAS' : 'RepoPress Workbench';
  let shell = page.replace(
    '<html lang="zh-Hans">',
    `<html lang="zh-Hans" data-workbench-host="linux" data-workbench-mode="${mode}"${editionAttribute}>`
  );
  const headExtras = [
    `  <meta name="apple-mobile-web-app-title" content="${appTitle}">`,
    ...(result.has('/favicon.png') ? ['  <link rel="icon" type="image/png" href="/favicon.png">'] : []),
    ...(result.has('/apple-touch-icon.png') ? ['  <link rel="apple-touch-icon" href="/apple-touch-icon.png">'] : [])
  ];
  if (mode === 'source-only') {
    headExtras.push('  <link rel="stylesheet" href="/workbench-standalone.css">');
    add('/workbench-standalone.css', readFileSync(new URL('workbench-standalone.css', import.meta.url)), 'text/css; charset=utf-8');
  }
  shell = shell.replace('</head>', `${headExtras.join('\n')}\n</head>`);
  add('/', shell, htmlType);
  add('/workbench.css', readFileSync(new URL('workbench.css', resources)), 'text/css; charset=utf-8');

  // Bundled Mermaid diagram sandbox assets (matching BrowserWorkbenchServer.swift)
  add('/mermaid.min.js', readFileSync(new URL('BlockPreview/mermaid.min.js', resources)), 'application/javascript; charset=utf-8');
  add('/workbench-diagram.js', readFileSync(new URL('workbench-diagram.js', resources)), javascript);
  const diagramHTML = `<!doctype html><meta charset="utf-8"><meta name="color-scheme" content="light dark"><title>Mermaid</title>
<style>html,body{margin:0;background:transparent}main{display:flex;justify-content:center;padding:8px}svg{max-width:100%;height:auto}</style>
<script defer src="/mermaid.min.js"></script><script defer src="/workbench-diagram.js"></script>
<body><main></main></body>`;
  add('/diagram.html', diagramHTML, htmlType, { diagram: true });

  const translations = readFileSync(new URL('workbench-en.json', resources), 'utf8');
  add('/workbench-locale.js', `window.RepoPressEnglish = ${JSON.stringify(JSON.parse(translations))};`, javascript);
  const manifestIcons = [];
  for (const size of availableIcons) {
    manifestIcons.push({ src: `/icon-${size}.png`, sizes: `${size}x${size}`, type: 'image/png', purpose: 'any' });
    if (size >= 256) {
      manifestIcons.push({ src: `/icon-${size}.png`, sizes: `${size}x${size}`, type: 'image/png', purpose: 'maskable' });
    }
  }
  add('/manifest.webmanifest', JSON.stringify({
    id: '/',
    scope: '/',
    name: nas ? 'RepoPress NAS' : 'RepoPress Workbench',
    short_name: nas ? 'RepoPress NAS' : 'RepoPress',
    start_url: '/',
    ...(manifestIcons.length ? { icons: manifestIcons } : {}),
    ...(nas ? {
      share_target: {
        action: '/capture',
        method: 'POST',
        enctype: 'multipart/form-data',
        params: {
          title: 'title',
          text: 'text',
          url: 'url',
          files: [{
            name: 'files',
            accept: ['image/*', 'application/pdf', 'text/plain', 'text/markdown', 'text/html', '.md', '.txt', '.docx', '.epub']
          }]
        }
      },
      shortcuts: [{ name: '收集到资料库', url: '/capture' }]
    } : {}),
    display: 'standalone',
    background_color: '#f7f7f6',
    theme_color: '#f7f7f6'
  }), 'application/manifest+json; charset=utf-8');

  const precachePaths = [...result.keys()].filter(p => p !== '/sw.js').sort();
  const versionHash = createHash('sha256');
  for (const p of precachePaths) {
    versionHash.update(p);
    versionHash.update(result.get(p).etag);
  }
  add('/sw.js', buildServiceWorkerSource(versionHash.digest('hex').slice(0, 16), precachePaths), javascript, { serviceWorker: true });
  return result;
}

function sendJSON(res, status, body, extraHeaders = null) {
  const output = JSON.stringify(body);
  res.writeHead(status, {
    ...baseHeaders,
    ...(extraHeaders || {}),
    'Content-Type': 'application/json; charset=utf-8',
    'Content-Length': Buffer.byteLength(output)
  });
  res.end(output);
}

async function sendAsset(req, res, asset) {
  const acceptsGzip = typeof req.headers['accept-encoding'] === 'string' &&
    /\bgzip\b/iu.test(req.headers['accept-encoding']);
  let payload = asset.body;
  if (acceptsGzip && asset.body.length >= 256) {
    asset.compression ??= compressAsset(asset.body, { level: 6 })
      .then(bytes => bytes.length < asset.body.length ? bytes : null)
      .catch(() => { asset.compression = null; return null; });
    payload = await asset.compression ?? asset.body;
  }
  const useGzip = payload !== asset.body;
  const etag = useGzip ? asset.gzipEtag : asset.etag;
  const assetHeaders = asset.diagram
    ? {
      'Cache-Control': 'no-cache',
      'Content-Security-Policy': DIAGRAM_CSP,
      'Referrer-Policy': 'no-referrer',
      'X-Content-Type-Options': 'nosniff',
      'X-Frame-Options': 'SAMEORIGIN',
      'Content-Type': asset.type,
      ETag: etag,
      Vary: 'Accept-Encoding'
    }
    : {
      ...baseHeaders,
      'Cache-Control': 'no-cache',
      ...(asset.serviceWorker ? { 'Service-Worker-Allowed': '/' } : {}),
      'Content-Type': asset.type,
      ETag: etag,
      Vary: 'Accept-Encoding'
    };

  if (req.headers['if-none-match'] === etag) {
    res.writeHead(304, assetHeaders);
    res.end();
    return;
  }
  if (useGzip) assetHeaders['Content-Encoding'] = 'gzip';
  assetHeaders['Content-Length'] = payload.length;
  res.writeHead(200, assetHeaders);
  res.end(payload);
}

function singleHeaders(req, names) {
  return names.every(name => (req.headersDistinct[name]?.length ?? 0) <= 1);
}

async function readJSON(req, maxBytes = maximumStandardRequestBytes) {
  if (!singleHeaders(req, ['content-type', 'content-length']) || req.headers['transfer-encoding'] ||
      req.headers['content-encoding'] || !/^application\/json(?:\s*;|$)/iu.test(req.headers['content-type'] ?? '')) {
    throw new WorkbenchError(400, 'Send a fixed-length JSON request.');
  }
  const rawLength = req.headers['content-length'];
  if (!/^[0-9]+$/u.test(rawLength ?? '')) throw new WorkbenchError(400, 'The request length is missing.');
  const size = Number(rawLength);
  if (!Number.isSafeInteger(size) || size > maxBytes) throw new WorkbenchError(413, 'The request is too large.');
  const bytes = [];
  let received = 0;
  for await (const value of req) {
    received += value.length;
    if (received > size) throw new WorkbenchError(400, 'The request length is invalid.');
    bytes.push(value);
  }
  try {
    if (size !== received) throw new Error();
    const body = bytes.length === 1 ? bytes[0] : Buffer.concat(bytes, received);
    const text = requestDecoder.decode(body);
    const object = JSON.parse(text);
    if (!object || typeof object !== 'object' || Array.isArray(object)) throw new Error();
    return object;
  } catch {
    throw new WorkbenchError(400, 'The JSON request is invalid.');
  }
}

export function createWorkbenchServer({
  store = null,
  origin = null,
  config = null,
  database = null,
  allowLoopbackFetchForTest = false
} = {}) {
  const mode = config ? config.mode : 'source-only';
  const listenCfg = config?.listen || {
    host: loopback,
    port: 18461,
    origin: origin ? normalizeOrigin(origin, { allowHttp: false }) : null,
    tls: null,
    allowPlainLanHttp: false
  };
  const external = listenCfg.origin
    ? normalizeOrigin(listenCfg.origin, { allowHttp: Boolean(listenCfg.allowPlainLanHttp) })
    : null;
  const tlsEnabled = Boolean(listenCfg.tls?.certPath && listenCfg.tls?.keyPath);

  const ownsDatabase = !database && Boolean(config && (config.dataDir || config.mode === 'full'));
  const db = database || (config?.dataDir ? openWorkbenchDatabase(config.dataDir) : (mode === 'full' ? openWorkbenchDatabase(null) : null));

  const streams = new Map();
  let controlHandle = null;

  function sendEvent(message, exceptTab) {
    for (const [stream, subscription] of streams) {
      if (!authStore.isKeyLive(subscription.key)) {
        stream.end();
      } else if ((!exceptTab || subscription.tab !== exceptTab) && !stream.write(message)) {
        stream.destroy();
      }
    }
  }

  function openEventStream(req, res, auth) {
    if (streams.size >= maximumStreams) throw new WorkbenchError(429, 'Too many live browser tabs.');
    res.writeHead(200, {
      ...baseHeaders,
      'Content-Type': 'text/event-stream; charset=utf-8',
      'X-Accel-Buffering': 'no',
      Connection: 'close'
    });
    res.write(': connected\n\n');
    streams.set(res, { key: auth.key, tab: req.headers['x-repopress-tab'] });
    res.on('close', () => streams.delete(res));
  }

  function sendEventToTab(authKey, tabID, eventName, data) {
    if (!authKey || !tabID) return;
    const message = `event: ${eventName}\ndata: ${JSON.stringify(data)}\n\n`;
    for (const [stream, subscription] of streams) {
      if (!authStore.isKeyLive(subscription.key)) {
        stream.end();
      } else if (subscription.key === authKey && subscription.tab === tabID) {
        if (!stream.write(message)) stream.destroy();
      }
    }
  }

  const libraryStore = mode === 'full' && db
    ? new LibraryStore({ database: db, tools: config?.tools, allowLoopbackForTest: allowLoopbackFetchForTest })
    : null;
  const aiService = mode === 'full'
    ? new AIService(config?.ai, {
      database: db,
      libraryStore: config?.modules?.library === false ? null : libraryStore,
      allowLoopbackForTest: allowLoopbackFetchForTest
    })
    : null;
  const readingStore = mode === 'full' && db
    ? new ReadingStore({
      database: db,
      tools: config?.tools,
      aiService: config?.modules?.ai === false ? null : aiService,
      externalSyncConfig: config?.readingExternalSync || null,
      allowLoopbackForTest: allowLoopbackFetchForTest
    })
    : null;

  const moduleRoutes = new Map();
  const refreshShutdown = new AbortController();
  let activeRefresh = null;
  let lastScheduledRefresh = null;
  async function refreshReading(payload = {}, scheduledMinutes = 0) {
    const feedID = payload.feedID || null;
    while (activeRefresh) {
      if (activeRefresh.feedID === feedID && activeRefresh.scheduledMinutes === scheduledMinutes) return activeRefresh.promise;
      await activeRefresh.promise.catch(() => {});
    }
    refreshShutdown.signal.throwIfAborted();
    const promise = readingStore.refreshFeeds({ feedID }, refreshShutdown.signal, scheduledMinutes);
    activeRefresh = { feedID, promise, scheduledMinutes };
    try { return await promise; }
    finally { activeRefresh = null; }
  }
  function registerRoutes(module, service, name, handlers) {
    for (const [action, handle] of Object.entries(handlers)) {
      moduleRoutes.set(`/api/${module}/${action}`, { module, service, name, handle });
    }
  }
  registerRoutes('ai', aiService, 'AI assistant', {
    status: payload => aiService.getStatus(payload.grade),
    budget: payload => aiService.estimateBudget(payload),
    templates: payload => aiService.listTemplates(payload),
    style: (_payload, { currentStore }) => aiService.getWritingStyle(currentStore?.siteID || ''),
    'style-save': (payload, { currentStore }) => aiService.saveWritingStyle(currentStore?.siteID || '', payload),
    'prompt-save': payload => aiService.saveCustomPrompt(payload),
    'prompt-remove': payload => aiService.removeCustomPrompt(payload),
    usage: (payload, { currentStore }) => aiService.getUsageSummary({
      siteID: payload.allSites ? '' : (currentStore?.siteID || ''),
      days: payload.days
    }),
    history: (payload, { currentStore, req }) => aiService.conversationCopies('list', {
      ...payload, siteID: payload.siteID ?? req.headers['x-repopress-site']
    }, currentStore),
    'history-save': (payload, { currentStore }) => aiService.conversationCopies('save', payload, currentStore),
    'history-remove': (payload, { currentStore }) => aiService.conversationCopies('remove', payload, currentStore),
    chat: (payload, { req, auth, currentStore }) => aiService.chat(payload, {
      currentStore,
      sendToTab: (eventName, data) => sendEventToTab(auth.key, req.headers['x-repopress-tab'] || '', eventName, data)
    }),
    action: (payload, { currentStore }) => aiService.runAction(payload, { currentStore }),
    test: (payload, { currentStore }) => aiService.testConnection(payload, { currentStore }),
    'batch-preview': (payload, { currentStore }) => aiService.batchMaintenancePreview(payload, { currentStore }),
    'batch-apply': (payload, { currentStore }) => aiService.batchMaintenanceApply(payload, { currentStore })
  });
  registerRoutes('library', libraryStore, 'Library module', {
    list: payload => semanticPage(libraryStore, payload),
    collections: () => libraryStore.collections(),
    'collection-save': payload => libraryStore.saveCollection(payload),
    'collection-remove': payload => libraryStore.removeCollection(payload),
    'folder-create': payload => libraryStore.createFolder(payload),
    'folder-update': payload => libraryStore.updateFolder(payload),
    'folder-delete': payload => libraryStore.deleteFolder(payload),
    'document-update': payload => libraryStore.updateDocuments(payload),
    create: payload => libraryStore.createNote(payload),
    save: payload => libraryStore.saveNote(payload),
    open: payload => libraryStore.openItem(payload, { reference: false }),
    reference: payload => libraryStore.openItem(payload, { reference: true }),
    recycle: payload => libraryStore.recycle(payload),
    'recycle-bin': payload => libraryStore.recycleBin(payload),
    'recycle-restore': payload => libraryStore.recycleRestore(payload),
    'recycle-delete': payload => libraryStore.recycleDelete(payload),
    'recycle-empty': payload => libraryStore.emptyRecycleBin(payload),
    archive: payload => libraryStore.setNoteArchived(payload),
    archived: payload => libraryStore.listArchivedNotes(payload),
    'attachment-add': payload => libraryStore.addNoteAttachment(payload),
    'attachment-remove': payload => libraryStore.removeNoteAttachment(payload),
    'attachment-download': payload => libraryStore.downloadNoteAttachment(payload),
    'original-html': payload => libraryStore.getOriginalHTML(payload),
    reclean: payload => libraryStore.recleanWebpage(payload),
    'rpnotes-export': payload => libraryStore.exportRPNotesZip(payload),
    'rpnotes-import-preview': payload => libraryStore.importRPNotesZipPreview(payload),
    'rpnotes-import-confirm': payload => libraryStore.importRPNotesZipConfirm(payload),
    'semantic-reindex': payload => backfillEmbeddings(libraryStore, payload),
    'import-preview': payload => libraryStore.importPreview(payload, { readingStore }),
    'import-confirm': payload => libraryStore.importConfirm(payload),
    'source-check': payload => libraryStore.sourceCheck(payload),
    'source-apply': payload => libraryStore.sourceApply(payload),
    history: payload => libraryStore.history(payload),
    compare: payload => libraryStore.compare(payload),
    restore: payload => libraryStore.restore(payload),
    annotation: payload => libraryStore.addAnnotation(payload),
    'annotation-edit': payload => libraryStore.editAnnotation(payload),
    'annotation-remove': payload => libraryStore.removeAnnotation(payload),
    cite: (payload, { currentStore }) => libraryStore.citeToArticle(payload, { markdownStore: currentStore }),
    related: payload => libraryStore.relatedItems(payload),
    'convert-to-draft': (payload, { currentStore }) => libraryStore.convertToDraft(payload, { markdownStore: currentStore }),
    'voice-note': async payload => {
      if (!readingStore) throw new WorkbenchError(503, 'Audio transcription is unavailable.');
      const transcribed = await readingStore.transcribeVoiceNote({
        data: payload.data,
        confirmed: payload.confirmed === true
      });
      if (payload.createNote === true) {
        const now = new Date();
        const defaultTitle = `语音速记 ${now.toISOString().slice(0, 16).replace('T', ' ')}`;
        const title = typeof payload.title === 'string' && payload.title.trim()
          ? payload.title.trim().slice(0, 200)
          : defaultTitle;
        const bodyText = payload.includeTimestamps ? transcribed.markdown : transcribed.plainText;
        const tags = Array.isArray(payload.tags) ? payload.tags.map(t => String(t).trim()).filter(Boolean).slice(0, 20) : ['语音速记'];
        const created = libraryStore.createNote({
          title,
          body: bodyText,
          folderID: typeof payload.folderID === 'string' && payload.folderID ? payload.folderID : null,
          tags
        });
        return { ...transcribed, id: created.id, title: created.title, created: true };
      }
      return { ...transcribed, created: false };
    }
  });
  registerRoutes('reading', readingStore, 'Reading module', {
    list: payload => readingStore.list(payload),
    open: payload => readingStore.openEntry(payload),
    state: payload => readingStore.updateState(payload),
    progress: payload => readingStore.saveProgress(payload),
    'mark-all-read': payload => readingStore.markAllRead(payload),
    discover: payload => readingStore.discoverFeed(payload),
    'feed-add': payload => readingStore.addFeed(payload),
    'feed-update': payload => readingStore.updateFeed(payload),
    'feed-remove': payload => readingStore.removeFeed(payload),
    'feed-refresh': payload => refreshReading(payload),
    'opml-import': payload => readingStore.importOPML(payload),
    'opml-export': payload => readingStore.exportOPML(payload),
    extract: payload => readingStore.extractFullText(payload),
    'revert-fulltext': payload => readingStore.revertFullText(payload),
    image: payload => readingStore.fetchArticleImage(payload),
    annotation: payload => readingStore.addHighlight(payload),
    'annotation-edit': payload => readingStore.editHighlight(payload),
    'annotation-remove': payload => readingStore.removeHighlight(payload),
    'highlights-export': (payload, { currentStore }) => readingStore.exportHighlights(payload, { markdownStore: currentStore }),
    cite: (payload, { currentStore }) => readingStore.citeToArticle(payload, { markdownStore: currentStore }),
    summary: payload => readingStore.summarizeEntry(payload),
    digest: (payload, { currentStore }) => readingStore.composeDigest(payload, { markdownStore: currentStore }),
    rules: () => readingStore.listRules(),
    'rule-save': payload => readingStore.saveRule(payload),
    'rule-remove': payload => readingStore.removeRule(payload),
    'smart-view-save': payload => readingStore.saveSmartView(payload),
    'smart-view-remove': payload => readingStore.removeSmartView(payload),
    prune: payload => readingStore.pruneOldEntries(payload),
    'external-sync': payload => readingStore.syncExternal(payload),
    translate: payload => readingStore.translate(payload),
    transcript: payload => readingStore.transcribe(payload)
  });

  const siteEntries = new Map();
  const orderedSiteIDs = [];
  if (config?.sites?.length) {
    for (const siteCfg of config.sites) {
      const siteStore = new MarkdownStore(siteCfg.contentPath, siteCfg.name, {
        siteID: siteCfg.id,
        siteUrl: siteCfg.url,
        frontMatterFormat: siteCfg.frontMatterFormat,
        structured: mode === 'full',
        database: db,
        ssg: siteCfg.ssg,
        repoPath: siteCfg.repoPath
      });
      const mediaStore = mode === 'full'
        ? new MediaStore({ siteConfig: siteCfg, markdownStore: siteStore, database: db, tools: config.tools })
        : null;
      if (mediaStore && config?.modules?.images !== false) siteStore.setMediaStore(mediaStore);
      const gitService = mode === 'full'
        ? new GitService({
          siteConfig: siteCfg,
          markdownStore: siteStore,
          mediaStore,
          database: db,
          tools: config.tools,
          allowLoopbackForTest: allowLoopbackFetchForTest,
          onPublishEvent: status => sendEvent(`event: publish-status\ndata: ${JSON.stringify(status)}\n\n`)
        })
        : null;
      const siteService = mode === 'full'
        ? new SiteService({ siteConfig: siteCfg, markdownStore: siteStore, mediaStore, gitService, database: db, dataDir: config.dataDir })
        : null;
      siteEntries.set(siteCfg.id, { config: siteCfg, store: siteStore, mediaStore, gitService, siteService });
      orderedSiteIDs.push(siteCfg.id);
    }
  } else if (store) {
    const fallbackCfg = {
      id: store.siteID,
      name: store.siteName,
      url: store.siteUrl || '',
      repoPath: store.repoPath || null,
      contentPath: store.root,
      contentDir: '.',
      assetDirs: [],
      ssg: store.ssg || 'plain',
      frontMatterFormat: store.frontMatterFormat || 'yaml',
      hasGit: false,
      capabilities: {
        allowGitPush: false,
        allowPublishAll: false,
        allowSiteSwitch: false,
        allowBuildCheck: false,
        buildCommand: null
      }
    };
    siteEntries.set(store.siteID, { config: fallbackCfg, store, mediaStore: null, gitService: null, siteService: null });
    orderedSiteIDs.push(store.siteID);
  } else {
    throw new Error('Provide either a MarkdownStore or a workbench config.');
  }

  let pendingCompletion;
  let siteGeneration = 0;
  let activeSiteID = orderedSiteIDs[0];
  if (db) {
    const savedActive = db.getState('activeSiteID');
    if (savedActive && siteEntries.has(savedActive)) activeSiteID = savedActive;
  }

  const activeEntry = () => siteEntries.get(activeSiteID);
  const web = buildAssets({ mode, edition: config?.edition });
  const authStore = new AuthStore({ database: db });

  const listenScheme = () => (tlsEnabled ? 'https' : 'http');
  const localOrigin = () => {
    const addr = server.address();
    const bindHost = listenCfg.host === '0.0.0.0' || listenCfg.host === '::' ? loopback : listenCfg.host;
    const formattedHost = bindHost.includes(':') ? `[${bindHost}]` : bindHost;
    return `${listenScheme()}://${formattedHost}:${addr.port}`;
  };

  let allowedOrigins = [];
  function allowedOriginsList() {
    const local = localOrigin();
    if (allowedOrigins[0]?.origin !== local) {
      allowedOrigins = [describeOrigin(local)];
      if (external && external !== local) allowedOrigins.push(describeOrigin(external));
    }
    return allowedOrigins;
  }

  function describeOrigin(origin) {
    const parsed = new URL(origin);
    const transportIsHTTP = parsed.protocol === 'http:';
    const isPlainLanHTTP = transportIsHTTP && !isLoopbackHost(parsed.hostname);
    return { origin, host: parsed.host, transportIsHTTP, isPlainLanHTTP };
  }

  function effectiveCapabilities(site, isPlainLanHTTP) {
    return computeCapabilities({
      mode,
      site,
      isPlainLanHTTP,
      persistentDB: Boolean(db?.persistent),
      siteCount: siteEntries.size,
      modules: config?.modules || {},
      allowWorkspaceBackup: config?.allowWorkspaceBackup,
      aiConfigured: Boolean(aiService?.isConfigured())
    });
  }

  function enabledAreas() {
    if (mode === 'source-only') return ['writing'];
    const areas = ['writing'];
    if (config?.modules?.library !== false && libraryStore) areas.push('library');
    if (config?.modules?.reading !== false && readingStore) areas.push('reading');
    if (config?.modules?.images !== false) areas.push('images');
    if (config?.modules?.site !== false) areas.push('site');
    return areas;
  }

  function issuePairingLink({ local = false } = {}) {
    const target = local ? localOrigin() : (external ?? localOrigin());
    const { transportIsHTTP } = describeOrigin(target);
    return authStore.issuePairing({ origin: target, plainHTTP: transportIsHTTP }).link;
  }

  function closeStreamsForKeys(keys) {
    const keySet = new Set(keys);
    for (const [stream, sub] of streams) {
      if (keySet.has(sub.key)) stream.end();
    }
  }

  function onlineKeySet() {
    const set = new Set();
    for (const sub of streams.values()) set.add(sub.key);
    return set;
  }

  function sitesSummaryList() {
    return orderedSiteIDs.map(id => {
      const entry = siteEntries.get(id);
      return {
        id: entry.config.id,
        name: entry.config.name,
        url: entry.config.url || '',
        ssg: entry.config.ssg,
        isActive: entry.config.id === activeSiteID
      };
    });
  }

  async function handle(req, res) {
    const path = req.url;
    const requestOrigin = allowedOriginsList().find(value => value.host === req.headers.host);
    if (!requestOrigin || !singleHeaders(req, ['host', 'origin', 'authorization', 'x-repopress-site', 'x-repopress-device', 'x-repopress-lan-device'])) {
      throw new WorkbenchError(403, 'This request host is not allowed.');
    }
    if (req.method === 'GET' && config?.edition === 'nas' && (path === '/capture' || path.startsWith('/capture?'))) {
      return sendAsset(req, res, web.get('/'));
    }
    if (req.method === 'GET' && web.has(path)) {
      return sendAsset(req, res, web.get(path));
    }
    if (req.method === 'GET' && path === '/api/events') {
      const { origin: incoming, transportIsHTTP } = requestOrigin;
      if (req.headers.origin && req.headers.origin !== incoming) {
        throw new WorkbenchError(403, 'This request origin is not allowed.');
      }
      const auth = authStore.authenticate(req, { origin: incoming, plainHTTP: transportIsHTTP });
      return openEventStream(req, res, auth);
    }
    if (req.method !== 'POST' || !path?.startsWith('/api/')) {
      throw new WorkbenchError(404, 'This workbench route is unavailable.');
    }
    const { origin: incoming, transportIsHTTP, isPlainLanHTTP } = requestOrigin;
    if (req.headers.origin !== incoming) {
      throw new WorkbenchError(403, 'This request origin is not allowed.');
    }

    if (path === '/api/pair') {
      const payload = await readJSON(req, maximumControlRequestBytes);
      sendJSON(res, 200, authStore.pair({
        code: payload.code,
        name: payload.name,
        origin: incoming,
        plainHTTP: transportIsHTTP
      }));
      return;
    }

    const authContext = { origin: incoming, plainHTTP: transportIsHTTP };
    const auth = authStore.authenticate(req, authContext);
    const routeMaxBytes = UPLOAD_ROUTES.has(path) ? maximumRequestBytes : maximumStandardRequestBytes;
    const payload = await readJSON(req, routeMaxBytes);
    // Re-verify live session/device right before state-reading or writing.
    authStore.authenticate(req, authContext);

    const currentEntry = activeEntry();
    const currentStore = currentEntry.store;
    const moduleRoute = moduleRoutes.get(path);
    const caps = moduleRoute ? null : effectiveCapabilities(currentEntry.config, isPlainLanHTTP);

    if (path.startsWith('/api/site/')) {
      if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
      if (config?.modules?.site === false) throw new WorkbenchError(404, 'Site module is disabled on this workbench.');
    }

    const isWorkspaceWideRoute = ['/api/ai/status', '/api/ai/budget', '/api/ai/templates', '/api/ai/prompt-save', '/api/ai/prompt-remove'].includes(path) ||
      (path.startsWith('/api/library/') && path !== '/api/library/cite' && path !== '/api/library/convert-to-draft') ||
      (path.startsWith('/api/reading/') && path !== '/api/reading/cite' && path !== '/api/reading/digest' && path !== '/api/reading/highlights-export');
    if (!SITE_HEADER_EXEMPT_ROUTES.has(path) && !isWorkspaceWideRoute && req.headers['x-repopress-site'] && req.headers['x-repopress-site'] !== currentStore.siteID) {
      throw new WorkbenchError(412, 'The current workspace has changed.');
    }

    const git = currentEntry.gitService;
    const ensureCurrentWorkspace = () => {
      authStore.authenticate(req, authContext);
      if (currentEntry !== activeEntry()) throw new WorkbenchError(412, 'The current workspace has changed.');
    };
    let publication = null;
    if (git && (path === '/api/list' || (['/api/open', '/api/save'].includes(path) &&
        !String(payload.id).startsWith('local:') && !(path === '/api/save' && payload.siteDraft === true)))) {
      publication = await git.writingPublication();
      ensureCurrentWorkspace();
    }
    let result;
    switch (path) {
      case '/api/areas': {
        result = {
          areas: enabledAreas(),
          ...(mode === 'full' ? { capabilities: caps, localDraftCount: currentStore.localDraftCount() } : {})
        };
        break;
      }
      case '/api/list': {
        const reviewFilters = caps.preflight && git ? ['attention', 'checkFailed'] : [];
        if (publication) reviewFilters.push('pendingChanges');
        const review = payload.reviewFilter;
        if (review !== undefined && !['pendingChanges', 'attention', 'checkFailed'].includes(review)) {
          throw new WorkbenchError(400, 'Unknown article review filter.');
        }
        const listed = currentStore.list({ includeLocal: Boolean(payload.includeLocal && caps.localDrafts), publication });
        if (review === 'pendingChanges' && publication) {
          for (const row of listed.drafts) if (row.articleState === 'ready') row.reviewMatch = review;
        } else if (reviewFilters.includes(review)) {
          await git.reviewWritingList(listed.drafts, review);
          ensureCurrentWorkspace();
        }
        const handoff = mode === 'full' && currentStore.writingHandoff(listed.drafts);
        result = {
          ...listed,
          ...(handoff ? { handoff } : {}),
          editorCapabilities: { maximumReplaceTargets, typography: mode === 'full' },
          areas: enabledAreas(),
          canRemember: Boolean(caps.rememberDevice),
          device: { id: auth.shortID, name: auth.name },
          ...(mode === 'full' ? { capabilities: caps, reviewFilters, hasPushBaseline: Boolean(publication) } : {})
        };
        break;
      }
      case '/api/open': {
        result = currentStore.open(payload.id, { localDraft: Boolean(payload.localDraft && caps.localDrafts), publication });
        if (db && result?.id) {
          const rawGoal = db.getState(`wordGoal:${currentStore.siteID}:${result.id}`);
          const parsedGoal = Number(rawGoal);
          if (Number.isInteger(parsedGoal) && parsedGoal > 0) result.wordGoal = parsedGoal;
        }
        break;
      }
      case '/api/word-goal': {
        if (mode === 'source-only' || !db) throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        const docID = typeof payload.id === 'string' ? payload.id.trim() : '';
        if (!docID || docID.length > 500) throw new WorkbenchError(400, 'Specify a valid article ID.');
        const goal = Math.floor(Number(payload.wordGoal) || 0);
        if (!Number.isFinite(goal) || goal < 0 || goal > 500_000) {
          throw new WorkbenchError(400, 'Specify a word goal between 0 and 500000.');
        }
        const stateKey = `wordGoal:${currentStore.siteID}:${docID}`;
        db.setState(stateKey, goal > 0 ? String(goal) : null);
        result = { ok: true, id: docID, wordGoal: goal };
        break;
      }
      case '/api/search':
        result = currentStore.search(payload.query, { includeLocal: Boolean(payload.includeLocal && caps.localDrafts) });
        break;
      case '/api/create':
        if (payload.localDraft !== undefined && typeof payload.localDraft !== 'boolean') {
          throw new WorkbenchError(400, 'Choose a valid draft destination.');
        }
        if (payload.localDraft) assertCapability(caps, 'localDrafts');
        result = currentStore.create(payload.title, payload.requestID, {
          template: payload.template || '',
          localDraft: Boolean(payload.localDraft && caps.localDrafts)
        });
        break;
      case '/api/save':
        result = currentStore.save(payload, undefined, publication);
        if (mode === 'full' && payload.caret !== undefined && !payload.isPrivate &&
            result.body.replace(/\r\n?/gu, '\n') === payload.body.replace(/\r\n?/gu, '\n')) {
          currentStore.recordWritingHandoff(result, payload.caret, auth.shortID, auth.name);
        }
        break;
      case '/api/device':
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        result = authStore.renameDevice(auth, payload.name);
        break;
      case '/api/devices':
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        result = {
          canRevoke: !isPlainLanHTTP,
          devices: authStore.listDevices(onlineKeySet()).map(dev => ({
            ...dev,
            isCurrent: dev.id === auth.shortID
          }))
        };
        break;
      case '/api/device-revoke': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        if (isPlainLanHTTP) throw new WorkbenchError(403, 'Revoking other devices from the browser requires HTTPS or loopback.');
        if (payload.confirmed !== true) throw new WorkbenchError(400, 'Confirm revoking the selected device or sessions.');
        const allOthers = payload.allOthers === true;
        if (!allOthers && String(payload.id || '').trim().toUpperCase() === auth.shortID) {
          throw new WorkbenchError(400, 'Use sign out to disconnect the current device.');
        }
        const revokedKeys = authStore.revoke({
          id: allOthers ? undefined : payload.id,
          all: allOthers,
          excludeKey: allOthers ? auth.key : null
        });
        closeStreamsForKeys(revokedKeys);
        db?.logOperation({
          siteID: currentStore.siteID,
          category: 'system',
          action: 'device-revoke',
          summary: allOthers ? `断开其他 ${revokedKeys.length} 个设备会话` : `吊销设备 ${String(payload.id || '').toUpperCase()}`
        });
        result = { ok: true, revoked: revokedKeys.length };
        break;
      }
      case '/api/remember': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        assertCapability(caps, 'rememberDevice', 'Remembering devices requires a persistent --data-dir.');
        const remembered = authStore.rememberDevice(req, auth);
        if (!auth.remembered) closeStreamsForKeys([auth.key]);
        sendJSON(res, 200, remembered.body, remembered.setCookie ? { 'Set-Cookie': remembered.setCookie } : null);
        return;
      }
      case '/api/logout': {
        const revokedKeys = authStore.logout(req, auth);
        closeStreamsForKeys(revokedKeys);
        sendJSON(res, 200, { ok: true }, transportIsHTTP ? null : { 'Set-Cookie': buildClearDeviceCookieHeader() });
        return;
      }
      case '/api/events':
        return openEventStream(req, res, auth);
      // --- Full Mode M1 Writing, Preview, Editor Helpers & Multi-Site Routes ---
      case '/api/preview': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        assertCapability(caps, 'preview');
        const bodyText = typeof payload.body === 'string' ? payload.body : '';
        if (Buffer.byteLength(bodyText) > 1024 * 1024) {
          throw new WorkbenchError(413, 'The Markdown body exceeds 1 MiB.');
        }
        result = renderMarkdownPreview(bodyText, { sourceLines: payload.sourceLines !== false });
        break;
      }
      case '/api/outline': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        assertCapability(caps, 'outline');
        const bodyText = typeof payload.bodyMarkdown === 'string'
          ? payload.bodyMarkdown
          : (typeof payload.body === 'string' ? payload.body : '');
        result = { headings: extractOutline(bodyText) };
        break;
      }
      case '/api/editor/table-edit': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        assertCapability(caps, 'tableEdit');
        result = editGFMTable(payload);
        break;
      }
      case '/api/editor/table-context': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        assertCapability(caps, 'tableEdit');
        result = tableContextAtCursor(payload);
        break;
      }
      case '/api/editor/table-paste': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        assertCapability(caps, 'tableEdit');
        result = convertDelimitedTablePaste(payload);
        break;
      }
      case '/api/editor/diagnostics': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        const bodyText = typeof payload.bodyMarkdown === 'string'
          ? payload.bodyMarkdown
          : (typeof payload.body === 'string' ? payload.body : '');
        const knownRoutes = new Set();
        try {
          for (const d of currentStore.list({ includeLocal: false }).drafts) {
            if (d.route) knownRoutes.add(d.route.replace(/\/+$/u, ''));
          }
        } catch {}
        result = analyzeMarkdownDiagnostics(bodyText, { knownRoutes });
        break;
      }
      case '/api/editor/format-typography': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        const bodyText = typeof payload.bodyMarkdown === 'string'
          ? payload.bodyMarkdown
          : (typeof payload.body === 'string' ? payload.body : '');
        result = formatChineseTypography(bodyText);
        break;
      }
      case '/api/editor/completions': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        assertCapability(caps, 'completions');
        const query = payload.query ?? '';
        if (typeof query !== 'string') throw new WorkbenchError(400, 'Invalid completion query.');
        const libraryItems = payload.trigger === '@' && libraryStore && config?.modules?.library !== false
          ? libraryStore.completionCandidates(query)
          : [];
        const customSnippets = payload.trigger === '/' ? currentStore.listCustomSnippets() : [];
        let assets = [];
        if (payload.trigger === '](' && caps.mediaUpload) {
          const media = currentEntry.mediaStore;
          const attached = payload.id ? currentStore.open(payload.id, { localDraft: Boolean(payload.localDraft) }).attachments : [];
          assets = attached.filter(item => item.repositoryPath).map(item => ({ name: item.fileName, url: item.relativePath }));
          const included = new Set(attached.map(item => item.repositoryPath));
          for (const file of media.scanAssets().images) {
            if (included.has(file.path)) continue;
            const url = media.publicURLForAsset(file.path).split('/').map(segment =>
              encodeURIComponent(segment).replace(/\(/gu, '%28').replace(/\)/gu, '%29')
            ).join('/');
            assets.push({ name: file.name, url });
          }
        }
        const generation = siteGeneration;
        const checkRequest = () => {
          if (closing) throw new WorkbenchError(503, 'The workbench is closing.');
          authStore.authenticate(req, authContext);
          if (generation !== siteGeneration) throw new WorkbenchError(412, 'The current workspace has changed.');
        };
        result = buildCompletions({
          trigger: payload.trigger,
          query,
          bodyMarkdown: typeof payload.bodyMarkdown === 'string' ? payload.bodyMarkdown : '',
          cursor: payload.cursor || 0,
          searchArticles: (q, limit) => {
            if (pendingCompletion) {
              // Share the descriptor budget. Recheck the queued request before reading its site.
              return pendingCompletion.catch(() => {}).then(() => {
                checkRequest();
                return currentStore.completionArticles(q, limit);
              });
            }
            const rows = currentStore.completionArticles(q, limit, process.platform === 'darwin');
            if (rows instanceof Promise) pendingCompletion = rows.finally(() => { pendingCompletion = undefined; });
            return pendingCompletion ?? rows;
          },
          libraryItems,
          assets,
          customSnippets
        });
        if (result instanceof Promise) {
          result = await result;
          checkRequest();
        }
        break;
      }
      case '/api/editor/backlink': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        if (libraryStore && config?.modules?.library !== false && payload.documentID && payload.id) {
          let articleTitle = String(payload.id);
          try {
            const doc = currentStore.open(payload.id, { localDraft: Boolean(payload.localDraft && caps.localDrafts) });
            if (doc?.title) articleTitle = doc.title;
          } catch {}
          result = libraryStore.recordBacklink({
            siteID: currentStore.siteID,
            articleID: payload.id,
            articleTitle,
            documentID: payload.documentID,
            revisionID: payload.revisionID || '',
            quotedExcerpt: payload.quotedExcerpt || ''
          });
        } else if (payload.id) {
          result = currentStore.articleBacklinks(payload.id);
        } else {
          result = { ok: true, incoming: [], outgoing: [] };
        }
        break;
      }
      case '/api/templates': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        result = currentStore.listTemplates(payload);
        break;
      }
      case '/api/template-save': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        result = currentStore.saveTemplate(payload);
        break;
      }
      case '/api/template-delete': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        result = currentStore.deleteTemplate(payload);
        break;
      }
      case '/api/slug-preview': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        result = currentStore.slugPreview(payload);
        break;
      }
      case '/api/slug-impact': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        result = currentStore.slugImpact(payload);
        break;
      }
      case '/api/slug-apply': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        result = currentStore.applySlugChange(payload);
        break;
      }
      case '/api/export-markdown': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        result = currentStore.exportMarkdown(payload);
        break;
      }
      case '/api/export-html': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        result = currentStore.exportHTML(payload, renderStandaloneHTML);
        break;
      }
      case '/api/export-richtext': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        const bodyText = typeof payload.body === 'string' ? payload.body : '';
        if (Buffer.byteLength(bodyText) > 1024 * 1024) {
          throw new WorkbenchError(413, 'The Markdown body exceeds 1 MiB.');
        }
        result = renderRichTextHTML({
          title: typeof payload.title === 'string' ? payload.title : '',
          body: bodyText,
          preset: payload.preset === 'zhihu' ? 'zhihu' : 'wechat'
        });
        break;
      }
      case '/api/transfer-to-site': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        assertCapability(caps, 'localDrafts');
        result = currentStore.transferToSite(payload);
        break;
      }
      case '/api/snapshot': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        assertCapability(caps, 'snapshots');
        result = currentStore.createSnapshot(payload);
        break;
      }
      case '/api/versions': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        assertCapability(caps, 'snapshots');
        result = currentStore.listVersions(payload);
        break;
      }
      case '/api/version-diff': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        assertCapability(caps, 'snapshots');
        result = currentStore.diffVersion(payload);
        break;
      }
      case '/api/version-restore': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        assertCapability(caps, 'snapshots');
        result = currentStore.restoreVersion(payload);
        break;
      }
      case '/api/version-partial-restore': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        assertCapability(caps, 'snapshots');
        result = currentStore.partialRestoreVersion(payload);
        break;
      }
      case '/api/unpublish-impact': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        result = currentStore.unpublishImpact(payload);
        break;
      }
      case '/api/trash': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        assertCapability(caps, 'recycleBin', 'Recycle bin requires a persistent --data-dir.');
        result = currentStore.trashArticle(payload);
        break;
      }
      case '/api/recycle-list': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        result = currentStore.listRecycleBin();
        break;
      }
      case '/api/recycle-compare': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        assertCapability(caps, 'recycleBin', 'Recycle bin requires a persistent --data-dir.');
        result = currentStore.compareRecycled(payload);
        break;
      }
      case '/api/recycle-restore': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        assertCapability(caps, 'recycleBin', 'Recycle bin requires a persistent --data-dir.');
        result = currentStore.restoreRecycled(payload);
        break;
      }
      case '/api/replace-preview': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        result = currentStore.replacePreview(payload);
        break;
      }
      case '/api/replace-confirm': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        result = currentStore.replaceConfirm(payload);
        break;
      }
      case '/api/replace-rollbacks': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        result = currentStore.listReplaceRollbacks();
        break;
      }
      case '/api/replace-rollback': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        result = currentStore.replaceRollback(payload);
        break;
      }
      case '/api/metadata-batch': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        if (!['all', 'selected'].includes(payload.scope) ||
            (payload.preview !== true && (payload.confirmed !== true || typeof payload.expected !== 'string'))) {
          throw new WorkbenchError(400, 'Preview the selected changes and confirm before applying them.');
        }
        result = currentStore.batchUpdateMetadata({ ...payload, preview: payload.preview === true });
        break;
      }
      case '/api/calendar': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        result = currentStore.calendar(payload.month);
        break;
      }
      case '/api/writing-stats': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        result = currentStore.writingStats({ days: payload.days });
        break;
      }
      case '/api/create-translation': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        result = currentStore.createTranslation(payload);
        break;
      }
      case '/api/search-sites': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        if (!payload.confirmed) throw new WorkbenchError(400, 'Confirm cross-site search.');
        const query = payload.query;
        const items = [];
        for (const id of orderedSiteIDs) {
          if (id === activeSiteID) continue;
          const entry = siteEntries.get(id);
          const { hits } = entry.store.search(query, { includeLocal: false });
          const docs = new Map(entry.store.list({ includeLocal: false }).drafts.map(d => [d.id, d]));
          for (const hit of hits.slice(0, 10)) {
            items.push({
              site: entry.config.name,
              siteID: entry.config.id,
              id: hit.id,
              title: docs.get(hit.id)?.title || '',
              snippet: hit.snippet
            });
          }
        }
        result = { items };
        break;
      }
      case '/api/site/overview':
      case '/api/site/summary': {
        result = await currentEntry.siteService.overview({
          sitesSummary: sitesSummaryList(),
          capabilities: caps
        });
        break;
      }
      case '/api/site/switch': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        if (isPlainLanHTTP) {
          throw new WorkbenchError(403, 'Switching sites is disabled over plain LAN HTTP.');
        }
        assertCapability(caps, 'siteSwitch', 'Switching sites is disabled by server configuration.');
        const targetID = payload.siteID || payload.id;
        let next = targetID && siteEntries.get(targetID);
        if (!next && typeof payload.name === 'string') {
          next = [...siteEntries.values()].find(e => e.config.name === payload.name.trim());
        }
        if (!next) throw new WorkbenchError(404, 'The requested site is not declared in server configuration.');
        if (activeSiteID !== next.config.id) siteGeneration++;
        activeSiteID = next.config.id;
        if (db) db.setState('activeSiteID', activeSiteID);
        result = { switched: true, siteID: activeSiteID, siteName: next.config.name };
        break;
      }
      // --- M2 Publish & Git Routes ---
      case '/api/publish/status': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        result = currentEntry.gitService.getStatus();
        break;
      }
      case '/api/publish/preflight': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        result = await currentEntry.gitService.preflightArticle(payload);
        break;
      }
      case '/api/publish/prepare': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        if (isPlainLanHTTP) throw new WorkbenchError(403, 'Git publishing is disabled over plain LAN HTTP.');
        assertCapability(caps, 'singlePublish', 'Single-article Git publishing is disabled by server configuration.');
        result = await currentEntry.gitService.prepareSinglePublish({
          id: payload.id,
          version: payload.version,
          tabID: req.headers['x-repopress-tab'] || ''
        });
        break;
      }
      case '/api/publish/confirm': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        if (isPlainLanHTTP) throw new WorkbenchError(403, 'Git publishing is disabled over plain LAN HTTP.');
        assertCapability(caps, 'singlePublish', 'Single-article Git publishing is disabled by server configuration.');
        result = await currentEntry.gitService.confirmSinglePublish({
          id: payload.id,
          version: payload.version,
          plan: payload.plan,
          acknowledgeWarnings: Boolean(payload.acknowledgeWarnings),
          tabID: req.headers['x-repopress-tab'] || ''
        });
        break;
      }
      case '/api/publish/receipt': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        if (!isPlainLanHTTP && !currentEntry.gitService.getStatus().running && (caps.singlePublish || caps.publishAll)) {
          await currentEntry.gitService.reconcilePublicationReceipts(payload.id);
        }
        result = currentEntry.gitService.getReceipt(payload.id);
        break;
      }
      // --- M2 Site Health, Build Preflight, Pages, Conflicts & Migration ---
      case '/api/site/health': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        result = await currentEntry.siteService.healthReport();
        break;
      }
      case '/api/site/health-suppress': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        result = currentEntry.siteService.manageHealthSuppression(payload);
        break;
      }
      case '/api/site/link-audit': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        result = await currentEntry.siteService.auditLinks({
          checkExternal: payload.checkExternal === true,
          confirmed: payload.confirmed === true,
          maxExternal: payload.maxExternal,
          allowLoopbackForTest: Boolean(config?.allowLoopbackForTest)
        });
        break;
      }
      case '/api/site/scan': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        const allowRemoteFetch = payload.fetch !== false && !isPlainLanHTTP && Boolean(caps.singlePublish || caps.publishAll);
        await currentEntry.gitService.scanRepository({ fetchRemote: allowRemoteFetch });
        result = await currentEntry.siteService.overview({
          sitesSummary: sitesSummaryList(),
          capabilities: caps
        });
        break;
      }
      case '/api/site/preflight': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        if (isPlainLanHTTP) throw new WorkbenchError(403, 'Build checks are disabled over plain LAN HTTP.');
        assertCapability(caps, 'buildCheck', 'Build check command is disabled or not declared in server configuration.');
        result = await currentEntry.siteService.runBuildPreflight();
        break;
      }
      case '/api/site/publish-all': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        if (isPlainLanHTTP) throw new WorkbenchError(403, 'Whole-site Git publishing is disabled over plain LAN HTTP.');
        assertCapability(caps, 'publishAll', 'Whole-site Git publishing is disabled by server configuration.');
        result = await currentEntry.gitService.publishAll({
          plan: payload.plan, acknowledgeWarnings: payload.acknowledgeWarnings === true,
          tabID: req.headers['x-repopress-tab'] || ''
        });
        break;
      }
      case '/api/site/deployment-check': {
        if (!currentEntry.gitService) throw new WorkbenchError(404, 'Site unavailable.');
        result = await currentEntry.gitService.checkDeployment(payload.id);
        sendEvent('event: publish-status\ndata: {"running":false,"phase":"deploymentChecked"}\n\n');
        break;
      }
      case '/api/site/rollback': {
        assertCapability(caps, 'publishAll', 'Rollback requires whole-site publishing permission.');
        if (!currentEntry.gitService) throw new WorkbenchError(404, 'Site unavailable.');
        result = await currentEntry.gitService.rollbackReceipt(payload);
        break;
      }
      case '/api/site/history': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        result = currentEntry.gitService.listHistory(payload.id || null);
        break;
      }
      case '/api/site/settings': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        throw new WorkbenchError(403, 'Site publish settings are read-only from the browser. Update workbench.json on the Linux host.');
      }
      case '/api/site/conflicts': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        result = await currentEntry.gitService.listConflicts();
        break;
      }
      case '/api/site/conflict-open': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        result = await currentEntry.gitService.openConflict(payload);
        break;
      }
      case '/api/site/conflict-compose': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        result = await currentEntry.gitService.composeConflict(payload);
        break;
      }
      case '/api/site/conflict-resolve': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        if (isPlainLanHTTP) throw new WorkbenchError(403, 'Staging Git conflict resolutions is disabled over plain LAN HTTP.');
        assertCapability(caps, 'conflictResolve', 'Git conflict staging is disabled for this site.');
        result = await currentEntry.gitService.resolveConflict(payload);
        break;
      }
      case '/api/site/open': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        result = currentEntry.siteService.openPage(payload);
        break;
      }
      case '/api/site/create': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        result = currentEntry.siteService.createPage(payload);
        break;
      }
      case '/api/site/save': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        result = currentEntry.siteService.savePage(payload);
        break;
      }
      case '/api/site/migration-preview': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        result = currentEntry.siteService.previewMigration(payload);
        break;
      }
      case '/api/site/migration-confirm': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        result = currentEntry.siteService.confirmMigration(payload);
        break;
      }
      case '/api/site/exchange-preview': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        result = previewWorkspaceExchange({
          data: payload.data,
          markdownStore: currentStore
        });
        break;
      }
      case '/api/site/exchange-import': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        result = await importWorkspaceExchange({
          data: payload.data,
          selectedDraftIDs: payload.selectedDraftIDs,
          destination: payload.destination,
          slugOverrides: payload.slugOverrides,
          confirmed: payload.confirmed === true,
          markdownStore: currentStore,
          mediaStore: currentEntry.mediaStore,
          database: db
        });
        break;
      }
      case '/api/site/exchange-export': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        result = exportWorkspaceExchange({
          draftIDs: payload.draftIDs,
          includeSite: payload.includeSite !== false,
          includeLocal: payload.includeLocal !== false,
          includeAttachments: payload.includeAttachments !== false,
          markdownStore: currentStore,
          mediaStore: currentEntry.mediaStore,
          siteConfig: currentEntry.config,
          database: db
        });
        break;
      }
      case '/api/site/branches': {
        result = await currentEntry.gitService.listBranches();
        break;
      }
      case '/api/site/branch-switch': {
        if (isPlainLanHTTP) throw new WorkbenchError(403, 'Switching Git branches is disabled over plain LAN HTTP.');
        if (!caps.singlePublish && !caps.publishAll) {
          throw new WorkbenchError(403, 'Switching Git branches requires Git write permission in workbench.json.');
        }
        result = await currentEntry.gitService.switchBranch(payload);
        break;
      }
      case '/api/site/pull': {
        if (isPlainLanHTTP) throw new WorkbenchError(403, 'Git pull is disabled over plain LAN HTTP.');
        if (!caps.singlePublish && !caps.publishAll) {
          throw new WorkbenchError(403, 'Git pull requires Git write permission in workbench.json.');
        }
        result = await currentEntry.gitService.safePull(payload);
        break;
      }
      case '/api/site/git-status': {
        result = await currentEntry.gitService.operationStatus();
        break;
      }
      case '/api/site/git-continue': {
        if (isPlainLanHTTP) throw new WorkbenchError(403, 'Continuing Git operations is disabled over plain LAN HTTP.');
        assertCapability(caps, 'conflictResolve', 'Git operation control is disabled for this site.');
        result = await currentEntry.gitService.continueOperation();
        break;
      }
      case '/api/site/git-abort': {
        if (isPlainLanHTTP) throw new WorkbenchError(403, 'Aborting Git operations is disabled over plain LAN HTTP.');
        assertCapability(caps, 'conflictResolve', 'Git operation control is disabled for this site.');
        result = await currentEntry.gitService.abortOperation();
        break;
      }
      case '/api/site/git-log': {
        result = await currentEntry.gitService.commitLog(payload);
        break;
      }
      case '/api/site/git-diff': {
        result = await currentEntry.gitService.fullDiff(payload);
        break;
      }
      case '/api/site/storage': {
        result = currentEntry.siteService.storageReport();
        break;
      }
      case '/api/site/operations': {
        result = {
          items: db ? db.listOperations({
            siteID: payload.allSites ? '' : currentStore.siteID,
            category: typeof payload.category === 'string' ? payload.category : '',
            limit: payload.limit || 80
          }) : []
        };
        break;
      }
      case '/api/site/backup-export': {
        assertCapability(caps, 'workspaceBackup');
        if (payload.confirmed !== true) throw new WorkbenchError(400, 'Confirm exporting all workspace sites.');
        result = await currentEntry.siteService.exportWorkspaceBackup(async (metadata, bytes) => {
          if (payload.download !== true) return { ...metadata, bytes: (await buffer(bytes)).toString('base64') };
          res.writeHead(200, { ...baseHeaders, 'Content-Type': metadata.mimeType,
            'Content-Length': metadata.size, 'Content-Disposition': "attachment; filename*=UTF-8''" + encodeURIComponent(metadata.filename) });
          await pipeline(bytes, res);
        });
        if (payload.download === true) return;
        break;
      }
      case '/api/site/backups': {
        if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        let lastRun = null;
        try {
          const rawLast = db?.getState('backupSchedule:lastRun');
          if (rawLast) lastRun = JSON.parse(rawLast);
        } catch {}
        result = {
          schedule: config?.backupSchedule || { enabled: false, intervalHours: 24, maxRetained: 7 },
          lastRun,
          canRunBackup: Boolean(caps.workspaceBackup && db?.persistent),
          items: currentEntry.siteService.listScheduledBackups()
        };
        break;
      }
      case '/api/site/backup-run': {
        assertCapability(caps, 'workspaceBackup');
        if (payload.confirmed !== true) throw new WorkbenchError(400, 'Confirm creating a local backup snapshot.');
        result = await currentEntry.siteService.runScheduledBackup({
          maxRetained: config?.backupSchedule?.maxRetained ?? 7,
          reason: 'manual'
        });
        break;
      }
      case '/api/site/backup-download': {
        assertCapability(caps, 'workspaceBackup');
        if (payload.confirmed !== true) throw new WorkbenchError(400, 'Confirm downloading this backup snapshot.');
        const opened = currentEntry.siteService.openScheduledBackup(payload.filename);
        res.writeHead(200, {
          ...baseHeaders,
          'Content-Type': opened.mimeType,
          'Content-Length': opened.size,
          'Content-Disposition': "attachment; filename*=UTF-8''" + encodeURIComponent(opened.filename)
        });
        await pipeline(opened.stream, res);
        return;
      }
      default: {
        const mediaAction = MEDIA_ROUTES.get(path);
        if (mediaAction) {
          if (mode === 'source-only') throw new WorkbenchError(404, 'This workbench operation is unavailable.');
          assertCapability(caps, 'mediaUpload', path === '/api/image' ? 'Image uploads are disabled.' : 'Image workspace is disabled.');
          result = await mediaAction(currentEntry.mediaStore, payload);
          break;
        }
        if (!moduleRoute) throw new WorkbenchError(404, 'This workbench operation is unavailable.');
        if (!moduleRoute.service || config?.modules?.[moduleRoute.module] === false) {
          throw new WorkbenchError(404, `${moduleRoute.name} is disabled on this workbench.`);
        }
        result = await moduleRoute.handle(payload, { req, auth, currentStore });
      }
    }

    sendJSON(res, 200, result);
    if (!streams.size) return;

    if (DRAFT_CHANGE_ROUTES.has(path) && !(path === '/api/metadata-batch' && payload.preview === true)) {
      sendEvent('event: drafts-changed\ndata: {}\n\n', req.headers['x-repopress-tab']);
    }
    if (SITE_CHANGE_ROUTES.has(path)) {
      sendEvent(`event: site-changed\ndata: ${JSON.stringify({ siteID: activeSiteID })}\n\n`);
    }
    if (HEALTH_CHANGE_ROUTES.has(path)) {
      sendEvent('event: health-changed\ndata: {}\n\n');
    }
    if (LIBRARY_CHANGE_ROUTES.has(path)) {
      sendEvent('event: library-changed\ndata: {}\n\n', req.headers['x-repopress-tab']);
    }
  }

  const serverOptions = {
    headersTimeout: 10_000,
    requestTimeout: 120_000,
    connectionsCheckingInterval: 5_000,
    keepAliveTimeout: 4_000,
    maxHeaderSize: 16_384
  };
  const requestListener = (req, res) => {
    void handle(req, res).catch(error => {
      if (res.headersSent || res.destroyed) { res.destroy(); return; }
      const issue = error instanceof WorkbenchError
        ? error
        : new WorkbenchError(503, 'The filesystem operation could not be confirmed. Reopen the file before retrying.');
      sendJSON(res, issue.status, { error: issue.message });
      if (!req.complete) res.once('finish', () => req.destroy());
    });
  };

  const server = tlsEnabled
    ? createHttpsServer({
      ...serverOptions,
      cert: readFileSync(listenCfg.tls.certPath),
      key: readFileSync(listenCfg.tls.keyPath)
    }, requestListener)
    : createHttpServer(serverOptions, requestListener);

  server.on('checkContinue', (req, res) => {
    sendJSON(res, 417, { error: 'The Expect header is unsupported.' });
    res.once('finish', () => req.destroy());
  });
  server.maxConnections = 48;
  const heartbeat = setInterval(() => { authStore.prune(); sendEvent(': ping\n\n'); }, 20_000);
  heartbeat.unref();
  server.on('close', () => clearInterval(heartbeat));
  let readingTimer;
  if (readingStore && config?.modules?.reading !== false && config?.readingRefreshMinutes) {
    server.on('listening', () => {
      readingTimer = setInterval(async () => {
        if (activeRefresh || refreshShutdown.signal.aborted) return;
        try {
          const { added, updated, failed } = await refreshReading({}, config.readingRefreshMinutes);
          lastScheduledRefresh = { completedAt: new Date().toISOString(), added, updated, failed };
        } catch {
          if (!refreshShutdown.signal.aborted) lastScheduledRefresh = { completedAt: new Date().toISOString(), error: true };
        }
      }, 5 * 60000);
      readingTimer.unref();
    });
    server.on('close', () => clearInterval(readingTimer));
  }
  let backupTimer;
  let activeScheduledBackup = false;
  if (db?.persistent && config?.backupSchedule?.enabled) {
    const intervalMs = (config.backupSchedule.intervalHours || 24) * 3600_000;
    const maybeRunBackup = async () => {
      if (activeScheduledBackup || refreshShutdown.signal.aborted) return;
      try {
        const rawLast = db.getState('backupSchedule:lastRun');
        if (rawLast) {
          const parsed = JSON.parse(rawLast);
          const elapsed = Date.now() - Date.parse(parsed.exportedAt || '');
          if (Number.isFinite(elapsed) && elapsed < intervalMs) return;
        }
      } catch {}
      activeScheduledBackup = true;
      try {
        await activeEntry().siteService.runScheduledBackup({
          maxRetained: config.backupSchedule.maxRetained ?? 7,
          reason: 'scheduled'
        });
      } catch {} finally {
        activeScheduledBackup = false;
      }
    };
    server.on('listening', () => {
      backupTimer = setInterval(() => { void maybeRunBackup(); }, Math.min(intervalMs, 30 * 60_000));
      backupTimer.unref();
    });
    server.on('close', () => clearInterval(backupTimer));
  }

  async function startControl(socketPath) {
    if (!socketPath) return null;
    controlHandle = await startControlSocket(socketPath, {
      pair({ local = false } = {}) {
        const link = issuePairingLink({ local: Boolean(local) });
        return { link, origin: new URL(link).origin, expiresInSeconds: 120 };
      },
      devices() {
        return { devices: authStore.listDevices(onlineKeySet()) };
      },
      revoke({ id, all = false } = {}) {
        const revoked = authStore.revoke({ id, all: Boolean(all) });
        closeStreamsForKeys(revoked);
        return { revoked: revoked.length };
      },
      status() {
        const current = activeEntry();
        const status = {
          pid: process.pid,
          mode,
          activeSiteID: current.config.id,
          activeSiteName: current.config.name,
          origins: allowedOriginsList().map(value => value.origin),
          sites: sitesSummaryList()
        };
        if (config?.backupSchedule) {
          let lastBackup = null;
          try {
            const raw = db?.getState('backupSchedule:lastRun');
            if (raw) lastBackup = JSON.parse(raw);
          } catch {}
          status.backupSchedule = { ...config.backupSchedule, lastRun: lastBackup };
        }
        if (config?.edition === 'nas') {
          status.edition = 'nas';
          status.rssRefresh = { intervalMinutes: readingTimer ? config.readingRefreshMinutes : 0, last: lastScheduledRefresh };
          status.storage = {};
          for (const [name, path] of Object.entries({ data: config.dataDir, site: current.config.contentPath })) {
            const { bavail, bsize } = statfsSync(path);
            status.storage[name] = { path, availableBytes: bavail * bsize };
          }
        }
        return status;
      }
    });
    return controlHandle;
  }

  let closing = false;
  return {
    server,
    authStore,
    database: db,
    aiService,
    libraryStore,
    readingStore,
    mode,
    issuePairingLink,
    startControl,
    getActiveSiteID: () => activeSiteID,
    listen(port = listenCfg.port, host = listenCfg.host) {
      for (const { config: site, gitService } of siteEntries.values()) {
        if (gitService && (site.capabilities?.allowGitPush || site.capabilities?.allowPublishAll)) {
          void gitService.reconcilePublicationReceipts().catch(() => {
            // Preserve the unresolved receipt when the repository is offline.
          });
        }
      }
      return server.listen(port, host);
    },
    async close() {
      if (closing) return;
      closing = true;
      clearInterval(readingTimer);
      refreshShutdown.abort();
      clearInterval(heartbeat);
      for (const stream of streams.keys()) stream.end();
      if (controlHandle) {
        await controlHandle.close();
        controlHandle = null;
      }
      await new Promise((resolve, reject) => {
        if (!server.listening) { resolve(); return; }
        server.close(error => error ? reject(error) : resolve());
        server.closeAllConnections();
      });
      await pendingCompletion?.catch(() => {});
      await activeRefresh?.promise.catch(() => {});
      for (const { store } of siteEntries.values()) store.checkpointCompletionIndex?.();
      if (ownsDatabase && db) {
        db.close();
      }
    }
  };
}
