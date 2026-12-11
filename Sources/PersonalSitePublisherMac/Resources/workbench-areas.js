'use strict';

const workbenchLanguage = document.getElementById('workbench-language');
let languagePreference = '';
try { languagePreference = localStorage.getItem('repopress.language') || ''; } catch {}
const preferredLanguage = languagePreference || navigator.language || 'zh-Hans';
document.documentElement.lang = /^zh\b/i.test(preferredLanguage) ? 'zh-Hans' : 'en';
const workbenchHost = document.documentElement.dataset.workbenchHost || 'mac';
const workbenchIsLinux = workbenchHost === 'linux';
const workbenchIsNAS = workbenchIsLinux && document.documentElement.dataset.workbenchEdition === 'nas';
const workbenchSourceOnly = document.documentElement.dataset.workbenchMode === 'source-only' ||
  (workbenchIsLinux && !document.documentElement.dataset.workbenchMode);

function ui(key) {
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
    .replaceAll('Mac 菜单栏', terminal).replaceAll('Mac', workbenchIsNAS ? 'NAS' : 'Linux');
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
    let leaving, beforeLeave, editDialog;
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

    function resetMount() {
      editDialog?.close();
      editDialog = null;
      leaving = beforeLeave = null;
      protectedRecovery = false;
    }

    function recordPosition() {
      if (active === 'writing') return;
      leaving?.();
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

    function reset() {
      recoverEdits();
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
      if (!await leaveAllowed()) return;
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
      const isCurrent = () => current === generation && (!scope || scope === recoveryScope?.());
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
        onLeave(fn) { if (isCurrent()) leaving = fn; },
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
  return { imageUploadName, register, connect, refreshAreas: options => window.workbenchAreas.refreshAreas(options) };
})();
