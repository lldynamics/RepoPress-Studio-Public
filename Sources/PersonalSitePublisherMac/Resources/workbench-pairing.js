'use strict';

(() => {
  // Shared marker contains no credential. A suspended tab can miss both events,
  // so compare the marker again before every private read or write.
  const marker = 'repopress.pairing.logout';
  const privateKey = key => /^repopress\.(?:standalone\.)?(?:session|article(?:-site)?|localDraftSite|(?:area-)?recovery|pins|sourceCreate|ai|reader\.progress|(?:reading|library)\.collapsedFolders)(?:\.|$)/u.test(key);
  const storageFor = (host, name) => {
    try { return host[name] || null; } catch { return null; }
  };

  function createSessionStore(storage, fence) {
    const memory = new Map(), failedWrites = new Set();
    const backing = storage === undefined ? storageFor(globalThis, 'sessionStorage') : storage;

    function stored(key) {
      if (privateKey(key) && fence && !fence.active()) return null;
      if (memory.has(key)) return memory.get(key);
      try { return backing?.getItem(key) ?? null; } catch { return null; }
    }

    function remember(key, value) {
      if (value !== null && privateKey(key) && fence && !fence.active()) return;
      memory.set(key, value);
      try {
        if (!backing) {
          if (value === null) failedWrites.delete(key);
          else failedWrites.add(key);
          return;
        }
        if (value === null) backing.removeItem(key);
        else backing.setItem(key, value);
        failedWrites.delete(key);
      } catch { failedWrites.add(key); }
    }

    function clearPaired() {
      let complete = Boolean(backing);
      const keys = new Set(memory.keys());
      try { for (const key of Object.keys(backing)) keys.add(key); } catch { complete = false; }
      for (const key of keys) {
        if (!privateKey(key)) continue;
        memory.delete(key);
        failedWrites.delete(key);
        try { backing?.removeItem(key); } catch { complete = false; }
      }
      return complete;
    }
    return { stored, remember, clearPaired, failedWrites, memory };
  }

  function createFence(host) {
    const local = storageFor(host, 'localStorage'), session = storageFor(host, 'sessionStorage');
    const shared = () => {
      try { return local ? local.getItem(marker) || '' : null; } catch { return null; }
    };
    let seen = shared(), revision = 0, blocked = false, notify, channel;
    let signingOut = false, deferredExpiry;
    // An earlier page may have been discarded while frozen. Never restore a
    // copied credential or recovery panel from before a confirmed sign-out.
    try {
      blocked = seen !== null && (session.getItem(marker) || '') !== seen &&
        Object.keys(session).some(privateKey);
    } catch { /* No accessible session storage. */ }

    function stamp() {
      try {
        if (seen) session?.setItem(marker, seen);
        else session?.removeItem(marker);
      } catch { /* A missing stamp will require a fresh pairing on reload. */ }
    }
    if (!blocked) stamp();

    function revoke(next) {
      seen = next;
      if (blocked) return;
      blocked = true;
      revision++;
      notify?.();
    }
    function active() {
      const generation = shared();
      if (generation !== null && generation !== seen) revoke(generation);
      return !blocked;
    }
    function capture(forPairing = false) {
      active();
      const at = revision, generation = seen;
      return () => (active() || forPairing) && revision === at && seen === generation;
    }
    function paired() {
      revision++;
      blocked = false;
      stamp();
    }
    function listen(handler) {
      notify = handler;
      if (blocked) notify();
      else active();
    }

    host.addEventListener('storage', event => {
      if (event.key === marker || event.key === null) active();
    });
    for (const name of ['pageshow', 'focus', 'pagehide']) host.addEventListener(name, active);
    host.document?.addEventListener('visibilitychange', active);
    try {
      channel = new host.BroadcastChannel(marker);
      channel.onmessage = ({ data }) => {
        if (!data || typeof data.id !== 'string' || !data.id) return;
        const latest = shared();
        // Reordered messages from a previous pairing must not close a new one.
        if (!data.persisted || latest === null) {
          if (data.id !== seen) revoke(data.id);
        } else active();
      };
    } catch { /* The durable marker and storage event work without BroadcastChannel. */ }

    function expire(effect) {
      if (!active()) return;
      if (signingOut) deferredExpiry = effect;
      else effect();
    }
    async function logout(send, clear) {
      if (signingOut || !active()) return;
      signingOut = true;
      const current = capture();
      try {
        await send();
        if (!current()) return;
        const id = Array.from(host.crypto.getRandomValues(new Uint32Array(4))).join('-');
        let persisted = false;
        try {
          local.setItem(marker, id);
          persisted = shared() === id;
        } catch { /* Storage may be full. Retry after cleanup. */ }
        try { channel?.postMessage({ id, persisted }); } catch {}
        let viewCleared = true;
        try { revoke(id); } catch { viewCleared = false; }
        const complete = await clear();
        if (!persisted) {
          try {
            local.setItem(marker, id);
            persisted = shared() === id;
          } catch {}
        }
        return persisted && viewCleared && complete;
      } finally {
        signingOut = false;
        const pending = deferredExpiry;
        deferredExpiry = null;
        if (pending && active()) pending();
      }
    }

    return { active, capture, paired, listen, expire, logout };
  }

  function resetFields($, ui, explicit) {
    for (const id of ['edit-title', 'edit-summary', 'edit-tags','edit-slug','edit-categories',
      'find-text', 'replace-text', 'editor-find-input', 'editor-replace-input', 'metaDate', 'metaAuthors']) {
      if ($(id)) $(id).value = '';
    }
    if ($('metaCover')) $('metaCover').replaceChildren(new Option(ui("无封面"), ''));
    for (const id of ['seoCards','galleryList','replace-targets','version-list','version-diff',
      'calendar-grid','calendar-day','pinned-tabs','recycled-list']) $(id)?.replaceChildren();
    $('device-dialog').close();
    $('calendar-dialog').close();
    $('search').placeholder = ui('当前站点全文搜索');
    $('site-name').textContent = ui("当前站点");
    $('article-filter').value = 'all';
    $('search').value = '';
    if (!explicit) return;
    for (const dialog of document.querySelectorAll('dialog[open]')) dialog.close();
    for (const field of document.querySelectorAll('textarea, dialog input[type="text"], dialog input:not([type])')) {
      field.value = '';
    }
    for (const id of ['pair-code', 'article-title-inline']) if ($(id)) $(id).value = '';
    for (const id of ['outlineList','outline-list','aiTemplatePanel','aiProposal','ai-conversation',
      'preflightIssues','preflightSummary','publishStatusBanner','copy-article','new-template']) $(id)?.replaceChildren();
    for (const node of document.querySelectorAll('dialog pre, #recovery-title, #aiChatLog')) node.replaceChildren();
    $('recovery-panel').hidden = true;
  }

  // Only the desktop launcher can mint new links for this local session.
  // Translate the instruction as a whole before the generic Linux host substitutions.
  function desktopPrompt(key) {
    switch (key) {
      case '连接 Mac 工作台': return '连接本机工作台';
      case '已连接 Mac': return '已连接本机工作台';
      case '等待连接 Mac': return '等待连接本机工作台';
      case '已保存到 Mac。': return '已保存到本机。';
      case '从 Mac 菜单栏打开设备配对链接，或在这里输入配对码。':
        return '请从 RepoPress Studio 启动器打开工作台，或点击“手动连接”获取配对码。';
      case '主屏幕应用可能需要单独配对。请粘贴新的配对链接或配对码。':
        return '使用期间请保持启动器中的工作台开关开启。';
      case '此设备的会话已失效，请从 Mac 菜单栏重新配对。未提交的修改保留在本标签页。':
        return '连接已过期。请在启动器中点击“手动连接”，在本标签页重新配对。未提交的修改仍保留在这里。';
      case 'The pairing link is invalid or expired.':
      case '配对链接无效或已过期，请从 Mac 重新打开。':
        return '配对链接无效或已过期，请从启动器重新打开工作台。';
      case '未收到 Mac 的完整响应。请检查服务与网络，刷新后核对操作结果。':
        return '本机工作台未响应。请确认启动器中的开关已打开，重新连接后核对操作结果。';
      default: return key;
    }
  }

  const exported = { createSessionStore, createFence, resetFields, storageFor, desktopPrompt };
  if (typeof window !== 'undefined') window.RepoPressPairing = exported;
  if (typeof module !== 'undefined' && module.exports) module.exports = exported;
})();
