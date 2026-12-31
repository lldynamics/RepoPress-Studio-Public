'use strict';

(() => {
  // A window opened from another tab inherits its sessionStorage. Only reloads
  // may reuse the writer ID. The transport uses a separate per-page identity.
  function createCheckpoints({ host, prefix, store, pairing, stash }, editor) {
    const { stored, remember, failedWrites, memory } = store;
    const recoveryPrefix = prefix + 'recovery.';
    const keyFor = (id, site) => recoveryPrefix + id + (site ? '.' + site : '');
    const newWriter = () => Array.from(host.crypto.getRandomValues(new Uint32Array(4))).join('-');
    const reloaded = host.performance.getEntriesByType('navigation')[0]?.type === 'reload';
    let writer = (reloaded && stored('repopress.writer')) || newWriter();
    remember('repopress.writer', writer);
    let lastSaved = 0, timer = null;

    function rotateWriterID() {
      writer = newWriter();
      remember('repopress.writer', writer);
    }
    function ownCheckpointKey(id, site) {
      return [id, site, writer].filter(Boolean).join(':');
    }
    function readStash(id, site = editor.currentSite()) {
      if (!pairing.active()) return null;
      try {
        const copy = JSON.parse(stored(keyFor(id, site)) ?? stored(keyFor(id)));
        return typeof copy?.body === 'string' && typeof copy.version === 'string' &&
          (!copy.siteId || !site || copy.siteId === site) ? copy : null;
      } catch { return null; }
    }
    function cancel() {
      host.clearTimeout(timer);
      timer = null;
    }
    function flush() {
      cancel();
      if (!pairing.active()) return;
      const edit = editor.capture();
      if (!edit) return;
      const { id, siteId } = edit.copy;
      const key = ownCheckpointKey(id, siteId);
      const storageKey = keyFor(id, siteId);
      const previous = readStash(id, siteId);
      if (!pairing.active()) return;
      if (!edit.dirty) {
        if (previous?.checkpoint?.key === key) void stash.remove(previous.checkpoint);
        remember(storageKey, null);
        return;
      }
      lastSaved = Math.max(Date.now(), lastSaved + 1, (previous?.checkpoint?.savedAt || 0) + 1);
      const copy = { ...edit.copy, checkpoint: { key, savedAt:lastSaved } };
      remember(storageKey, JSON.stringify(copy));
      void stash.put({ ...copy, draftId:key, savedAt:lastSaved });
    }
    function schedule(length) {
      cancel();
      if (length <= 32768) return flush();
      const current = pairing.capture();
      timer = host.setTimeout(() => {
        timer = null;
        if (!current()) return;
        flush();
        editor.onStatus();
      }, 250);
    }

    return {
      readStash, ownCheckpointKey, rotateWriterID, schedule, flush, cancel,
      get pending() { return timer !== null; },
      failed: (id, site) => failedWrites.has(keyFor(id, site)),
      hasMemoryCopy: () => [...failedWrites].some(key => key.startsWith(recoveryPrefix) && memory.get(key))
    };
  }

  function connect({ host, prefix, store, pairing, stash }) {
    const { location, history, document } = host;
    const deviceSession = 'remembered-device';
    const tokenKey = prefix + 'session';
    const deviceKeyName = prefix + 'rememberedBrowser';
    const deviceNameKey = prefix + 'deviceName';
    const plainHTTP = location.protocol === 'http:' && !['localhost', '127.0.0.1', '[::1]'].includes(location.hostname);
    const tabID = Array.from(host.crypto.getRandomValues(new Uint8Array(32)), byte => byte.toString(16).padStart(2,'0')).join('');
    let profile = null, canRemember = false, pendingCode = null, hiddenAt = 0;

    function deviceKey() {
      if (!pairing.active()) return null;
      try { return host.localStorage.getItem(deviceKeyName); } catch { return null; }
    }
    function savedDeviceName() {
      try { return host.localStorage.getItem(deviceNameKey) || ''; } catch { return ''; }
    }
    function updateDeviceProfile(value) {
      if (!pairing.active() || !/^[0-9A-F]{8}$/.test(value?.id) || typeof value.name !== 'string') return;
      profile = value;
      if (savedDeviceName() === profile.name) return;
      try {
        if (profile.name) host.localStorage.setItem(deviceNameKey, profile.name);
        else host.localStorage.removeItem(deviceNameKey);
      } catch {}
    }
    function acceptList(result) {
      canRemember = result.canRemember === true;
      profile = null;
      updateDeviceProfile(result.device);
    }
    function takeHiddenDuration() {
      const elapsed = hiddenAt ? Date.now() - hiddenAt : 0;
      hiddenAt = 0;
      return elapsed;
    }

    // Connect only after the editor, recovery UI and transport are ready. A
    // fence listener may synchronously revoke a suspended tab on registration.
    function bind(context, workspace) {
      const { $, ui, perform, api, notice, refreshControls } = context;
      const { areas, transport, checkpoints, pairingGuide } = workspace;
      const saveToken = value => {
        workspace.token = value;
        store.remember(tokenKey, value);
      };

      function disconnect(explicit = false) {
        if (!explicit && !pairing.active()) return;
        if (explicit) {
          pendingCode = null;
          checkpoints.cancel();
          if (location.pathname === '/capture') {
            try { history.replaceState(history.state, '', '/'); } catch {}
          }
          store.clearPaired();
        } else checkpoints.flush();
        transport.stopSSE();
        areas.reset(explicit);
        host.dispatchEvent(new host.CustomEvent('workbench-disconnect', {
          detail:{ remembered:workspace.token === deviceSession, explicit }
        }));
        saveToken(null);
        canRemember = false;
        profile = null;
        if (!explicit) try { host.localStorage.removeItem(deviceKeyName); } catch {}
        workspace.reset();
        host.RepoPressPairing.resetFields($, ui, explicit);
        context.renderList();
        refreshControls();
      }

      async function openWorkspace(restored) {
        const current = pairing.capture();
        try { await workspace.open(restored); }
        finally { if (current() && workspace.token) transport.startSSE(); }
      }
      async function pair(code) {
        const current = pairing.capture(true);
        const result = await api('pair', { code, name:savedDeviceName() });
        if (!current()) return;
        if (typeof result?.token !== 'string' || !result.token) throw new Error(ui("未收到会话凭据，请重新配对。"));
        // Checkpoint the old site before installing its replacement credentials.
        if (workspace.token) disconnect();
        else transport.stopSSE();
        if (!current()) return;
        pairing.paired();
        saveToken(result.token);
        updateDeviceProfile(result.device);
        $('pair-code').value = '';
        pairingGuide.paired();
        await openWorkspace(false);
      }

      function receivePairingLink() {
        const fragment = new URLSearchParams(location.hash.slice(1));
        if (!fragment.has('code')) return;
        history.replaceState(history.state, '', location.pathname + location.search);
        const code = fragment.get('code').trim();
        if (code && code.length <= 256) {
          pendingCode = code;
          processPairingLink();
        }
      }
      function processPairingLink() {
        if (!pendingCode || workspace.busy) return;
        const code = pendingCode, current = pairing.capture(true);
        pendingCode = null;
        perform(async () => {
          if (workspace.token) {
            const existing = workspace.token;
            try { await api('list'); return; }
            catch (error) {
              // Revocation may close the connection before a 401 arrives.
              if (workspace.token && (workspace.token !== existing || error.status)) throw error;
            }
          }
          if (current()) await pair(code);
        }, workspace.token ? $('notice').textContent : ui("正在配对…"));
      }

      async function rememberDevice() {
        if (!pairing.active() || !workspace.token || !canRemember || workspace.token === deviceSession) return;
        const current = pairing.capture();
        const warning = plainHTTP ? ui("HTTP 会明文传输工作区内容和长期设备凭据。仅在自己的可信局域网上记住此设备？") : ui("允许这台设备今后直接打开当前工作台？仅在自己的设备上启用。");
        if (!host.confirm(warning) || !current()) return;
        try {
          if (plainHTTP) {
            host.localStorage.setItem(deviceKeyName + '.check', '1');
            host.localStorage.removeItem(deviceKeyName + '.check');
          } else if (!/^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i.test(deviceKey() || '')) {
            host.localStorage.setItem(deviceKeyName, host.crypto.randomUUID());
          }
        } catch { throw new Error(ui("请允许 Safari 保存此站点的数据，再启用记住设备。")); }
        const result = await api('remember');
        if (!current() || !workspace.token) return;
        updateDeviceProfile(result.device);
        if (plainHTTP) {
          if (!/^[0-9a-f]{64}$/.test(result.deviceKey)) throw new Error(ui("Mac 返回的设备凭据无效，请重新配对。"));
          try { host.localStorage.setItem(deviceKeyName, result.deviceKey); }
          catch { throw new Error(ui("此设备未能保存凭据，请重新配对。")); }
        }
        transport.stopSSE();
        workspace.clearPlan();
        saveToken(deviceSession);
        transport.startSSE();
        await api('areas', $('includeLocalToggle')?.checked ? { includeLocal:true } : {});
        if (current() && workspace.token === deviceSession) notice(ui("已记住此设备。将当前地址加入 Safari 书签即可再次打开。"));
      }

      async function logout() {
        const panel = $('area-panel');
        panel.inert = true;
        const current = pairing.capture();
        try {
          if (!await areas.leaveAllowed() || !current()) return;
          if (!host.confirm(ui("退出配对会清除此地址在浏览器中的离线草稿、剪藏、待分享内容和阅读记录，包括未同步修改。请先保存或导出。仍要退出吗？"))) return;
          if (!current()) return;
          const cleared = await pairing.logout(() => api('logout'), () => host.RepoPressRecovery.clearPairedContent({
            host, stash, session:store, reader:host.RepoPressAreas.offlineReader }));
          if (cleared === undefined) return;
          notice(cleared ? ui("已断开此设备的会话。") : ui("会话已断开，部分离线内容未能清除。请在浏览器中清除此站点的数据。"));
        } finally { panel.inert = false; }
      }

      function extract(raw) {
        return host.RepoPressCore.extractPairingCode ? host.RepoPressCore.extractPairingCode(raw) : raw.trim();
      }
      $('pair-form').addEventListener('submit', event => {
        event.preventDefault();
        const code = extract($('pair-code').value);
        if (code) {
          $('pair-code').value = code;
          perform(() => pair(code), ui("正在配对…"));
        }
      });
      $('pair-code')?.addEventListener('paste', event => {
        const pasted = event.clipboardData?.getData('text');
        if (!pasted) return;
        const extracted = extract(pasted);
        if (extracted && extracted !== pasted.trim()) {
          event.preventDefault();
          $('pair-code').value = extracted;
        }
      });
      $('remember-device').addEventListener('click', () => perform(rememberDevice));
      $('close-session').addEventListener('click', () => perform(logout));
      host.addEventListener('pagehide', () => { hiddenAt = Date.now(); checkpoints.flush(); transport.stopSSE(); });
      host.addEventListener('pageshow', event => { if (event.persisted) void workspace.returnedToPage(); });
      document.addEventListener('visibilitychange', () => {
        if (document.visibilityState === 'hidden') { hiddenAt = Date.now(); checkpoints.flush(); }
        else void workspace.returnedToPage();
      });
      host.addEventListener('focus', () => { void workspace.returnedToPage(); });
      host.addEventListener('hashchange', receivePairingLink);
      host.addEventListener('beforeunload', event => {
        if (!pairing.active()) return;
        if (workspace.dirty || areas.dirty || checkpoints.hasMemoryCopy()) {
          checkpoints.flush();
          event.preventDefault();
          event.returnValue = '';
        }
      });

      function start() {
        pairing.listen(() => {
          disconnect(true);
          notice(ui("已断开此设备的会话。"));
        });
        refreshControls();
        if (!workspace.token && deviceKey() && !new URLSearchParams(location.hash.slice(1)).has('code')) {
          workspace.token = deviceSession;
        }
        if (workspace.token) void openWorkspace(true);
        receivePairingLink();
      }
      return { start, processPairingLink, expire:() => pairing.expire(disconnect), logout };
    }

    return {
      deviceSession, deviceKey, plainHTTP, tabID, get savedToken() { return store.stored(tokenKey); },
      get profile() { return profile; }, get canRemember() { return canRemember; },
      updateDeviceProfile, acceptList, takeHiddenDuration, bind
    };
  }

  const exported = { createCheckpoints, connect };
  if (typeof window !== 'undefined') window.RepoPressSession = exported;
  if (typeof module !== 'undefined' && module.exports) module.exports = exported;
})();
