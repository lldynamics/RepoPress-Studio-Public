'use strict';

(() => {
  const SITE_HEADER_EXCLUDED = new Set(['pair', 'events', 'list', 'areas', 'remember', 'logout', 'device']);
  const UUID_RE = /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;
  const LONG_REQUEST_PATHS = new Set([
    'reading/extract', 'reading/translate', 'site/conflict-resolve', 'site/migration-confirm',
    'site/scan', 'site/publish-all', 'site/settings', 'site/switch', 'reading/feed-refresh',
    'media/process'
  ]);
  const EXTENDED_DEADLINE_PATHS = new Set([
    'site/backup-export', 'site/preflight', 'site/publish-all', 'site-preview', 'reading/transcript'
  ]);

  function timeoutForRequest(path, standalone = false) {
    if (EXTENDED_DEADLINE_PATHS.has(path)) return 900000;
    const isLong = LONG_REQUEST_PATHS.has(path) ||
      path.includes('preview') ||
      (path.startsWith('publish/') && path !== 'publish/receipt') ||
      path.startsWith('ai/');
    if (isLong) return 180000;
    return standalone ? 120000 : 45000;
  }

  function buildRequestHeaders({
    path,
    session,
    tabID,
    deviceKey,
    plainHTTP = false,
    deviceSession = 'remembered-device',
    currentSiteID = ''
  }) {
    const headers = { 'Content-Type': 'application/json', 'X-RepoPress-Tab': tabID };
    if (deviceKey && (path === 'remember' || path === 'logout' || session === deviceSession)) {
      headers[plainHTTP ? 'X-RepoPress-LAN-Device' : 'X-RepoPress-Device'] = deviceKey;
    }
    if (path !== 'pair' && session && session !== deviceSession) {
      headers.Authorization = 'Bearer ' + session;
    }
    if (!SITE_HEADER_EXCLUDED.has(path) && UUID_RE.test(currentSiteID)) {
      headers['X-RepoPress-Site'] = currentSiteID;
    }
    return headers;
  }

  function createSSEParser(onEvent) {
    let buffer = '';
    let eventName = 'message';
    let dataLines = [];

    function feed(text) {
      buffer += text;
      const lines = buffer.split('\n');
      buffer = lines.pop() ?? '';
      for (const rawLine of lines) {
        const line = rawLine.replace(/\r$/, '');
        if (line === '') {
          if (dataLines.length) {
            const rawPayload = dataLines.join('\n');
            let parsed = rawPayload;
            try { parsed = JSON.parse(rawPayload); } catch {}
            onEvent(eventName, parsed);
          }
          eventName = 'message';
          dataLines = [];
        } else if (line.startsWith(':')) {
          continue;
        } else if (line.startsWith('event:')) {
          eventName = line.slice(6).trim() || 'message';
        } else if (line.startsWith('data:')) {
          dataLines.push(line.slice(5).trimStart());
        }
      }
    }

    return { feed };
  }

  function createTransport(ctx) {
    const fetchFn = ctx.fetchImpl || ((...args) => fetch(...args));
    const uiFn = ctx.ui || (key => key);
    const deviceSession = ctx.deviceSession || 'remembered-device';
    const initialBackoff = ctx.initialBackoffMs ?? 1000;
    const maxBackoff = ctx.maxBackoffMs ?? 30000;
    // The Mac normally sends a heartbeat every 20 seconds.
    const streamIdleMs = ctx.streamIdleMs ?? 60000;
    let sseController = null;
    let sseTimer = null;
    let sseBackoff = initialBackoff;
    let sseStopped = false;
    let lastSSEActivityAt = 0;

    function requestHeaders(path, session) {
      return buildRequestHeaders({
        path,
        session,
        tabID: ctx.getTabID(),
        deviceKey: ctx.getDeviceKey(),
        plainHTTP: Boolean(ctx.plainHTTP),
        deviceSession,
        currentSiteID: ctx.getSiteID() || ''
      });
    }

    function stopSSE() {
      sseStopped = true;
      clearTimeout(sseTimer);
      sseTimer = null;
      sseBackoff = initialBackoff;
      if (sseController) {
        sseController.abort();
        sseController = null;
      }
      lastSSEActivityAt = 0;
    }

    function isSSEStale(maxAgeMs = 35000) {
      if (!sseController) return true;
      if (!lastSSEActivityAt) return false;
      return (Date.now() - lastSSEActivityAt) >= maxAgeMs;
    }

    function reconnectSSEIfStale(maxAgeMs = 35000) {
      if (!ctx.getToken()) return false;
      if (!sseController) {
        startSSE();
        return true;
      }
      if (!isSSEStale(maxAgeMs)) return false;
      stopSSE();
      startSSE();
      return true;
    }

    function startSSE() {
      if (!ctx.getToken() || sseController) return;
      sseStopped = false;
      clearTimeout(sseTimer);
      sseTimer = null;
      const connect = async () => {
        const sessionToken = ctx.getToken();
        const current = ctx.capturePairing?.() ?? (() => true);
        if (sseStopped || !sessionToken || sseController) return;
        const controller = new AbortController();
        sseController = controller;
        const headers = requestHeaders('events', sessionToken);
        let idleTimer;
        let stalled = false;
        // A suspended or custom stream can keep read() pending after abort.
        controller.signal.addEventListener('abort', () => clearTimeout(idleTimer), { once: true });
        function resetIdleTimer() {
          clearTimeout(idleTimer);
          idleTimer = setTimeout(() => {
            stalled = true;
            controller.abort();
          }, streamIdleMs);
        }
        resetIdleTimer();
        try {
          const response = await fetchFn('/api/events', {
            method: 'POST', headers, body: '{}', cache: 'no-store',
            credentials: 'same-origin', redirect: 'error', referrerPolicy: 'no-referrer',
            signal: controller.signal
          });
          if (!current() || sseController !== controller || controller.signal.aborted || ctx.getToken() !== sessionToken) return;
          if (response.status === 401) {
            ctx.onExpired();
            ctx.onNotice(uiFn("此设备的会话已失效，请从 Mac 菜单栏重新配对。未提交的修改保留在本标签页。"));
            return;
          }
          if (!response.ok || !response.body) throw new Error('SSE unavailable');
          const reconnected = sseBackoff > initialBackoff;
          sseBackoff = initialBackoff;
          lastSSEActivityAt = Date.now();
          ctx.setOnline(true);
          ctx.onRenderControls();
          ctx.onSSEConnected(reconnected);
          const reader = response.body.getReader();
          controller.signal.addEventListener('abort', () => {
            if (typeof reader.cancel === 'function') void reader.cancel().catch(() => {});
          }, { once: true });
          const decoder = new TextDecoder('utf-8');
          const parser = createSSEParser((eventName, parsed) => ctx.onSSEEvent(eventName, parsed));
          while (!sseStopped && ctx.getToken() === sessionToken) {
            const { value, done } = await reader.read();
            if (done || !current() || controller.signal.aborted || ctx.getToken() !== sessionToken) break;
            lastSSEActivityAt = Date.now();
            resetIdleTimer();
            parser.feed(decoder.decode(value, { stream: true }));
          }
        } catch {
          // Reconnect with backoff unless aborted/logged out.
        } finally {
          clearTimeout(idleTimer);
          if (sseController === controller) {
            sseController = null;
            if (current() && !sseStopped && ctx.getToken() === sessionToken && (stalled || !controller.signal.aborted)) {
              if (ctx.isOnline()) ctx.onOffline();
              const delay = sseBackoff;
              sseBackoff = Math.min(maxBackoff, sseBackoff * 2);
              clearTimeout(sseTimer);
              sseTimer = setTimeout(connect, delay);
            }
          }
        }
      };
      void connect();
    }

    async function api(path, payload = {}, callerSignal = undefined) {
      const isPair = path === 'pair';
      const current = ctx.capturePairing?.(isPair) ?? (() => true);
      if (!current()) throw new Error(uiFn("浏览器会话已更改。"));
      const requestToken = ctx.getToken();
      if (!isPair && !requestToken) throw new Error(uiFn("请重新配对这台设备。"));
      const headers = requestHeaders(path, requestToken);
      let response;
      let result;
      const abort = new AbortController();
      const onCallerAbort = () => abort.abort();
      if (callerSignal) {
        if (callerSignal.aborted) {
          const err = new Error('Aborted');
          err.name = 'AbortError';
          throw err;
        }
        callerSignal.addEventListener('abort', onCallerAbort, { once: true });
      }
      const timeout = setTimeout(() => abort.abort(), timeoutForRequest(path, ctx.standalone));
      try {
        const request = {
          method: 'POST', headers, body: JSON.stringify(payload), cache: 'no-store',
          credentials: 'same-origin', redirect: 'error', referrerPolicy: 'no-referrer',
          signal: abort.signal
        };
        try {
          response = await fetchFn('/api/' + path, request);
        } catch (error) {
          // Retry a fresh Linux loopback pairing once if fetch failed before headers.
          // HTTP errors, incomplete bodies and edits never enter this recovery path.
          if (!isPair || !ctx.standalone || requestToken || error?.name !== 'TypeError' ||
              globalThis.location?.protocol !== 'http:' || globalThis.location.hostname !== '127.0.0.1' ||
              globalThis.document?.documentElement?.dataset?.workbenchEdition === 'nas' ||
              typeof payload?.code !== 'string' || !/^[a-f0-9]{64}$/.test(payload.code) ||
              abort.signal.aborted) throw error;
          await new Promise(resolve => setTimeout(resolve, 400));
          if (abort.signal.aborted || !current() || ctx.getToken() !== requestToken) throw error;
          response = await fetchFn('/api/pair', request);
        }
        if (response.ok && (path === 'site/backup-export' || path === 'site/backup-download') && payload.download) {
          result = await response.blob();
        } else {
          result = await response.json();
        }
      } catch (err) {
        if (callerSignal?.aborted) {
          const abortErr = new Error('Aborted');
          abortErr.name = 'AbortError';
          throw abortErr;
        }
        if (!current()) throw new Error(uiFn("浏览器会话已更改。"));
        if (ctx.getToken() === requestToken) ctx.onOffline();
        throw new Error(uiFn("未收到 Mac 的完整响应。请检查服务与网络，刷新后核对操作结果。"));
      } finally {
        clearTimeout(timeout);
        if (callerSignal) callerSignal.removeEventListener('abort', onCallerAbort);
      }
      if (!current() || (!isPair && ctx.getToken() !== requestToken)) throw new Error(uiFn("浏览器会话已更改。"));
      if (headers['X-RepoPress-Site'] && headers['X-RepoPress-Site'] !== ctx.getSiteID() && path !== 'site/switch') {
        throw new Error(uiFn("工作区已切换。"));
      }
      if (!ctx.isOnline()) {
        ctx.setOnline(true);
        if (ctx.getToken()) ctx.onRenderControls();
      }
      if (!response.ok) {
        if (response.status === 412) ctx.onSiteRefresh();
        if (!isPair && response.status === 401) {
          ctx.onExpired();
          const message = uiFn("此设备的会话已失效，请从 Mac 菜单栏重新配对。未提交的修改保留在本标签页。");
          ctx.onNotice(message);
          throw new Error(message);
        }
        const error = new Error(typeof result?.error === 'string' ? uiFn(result.error) : uiFn("Mac 无法完成这个操作。"));
        error.status = response.status;
        throw error;
      }
      if (path === 'site/switch' && result?.switched) ctx.onSiteRefresh();
      return result;
    }

    return {
      requestHeaders,
      api,
      startSSE,
      stopSSE,
      isSSEActive: () => Boolean(sseController),
      isSSEStale,
      reconnectSSEIfStale,
      getLastSSEActivityAt: () => lastSSEActivityAt
    };
  }

  const exported = {
    timeoutForRequest,
    buildRequestHeaders,
    createSSEParser,
    createTransport
  };

  if (typeof window !== 'undefined') window.RepoPressTransport = exported;
  if (typeof module !== 'undefined' && module.exports) module.exports = exported;
})();
