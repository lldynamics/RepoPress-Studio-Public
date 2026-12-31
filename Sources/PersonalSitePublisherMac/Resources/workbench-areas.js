'use strict';

const workbenchLanguage = document.getElementById('workbench-language');
let languagePreference = '';
try { languagePreference = localStorage.getItem('repopress.language') || ''; } catch {}
const preferredLanguage = languagePreference || navigator.language || 'zh-Hans';
document.documentElement.lang = /^zh\b/i.test(preferredLanguage) ? 'zh-Hans' : 'en';
const workbenchIsLinux = document.documentElement.dataset.workbenchHost === 'linux';
const workbenchIsNAS = workbenchIsLinux && document.documentElement.dataset.workbenchEdition === 'nas';
const workbenchSourceOnly = document.documentElement.dataset.workbenchMode === 'source-only' ||
  (workbenchIsLinux && !document.documentElement.dataset.workbenchMode);

function ui(key) {
  if (workbenchIsLinux && document.documentElement.dataset.workbenchEdition === 'desktop') key = window.RepoPressPairing.desktopPrompt(key);
  const english = document.documentElement.lang === 'en';
  const label = english && Object.hasOwn(window.RepoPressEnglish || {}, key) ? window.RepoPressEnglish[key] : key;
  if (!workbenchIsLinux) return label;
  if (workbenchIsNAS && (key === '工作台 · RepoPress Studio' || key === 'RepoPress Studio')) return 'RepoPress NAS';
  if (workbenchSourceOnly) {
    if (key === 'Markdown 正文') return ui("Markdown 源文件");
    if (key === '搜索文章、资料和订阅') return ui("搜索文章");
  }
  const terminal = () => workbenchIsNAS ? ui("NAS 容器终端") : ui("Linux 服务终端");
  return label.replaceAll('Mac menu bar', terminal)
    .replaceAll('Mac 菜单栏', terminal)
    .replace(/\bMac\b/g, workbenchIsNAS ? 'NAS' : 'Linux');
}

// Use only on the authored HTML shell, before any workspace content is inserted.
function localizeWorkbenchShell(root) {
  if (document.documentElement.lang !== 'en' && !workbenchIsLinux) return;
  const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
  while (walker.nextNode()) {
    const text = walker.currentNode;
    text.data = text.data.replace(/\S[\s\S]*\S|\S/, value => ui(value));
  }
  for (const node of root.querySelectorAll('[aria-label],[title],[placeholder]')) {
    for (const key of ['aria-label','title','placeholder']) {
      if (node.hasAttribute(key)) node.setAttribute(key,ui(node.getAttribute(key)));
    }
  }
}
localizeWorkbenchShell(document);
workbenchLanguage.value = languagePreference;
workbenchLanguage.onchange = () => {
  try { localStorage.setItem('repopress.language',workbenchLanguage.value); } catch { return; }
  location.reload();
};

window.RepoPressAreas = (() => {
  const mounts = new Map();
  let activeController = null;

  window.workbenchAreas = {
    select(name, options) {
      return activeController ? activeController.select(name, options) : Promise.resolve(null);
    },
    refreshAreas(options) {
      return activeController ? activeController.refreshAreas(options) : Promise.resolve(null);
    },
    get localDraftCount() {
      return activeController ? activeController.localDraftCount : null;
    },
    available: name => activeController ? activeController.available(name) : name === 'writing',
      get writing() {
      return activeController ? activeController.writing : true;
    },
    get dirty() {
      return activeController ? activeController.dirty : false;
    }
  };

  function register(name, mount) {
    mounts.set(name, mount);
  }

  const capturePairing = () => window.RepoPressPairingFence?.capture() ?? (() => true);
  function connect({ api, notice, canNavigate, onWriting, onLeaveWriting, onSessionStatus, readState, saveState, openWriting, hasEdits, recoveryScope }) {
    const workspace = document.getElementById('workspace');
    const panel = document.getElementById('area-panel');
    const recovery = document.getElementById('area-recovery');
    const buttons = [...workspace.querySelectorAll('.rail button[data-area]')];
    let active = 'writing';
    let enabled = new Set(['writing']);
    let generation = 0;
    let dirty = false;
    let localDraftCount = null;
    let lastIncludeLocal = false;
    let refreshEpoch = 0;

    const checkpointPrefix = 'repopress.area-recovery.';
    const memoryCheckpoints = new Map();
    let leaveCallbacks = [], beforeLeave, editDialog;
    let protectedRecovery = false;

    function clearRecovery() {
      memoryCheckpoints.clear();
      try {
        for (const key of Object.keys(sessionStorage)) {
          if (key.startsWith(checkpointPrefix)) sessionStorage.removeItem(key);
        }
      } catch { /* A blocked storage adapter has no accessible browser copies. */ }
    }

    function readCheckpoint(key) {
      if (!key) return null;
      if (memoryCheckpoints.has(key)) return memoryCheckpoints.get(key);
      try { return JSON.parse(sessionStorage.getItem(key)); } catch { return null; }
    }

    function saveCheckpoint(key, value) {
      if (!key) return false;
      try {
        if (value === null) sessionStorage.removeItem(key);
        else sessionStorage.setItem(key, JSON.stringify(value));
        memoryCheckpoints.delete(key);
        return true;
      } catch {
        memoryCheckpoints.set(key, value);
        return false;
      }
    }

    async function confirmEdits({ title, save, discard }, isCurrent) {
      if (editDialog || !isCurrent()) return false;
      const dialog = document.createElement('dialog');
      const heading = document.createElement('h3');
      const actions = document.createElement('div');
      heading.textContent = title;
      dialog.setAttribute('aria-label', title);
      actions.className = 'area-actions';
      for (const [value, label] of [['stay',ui("继续编辑")], ['save',ui("保存并离开")], ['discard',ui("放弃修改")]]) {
        const button = document.createElement('button');
        button.type = 'button';
        button.textContent = label;
        button.onclick = () => dialog.close(value);
        actions.append(button);
      }
      dialog.append(heading, actions);
      document.body.append(dialog);
      editDialog = dialog;
      try {
        const choice = await new Promise(resolve => {
          dialog.onclose = () => resolve(dialog.returnValue);
          dialog.showModal();
        });
        dialog.remove();
        if (!isCurrent()) return false;
        if (choice === 'save') await save();
        else if (choice === 'discard') discard();
        else return false;
        return isCurrent();
      } catch (error) {
        if (isCurrent()) notice(error.message);
        return false;
      } finally {
        dialog.remove();
        if (editDialog === dialog) editDialog = null;
      }
    }

    function runLeaveCallbacks() {
      const callbacks = leaveCallbacks;
      leaveCallbacks = [];
      for (const fn of callbacks) {
        try { fn(); } catch {}
      }
    }

    function resetMount() {
      runLeaveCallbacks();
      editDialog?.close();
      editDialog = null;
      beforeLeave = null;
      protectedRecovery = false;
    }

    function recordPosition() {
      if (active === 'writing') return;
      saveState(active, 'scroll', {panel:panel.scrollTop, page:window.scrollY});
    }
    function render() {
      document.body.dataset.area = active;
      panel.hidden = active === 'writing';
      for (const button of buttons) {
        button.hidden = !enabled.has(button.dataset.area);
        if (button.dataset.area === active) button.setAttribute('aria-current', 'page');
        else button.removeAttribute('aria-current');
      }
    }

    function leaveAllowed() {
      if (beforeLeave) return beforeLeave();
      return !dirty || window.confirm(ui("当前工作区的修改尚未保存，仍要离开吗？"));
    }

    function recoverEdits() {
      if (!dirty || protectedRecovery) return;
      const fields = panel.querySelectorAll('.area-detail textarea:not([readonly]),.area-detail input:not([type]),.area-detail input[type=text]');
      const values = [...fields].filter(field => !field.readOnly && field.value).map(field => field.value);
      if (values.length) {
        recovery.querySelector('textarea').value = values.join('\n\n');
        recovery.hidden = false;
        recovery.open = true;
      }
    }

    function reset(explicit = false) {
      if (explicit) {
        clearRecovery();
        recovery.querySelector('textarea').value = '';
        recovery.hidden = true;
        recovery.open = false;
      } else recoverEdits();
      resetMount();
      generation++;
      refreshEpoch++;
      active = 'writing';
      dirty = false;
      localDraftCount = null;
      lastIncludeLocal = false;
      enabled = new Set(['writing']);
      panel.replaceChildren();
      render();
    }

    async function select(name, { refresh = true, documentID = null, section = null } = {}) {
      if (!enabled.has(name) || !canNavigate()) return;
      if (name === active && !documentID && !section) {
        if (name === 'writing') onWriting?.(false);
        return;
      }
      const paired = capturePairing();
      if (!await leaveAllowed() || !paired()) return;
      if (active === 'writing') onLeaveWriting();
      recordPosition();
      resetMount();
      const current = ++generation;
      active = name;
      dirty = false;
      panel.replaceChildren();
      notice();
      render();
      if (name === 'writing') {
        if (refresh) await onWriting?.(true);
        return;
      }
      const root = document.createElement('section');
      const back = document.createElement('button');
      back.type = 'button';
      back.className = 'area-back';
      back.textContent = ui("‹ 返回列表");
      back.hidden = true;
      back.addEventListener('click', async () => {
        if (beforeLeave && !await beforeLeave()) return;
        root.classList.remove('showing-detail');
        back.hidden = true;
        const target = root.querySelector('[aria-current=page], [aria-pressed=true], .area-list button, .area-toolbar button');
        if (target) target.focus();
      });
      const label = buttons.find(button => button.dataset.area === name).textContent.trim();
      root.setAttribute('aria-label', label);
      root.className = 'area-content';
      panel.append(back, root);
      const scope = recoveryScope?.();
      const isCurrent = () => paired() && current === generation && (!scope || scope === recoveryScope?.());
      const checkpointKey = key => scope && isCurrent() ? checkpointPrefix + JSON.stringify([scope, name, key]) : null;
      const context = {
        root, isCurrent, openWriting, hasEdits, documentID, section,
        beforeLeave(fn) { if (isCurrent()) beforeLeave = fn; },
        confirmEdits(options) { return confirmEdits(options, isCurrent); },
        protectRecovery() { if (isCurrent()) protectedRecovery = true; },
        readCheckpoint: key => readCheckpoint(checkpointKey(key)),
        saveCheckpoint: (key, value) => saveCheckpoint(checkpointKey(key), value),
        read: key => readState(name, key),
        save(key, value) { if (isCurrent()) saveState(name, key, value); },
        onLeave(fn) { if (isCurrent() && typeof fn === 'function') leaveCallbacks.push(fn); },
        notice(message) { if (isCurrent()) notice(message); },
        setDirty(value) { if (isCurrent()) dirty = Boolean(value); },
        showDetail() {
          if (!isCurrent()) return;
          root.classList.add('showing-detail');
          back.hidden = false;
          if (window.matchMedia('(max-width: 650px)').matches) back.scrollIntoView({ block: 'nearest' });
        },
        async api(path, payload) {
          if (!isCurrent()) throw new Error(ui("工作区已切换。"));
          try {
            const result = await api(path, payload);
            if (!isCurrent()) throw new Error(ui("工作区已切换。"));
            return result;
          } catch (error) {
            if (error.status === 403 && isCurrent()) {
              try {
                const permissions = await api('areas');
                if (isCurrent()) {
                  setAvailable(permissions.areas);
                  notice(error.message);
                }
              } catch (statusError) { if (isCurrent()) notice(statusError.message); }
            }
            throw error;
          } finally {
            if (isCurrent()) onSessionStatus();
          }
        }
      };
      try {
        const position = context.read('scroll');
        await mounts.get(name)(context);
        if (position && !documentID && !section && isCurrent()) {
          panel.scrollTop = position.panel;
          window.scrollTo(0, position.page);
        }
      } catch (error) {
        if (!isCurrent()) return;
        notice(error.message);
        const retry = document.createElement('button');
        retry.type = 'button';
        retry.textContent = ui("重新打开");
        retry.addEventListener('click', async () => {
          if (!await leaveAllowed()) return;
          dirty = false;
          active = 'writing';
          select(name, {documentID, section});
        });
        root.append(retry);
      }
    }

    function setAvailable(names) {
      const next = new Set(['writing', ...(Array.isArray(names) ? names.filter(name => mounts.has(name)) : [])]);
      if (!next.has(active)) {
        recoverEdits();
        resetMount();
        generation++;
        active = 'writing';
        dirty = false;
        panel.replaceChildren();
      }
      enabled = next;
      render();
    }

    for (const button of buttons) button.addEventListener('click', () => select(button.dataset.area));
    recovery.querySelector('button').addEventListener('click', () => {
      recovery.querySelector('textarea').value = '';
      recovery.hidden = true;
    });
    function checkpointReader() {
      if (window.RepoPressPairingFence?.active() === false) return;
      saveState('workspace', 'reader', active === 'reading' || active === 'library' ? active : null);
      recordPosition();
    }
    window.addEventListener('pagehide', checkpointReader);
    document.addEventListener('visibilitychange', () => {
      if (document.visibilityState === 'hidden') checkpointReader();
    });
    function restoreReader() {
      const name = readState('workspace', 'reader');
      if (name === 'reading' || name === 'library') return select(name);
    }
    async function refreshAreas(options) {
      const opts = typeof options === 'boolean' ? { includeLocal: options } : (options || {});
      if (Object.hasOwn(opts, 'includeLocal')) {
        lastIncludeLocal = Boolean(opts.includeLocal);
      }
      const includeLocal = Object.hasOwn(opts, 'includeLocal') ? Boolean(opts.includeLocal) : lastIncludeLocal;
      const epoch = ++refreshEpoch;
      const result = await api('areas', includeLocal ? { includeLocal: true } : {});
      if (epoch !== refreshEpoch) return result;
      if (Array.isArray(result?.areas)) {
        setAvailable(result.areas);
      }
      if (typeof result?.localDraftCount === 'number') {
        localDraftCount = result.localDraftCount;
      } else if (!includeLocal) {
        localDraftCount = null;
      }
      onSessionStatus?.();
      return result;
    }

    function handleSSE(event) {
      const name = event?.detail?.event ?? event?.detail?.type;
      if (name !== 'site-changed' && name !== 'drafts-changed') return;
      if (!canNavigate()) return;
      const includeLocal = name === 'drafts-changed' ? true : lastIncludeLocal;
      refreshAreas({ includeLocal }).catch(() => {});
    }
    window.addEventListener('workbench:sse', handleSSE);

    render();
    const controller = {
      select, reset, setAvailable, refreshAreas, leaveAllowed, restoreReader, clearRecovery,
      available: name => enabled.has(name),
      get writing() { return active === 'writing'; },
      get dirty() { return dirty; },
      get localDraftCount() { return localDraftCount; }
    };
    activeController = controller;
    return controller;
  }

  function imageUploadName(file, allowSVG = false) {
    const suffix = { 'image/jpeg':'jpg', 'image/png':'png', 'image/webp':'webp',
      'image/heic':'heic', 'image/heif':'heif', 'image/svg+xml':'svg' }[file.type];
    const name = file.name || (suffix ? 'pasted-image.' + suffix : '');
    if (file.size > 6 * 1024 * 1024) return '';
    return /\.(png|jpe?g|webp|heic|heif)$/i.test(name) || (allowSVG && /\.svg$/i.test(name)) ? name : '';
  }

  function fileToBase64(blob) {
    return new Promise((resolve, reject) => {
      const reader = new FileReader();
      reader.onload = () => resolve(String(reader.result || '').split(',')[1] || '');
      reader.onerror = () => reject(new Error(ui("无法读取所选图片。")));
      reader.readAsDataURL(blob);
    });
  }

  async function decodeImageForCanvas(file) {
    if (typeof createImageBitmap === 'function') {
      try {
        const bitmap = await createImageBitmap(file);
        return { source: bitmap, width: bitmap.width, height: bitmap.height, cleanup: () => bitmap.close?.() };
      } catch {}
    }
    if (typeof Image === 'function' && typeof URL?.createObjectURL === 'function') {
      const objectURL = URL.createObjectURL(file);
      try {
        const img = await new Promise((resolve, reject) => {
          const el = new Image();
          el.onload = () => resolve(el);
          el.onerror = () => reject(new Error('decode failed'));
          el.src = objectURL;
        });
        return { source: img, width: img.naturalWidth || img.width, height: img.naturalHeight || img.height, cleanup: () => URL.revokeObjectURL(objectURL) };
      } catch {
        URL.revokeObjectURL(objectURL);
      }
    }
    return null;
  }

  async function prepareImageUpload(file, { maxBytes = 6 * 1024 * 1024, allowSVG = false, convertHEIC = false, maxDimension = 2800 } = {}) {
    if (!file) return null;
    const suffix = {
      'image/jpeg': 'jpg', 'image/png': 'png', 'image/webp': 'webp',
      'image/heic': 'heic', 'image/heif': 'heif', 'image/svg+xml': 'svg'
    }[file.type];
    const rawName = file.name || (suffix ? 'pasted-image.' + suffix : '');
    const isSVG = /\.svg$/i.test(rawName) || file.type === 'image/svg+xml';
    if (isSVG) {
      if (!allowSVG || file.size > maxBytes) return null;
      return { file, name: rawName || 'image.svg', mimeType: 'image/svg+xml', compressed: false, originalSize: file.size, size: file.size };
    }
    const isRaster = /\.(png|jpe?g|webp|heic|heif)$/i.test(rawName) || /^image\/(png|jpeg|webp|heic|heif)$/i.test(file.type || '');
    if (!isRaster) return null;
    const isHEIC = /\.(heic|heif)$/i.test(rawName) || /^image\/hei[cf]$/i.test(file.type || '');
    if (file.size <= maxBytes && !(convertHEIC && isHEIC)) {
      return { file, name: rawName, mimeType: file.type || 'image/jpeg', compressed: false, originalSize: file.size, size: file.size };
    }
    // Client-side resize & JPEG compression fallback for oversized mobile photos or HEIC->JPEG for AI
    if (typeof document === 'undefined') return null;
    const decoded = await decodeImageForCanvas(file);
    if (!decoded || !decoded.width || !decoded.height) return null;
    try {
      let scale = Math.min(1, maxDimension / Math.max(decoded.width, decoded.height));
      const canvas = document.createElement('canvas');
      const ctx = canvas.getContext('2d');
      if (!ctx) return null;
      const toBlob = quality => new Promise(resolve => canvas.toBlob(resolve, 'image/jpeg', quality));
      for (let attempt = 0; attempt < 4; attempt += 1) {
        canvas.width = Math.max(1, Math.round(decoded.width * scale));
        canvas.height = Math.max(1, Math.round(decoded.height * scale));
        ctx.clearRect(0, 0, canvas.width, canvas.height);
        ctx.drawImage(decoded.source, 0, 0, canvas.width, canvas.height);
        for (const quality of [0.88, 0.78, 0.68, 0.56, 0.45]) {
          const blob = await toBlob(quality);
          if (blob && blob.size > 0 && blob.size <= maxBytes) {
            const baseName = (rawName || 'photo').replace(/\.[a-z0-9]+$/i, '');
            return {
              file: blob,
              name: baseName + '.jpg',
              mimeType: 'image/jpeg',
              compressed: true,
              originalSize: file.size,
              size: blob.size
            };
          }
        }
        scale *= 0.72;
      }
      return null;
    } finally {
      decoded.cleanup();
    }
  }

  function createOfflineReaderStore({ storage, indexedDBImpl } = {}) {
    if (storage === undefined) try { storage = globalThis.localStorage; } catch {}
    if (indexedDBImpl === undefined) try { indexedDBImpl = globalThis.indexedDB; } catch {}
    const DB_NAME = 'repopress-offline-reader-v1';
    const STORE_NAME = 'docs';
    const QUEUE_KEY = 'repopress.offline.readingActions';
    const MAX_DOCS = 80;
    const memoryDocs = new Map();
    let dbPromise = null;

    function openDB() {
      if (!indexedDBImpl) return Promise.resolve(null);
      if (dbPromise) return dbPromise;
      dbPromise = new Promise(resolve => {
        try {
          const req = indexedDBImpl.open(DB_NAME, 1);
          req.onupgradeneeded = () => {
            const db = req.result;
            if (!db.objectStoreNames.contains(STORE_NAME)) {
              db.createObjectStore(STORE_NAME, { keyPath: 'key' });
            }
          };
          req.onsuccess = () => resolve(req.result);
          req.onblocked = req.onerror = () => resolve(null);
        } catch {
          resolve(null);
        }
      });
      return dbPromise;
    }

    function sanitizeDoc(area, doc) {
      if (!doc || typeof doc !== 'object' || !doc.id) return null;
      return {
        key: area + ':' + doc.id,
        area,
        id: String(doc.id),
        title: String(doc.title || '').slice(0, 400),
        summary: String(doc.summary || '').slice(0, 2000),
        body: String(doc.body || '').slice(0, 400_000),
        html: typeof doc.html === 'string' ? doc.html.slice(0, 400_000) : '',
        author: String(doc.author || ''),
        feedID: String(doc.feedID || ''),
        feedTitle: String(doc.feedTitle || ''),
        folderID: String(doc.folderID || ''),
        folderPath: String(doc.folderPath || ''),
        kind: String(doc.kind || ''),
        date: String(doc.date || doc.publishedAt || ''),
        publishedAt: String(doc.publishedAt || doc.date || ''),
        updatedAt: String(doc.updatedAt || ''),
        tags: Array.isArray(doc.tags) ? doc.tags.slice(0, 32).map(String) : [],
        read: Boolean(doc.read),
        starred: Boolean(doc.starred),
        url: typeof doc.url === 'string' ? doc.url : '',
        audio: Array.isArray(doc.audio) ? doc.audio.slice(0, 4).map(String) : [],
        annotations: Array.isArray(doc.annotations) ? doc.annotations.slice(0, 100) : [],
        cachedAt: Date.now(),
        offlineCached: true
      };
    }

    async function read(key) {
      const current = capturePairing(), empty = key ? null : [];
      if (!current()) return empty;
      const fallback = () => key ? memoryDocs.get(key) || null : [...memoryDocs.values()];
      const db = await openDB();
      if (!current()) return empty;
      if (!db) return fallback();
      const result = await new Promise(resolve => {
        try {
          const store = db.transaction(STORE_NAME, 'readonly').objectStore(STORE_NAME);
          const req = key ? store.get(key) : store.getAll();
          req.onsuccess = () => resolve(req.result ?? fallback());
          req.onerror = () => resolve(fallback());
        } catch { resolve(fallback()); }
      });
      return current() ? result : empty;
    }

    function mutate(db, apply, strict = false) {
      return new Promise((resolve, reject) => {
        try {
          const tx = db.transaction(STORE_NAME, 'readwrite');
          tx.oncomplete = () => resolve();
          tx.onabort = tx.onerror = strict ? reject : resolve;
          apply(tx.objectStore(STORE_NAME));
        } catch (error) { if (strict) reject(error); else resolve(); }
      });
    }

    async function put(area, doc) {
      const current = capturePairing(), entry = sanitizeDoc(area, doc);
      if (!entry || !current()) return null;
      memoryDocs.set(entry.key, entry);
      const db = await openDB();
      if (!current()) return null;
      if (db) await mutate(db, store => store.put(entry));
      if (!current()) return null;
      const all = await read();
      if (!current()) return null;
      if (all.length > MAX_DOCS) {
        all.sort((a, b) => (a.cachedAt || 0) - (b.cachedAt || 0));
        const evict = all.slice(0, all.length - MAX_DOCS);
        for (const item of evict) memoryDocs.delete(item.key);
        if (db) await mutate(db, store => { for (const item of evict) store.delete(item.key); });
      }
      return current() ? entry : null;
    }

    const get = (area, id) => read(area + ':' + id);
    async function list(area, { query = '' } = {}) {
      const q = String(query || '').trim().toLowerCase();
      const all = await read();
      return all
        .filter(item => item && item.area === area && (!q ||
          (item.title || '').toLowerCase().includes(q) ||
          (item.summary || '').toLowerCase().includes(q) ||
          (item.body || '').toLowerCase().includes(q)))
        .sort((a, b) => (b.cachedAt || 0) - (a.cachedAt || 0));
    }

    async function count(area) {
      const items = await list(area);
      return items.length;
    }

    async function clearArea(area, strict = false) {
      const current = capturePairing();
      for (const [k, v] of memoryDocs) if (!area || v.area === area) memoryDocs.delete(k);
      const db = await openDB();
      if (strict && indexedDBImpl && !db) throw new Error("Reader storage unavailable");
      if (!db) return;
      const all = area ? await read() : [];
      if (!strict && !current()) return;
      await mutate(db, store => {
        if (!area) store.clear();
        else for (const item of all) if (item.area === area) store.delete(item.key);
      }, strict);
    }
    function readQueue() {
      if (window.RepoPressPairingFence?.active() === false) return [];
      try {
        const raw = storage?.getItem(QUEUE_KEY);
        const parsed = raw ? JSON.parse(raw) : [];
        return Array.isArray(parsed) ? parsed : [];
      } catch { return []; }
    }

    function writeQueue(items) {
      try {
        if (!storage) return;
        if (!items.length) storage.removeItem(QUEUE_KEY);
        else storage.setItem(QUEUE_KEY, JSON.stringify(items.slice(-200)));
      } catch {}
    }

    async function queueReadingState(id, patch) {
      const current = capturePairing();
      if (!current()) return null;
      const listNow = readQueue().filter(x => x && x.id !== id);
      const prev = readQueue().find(x => x && x.id === id) || {};
      const merged = {
        id: String(id),
        ...(typeof patch.read === 'boolean' ? { read: patch.read } : (typeof prev.read === 'boolean' ? { read: prev.read } : {})),
        ...(typeof patch.starred === 'boolean' ? { starred: patch.starred } : (typeof prev.starred === 'boolean' ? { starred: prev.starred } : {})),
        queuedAt: Date.now()
      };
      listNow.push(merged);
      writeQueue(listNow);
      const cached = await get('reading', id);
      if (cached && current()) {
        if (typeof merged.read === 'boolean') cached.read = merged.read;
        if (typeof merged.starred === 'boolean') cached.starred = merged.starred;
        await put('reading', cached);
      }
      return merged;
    }

    let flushing;
    async function flushReadingStates(applyFn) {
      if (flushing) return flushing;
      const current = capturePairing();
      flushing = (async () => {
        const pending = readQueue();
        let flushed = 0;
        for (const item of pending) {
          if (!current()) break;
          if (!readQueue().some(x => x.id === item.id && x.queuedAt === item.queuedAt)) continue;
          try {
            await applyFn({
              id: item.id,
              ...(typeof item.read === 'boolean' ? { read: item.read } : {}),
              ...(typeof item.starred === 'boolean' ? { starred: item.starred } : {})
            });
            if (!current()) break;
            writeQueue(readQueue().filter(x => x.id !== item.id || JSON.stringify(x) !== JSON.stringify(item)));
            flushed++;
          } catch { /* Keep rejected changes available for retry. */ }
        }
        return { flushed, remaining: readQueue().length };
      })();
      try { return await flushing; } finally { flushing = null; }
    }

    async function clearAll() {
      writeQueue([]);
      await clearArea('', true);
    }

    return { put, get, list, count, clearArea, clearAll, forget: () => memoryDocs.clear(), queueReadingState, pendingReadingStates: readQueue, flushReadingStates };
  }

  const offlineReader = createOfflineReaderStore();
  if (typeof window !== 'undefined' && typeof window.addEventListener === 'function') {
    window.addEventListener('workbench-disconnect', event => {
      if (event?.detail?.explicit) offlineReader.forget();
      else void offlineReader.clearArea('');
    });
  }

  return {
    imageUploadName, prepareImageUpload, fileToBase64, decodeImageForCanvas,
    offlineReader, createOfflineReaderStore,
    register, connect, refreshAreas: options => window.workbenchAreas.refreshAreas(options)
  };
})();
