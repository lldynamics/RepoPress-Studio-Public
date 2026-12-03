import { createHash, randomBytes } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { createServer } from 'node:http';
import { fileURLToPath } from 'node:url';
import { WorkbenchError } from './markdown-store.mjs';

const loopback = '127.0.0.1';
const maximumRequestBytes = 6 * 1024 * 1024 + 8192;
const pairingDuration = 2 * 60_000;
const sessionDuration = 8 * 60 * 60_000;
const maximumSessions = 32;
const policy = "default-src 'none'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'; script-src 'self'; style-src 'self'; img-src 'self' data: blob:; connect-src 'self'; manifest-src 'self'";
const headers = {
  'Cache-Control': 'no-store',
  'Content-Security-Policy': policy,
  'Referrer-Policy': 'no-referrer',
  'X-Content-Type-Options': 'nosniff',
  'X-Frame-Options': 'DENY'
};
const resources = new URL('../PersonalSitePublisherMac/Resources/', import.meta.url);
const javascript = 'text/javascript; charset=utf-8';
const html = 'text/html; charset=utf-8';

function assets() {
  const page = readFileSync(new URL('workbench.html', resources), 'utf8');
  const scripts = Array.from(page.matchAll(/<script defer src="\/(workbench(?:-[a-z]+)?\.js|katex\.min\.js)"><\/script>/gu), match => match[1]);
  const result = new Map();
  const add = (path, body, type) => result.set(path, { body, type });
  for (const name of scripts) {
    if (name === 'workbench-locale.js') continue;
    const location = name === 'katex.min.js' ? `BlockPreview/${name}` : name;
    add(`/${name}`, readFileSync(new URL(location, resources)), javascript);
  }
  if (!result.has('/workbench.js') || !page.includes('<html lang="zh-Hans">') || !page.includes('</head>')) {
    throw new Error('The shared workbench shell is incomplete.');
  }
  const shell = page.replace('<html lang="zh-Hans">', '<html lang="zh-Hans" data-workbench-host="linux">')
    .replace('</head>', '  <link rel="stylesheet" href="/workbench-standalone.css">\n</head>');
  add('/', shell, html);
  add('/workbench.css', readFileSync(new URL('workbench.css', resources)), 'text/css; charset=utf-8');
  add('/workbench-standalone.css', readFileSync(new URL('workbench-standalone.css', import.meta.url)), 'text/css; charset=utf-8');
  const translations = readFileSync(new URL('workbench-en.json', resources), 'utf8');
  add('/workbench-locale.js', `window.RepoPressEnglish = ${JSON.stringify(JSON.parse(translations))};`, javascript);
  add('/manifest.webmanifest', JSON.stringify({
    name: 'RepoPress Workbench', short_name: 'RepoPress', start_url: '/', display: 'standalone'
  }), 'application/manifest+json; charset=utf-8');
  return result;
}

function response(res, status, body, type = 'application/json; charset=utf-8') {
  const output = type.startsWith('application/json') ? JSON.stringify(body) : body;
  res.writeHead(status, { ...headers, 'Content-Type': type, 'Content-Length': Buffer.byteLength(output) });
  res.end(output);
}

function httpsOrigin(value) {
  if (!value) return null;
  let url;
  try { url = new URL(value); } catch { throw new Error('Use an HTTPS origin for --origin.'); }
  if (url.protocol !== 'https:' || url.username || url.password || url.pathname !== '/' ||
      url.search || url.hash) throw new Error('Use an HTTPS origin without a path, credentials, query or fragment.');
  return url.origin;
}

function singleHeaders(req, names) {
  return names.every(name => (req.headersDistinct[name]?.length ?? 0) <= 1);
}

async function readJSON(req) {
  if (!singleHeaders(req, ['content-type', 'content-length']) || req.headers['transfer-encoding'] ||
      req.headers['content-encoding'] || !/^application\/json(?:\s*;|$)/iu.test(req.headers['content-type'] ?? '')) {
    throw new WorkbenchError(400, 'Send a fixed-length JSON request.');
  }
  const rawLength = req.headers['content-length'];
  if (!/^[0-9]+$/u.test(rawLength ?? '')) throw new WorkbenchError(400, 'The request length is missing.');
  const size = Number(rawLength);
  if (!Number.isSafeInteger(size) || size > maximumRequestBytes) throw new WorkbenchError(413, 'The request is too large.');
  const bytes = [];
  let received = 0;
  for await (const value of req) {
    received += value.length;
    if (received > size) throw new WorkbenchError(400, 'The request length is invalid.');
    bytes.push(value);
  }
  try {
    if (size !== received) throw new Error();
    const text = new TextDecoder('utf-8', { fatal: true }).decode(Buffer.concat(bytes));
    const object = JSON.parse(text);
    if (!object || typeof object !== 'object' || Array.isArray(object)) throw new Error();
    return object;
  } catch {
    throw new WorkbenchError(400, 'The JSON request is invalid.');
  }
}

function secret() {
  return randomBytes(32).toString('hex');
}

function digest(value) {
  return createHash('sha256').update(value).digest('hex');
}

export function createWorkbenchServer({ store, origin }) {
  const external = httpsOrigin(origin);
  const web = assets();
  const pairings = new Map();
  const sessions = new Map();
  const streams = new Map();
  const localOrigin = () => `http://${loopback}:${server.address().port}`;
  const now = () => performance.now();
  const prune = () => {
    const time = now();
    for (const map of [pairings, sessions]) {
      for (const [key, entry] of map) if (entry.expires <= time) map.delete(key);
    }
  };

  function issuePairingLink({ local = false } = {}) {
    prune();
    if (pairings.size >= 8) throw new Error('Wait for the earlier pairing links to expire.');
    const code = secret();
    const target = local ? localOrigin() : external ?? localOrigin();
    pairings.set(digest(code), { origin: target, expires: now() + pairingDuration });
    return `${target}/#code=${code}`;
  }

  function authenticate(req, origin) {
    const bearer = /^Bearer ([a-f0-9]{64})$/u.exec(req.headers.authorization ?? '')?.[1];
    const key = bearer && digest(bearer);
    const grant = sessions.get(key);
    if (!grant || grant.origin !== origin || grant.expires <= now()) {
      throw new WorkbenchError(401, 'The session expired. Generate a new pairing link in the server terminal.');
    }
    return key;
  }

  function pair(payload, origin) {
    const key = typeof payload.code === 'string' && /^[a-f0-9]{64}$/u.test(payload.code) && digest(payload.code);
    prune();
    const entry = pairings.get(key);
    if (!entry || entry.origin !== origin) throw new WorkbenchError(401, 'The pairing link is invalid or expired.');
    if (sessions.size >= maximumSessions) throw new WorkbenchError(429, 'Sign out of an existing browser session first.');
    pairings.delete(key);
    const token = secret();
    sessions.set(digest(token), { origin, expires: now() + sessionDuration });
    return { token };
  }

  function sendEvent(message, exceptTab) {
    for (const [stream, subscription] of streams) {
      if (!sessions.has(subscription.key)) stream.end();
      else if ((!exceptTab || subscription.tab !== exceptTab) && !stream.write(message)) stream.destroy();
    }
  }

  async function handle(req, res) {
    const path = req.url;
    const allowedOrigins = [localOrigin(), external].filter(Boolean);
    const incoming = allowedOrigins.find(value => new URL(value).host === req.headers.host);
    if (!incoming || !singleHeaders(req, ['host', 'origin', 'authorization', 'x-repopress-site'])) {
      throw new WorkbenchError(403, 'This request host is not allowed.');
    }
    if (req.method === 'GET' && web.has(path)) {
      const { body, type } = web.get(path);
      response(res, 200, body, type);
      return;
    }
    if (req.method !== 'POST' || !path?.startsWith('/api/')) {
      throw new WorkbenchError(404, 'This workbench route is unavailable.');
    }
    if (req.headers.origin !== incoming) throw new WorkbenchError(403, 'This request origin is not allowed.');
    if (path === '/api/pair') {
      response(res, 200, pair(await readJSON(req), incoming));
      return;
    }
    const key = authenticate(req, incoming);
    const payload = await readJSON(req);
    // A slow request must still belong to the same live session at the write boundary.
    authenticate(req, incoming);
    if (req.headers['x-repopress-site'] && req.headers['x-repopress-site'] !== store.siteID) {
      throw new WorkbenchError(412, 'The current workspace has changed.');
    }
    let result;
    switch (path) {
    case '/api/list': result = store.list(); break;
    case '/api/areas': result = { areas: ['writing'] }; break;
    case '/api/open': result = store.open(payload.id); break;
    case '/api/search': result = store.search(payload.query); break;
    case '/api/create': result = store.create(payload.title, payload.requestID); break;
    case '/api/save': result = store.save(payload); break;
    case '/api/logout':
      sessions.delete(key);
      for (const [stream, subscription] of streams) if (subscription.key === key) stream.end();
      result = { ok: true };
      break;
    case '/api/events':
      if (streams.size >= maximumSessions) throw new WorkbenchError(429, 'Too many live browser tabs.');
      res.writeHead(200, { ...headers, 'Content-Type': 'text/event-stream; charset=utf-8', 'X-Accel-Buffering': 'no' });
      res.write(': connected\n\n');
      streams.set(res, { key, tab: req.headers['x-repopress-tab'] });
      res.on('close', () => streams.delete(res));
      return;
    default: throw new WorkbenchError(404, 'This workbench operation is unavailable.');
    }
    response(res, 200, result);
    if (path === '/api/save' || path === '/api/create') {
      sendEvent('event: drafts-changed\ndata: {}\n\n', req.headers['x-repopress-tab']);
    }
  }

  const server = createServer({
    headersTimeout: 10_000, requestTimeout: 25_000, connectionsCheckingInterval: 5_000,
    keepAliveTimeout: 4_000, maxHeaderSize: 16_384
  }, (req, res) => {
    void handle(req, res).catch(error => {
      if (res.headersSent || res.destroyed) { res.destroy(); return; }
      const issue = error instanceof WorkbenchError ? error :
        new WorkbenchError(503, 'The filesystem operation could not be confirmed. Reopen the file before retrying.');
      response(res, issue.status, { error: issue.message });
      if (!req.complete) res.once('finish', () => req.destroy());
    });
  });
  server.on('checkContinue', (req, res) => {
    response(res, 417, { error: 'The Expect header is unsupported.' });
    res.once('finish', () => req.destroy());
  });
  server.maxConnections = 48;
  const heartbeat = setInterval(() => { prune(); sendEvent(': ping\n\n'); }, 20_000);
  heartbeat.unref();
  server.on('close', () => clearInterval(heartbeat));
  return {
    server, issuePairingLink,
    listen(port) { return server.listen(port, loopback); },
    close() {
      for (const stream of streams.keys()) stream.end();
      return new Promise((resolve, reject) => {
        server.close(error => error ? reject(error) : resolve());
        server.closeAllConnections();
      });
    }
  };
}
