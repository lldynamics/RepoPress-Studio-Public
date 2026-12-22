// Version URLs as well as the cache. A worker from the previous release may
// still control the tab while the new HTML is loading its deferred scripts.
export function versionShell(html, assets) {
  const aliases = new Set();
  const page = html.replace(/(src|href)="(\/workbench(?:-[a-z]+)?\.(?:js|css))"/gu, (_, attr, path) => {
    const asset = assets.get(path);
    if (!asset) throw new Error('Missing workbench asset: ' + path);
    const url = '/static/' + asset.etag.slice(1,-1) + path;
    assets.set(url,asset);
    aliases.add(path);
    return attr + '="' + url + '"';
  });
  return {page, aliases};
}

export function buildServiceWorkerSource(cacheVersion, precachePaths) {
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
        if (cached) return cached;
        const response = await fetch(req);
        if (response.ok) await cache.put(url.pathname, response.clone()).catch(() => {});
        return response;
      })
    );
  }
});
`;
}
