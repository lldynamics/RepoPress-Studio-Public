'use strict';

(() => {
  const $ = id => document.getElementById(id);
  const sessionPrefix = workbenchSourceOnly ? 'repopress.standalone.' : 'repopress.';
  const recoveryPrefix = sessionPrefix + 'recovery.';
  const recoveryKey = id => recoveryPrefix + id;
  const scopedRecoveryKey = (id, site) => site ? recoveryKey(id) + '.' + site : recoveryKey(id);
  const tokenKey = sessionPrefix + 'session';
  const activeKey = sessionPrefix + 'article';
  const activeSiteKey = sessionPrefix + 'article-site';
  const scopedActiveKey = site => site ? activeKey + '.' + site : activeKey;
  const Core = window.RepoPressCore;
  const UI = window.RepoPressUI;
  const Transport = window.RepoPressTransport;
  const Recovery = window.RepoPressRecovery;
  const Publish = window.RepoPressPublish;
  const Search = window.RepoPressSearch;
  const sessionStore = Core.createSessionStore();
  const { stored, remember, failedWrites, memory } = sessionStore;
  const RepoPressWorkbenchStash = Core.createStash();
  window.RepoPressWorkbenchStash = RepoPressWorkbenchStash;

  function safePreview(html, image, link) {
    if (typeof window.RepoPressWriting?.safePreview === 'function') {
      const imgFn = typeof image === 'function' ? image : node => document.createTextNode(node.getAttribute('alt') || '');
      const linkFn = typeof link === 'function' ? link : node => document.createTextNode(node.textContent || '');
      return window.RepoPressWriting.safePreview(html, imgFn, linkFn);
    }
    return Core.fallbackSafePreview(html, image, link);
  }
  if (window.RepoPressWriting && typeof window.RepoPressWriting.safePreview !== 'function') {
    window.RepoPressWriting.safePreview = safePreview;
  }

  const deviceSession = 'remembered-device';
  let token = stored(tokenKey);
  let canRemember = false;
  const plainHTTP = location.protocol === 'http:';
  const deviceKeyName = sessionPrefix + 'rememberedBrowser';
  const deviceNameKey = sessionPrefix + 'deviceName';
  let deviceProfile = null;
  function deviceKey() {
    try { return localStorage.getItem(deviceKeyName); } catch { return null; }
  }
  function savedDeviceName() {
    try { return localStorage.getItem(deviceNameKey) || ''; } catch { return ''; }
  }
  function updateDeviceProfile(profile) {
    if (!/^[0-9A-F]{8}$/.test(profile?.id) || typeof profile.name !== 'string') return;
    deviceProfile = profile;
    if (savedDeviceName() === profile.name) return;
    try {
      if (profile.name) localStorage.setItem(deviceNameKey, profile.name);
      else localStorage.removeItem(deviceNameKey);
    } catch {}
  }
  let pendingPairCode = null;
  let articles = [];
  let article = null;
  let articleSiteID = '';
  let currentIsLocalDraft = false;
  let currentSiteID = '';
  let areaRecoveryScope = null;
  let writingListRequest = 0;
  let needsWritingSiteRefresh = false;
  let refreshingWritingSite = false;
  let conflict = null;
  let busy = false;
  let saveBusy = false;
  let aiBusy = false;
  let composing = false;
  let online = false;
  let reviewBeforeSave = false;
  let recoveredForManualSave = false;
  let savingArticle = false;
  let checkingForeground = false;
  let hasAreaList = false;
  let checkingAreas = false;
  let capabilities = null;
  let editorCapabilities = null;
  const cap = name => !capabilities || capabilities[name] !== false;
  const isSourceOnlyEditor = () => Boolean(workbenchSourceOnly || article?.sourceOnly);
  let initialWorkspacePending = false;
  let autosaveTimer = null;
  let activeInspectorTab = 'info';
  const expanded = window.matchMedia('(min-width: 1244px)');
  const narrow = window.matchMedia('(max-width: 959px)');
  const splitViewport = window.matchMedia('(min-width: 900px), (min-width: 651px) and (min-height: 500px)');
  const splitPreviewKey = 'repopress.splitPreview';
  let splitPreviewRequested = false;
  try { splitPreviewRequested = localStorage.getItem(splitPreviewKey) === '1'; } catch {}
  const taskFeed = [];
  let inspectorRequested = expanded.matches;
  let splitInspectorMode = 'auto';
  let measuredBody;
  let lineStarts = [0];
  const articleHistories = new Map();
  let editHistory = null;
  let beforeSelection = null;

  const writing = window.RepoPressWriting.connect({
    api, articles: () => articles, reveal: revealEditorPanel, refreshStatus: renderControls,
    getDocument: () => ({ id: article.id, version: article.version, body: $('body').value, localDraft: currentIsLocalDraft, attachments: article.attachments })
  });
  const areas = window.RepoPressAreas.connect({
    onLeaveWriting: () => { $('workspace').classList.remove('focused-writing', 'split-editing'); $('focus-writing').setAttribute('aria-pressed','false'); clearPreview(); writing.closeOutline(); },
    api, notice, onWriting: returning => (returning ? returnToWriting() : showList()),
    canNavigate: () => Boolean(token) && !busy && !saveBusy && !composing,
    recoveryScope: () => token ? areaRecoveryScope : null,
    readState(area, key) {
      try { return JSON.parse(stored(pinKey + '.' + area + '.' + key)); } catch { return null; }
    },
    saveState(area, key, value) {
      remember(pinKey + '.' + area + '.' + key, value == null ? null : JSON.stringify(value));
    },
    hasEdits: id => Boolean(readStash(id) || (article?.id === id && changed())),
    async openWriting(id, line, reviewPublish = false) {
      await areas.select('writing', { refresh: false });
      if (areas.writing) await perform(async () => {
        await list();
        await openArticle(id);
        if (Number.isInteger(line) && line > 0) {
          const field = $('body'), rows = field.value.split('\n');
          const offset = rows.slice(0,line - 1).reduce((sum,row)=>sum+row.length+1,0);
          field.focus(); field.setSelectionRange(offset,offset + (rows[line-1]?.length || 0));
        }
        if (reviewPublish && article?.id === id && !changed() && !conflict &&
            !currentIsLocalDraft && !article.siteDraft) {
          await preparePublish();
        }
      });
    },
    onSessionStatus: renderControls
  });

  function bodySelection() {
    const field = $('body');
    return [field.selectionStart, field.selectionEnd, field.selectionDirection];
  }

  function openHistory(id, text) {
    let history = articleHistories.get(id);
    if (!history || history.text !== text) history = { text, undo: [], redo: [], typedAt: 0 };
    history.typedAt = 0;
    articleHistories.delete(id);
    articleHistories.set(id, history);
    if (articleHistories.size > 6) articleHistories.delete(articleHistories.keys().next().value);
    editHistory = history;
    beforeSelection = null;
  }

  function recordBodyEdit(inputType, selection) {
    const history = editHistory;
    if (!history) return;
    const previous = history.text;
    const current = $('body').value;
    if (current === previous) return;
    let start = 0;
    const prefixLimit = Math.min(previous.length, current.length, selection?.[0] ?? Infinity);
    while (start < prefixLimit && previous.charCodeAt(start) === current.charCodeAt(start)) start++;
    let oldEnd = previous.length;
    let newEnd = current.length;
    while (oldEnd > start && newEnd > start && previous.charCodeAt(oldEnd - 1) === current.charCodeAt(newEnd - 1)) {
      oldEnd--;
      newEnd--;
    }
    const step = {
      start, removed: previous.slice(start, oldEnd), added: current.slice(start, newEnd),
      before: selection || [start, oldEnd, 'none'], after: bodySelection()
    };
    const last = history.undo[history.undo.length - 1];
    const now = performance.now();
    const typing = inputType === 'insertText' && !step.removed && !step.added.includes('\n');
    if (typing && history.typedAt && now - history.typedAt < 800 && last &&
        last.start + last.added.length === start && !last.removed) {
      last.added += step.added;
      last.after = step.after;
    } else {
      history.undo.push(step);
    }
    history.typedAt = typing ? now : 0;
    history.redo.length = 0;
    history.text = current;
    let units = history.undo.reduce((sum, item) => sum + item.added.length + item.removed.length, 0);
    while (history.undo.length > 100 || (units > 2 * 1024 * 1024 && history.undo.length > 1)) {
      const dropped = history.undo.shift();
      units -= dropped.added.length + dropped.removed.length;
    }
  }

  function replayEdit(redo) {
    if (!article || !editHistory || composing || busy) return;
    const field = $('body');
    const source = redo ? editHistory.redo : editHistory.undo;
    if (!source.length || field.value !== editHistory.text) return;
    const step = source.pop();
    const removed = redo ? step.removed : step.added;
    const inserted = redo ? step.added : step.removed;
    field.setRangeText(inserted, step.start, step.start + removed.length);
    field.focus({ preventScroll: true });
    field.setSelectionRange(...(redo ? step.after : step.before));
    (redo ? editHistory.undo : editHistory.redo).push(step);
    editHistory.typedAt = 0;
    editHistory.text = field.value;
    beforeSelection = null;
    editorChanged();
  }

  function switchInspectorTab(tab, focusTab = false) {
    const valid = inspectorTabAvailable(tab) ? tab : 'info';
    activeInspectorTab = valid;
    const tabs = $('inspectorTabs');
    if (tabs) {
      for (const btn of tabs.querySelectorAll('[data-inspector-tab]')) {
        const isCurrent = btn.dataset.inspectorTab === valid;
        btn.classList.toggle('active', isCurrent);
        btn.setAttribute('aria-selected', String(isCurrent));
        btn.tabIndex = isCurrent ? 0 : -1;
        if (isCurrent && focusTab) btn.focus();
      }
    }
    $('inspectorPanelInfo')?.classList.toggle('hidden', valid !== 'info');
    $('inspectorPanelAI')?.classList.toggle('hidden', valid !== 'ai');
    $('inspectorPanelPreflight')?.classList.toggle('hidden', valid !== 'preflight');
    if (valid === 'preflight' && token && !$('inspector').hidden) {
      void refreshPreflightAndStatus();
    }
  }

  function inspectorTabAvailable(tab) {
    if (tab === 'info') return true;
    if (workbenchSourceOnly) return false;
    if (tab === 'ai') return cap('ai') || capabilities?.aiModuleEnabled === true;
    return tab === 'preflight' && (cap('preflight') || cap('singlePublish') || cap('buildCheck'));
  }

  function openInspectorTab(tab) {
    if (!article || !inspectorTabAvailable(tab)) return;
    $('workspace').classList.remove('focused-writing');
    $('focus-writing').setAttribute('aria-pressed', 'false');
    inspectorRequested = true;
    if ($('workspace').classList.contains('split-editing')) splitInspectorMode = 'open';
    if (narrow.matches) $('workspace').classList.add('editing');
    renderInspector();
    switchInspectorTab(tab, !expanded.matches);
  }

  function syncSplitPreviewUI() {
    const canSplit = Boolean(!workbenchSourceOnly && cap('preview') && token && article && areas.writing && splitViewport.matches);
    const active = Boolean(splitPreviewRequested && canSplit && !conflict);
    if (!active) splitInspectorMode = 'auto';
    $('workspace').classList.toggle('split-editing', active);
    const btn = $('split-preview');
    if (btn) {
      const stacked = innerWidth < 900 && splitViewport.matches;
      const label = stacked ? ui("上下对照") : ui("并排预览");
      btn.textContent = label;
      $('editorSplitter').setAttribute('aria-orientation', stacked ? 'horizontal' : 'vertical');
      btn.setAttribute('aria-pressed', String(active && writing.live));
      btn.hidden = !splitViewport.matches;
      btn.disabled = !splitViewport.matches || busy || saveBusy || !token || composing || !article || Boolean(conflict);
    }
    renderInspector();
    return active;
  }

  function applySplitPreviewState() {
    const active = syncSplitPreviewUI();
    if (active && !conflict && !writing.live) {
      writing.togglePreview();
      syncSplitPreviewUI();
    }
  }

  function toggleSplitPreview() {
    if (workbenchSourceOnly || !cap('preview') || !article || conflict || !splitViewport.matches) return;
    splitPreviewRequested = !splitPreviewRequested;
    try { localStorage.setItem(splitPreviewKey, splitPreviewRequested ? '1' : '0'); } catch {}
    if (!splitPreviewRequested && writing.live) clearPreview();
    applySplitPreviewState();
  }

  function renderTaskCenter() {
    UI.renderTaskCenter($('taskCenterBadge'), $('taskCenterList'), taskFeed, ui);
  }

  function recordTask(title, status, isError = false) {
    taskFeed.unshift({
      title: String(title || ui("后台任务")),
      status: String(status || ''),
      isError: Boolean(isError),
      at: new Date()
    });
    if (taskFeed.length > 20) taskFeed.length = 20;
    renderTaskCenter();
  }

  function renderGalleryList(doc) {
    const container = $('galleryList');
    if (!container) return;
    container.replaceChildren();
    const attachments = Array.isArray(doc?.attachments) ? doc.attachments : [];
    const figures = Array.isArray(doc?.figures) ? doc.figures : [];
    const seen = new Set();
    const items = [];
    for (const att of attachments) {
      const path = att?.relativePath || att?.repositoryPath || '';
      const key = att?.id || path;
      if (!key || seen.has(key)) continue;
      seen.add(key);
      items.push({
        id: att.id || '',
        label: att.fileName || path || att.id,
        alt: att.caption || att.alt || att.fileName || ui("图片"),
        path
      });
    }
    for (const fig of figures) {
      const path = fig?.source || '';
      if (!path || seen.has(path)) continue;
      seen.add(path);
      items.push({
        id: '',
        label: fig.caption || path,
        alt: fig.alt || fig.caption || ui("图片"),
        path
      });
    }
    if (!items.length) {
      const empty = document.createElement('p');
      empty.className = 'muted';
      empty.textContent = ui("暂无文章附图。可在正文粘贴或拖入图片。");
      container.append(empty);
      return;
    }
    for (const item of items) {
      const card = document.createElement('div');
      card.className = 'gallery-item';
      const title = document.createElement('span');
      title.textContent = item.label;
      const actions = document.createElement('div');
      actions.className = 'gallery-item-actions';
      if (item.path) {
        const insertBtn = document.createElement('button');
        insertBtn.type = 'button';
        insertBtn.textContent = ui("插入正文");
        insertBtn.addEventListener('click', () => {
          if (!article || busy || composing) return;
          const field = $('body');
          const beforeSel = bodySelection();
          const [start, end] = beforeSel;
          const snippet = '![' + item.alt + '](' + item.path + ')';
          field.focus({ preventScroll: true });
          field.setRangeText(snippet, start, end, 'end');
          recordBodyEdit('insertImageRef', beforeSel);
          editorChanged();
          notice(ui("已插入图片引用。"));
        });
        actions.append(insertBtn);
      }
      if (item.id) {
        const coverBtn = document.createElement('button');
        coverBtn.type = 'button';
        coverBtn.textContent = ui("设为封面");
        coverBtn.addEventListener('click', () => {
          const coverEl = $('metaCover');
          if (!article || !coverEl) return;
          coverEl.value = item.id;
          editorChanged();
          notice(ui("已设为封面附件，请保存文章。"));
        });
        actions.append(coverBtn);
      }
      card.append(title, actions);
      container.append(card);
    }
  }

  function initSplitters() {
    UI.initSplitters($);
  }

  function renderSEOCards(seo) {
    UI.renderSEOCards($('seoCards'), seo, ui);
  }

  function renderInspector() {
    const workspace = $('workspace');
    if (workspace.classList.contains('split-editing') && splitInspectorMode === 'auto' &&
        workspace.classList.contains('inspector-open')) {
      const width = $('editor').getBoundingClientRect().width;
      if (width > 0 && width < 840) splitInspectorMode = 'folded';
    }
    const visible = Boolean(token && article && inspectorRequested && splitInspectorMode !== 'folded' &&
      (!narrow.matches || $('workspace').classList.contains('editing')));
    $('workspace').classList.toggle('inspector-open', visible);
    $('inspector').hidden = !visible;
    $('article-info').setAttribute('aria-expanded', String(visible));
    $('details-toggle').disabled = !article;
    $('details-toggle').setAttribute('aria-expanded', String(visible));
    $('detail-title').textContent = article?.title || '—';
    $('detail-summary').textContent = article?.summary || '—';
    $('detail-tags').textContent = Array.isArray(article?.tags) ? article.tags.join('、') || '—' : '—';
    const date = Date.parse(article?.updatedAt);
    $('detail-date').textContent = Number.isFinite(date) ? new Date(date).toLocaleString(document.documentElement.lang) : '—';
  }

  function renderCursor() {
    const field = $('body');
    const cursor = field.selectionDirection === 'backward' ? field.selectionStart : field.selectionEnd;
    const pos = Core.findLineColumn(lineStarts, cursor);
    $('cursor-position').textContent = article ? ui("行 ") + pos.line + ui("，列 ") + pos.column : '—';
  }

  let diagnosedSource = null;
  let diagnosticLines = new Set();
  function colorSource(text) {
    const mirror = $('source-colors'), nodes = document.createDocumentFragment();
    const plain = text.length > 120000 || text.split('\n',3001).length > 3000;
    mirror.parentElement.classList.toggle('plain',plain);
    if (plain) { mirror.replaceChildren(); return; }
    let fenced = false;
    let lineNumber = 0;
    for (const line of text.split('\n')) {
      lineNumber++;
      const hasIssue = diagnosedSource === text && diagnosticLines.has(lineNumber);
      const fence = /^ {0,3}(```|~~~)/.test(line);
      const heading = !fenced && line.match(/^ {0,3}(#{1,6})\s/);
      const marker = !fenced && line.match(/^(\s*(?:[-*+]|\d+[.)]|>)\s+)/);
      if (hasIssue) {
        const span = document.createElement('span');
        span.className = 'md-diagnostic';
        span.textContent = line;
        nodes.append(span);
      } else if (heading || marker || fence || fenced) {
        const span = document.createElement('span');
        span.className = heading ? 'md-heading' : marker ? 'md-marker' : 'md-code';
        if (heading) span.dataset.level = heading[1].length;
        span.textContent = marker ? marker[0] : line;
        nodes.append(span);
        if (marker) nodes.append(line.slice(marker[0].length));
      } else { nodes.append(line); }
      nodes.append('\n');
      if (fence) fenced = !fenced;
    }
    mirror.replaceChildren(nodes); mirror.scrollTop = $('body').scrollTop;
  }
  let colorSourceFrame = 0;
  function scheduleColorSource(text) {
    if (colorSourceFrame) cancelAnimationFrame(colorSourceFrame);
    colorSourceFrame = requestAnimationFrame(() => {
      colorSourceFrame = 0;
      colorSource(text);
    });
  }

  $('body').addEventListener('scroll',() => {
    $('source-colors').scrollTop = $('body').scrollTop;
    $('source-colors').scrollLeft = $('body').scrollLeft;
  }, { passive: true });
  function renderStatistics() {
    const text = article ? $('body').value : null;
    if (measuredBody !== text) {
      measuredBody = text;
      scheduleColorSource(text || '');
      lineStarts = Core.computeLineStarts(text || '');
      const count = Core.countWritingUnits(text || '');
      let goalSuffix = '';
      if (text !== null && article?.id) {
        let goal = 0;
        try { goal = Number(localStorage.getItem('repopress.wordGoal.' + article.id) || 0); } catch {}
        if (goal > 0) {
          const pct = Math.min(999, Math.round((count / goal) * 100));
          goalSuffix = ' / ' + goal + ui(" 字") + ' (' + pct + '%)';
        }
      }
      $('word-count').textContent = $('detail-length').textContent = text === null
        ? '—'
        : (goalSuffix ? count + goalSuffix : count + ui(" 字"));
      const readingEl = $('reading-time');
      if (readingEl) {
        if (text === null || count === 0) readingEl.textContent = '';
        else readingEl.textContent = ui("约 ") + Math.max(1, Math.ceil(count / 350)) + ui(" 分钟");
      }
    }
    renderCursor();
  }

  let listNavigationEpoch = 0;
  function showList() {
    $('workspace').classList.remove('focused-writing');
    $('focus-writing').setAttribute('aria-pressed','false');
    listNavigationEpoch++;
    if (narrow.matches) $('workspace').classList.remove('editing');
    if (!expanded.matches) inspectorRequested = false;
    renderInspector();
    ($('drafts').querySelector('[aria-current="page"]') || $('search')).focus();
  }

  let noticeTimer = null;
  function notice(message = '', isError = false) {
    clearTimeout(noticeTimer);
    const elNotice = $('notice');
    if (!elNotice) return;
    elNotice.textContent = ui(message);
    elNotice.classList.toggle('is-error', Boolean(isError && message));
    elNotice.setAttribute('role', isError && message ? 'alert' : 'status');
    elNotice.hidden = !message;
    if (message && !isError && !busy && !saveBusy) {
      noticeTimer = setTimeout(() => {
        if (!busy && !saveBusy) elNotice.hidden = true;
      }, 3600);
    }
  }

  function checkedState() {
    return typeof article?.siteDraft === 'boolean' ? $('site-draft').checked : undefined;
  }

  function parseAuthorsInput(raw) {
    return Core.parseAuthorsInput(raw);
  }

  function showLocalDate(value) {
    $('metaDate').value = value;
    const instant = new Date(value);
    const field = $('date-local');
    if (value && Number.isFinite(instant.getTime())) {
      const pad = part => String(part).padStart(2,'0');
      field.value = instant.getFullYear() + '-' + pad(instant.getMonth()+1) + '-' + pad(instant.getDate()) +
        'T' + pad(instant.getHours()) + ':' + pad(instant.getMinutes()) + ':' + pad(instant.getSeconds());
    } else field.value = '';
    field.dataset.display = field.value;
    $('date-zone').textContent = ui("时区") + ' · ' + Intl.DateTimeFormat().resolvedOptions().timeZone;
  }
  $('date-local').onchange = () => {
    const field = $('date-local');
    if (field.value === field.dataset.display) return;
    if (!field.value || !field.validity.valid) { showLocalDate($('metaDate').value); return; }
    const instant = new Date(field.value);
    if (!Number.isFinite(instant.getTime())) return;
    showLocalDate(instant.toISOString());
    $('metaDate').dispatchEvent(new Event('input', {bubbles:true}));
  };

  function renderTaxonomy(box) {
    const text = box.querySelector('textarea');
    if (box.dataset.rendered === text.value) return;
    box.dataset.rendered = text.value;
    const terms = text.value.split('\n').filter(Boolean);
    box.querySelector('.taxonomy-values').replaceChildren(...terms.map((term,index) => {
      const chip = document.createElement('button');
      chip.type = 'button';
      chip.textContent = term + ' ×';
      chip.setAttribute('aria-label',ui("移除") + ' ' + term);
      chip.onclick = () => {
        terms.splice(index,1);
        text.value = terms.join('\n');
        text.dispatchEvent(new Event('input',{bubbles:true}));
        box.querySelector('input').focus();
      };
      return chip;
    }));
  }
  const taxonomyEditors = [...document.querySelectorAll('[data-taxonomy]')];
  for (const box of taxonomyEditors) {
    const field = box.querySelector('input'), text = box.querySelector('textarea');
    const add = () => {
      const term = field.value.trim();
      if (!term) return;
      field.value = '';
      const terms = text.value.split('\n').filter(Boolean);
      if (!terms.includes(term)) {
        text.value = [...terms,term].join('\n');
        text.dispatchEvent(new Event('input',{bubbles:true}));
      }
    };
    box.querySelector('.taxonomy-entry button').onclick = add;
    field.addEventListener('change',add);
    field.onkeydown = event => {
      if (event.key === 'Enter' && !event.isComposing) { event.preventDefault(); add(); }
    };
    text.addEventListener('input', () => renderTaxonomy(box));
  }

  function metadata() {
    const authorsEl = $('metaAuthors');
    const authorsInitial = article?._initialAuthorsText ?? '';
    const dateEl = $('metaDate');
    const coverEl = $('metaCover');
    const out = {
      slug: $('edit-slug').value,
      categories: $('edit-categories').value.split('\n').map(s => s.trim()).filter(Boolean),
      title: $('edit-title').value,
      summary: $('edit-summary').value,
      tags: $('edit-tags').value === (article.tags || []).join('\n') ? (article.tags || []) :
        $('edit-tags').value.split('\n').map(tag => tag.trim()).filter(Boolean)
    };
    if (authorsEl) {
      out.authors = authorsEl.value === authorsInitial ? (article.authors || []) : parseAuthorsInput(authorsEl.value);
    }
    if (dateEl) {
      out.date = dateEl.value.trim();
    }
    if (coverEl && (article.coverAttachmentID !== undefined || coverEl.value)) {
      out.coverAttachmentID = coverEl.value;
    }
    const privateEl = $('article-private');
    if (privateEl && article && !article.sourceOnly && !currentIsLocalDraft) {
      out.isPrivate = Boolean(privateEl.checked);
    }
    return out;
  }

  // A second window inherits sessionStorage from its opener. Reuse a writer ID only on reload.
  const isReload = performance.getEntriesByType('navigation')[0]?.type === 'reload';
  let writerID = (isReload && stored('repopress.writer')) || Array.from(crypto.getRandomValues(new Uint32Array(4))).join('-');
  const tabID = Array.from(crypto.getRandomValues(new Uint8Array(32)), byte => byte.toString(16).padStart(2,'0')).join('');
  const ownCheckpointKey = (id, site) => [id, site, writerID].filter(Boolean).join(':');
  remember('repopress.writer', writerID);
  let lastCheckpointTime = 0;
  let sourceCheckpoint = null;

  function changed() {
    return Boolean(article && stashDiffersFromServer(snapshot(), article));
  }

  let stashDebounceTimer = null;
  function scheduleStash() {
    clearTimeout(stashDebounceTimer);
    stashDebounceTimer = null;
    if (($('body')?.value?.length || 0) <= 32768) {
      stash();
      return;
    }
    stashDebounceTimer = setTimeout(() => {
      stashDebounceTimer = null;
      stash();
    }, 250);
  }

  function stash() {
    clearTimeout(stashDebounceTimer);
    stashDebounceTimer = null;
    if (!article) return;
    const key = ownCheckpointKey(article.id, articleSiteID);
    const storageKey = scopedRecoveryKey(article.id, articleSiteID);
    const previous = readStash(article.id, articleSiteID);
    if (!changed()) {
      if (previous?.checkpoint?.key === key) void RepoPressWorkbenchStash.remove(previous.checkpoint);
      remember(storageKey, null);
      return;
    }
    lastCheckpointTime = Math.max(Date.now(), lastCheckpointTime + 1, (previous?.checkpoint?.savedAt || 0) + 1);
    const copy = {...snapshot(), siteId:articleSiteID, sourceCheckpoint, reviewBeforeSave, recoveredForManualSave,
      checkpoint:{key, savedAt:lastCheckpointTime}};
    remember(storageKey, JSON.stringify(copy));
    void RepoPressWorkbenchStash.put({...copy, draftId:key, savedAt:lastCheckpointTime});
  }

  function readStash(id, site = currentSiteID) {
    try {
      const copy = JSON.parse(stored(scopedRecoveryKey(id,site)) ?? stored(recoveryKey(id)));
      return typeof copy?.body === 'string' && typeof copy.version === 'string' &&
        (!copy.siteId || !site || copy.siteId === site) ? copy : null;
    } catch { return null; }
  }

  function clearPlan() {
    publish.clearPlan();
  }

  function clearPreview() {
    writing.resetPreview();
  }

  function renderControls() {
    const dirty = changed();
    const blocked = busy || saveBusy || !token || composing || needsWritingSiteRefresh || refreshingWritingSite;
    for (const button of $('workspace').querySelectorAll('.rail button[data-area]')) {
      button.disabled = busy || saveBusy || !token || composing;
    }
    refreshWritingSiteWhenIdle();
    $('connection').textContent = !token ? ui("未配对") : online ? ui("已连接 Mac") : ui("等待连接 Mac");
    $('connection').parentElement.dataset.online = String(online && Boolean(token));
    const stages = {draft:ui("草稿"), ready:ui("待发布"), pendingChanges:ui("有更新待发布"),
      waitingForDeployment:ui("正在等待网站部署"), verifyingArticle:ui("正在核验文章版本"),
      verifiedOnline:ui("已上线"), needsAttention:ui("已推送，尚未确认上线")};
    const stage = stages[article?.publicationStage];
    $('publication-stage').hidden = !stage || currentIsLocalDraft;
    $('publication-stage').textContent = stage && dirty ? ui('已保存版本') + ' · ' + stage : (stage || '');
    $('article-kind').hidden = Boolean(stage && !currentIsLocalDraft && !$('site-draft').checked) || typeof article?.siteDraft !== 'boolean' && !currentIsLocalDraft;
    $('article-kind').textContent = currentIsLocalDraft ? ui("本地草稿") : $('site-draft').checked ? ui("网站草稿") : ui("正式文章");
    $('device-profile').hidden = !token || !deviceProfile;
    $('device-profile').textContent = deviceProfile?.id || '';
    $('device-profile').title = ui("设备资料");
    $('device-profile').setAttribute('aria-label', ui("设备资料"));
    $('device-profile').disabled = blocked;
    $('remember-device').hidden = !token || !canRemember || token === deviceSession;
    $('remember-device').disabled = blocked;
    $('pin-article').disabled = !article || !areas.writing;
    $('export-md').disabled = blocked || !article || Boolean(conflict);
    $('export-body').disabled = !article;
    $('close-session').hidden = !token;
    $('close-session').disabled = busy;
    $('pair-panel').hidden = Boolean(token);
    $('workspace').hidden = !token;
    $('workbench-toolbar').hidden = !token;
    renderStatistics();
    for (const button of $('format-toolbar').querySelectorAll('button[data-format], button[data-fmt]')) {
      const kind = button.dataset.format || button.dataset.fmt;
      button.disabled = blocked || !article;
      if (kind === 'undo' || kind === 'redo') {
        button.disabled ||= !editHistory?.[kind].length;
      }
    }
    for (const select of $('format-toolbar').querySelectorAll('select')) select.disabled = blocked || !article;
    const outlineAction = $('format-toolbar').querySelector('button[data-action="outline"]');
    if (outlineAction) outlineAction.disabled = blocked || !article || Boolean(conflict);
    const findAction = $('open-find');
    if (findAction) findAction.disabled = blocked || !article;
    $('show-outline').disabled = $('preview').disabled = blocked || !article || Boolean(conflict);
    $('preview').hidden = !cap('preview');
    $('show-outline').hidden = !cap('outline');
    if (outlineAction) outlineAction.hidden = !cap('outline');
    if ($('split-preview')) $('split-preview').disabled = blocked || !article || Boolean(conflict);
    if ($('translationLang')) $('translationLang').disabled = blocked || !article || Boolean(conflict);
    if ($('create-translation')) $('create-translation').disabled = blocked || !article || Boolean(conflict);
    syncSplitPreviewUI();
    for (const button of $('workspace').querySelectorAll('.rail button[data-area]')) {
      button.disabled = busy || saveBusy || !token || composing;
    }
    $('trash-draft').disabled = blocked || !article || dirty || currentIsLocalDraft || Boolean(conflict);
    $('trash-draft').hidden = !cap('recycleBin');
    $('recycled-drafts').hidden = !cap('recycleBin');
    $('version-panel').hidden = !cap('snapshots');
    $('article-history').hidden = !cap('snapshots');
    const localOpt = document.querySelector('.include-local-option');
    if (localOpt) localOpt.hidden = !cap('localDrafts');
    const aiTabBtn = document.querySelector('[data-inspector-tab="ai"]');
    const showAITab = inspectorTabAvailable('ai');
    if (aiTabBtn) aiTabBtn.hidden = !showAITab;
    const preflightTabBtn = document.querySelector('[data-inspector-tab="preflight"]');
    const showPreflightTab = inspectorTabAvailable('preflight');
    if (preflightTabBtn) preflightTabBtn.hidden = !showPreflightTab;
    if ((activeInspectorTab === 'ai' && !showAITab) ||
        (activeInspectorTab === 'preflight' && !showPreflightTab)) {
      switchInspectorTab('info');
    }
    $('empty-new').disabled = $('new').disabled = $('refresh').disabled = blocked;
    $('confirm-publish').disabled = blocked || !publish.hasPlan() || dirty || (!$('warning-panel').hidden && !$('acknowledge').checked);
    $('save').disabled = blocked || saveBusy || !article || (!dirty && !article.filePending) || Boolean(conflict);
    $('upload').disabled = blocked || !article || Boolean(conflict);
    $('upload').hidden = !cap('mediaUpload');
    $('prepare').hidden = !cap('singlePublish');
    $('site-preview').hidden = Boolean(capabilities && capabilities.sitePreview !== true);
    for (const id of ['site-preview', 'prepare']) {
      $(id).disabled = blocked || !article || dirty || Boolean(conflict);
    }
    for (const id of ['version-list','restore-version', 'load-versions', 'create-version', 'replace-batch']) $(id).disabled = blocked || !article || dirty;
    $('load-versions').disabled = $('version-list').disabled = blocked || !article;
    $('restore-version').disabled ||= !Boolean($('version-diff').dataset.snapshot) ||
      $('version-diff').dataset.snapshot !== $('version-list').value;
    $('replace-all').disabled = blocked || !article;
    $('transfer-draft').hidden = !currentIsLocalDraft;
    $('transfer-draft').disabled = blocked || !article || dirty || Boolean(conflict);
    $('prepare').disabled ||= currentIsLocalDraft || article?.siteDraft === true;
    $('prepare').title = currentIsLocalDraft ? ui("仅本地草稿不能直接发布，请先转为站点文章。") :
      article?.siteDraft ? ui("取消网站草稿并保存后可准备发布。") : '';
    $('merge').disabled = $('use-remote').disabled = blocked || !conflict;
    $('empty-editor').hidden = Boolean(article);
    $('editor').hidden = !article;
    $('conflict').hidden = !conflict;
    const recoverySite = currentSiteID || (!token && stored(activeSiteKey)) || '';
    const recoveryID = stored(scopedActiveKey(recoverySite)) || stored(activeKey);
    const recovery = (!article || !token) ? readStash(recoveryID,recoverySite) : null;
    $('recovery-panel').hidden = !recovery;
    $('recovery-body').value = recovery?.body || '';
    $('recovery-title').textContent = recovery?.title || ui("恢复副本");
    $('find-copies').disabled = $('article-history').disabled = !article || !areas.writing || blocked;
    $('review-copy').hidden = !article || !reviewBeforeSave || !dirty;
    $('review-copy').disabled = blocked;
    $('project-save-state').hidden = !article?.filePending;
    $('save').disabled ||= reviewBeforeSave && dirty;
    if (article) {
      let status = ui("当前为 Mac 已保存版本");
      let dotState = 'saved';
      if (dirty) {
        status = recoveredForManualSave ? ui("离线副本已载入，请手动保存到 Mac") : ui("有修改，尚未保存到 Mac");
        dotState = 'dirty';
      }
      if (dirty && (reviewBeforeSave || !online)) {
        status = ui("修改已暂存于浏览器，尚未保存到 Mac");
        dotState = 'offline';
      }
      if (savingArticle) {
        status = ui("正在保存到 Mac…");
        dotState = 'saving';
      }
      if (conflict) {
        status = ui("版本冲突，修改待核对");
        dotState = 'conflict';
      }
      if (dirty && failedWrites.has(scopedRecoveryKey(article.id,articleSiteID))) {
        status = ui("修改仅在内存中，请先复制正文再离开");
        dotState = 'conflict';
      }
      if ($('save-state').textContent !== status) $('save-state').textContent = status;
      if ($('save-dot')) $('save-dot').dataset.state = dotState;
    } else if ($('save-dot')) {
      $('save-dot').dataset.state = 'idle';
    }
  }

  let writingContextMenu = null;
  function dismissWritingContextMenu() {
    if (!writingContextMenu) return;
    writingContextMenu.remove();
    writingContextMenu = null;
  }
  function openWritingContextMenu(x, y, entries) {
    dismissWritingContextMenu();
    const menu = document.createElement('div');
    menu.className = 'workbench-context-menu';
    menu.setAttribute('role', 'menu');
    for (const entry of entries) {
      if (entry.separator) {
        const sep = document.createElement('div');
        sep.className = 'workbench-context-sep';
        menu.append(sep);
        continue;
      }
      const item = document.createElement('button');
      item.type = 'button';
      item.className = 'workbench-context-item' + (entry.danger ? ' is-danger' : '') + (entry.checked ? ' is-checked' : '');
      item.setAttribute('role', 'menuitem');
      item.textContent = entry.label;
      if (entry.disabled) item.disabled = true;
      item.addEventListener('click', () => {
        dismissWritingContextMenu();
        entry.action();
      });
      menu.append(item);
    }
    menu.style.visibility = 'hidden';
    document.body.append(menu);
    const rect = menu.getBoundingClientRect();
    menu.style.left = Math.max(8, Math.min(x, window.innerWidth - rect.width - 8)) + 'px';
    menu.style.top = Math.max(8, Math.min(y, window.innerHeight - rect.height - 8)) + 'px';
    menu.style.visibility = 'visible';
    writingContextMenu = menu;
    menu.querySelector('button:not(:disabled)')?.focus();
  }
  document.addEventListener('pointerdown', event => {
    if (writingContextMenu && !writingContextMenu.contains(event.target)) dismissWritingContextMenu();
  });
  window.addEventListener('resize', dismissWritingContextMenu);
  window.addEventListener('workbench-disconnect', dismissWritingContextMenu);

  function formatShortDraftDate(iso) {
    if (!iso) return '';
    const ts = Date.parse(iso);
    if (!Number.isFinite(ts)) return '';
    const d = new Date(ts);
    const now = new Date();
    const sameYear = d.getFullYear() === now.getFullYear();
    const sameDay = sameYear && d.getMonth() === now.getMonth() && d.getDate() === now.getDate();
    const pad = n => String(n).padStart(2, '0');
    if (sameDay) return pad(d.getHours()) + ':' + pad(d.getMinutes());
    if (sameYear) return pad(d.getMonth() + 1) + '/' + pad(d.getDate());
    return d.getFullYear() + '/' + pad(d.getMonth() + 1) + '/' + pad(d.getDate());
  }

  let pinKey = '';
  let pins = [];
  function togglePinID(id) {
    if (!id || !pinKey) return;
    pins = pins.includes(id) ? pins.filter(item => item !== id) : [...pins, id];
    remember(pinKey, JSON.stringify(pins));
    renderPins();
  }
  function renderPins() {
    const tabs = $('pinned-tabs');
    tabs.replaceChildren();
    for (const id of pins) {
      const row = articles.find(item => item.id === id);
      if (!row) continue;
      const button = document.createElement('button');
      button.type = 'button';
      button.className = 'pinned-tab';
      button.textContent = row.title || ui("无标题文章");
      button.title = row.title || ui("无标题文章");
      if (id === article?.id) button.setAttribute('aria-current', 'page');
      button.onclick = () => perform(() => openArticle(id));
      button.addEventListener('contextmenu', event => {
        event.preventDefault();
        openWritingContextMenu(event.clientX, event.clientY, [
          { label: ui("取消固定"), action: () => togglePinID(id) },
          ...(pins.length > 1 ? [{
            label: ui("关闭其他固定标签"),
            action: () => {
              pins = [id];
              remember(pinKey, JSON.stringify(pins));
              renderPins();
            }
          }] : [])
        ]);
      });
      tabs.append(button);
    }
    tabs.hidden = !tabs.childElementCount;
    const pinned = pins.includes(article?.id);
    $('pin-article').textContent = pinned ? ui("取消固定") : ui("固定标签页");
    $('pin-article').setAttribute('aria-pressed', String(pinned));
  }
  $('pin-article').onclick = () => {
    if (!article || !pinKey) return;
    togglePinID(article.id);
  };

  async function loadCalendar() {
    const month = $('calendar-month').value;
    if (!month) return;
    const data = await api('calendar', {month});
    const grid = $('calendar-grid'), detail = $('calendar-day');
    grid.replaceChildren();
    detail.replaceChildren();
    function dayDetail(entry) {
      detail.replaceChildren();
      for (const [label, items] of [[ui("发表的文章"), entry.articles], [ui("正文保存记录"), entry.changes]]) {
        const heading = document.createElement('h3');
        heading.textContent = entry.day + ' · ' + label + '（' + items.length + '）';
        detail.append(heading);
        for (const item of items) {
          const link = document.createElement('button');
          link.textContent = (item.title || ui("无标题文章")) + (item.saves ? ui(" · 保存 ") + item.saves + ui(" 次") +
            (item.added == null ? '' : ui("，新增 ") + item.added + ui("，删去 ") + item.removed) : '');
          link.onclick = () => { $('calendar-dialog').close(); perform(() => openArticle(item.id)); };
          detail.append(link);
        }
      }
    }
    const weekdays = [ui("日"),ui("一"),ui("二"),ui("三"),ui("四"),ui("五"),ui("六")];
    for (const label of weekdays) { const cell = document.createElement('span'); cell.textContent = label; grid.append(cell); }
    for (const [index, entry] of data.days.entries()) {
      const cell = document.createElement('button');
      if (!index) cell.classList.add('cal-col-' + (new Date(entry.day + 'T12:00:00').getDay() + 1));
      cell.textContent = String(index + 1);
      cell.setAttribute('aria-label', entry.day + ui("，发表 ") + entry.articles.length + ui(" 篇，修改 ") + entry.changes.length + ui(" 篇"));
      if (entry.articles.length || entry.changes.length) cell.classList.add('active-day');
      cell.onclick = () => { for (const other of grid.querySelectorAll('button')) other.removeAttribute('aria-current');
        cell.setAttribute('aria-current','date'); dayDetail(entry); };
      grid.append(cell);
    }
    const today = new Date();
    const index = month === localMonth(today) ? today.getDate() - 1 : 0;
    grid.querySelectorAll('button')[index]?.click();
  }
  function localMonth(date) { return Core.localMonth(date); }
  $('show-calendar').onclick = () => perform(async () => {
    $('calendar-month').value ||= localMonth(new Date());
    await loadCalendar();
    $('calendar-dialog').showModal();
  });
  $('calendar-month').onchange = () => perform(loadCalendar);

  let searchEpoch = 0, searchTimer;
  let searchHits = new Map();
  let searchPending = false, searchError = '';
  const fieldLabels = {title:'标题', summary:'摘要', body:'正文', tags:'标签', categories:'分类',
    slug:'网址别名', authors:'作者', repositoryPath:'仓库路径'};
  let bodyMatches = [], matchIndex = 0, matchLength = 0;

  function closeBodyMatches() {
    bodyMatches = [];
    $('body-matches').hidden = true;
  }

  function moveBodyMatch(direction) {
    if (!bodyMatches.length) return;
    matchIndex = (matchIndex + direction + bodyMatches.length) % bodyMatches.length;
    $('match-position').textContent = ui('正文') + ' · ' + (matchIndex + 1) + ' / ' + bodyMatches.length;
    writing.jumpToHeading(bodyMatches[matchIndex], matchLength);
  }

  function locateHit(hit) {
    if (!hit?.match) return;
    if (hit.field === 'body') {
      const body = $('body').value;
      const start = hit.start, term = hit.match;
      if (body.slice(start, start + term.length) !== term) return;
      matchLength = term.length;
      const pattern = literalPattern(term);
      for (const match of body.matchAll(pattern)) bodyMatches.push(match.index);
      matchIndex = bodyMatches.indexOf(start);
      if (bodyMatches.length > 1 && matchIndex >= 0) {
        $('body-matches').hidden = false;
        moveBodyMatch(0);
      } else writing.jumpToHeading(start, matchLength);
      return;
    }
    const field = $('edit-' + hit.field);
    if (!field) return;
    const listed = hit.field === 'tags' || hit.field === 'categories';
    const value = listed ? field.value.split('\n').join(' · ') : field.value;
    const at = value.slice(hit.start, hit.start + hit.match.length) === hit.match
      ? hit.start : value.indexOf(hit.match);
    if (at < 0) return;
    let start = at, end = at + hit.match.length;
    if (listed) {
      let sourceStart = 0;
      for (const line of field.value.split('\n')) {
        const separator = sourceStart + line.length;
        start -= Math.min(2, Math.max(0, at - separator - 1));
        end -= Math.min(2, Math.max(0, at + hit.match.length - separator - 1));
        sourceStart = separator + 3;
      }
    }
    inspectorRequested = true;
    if ($('workspace').classList.contains('split-editing')) splitInspectorMode = 'open';
    switchInspectorTab('info');
    renderInspector();
    field.closest('details').open = true;
    if (listed) {
      field.hidden = false;
      field.setAttribute('aria-label', hit.field === 'tags' ? ui("标签") : ui("分类"));
      field.addEventListener('blur', () => { field.hidden = true; }, {once:true});
    }
    field.focus();
    field.setSelectionRange(start, end);
    field.scrollIntoView({block:'nearest'});
  }

  function literalPattern(text) {
    return Core.literalPattern(text);
  }

  function searchArticles() {
    const query = $('search').value.trim();
    const epoch = ++searchEpoch;
    clearTimeout(searchTimer);
    clearTimeout(localSearchTimer);
    searchHits = new Map();
    searchPending = Boolean(query);
    searchError = '';
    closeBodyMatches();
    renderList();
    if (!query) return;
    searchTimer = setTimeout(async () => {
      try {
        const data = await api('search', {query,includeLocal:Boolean($('includeLocalToggle')?.checked)});
        if (epoch !== searchEpoch || !token) return;
        searchHits = new Map(data.hits.map(hit => [hit.id,hit]));
      } catch (error) {
        if (epoch === searchEpoch) searchError = error.message;
      } finally {
        if (epoch === searchEpoch) { searchPending = false; renderList(); }
      }
    }, 140);
  }
  const displayedHits = new WeakMap();
  let localSearchTimer;
  function hitForCopy(original, copy, pattern) {
    return Core.hitForCopy(original, copy, pattern);
  }

  function groupKeyForArticle(item, groupBy) {
    return Core.groupKeyForArticle(item, groupBy, ui);
  }

  function syncWritingFilterPills() {
    const bar = $('writing-filter-pills');
    if (!bar) return;
    const scope = $('article-filter').value || 'all';
    for (const pill of bar.querySelectorAll('button[data-filter-scope]')) {
      const matched = pill.dataset.filterScope === scope;
      pill.classList.toggle('is-active', matched);
      pill.setAttribute('aria-pressed', String(matched));
    }
  }

  function renderList() {
    renderPins();
    syncWritingFilterPills();
    const filter = $('search').value.trim();
    const pattern = filter && literalPattern(filter);
    const scope = $('article-filter').value;
    const sortBy = $('draft-sort')?.value || 'updatedDesc';
    const groupBy = $('listGroupBy')?.value || 'none';
    const activeFilters = [scope !== 'all', sortBy !== 'updatedDesc', groupBy !== 'none', $('includeLocalToggle').checked].filter(Boolean).length;
    $('compact-article-filters').querySelector('summary').textContent = ui("筛选") + (activeFilters ? ' (' + activeFilters + ')' : '');
    const entries = [];
    for (const item of articles) {
      const local = readStash(item.id);
      const summary = local?.summary ?? item.summary ?? '';
      const siteDraft = local?.siteDraft ?? item.siteDraft;
      if (scope === 'siteDraft' && siteDraft !== true) continue;
      if (scope === 'article' && siteDraft !== false) continue;
      const hit = filter && !searchPending && !searchError && hitForCopy(searchHits.get(item.id), local, pattern);
      if (filter && !hit) continue;
      const button = document.createElement('button');
      button.type = 'button';
      button.dataset.id = item.id;
      if (hit) displayedHits.set(button, hit);
      const isDirtyItem = Boolean(local || (item.id === article?.id && changed()));
      const head = document.createElement('div');
      head.className = 'draft-card-head';
      if (isDirtyItem) {
        const dot = document.createElement('span');
        dot.className = 'draft-dirty-dot';
        dot.title = ui("有未保存修改");
        head.append(dot);
      }
      const title = document.createElement('span');
      title.className = 'draft-title';
      title.textContent = (local?.title ?? item.title) || ui("无标题文章");
      if (item.localDraft) {
        const badge = document.createElement('span');
        badge.className = 'badge-local';
        badge.textContent = ui("本地草稿");
        title.append(badge);
      }
      head.append(title);
      button.append(head);

      const meta = document.createElement('div');
      meta.className = 'draft-card-meta';
      if (!item.localDraft && typeof siteDraft === 'boolean') {
        const chip = document.createElement('span');
        chip.className = 'draft-status-chip' + (siteDraft ? ' is-draft' : ' is-published');
        chip.textContent = siteDraft ? ui("网站草稿") : ui("正式文章");
        meta.append(chip);
      }
      const shortDate = formatShortDraftDate(item.updatedAt || item.date);
      if (shortDate) {
        const timeSpan = document.createElement('span');
        timeSpan.className = 'draft-card-time';
        timeSpan.textContent = shortDate;
        meta.append(timeSpan);
      }
      if (meta.childElementCount) button.append(meta);

      const itemTags = Array.isArray(local?.tags) ? local.tags : (Array.isArray(item.tags) ? item.tags : []);
      if (itemTags.length && !hit) {
        const tagsRow = document.createElement('div');
        tagsRow.className = 'draft-card-tags';
        for (const tagName of itemTags.slice(0, 2)) {
          const pill = document.createElement('span');
          pill.className = 'library-tag-pill';
          pill.textContent = '#' + tagName;
          tagsRow.append(pill);
        }
        if (itemTags.length > 2) {
          const more = document.createElement('span');
          more.className = 'library-tag-pill';
          more.textContent = '+' + (itemTags.length - 2);
          tagsRow.append(more);
        }
        button.append(tagsRow);
      }

      const secondary = hit?.snippet || summary;
      if (secondary) {
        const subtitle = document.createElement('span');
        subtitle.className = 'draft-summary';
        if (hit?.match && secondary.includes(hit.match)) {
          const at = secondary.indexOf(hit.match);
          const prefix = Array.from(secondary.slice(0, at));
          const mark = document.createElement('mark');
          mark.textContent = hit.match;
          subtitle.classList.add('has-hit');
          subtitle.append(ui(fieldLabels[hit.field]) + ' · ',
            prefix.length > 10 ? '…' + prefix.slice(-10).join('') : prefix.join(''),
            mark, secondary.slice(at + hit.match.length));
        } else subtitle.textContent = secondary;
        button.append(subtitle);
      }
      if (item.id === article?.id) button.setAttribute('aria-current', 'page');
      const li = document.createElement('li');
      li.append(button);
      entries.push({ item, li, local });
    }
    if (!filter && sortBy !== 'updatedDesc') {
      entries.sort((a, b) => {
        if (sortBy === 'titleAsc') {
          const at = (a.local?.title ?? a.item.title ?? '').toLocaleLowerCase();
          const bt = (b.local?.title ?? b.item.title ?? '').toLocaleLowerCase();
          return at.localeCompare(bt);
        }
        const ad = Date.parse(a.item.date || a.item.updatedAt || '') || 0;
        const bd = Date.parse(b.item.date || b.item.updatedAt || '') || 0;
        return bd - ad;
      });
    }
    const domRows = [];
    if (groupBy === 'none') {
      for (const entry of entries) domRows.push(entry.li);
    } else {
      const groups = new Map();
      for (const entry of entries) {
        const key = groupKeyForArticle(entry.item, groupBy);
        if (!groups.has(key)) groups.set(key, []);
        groups.get(key).push(entry.li);
      }
      for (const [label, groupItems] of groups) {
        const header = document.createElement('li');
        header.className = 'list-group-header';
        header.setAttribute('role', 'presentation');
        header.textContent = label;
        domRows.push(header, ...groupItems);
      }
    }
    $('drafts').replaceChildren(...domRows);
    $('article-count').textContent = entries.length === articles.length
      ? articles.length + ui(" 篇") : entries.length + ' / ' + articles.length + ui(" 篇");
    $('drafts').setAttribute('aria-busy', String(searchPending));
    $('article-count').hidden = searchPending || Boolean(searchError);
    $('search-retry').hidden = !searchError;
    $('empty-list').textContent = searchPending ? ui('正在搜索…') : searchError ||
      (filter || scope !== 'all' ? ui("没有匹配的文章。") : ui("还没有文章。"));
    $('empty-list').hidden = entries.length > 0;
  }

  function validateDoc(value, expectedID) {
    if (typeof value?.id !== 'string' || (expectedID && value.id !== expectedID) ||
        typeof value.title !== 'string' || typeof value.version !== 'string' || typeof value.body !== 'string') {
      throw new Error(ui("Mac 返回的文章不完整，请刷新后核对。"));
    }
    return value;
  }

  function showArticle(value, copy) {
    if (article?.id !== value.id || articleSiteID !== currentSiteID) {
      diagnosedSource = null;
      diagnosticLines.clear();
      measuredBody = undefined;
    }
    sourceCheckpoint = copy?.checkpoint && copy.checkpoint.key !== ownCheckpointKey(value.id,currentSiteID)
      ? copy.checkpoint : copy?.sourceCheckpoint ?? null;
    reviewBeforeSave = Boolean(copy?.reviewBeforeSave);
    recoveredForManualSave = Boolean(copy?.recoveredForManualSave);
    closeBodyMatches();
    const keepPreview = writing.live && article?.id === value.id;
    if (!keepPreview) clearPreview();
    writing.closeOutline();
    clearPlan();
    clearTimeout(autosaveTimer);
    conflict = null;
    if (article?.id !== value.id && !expanded.matches) inspectorRequested = false;
    currentIsLocalDraft = Boolean(value.isLocalDraft ?? value.localDraft);
    articleSiteID = currentSiteID;
    const initialDate = value.date || '';
    const initialAuthors = Array.isArray(value.authors) ? value.authors : [];
    const initialAuthorsText = initialAuthors.join(', ');
    article = {
      ...value,
      _initialDate: initialDate,
      _initialAuthorsText: initialAuthorsText
    };
    let replaceTargetsDirty = true;
    function populateReplaceTargets() {
      if (!replaceTargetsDirty) return;
      replaceTargetsDirty = false;
      $('replace-targets').replaceChildren(...articles.map(item => {
        const label = document.createElement('label');
        const check = document.createElement('input');
        check.type = 'checkbox';
        check.value = item.id;
        label.append(check, document.createTextNode(item.title || ui("无标题文章")));
        return label;
      }));
    }
    const replaceDetails = $('replace-targets')?.closest('details');
    if (replaceDetails) {
      replaceDetails.ontoggle = () => { if (replaceDetails.open) populateReplaceTargets(); };
      if (replaceDetails.open) populateReplaceTargets();
      else $('replace-targets').replaceChildren();
    } else {
      populateReplaceTargets();
    }
    $('version-panel').open = false;
    delete $('version-diff').dataset.snapshot;
    $('version-list').replaceChildren();
    $('version-list').hidden = true;
    $('version-diff').textContent = '';
    $('edit-title').value = copy?.title ?? value.title;
    $('edit-slug').value = copy?.slug ?? value.slug ?? '';
    $('edit-categories').value = (copy?.categories ?? value.categories ?? []).join('\n');
    $('restore-version').hidden = true;
    $('edit-summary').value = copy?.summary ?? value.summary ?? '';
    $('edit-tags').value = (copy?.tags ?? value.tags ?? []).join('\n');
    showLocalDate(copy?.date ?? initialDate);
    for (const box of taxonomyEditors) { box.querySelector('input').value = ''; renderTaxonomy(box); }
    if ($('metaAuthors')) $('metaAuthors').value = Array.isArray(copy?.authors) ? copy.authors.join(', ') : initialAuthorsText;
    if ($('metaCover')) {
      const coverSelect = $('metaCover');
      const attachments = Array.isArray(value.attachments) ? value.attachments : [];
      const coverTarget = copy?.coverAttachmentID ?? value.coverAttachmentID ?? '';
      coverSelect.replaceChildren(new Option(ui("无封面"), ''));
      for (const att of attachments) {
        if (att?.id) coverSelect.append(new Option(att.fileName || att.relativePath || att.id, att.id));
      }
      if (coverTarget && !attachments.some(att => att?.id === coverTarget)) {
        coverSelect.append(new Option(coverTarget, coverTarget));
      }
      coverSelect.value = coverTarget;
    }
    renderSEOCards(value.seo);

    const row = articles.find(item => item.id === value.id);
    if (row) {
      row.title = value.title;
      if (value.route) row.route = value.route;
      if (typeof value.summary === 'string') row.summary = value.summary;
      if (typeof value.siteDraft === 'boolean') row.siteDraft = value.siteDraft;
      if (Array.isArray(value.tags)) row.tags = value.tags.slice(0, 5);
      if (value.date) row.date = value.date;
      if (value.updatedAt) row.updatedAt = value.updatedAt;
      const folder = value.folder ?? value.relativeDirectory;
      if (typeof folder === 'string') row.folder = folder;
      row.localDraft = currentIsLocalDraft;
    }
    if ($('article-title-inline')) $('article-title-inline').hidden = true;
    $('article-title').hidden = false;
    $('article-title').textContent = (copy?.title ?? value.title) || ui("无标题文章");
    closeEditorFindBar(false);
    $('site-draft-option').hidden = typeof value.siteDraft !== 'boolean';
    const nextBody = copy?.body ?? copy?.bodyMarkdown ?? value.body;
    if ($('body').value !== nextBody) $('body').value = nextBody;
    openHistory(value.id, $('body').value);
    $('site-draft').checked = copy?.siteDraft ?? value.siteDraft ?? false;
    if ($('private-article-option') && $('article-private')) {
      $('private-article-option').hidden = Boolean(currentIsLocalDraft || value.sourceOnly || workbenchSourceOnly);
      $('article-private').checked = Boolean(copy?.isPrivate ?? value.isPrivate);
    }
    if (copy && changed() && copy.version !== value.version) {
      conflict = value;
      article = { ...article, version: copy.version };
      const flag = typeof value.siteDraft === 'boolean' ? (value.siteDraft ? ui("网站草稿") : ui("正式文章")) + '\n\n' : '';
      const details = [];
      if (metadata().title !== value.title) details.push(ui("标题：") + value.title);
      if (metadata().summary !== (value.summary || '')) details.push(ui("摘要：") + (value.summary || ''));
      if (article.slug != null && metadata().slug !== (value.slug || '')) details.push(ui("网址别名") + '：' + (value.slug || ''));
      if (JSON.stringify(metadata().categories) !== JSON.stringify(value.categories || [])) details.push(ui("分类") + '：' + (value.categories || []).join('、'));
      if (JSON.stringify(metadata().tags) !== JSON.stringify(value.tags || [])) details.push(ui("标签：") + (value.tags || []).join('、'));
      $('remote-body').textContent = (details.length ? details.join('\n') + '\n\n' : '') + flag + value.body;
    }
    if (keepPreview) {
      if (conflict) clearPreview();
      else writing.changed(false);
    }
    remember(activeKey, value.id);
    remember(activeSiteKey, articleSiteID);
    remember(scopedActiveKey(articleSiteID), value.id);
    stash();
    $('workspace').classList.add('editing');
    renderList();
    renderControls();
    renderGalleryList(value);
    void refreshPublishReceipt();
    applySplitPreviewState();
    window.dispatchEvent(new CustomEvent('workbench:draft-opened', {
      detail: { id: article.id, title: article.title, localDraft: currentIsLocalDraft, article }
    }));
    if (activeInspectorTab === 'preflight' && !$('inspector').hidden) {
      void refreshPreflightAndStatus();
    }
  }

  const transport = Transport.createTransport({
    standalone: workbenchIsLinux,
    getToken: () => token,
    getSiteID: () => currentSiteID,
    getTabID: () => tabID,
    getDeviceKey: deviceKey,
    plainHTTP,
    deviceSession,
    isOnline: () => online,
    setOnline: value => { online = value; },
    onExpired: () => expired(),
    onOffline: () => markOffline(),
    onSiteRefresh: () => queueWritingSiteRefresh(),
    onSSEConnected: reconnected => {
      if (initialWorkspacePending) void openInitialWorkspace();
      else if (reconnected && currentSiteID) queueWritingSiteRefresh();
    },
    onRenderControls: () => renderControls(),
    onNotice: message => notice(message),
    onSSEEvent: (event, data) => handleSSEEvent(event, data),
    ui
  });

  function stopSSE() { transport.stopSSE(); }
  function startSSE() { transport.startSSE(); }
  function api(path, payload = {}, signal = undefined) { return transport.api(path, payload, signal); }

  let publicationRefreshTimer;
  function schedulePublicationRefresh() {
    clearTimeout(publicationRefreshTimer);
    if (!article || !token || !areas.writing || currentIsLocalDraft) return;
    const current = article;
    publicationRefreshTimer = setTimeout(async () => {
      try {
        const doc = await api('open',{id:current.id});
        if (article === current && doc.version === current.version && doc.publicationStage) {
          article.publicationStage = doc.publicationStage;
          renderControls();
        }
      } catch { /* The next workspace refresh reloads the article and its status. */ }
    }, 350);
  }
  function handleSSEEvent(event, data) {
    if (event === 'site-changed' && data?.siteID && data.siteID !== currentSiteID && token) {
      queueWritingSiteRefresh();
    }
    window.dispatchEvent(new CustomEvent('workbench:sse', { detail: { event, data } }));
    if (!token) return;
    if (event === 'drafts-changed') {
      if (areas.writing && !busy && !saveBusy && !composing) {
        void list().then(() => refreshOnReturn()).catch(() => {});
      }
    } else if (event === 'site-changed') {
      if (areas.writing && !busy && !saveBusy && !composing && !refreshingWritingSite && !needsWritingSiteRefresh) {
        void list().catch(() => {});
      }
    } else if (event === 'publish-status') {
      schedulePublicationRefresh();
      if (!busy && areas.writing) void refreshPublishReceipt();
      const statusText = data?.message || data?.phase || (data?.running ? ui("进行中") : ui("已更新"));
      recordTask(ui("发布状态"), statusText, data?.status === 'error' || data?.failed === true);
      if (activeInspectorTab === 'preflight' && !$('inspector').hidden) {
        void refreshPublishStatusOnly();
      }
    } else if (event === 'health-changed') {
      if (activeInspectorTab === 'preflight' && !$('inspector').hidden) {
        void refreshPreflightAndStatus();
      }
    }
  }

  function expired() {
    search.reset();
    $('workspace').classList.remove('focused-writing', 'split-editing');
    $('taskCenterPanel')?.classList.add('hidden');
    $('taskCenterBtn')?.setAttribute('aria-expanded', 'false');
    taskFeed.length = 0;
    renderTaskCenter();
    stopSSE();
    clearTimeout(autosaveTimer);
    stash();
    searchPending = false; searchError = '';
    closeBodyMatches();
    closeEditorFindBar(false);
    areas.reset();
    hasAreaList = false;
    capabilities = null;
    editorCapabilities = null;
    initialWorkspacePending = false;
    window.dispatchEvent(new Event('workbench-disconnect'));
    $('recycled-list').replaceChildren();
    token = null;
    deviceProfile = null;
    $('device-dialog').close();
    online = false;
    currentIsLocalDraft = false;
    currentSiteID = '';
    areaRecoveryScope = null;
    articleSiteID = '';
    writingListRequest++;
    needsWritingSiteRefresh = false;
    remember(tokenKey, null);
    try { localStorage.removeItem(deviceKeyName); } catch {}
    clearPreview();
    clearPlan();
    writing.closeOutline();
    $('calendar-dialog').close();
    $('calendar-grid').replaceChildren();
    $('calendar-day').replaceChildren();
    $('pinned-tabs').replaceChildren();
    article = conflict = null;
    renderPublishReceipt(null);
    articles = [];
    searchEpoch++; clearTimeout(searchTimer); searchHits.clear();
    for (const id of ['edit-title', 'edit-summary', 'edit-tags','edit-slug','edit-categories', 'find-text', 'replace-text', 'metaDate', 'metaAuthors']) {
      if ($(id)) $(id).value = '';
    }
    if ($('metaCover')) $('metaCover').replaceChildren(new Option(ui("无封面"), ''));
    if ($('seoCards')) $('seoCards').replaceChildren();
    if ($('galleryList')) $('galleryList').replaceChildren();
    for (const id of ['replace-targets', 'version-list', 'version-diff']) $(id).replaceChildren();
    $('body').value = '';
    $('article-title').textContent = $('remote-body').textContent = '';
    $('workspace').classList.remove('editing');
    inspectorRequested = expanded.matches;
    articleHistories.clear();
    editHistory = beforeSelection = null;
    $('search').placeholder = ui('当前站点全文搜索');
    $('site-name').textContent = ui("当前站点");
    $('article-filter').value = 'all';
    $('search').value = '';
    renderList();
    renderControls();
  }

  function queueWritingSiteRefresh() {
    needsWritingSiteRefresh = true;
    clearTimeout(autosaveTimer);
    renderControls();
  }

  function refreshWritingSiteWhenIdle() {
    if (!needsWritingSiteRefresh || !token || busy || saveBusy || composing || refreshingWritingSite) return;
    needsWritingSiteRefresh = false;
    refreshingWritingSite = true;
    void list().catch(error => {
      if (token && error.status !== 401) notice(error.message);
    }).finally(() => {
      refreshingWritingSite = false;
      renderControls();
    });
  }

  async function perform(work, progress = '') {
    if (busy || saveBusy || composing || needsWritingSiteRefresh || refreshingWritingSite) return;
    busy = true;
    renderControls();
    notice(progress);
    try { await work(); return true; }
    catch (error) { notice(error.message, true); }
    finally { busy = false; renderControls(); processPairingLink(); }
  }

  async function list() {
    const request = ++writingListRequest;
    const includeLocal = Boolean($('includeLocalToggle')?.checked);
    const result = await api('list', includeLocal ? { includeLocal: true } : {});
    if (request !== writingListRequest) return;
    if (!Array.isArray(result?.drafts)) throw new Error(ui("无法读取文章列表，请刷新重试。"));
    $('new-template').replaceChildren(new Option(ui("空白文章"),''), ...(result.templates || []).map(t=>new Option(t.title,t.id)));
    canRemember = result.canRemember === true;
    editorCapabilities = result.editorCapabilities || null;
    capabilities = result.capabilities && typeof result.capabilities === 'object' ? result.capabilities : null;
    updateDeviceProfile(result.device);
    hasAreaList = Array.isArray(result.areas);
    const nextSiteID = result.siteID || '';
    const nextRecoveryScope = typeof result.recoveryScope === 'string' && /^[a-f0-9]{64}$/.test(result.recoveryScope)
      ? result.recoveryScope : null;
    if ((currentSiteID && nextSiteID && currentSiteID !== nextSiteID) ||
        (areaRecoveryScope && areaRecoveryScope !== nextRecoveryScope)) {
      areas.reset();
      changeWritingSite(nextSiteID);
    } else currentSiteID = nextSiteID;
    areaRecoveryScope = nextRecoveryScope;
    areas.setAvailable(result.areas);
    pinKey = result.siteID ? 'repopress.pins.' + result.siteID : '';
    try { const saved = JSON.parse(stored(pinKey) || '[]'); pins = Array.isArray(saved) ? saved : []; }
    catch { pins = []; }
    for (const box of taxonomyEditors) {
      const key = box.dataset.taxonomy;
      const options = [...new Set([...(result[key] || []), ...box.querySelector('textarea').value.split('\n')])].filter(Boolean);
      box.querySelector('datalist').replaceChildren(...options.map(term => new Option(term,term)));
    }
    articles = result.drafts.filter(item => typeof item?.id === 'string' && typeof item.title === 'string');
    $('search').placeholder = ui('当前站点全文搜索');
    $('site-name').textContent = typeof result.siteName === 'string' && result.siteName.trim() ? result.siteName : ui("当前站点");
    if ($('search').value.trim()) searchArticles();
    else renderList();
    renderControls();
  }

  function changeWritingSite(site) {
    clearTimeout(autosaveTimer);
    if (changed()) {
      reviewBeforeSave = true;
      stash();
      if (failedWrites.has(scopedRecoveryKey(article.id,articleSiteID))) {
        notice(ui("修改仅在内存中，请先复制正文再离开"));
      }
    }
    currentSiteID = site;
    articleSiteID = '';
    article = conflict = sourceCheckpoint = null;
    currentIsLocalDraft = reviewBeforeSave = recoveredForManualSave = false;
    clearPlan();
    clearPreview();
    writing.closeOutline();
    closeBodyMatches();
    closeEditorFindBar(false);
    recovery.close();
    articleHistories.clear();
    editHistory = beforeSelection = null;
    $('body').value = '';
    $('article-title').textContent = $('remote-body').textContent = '';
    $('workspace').classList.remove('editing');
    window.dispatchEvent(new CustomEvent('workbench:draft-opened'));
  }

  function stashDiffersFromServer(record, serverDoc) {
    return Core.stashDiffersFromServer(record, serverDoc);
  }

  async function saveBeforeArticleChange() {
    if (!reviewBeforeSave && !recoveredForManualSave && article && changed() && !conflict && !composing && !saveBusy && $('autosave-mac').checked &&
        (article.slug == null || metadata().slug === article.slug)) await save({silent:true});
  }

  const recovery = Recovery.connect({
    $,
    UI,
    Core,
    ui,
    stashStore: RepoPressWorkbenchStash,
    readStash,
    stashDiffersFromServer,
    ownCheckpointKey,
    getOpenArticleID: () => article?.id || null,
    notice,
    rotateWriterID() {
      writerID = Array.from(crypto.getRandomValues(new Uint32Array(4))).join('-');
      remember('repopress.writer', writerID);
    }
  });

  function markOffline() {
    online = false;
    if (changed()) {
      reviewBeforeSave = true;
      stash();
    }
    renderControls();
  }

  async function openArticle(id, forceReview = false) {
    if (article && id !== article.id) await saveBeforeArticleChange();
    const navigation = listNavigationEpoch, session = token, site = currentSiteID;
    const rowHint = articles.find(item => item.id === id);
    const allowLocal = Boolean(rowHint?.localDraft || $('includeLocalToggle')?.checked || (article?.id === id && currentIsLocalDraft));
    const result = validateDoc(await api('open', allowLocal ? { id, localDraft: true } : { id }), id);
    const stillViewing = () => session === token && site === currentSiteID &&
      (!narrow.matches || navigation === listNavigationEpoch);
    if (!stillViewing()) return false;
    stash();
    const resolved = await recovery.resolveCopyForOpen({ id, site, serverDoc: result, forceReview, stillViewing });
    if (resolved.cancelled) return false;
    showArticle(result, resolved.copy);
    return true;
  }

  async function refresh() {
    const keepListVisible = narrow.matches && article && !$('workspace').classList.contains('editing');
    await list();
    const id = article?.id || stored(scopedActiveKey(currentSiteID)) || stored(activeKey);
    if (id && articles.some(item => item.id === id)) {
      await openArticle(id);
      if (keepListVisible && narrow.matches) {
        $('workspace').classList.remove('editing');
        renderInspector();
      }
    }
    else if (id && article?.id === id) {
      notice(ui("Mac 的文章列表中已找不到当前文章，可先复制编辑框中的文字。"));
      return;
    }
    notice();
  }

  function openCapture() {
    if (!workbenchIsNAS || location.pathname !== '/capture' || $('nas-capture')) return;
    const params = new URLSearchParams(location.search || location.hash.slice(1));
    const dialog = document.createElement('dialog');
    dialog.id = 'nas-capture';
    const heading = document.createElement('h2');
    heading.textContent = ui('收集到资料库');
    dialog.setAttribute('aria-label',heading.textContent);
    const title = document.createElement('input');
    title.maxLength=200; title.setAttribute('aria-label',ui('标题'));
    title.value = (params.get('title') || '').slice(0,200);
    const body = document.createElement('textarea');
    body.setAttribute('aria-label',ui('正文')); body.rows=8;
    body.value = [params.get('text'),params.get('url')].filter(Boolean).join('\n\n');
    const status = document.createElement('p');
    status.setAttribute('role','status');
    const cancel = document.createElement('button');
    cancel.textContent = ui('取消'); cancel.onclick=()=>dialog.close();
    const save = document.createElement('button');
    save.textContent = ui('保存笔记');
    save.onclick = async () => {
      if (!(body.value.trim() || title.value.trim())) return;
      save.disabled = cancel.disabled = true;
      try {
        const created = await api('library/create',{ title:title.value,body:body.value });
        dialog.close(); await areas.select('library',{documentID:created.id}); notice(ui('笔记已保存到 Mac。'));
      } catch (error) { status.textContent=error.message; }
      finally { save.disabled = cancel.disabled = false; }
    };
    dialog.oncancel = e => { if (save.disabled) e.preventDefault(); };
    dialog.onclose = () => { history.replaceState(history.state,'','/'); dialog.remove(); };
    dialog.append(heading,title,body,status,cancel,save); document.body.append(dialog);
    dialog.showModal(); title.focus();
  }

  async function loadInitialWorkspace() {
    const session = token;
    await refresh();
    if (session === token) { initialWorkspacePending = false; openCapture(); }
  }

  async function openInitialWorkspace() {
    if (!initialWorkspacePending || !token) return;
    const session = token;
    const ready = await perform(loadInitialWorkspace, ui("正在打开 Mac 工作区…"));
    if (ready && session === token && pinKey && areas.writing) await areas.restoreReader();
  }

  async function returnToWriting() {
    await perform(async () => {
      const openID = article && !changed() && !conflict ? article.id : null;
      const keepListVisible = narrow.matches && article && !$('workspace').classList.contains('editing');
      await list();
      if (openID && article?.id === openID && !changed() && !conflict) {
        if (articles.some(item => item.id === openID)) {
          await openArticle(openID);
          if (keepListVisible && narrow.matches) {
            $('workspace').classList.remove('editing');
            renderInspector();
          }
        } else {
          notice(ui("Mac 的文章列表中已找不到当前文章，可先复制编辑框中的文字。"));
        }
      }
    });
  }

  async function refreshOnReturn() {
    if (!areas.writing || checkingForeground || document.visibilityState !== 'visible' || busy || saveBusy || !token || !article ||
        composing || needsWritingSiteRefresh || refreshingWritingSite || changed() || conflict || publish.hasPlan() ||
        $('outline-dialog').open || !$('preview-panel').hidden) return;
    const current = article;
    const session = token;
    checkingForeground = true;
    try {
      const value = validateDoc(await api('open', currentIsLocalDraft ? { id: current.id, localDraft: true } : { id: current.id }), current.id);
      if (!areas.writing || session !== token || current !== article ||
          busy || saveBusy || composing || changed() || conflict || publish.hasPlan() || $('outline-dialog').open || !$('preview-panel').hidden) return;
      if (value.version === current.version) {
        current.publicationStage = value.publicationStage;
        return;
      }
      const body = $('body');
      const { selectionStart, selectionEnd, scrollTop } = body;
      if (document.activeElement === body && selectionStart !== selectionEnd) return;
      const editing = $('workspace').classList.contains('editing');
      showArticle(value, null);
      $('workspace').classList.toggle('editing', editing);
      body.setSelectionRange(selectionStart, selectionEnd);
      body.scrollTop = scrollTop;
      notice(ui("已读入 Mac 上的新版本。"));
    } catch (error) {
      if (!token && session) notice(error.message);
    } finally {
      checkingForeground = false;
      renderControls();
      processPairingLink();
    }
  }

  async function pair(code) {
    const result = await api('pair', { code, name: savedDeviceName() });
    if (typeof result?.token !== 'string' || !result.token) throw new Error(ui("未收到会话凭据，请重新配对。"));
    // Stash under the old site before a replacement session loads its workspace.
    if (token) expired();
    else stopSSE();
    token = result.token;
    updateDeviceProfile(result.device);
    remember(tokenKey, token);
    $('pair-code').value = '';
    initialWorkspacePending = true;
    renderControls();
    try { await loadInitialWorkspace(); }
    finally { startSSE(); }
  }

  function receivePairingLink() {
    const fragment = new URLSearchParams(location.hash.slice(1));
    if (!fragment.has('code')) return;
    history.replaceState(history.state, '', location.pathname + location.search);
    const code = fragment.get('code').trim();
    if (code && code.length <= 256) {
      pendingPairCode = code;
      processPairingLink();
    }
  }

  function processPairingLink() {
    if (!pendingPairCode || busy || saveBusy || composing || checkingForeground) return;
    const code = pendingPairCode;
    pendingPairCode = null;
    perform(async () => {
      if (token) {
        const existingSession = token;
        try { await api('list'); return; }
        catch (error) {
          // Revocation can close the connection before the old session returns a 401.
          if (token && (token !== existingSession || error.status)) throw error;
        }
      }
      await pair(code);
    }, token ? $('notice').textContent : ui("正在配对…"));
  }

  function scheduleAutosave() {
    clearTimeout(autosaveTimer);
    if (!token || !article || composing || conflict || needsWritingSiteRefresh || refreshingWritingSite) return;
    autosaveTimer = setTimeout(() => { void runAutosave(); }, 3000);
  }

  async function runAutosave() {
    if (!token || !article || composing || conflict || !changed() || needsWritingSiteRefresh || refreshingWritingSite) return;
    if (busy || saveBusy) { scheduleAutosave(); return; }
    stash();
    if (reviewBeforeSave || recoveredForManualSave || !$('autosave-mac').checked) return;
    if (new TextEncoder().encode($('body').value).length > 1024 * 1024) return;
    if (article.slug != null && metadata().slug !== article.slug) return;
    saveBusy = true;
    renderControls();
    try {
      await save({ silent: true });
    } catch (error) {
      notice(error.message);
    } finally {
      saveBusy = false;
      renderControls();
      processPairingLink();
    }
  }

  function editorChanged() {
    closeBodyMatches();
    clearPlan();
    writing.changed(composing);
    if ((!online || !navigator.onLine) && changed()) reviewBeforeSave = true;
    scheduleStash();
    if ($('search').value.trim() && !composing) {
      clearTimeout(localSearchTimer);
      localSearchTimer = setTimeout(renderList, 140);
    }
    scheduleAutosave();
    renderControls();
  }

  function formattedRange(kind, text, start, end) {
    return Core.formattedRange(kind, text, start, end, ui, window.RepoPressWriting?.formatLines);
  }

  function applyFormat(kind) {
    if (composing || busy || !token || !article) return;
    if (kind === 'undo' || kind === 'redo') {
      replayEdit(kind === 'redo');
      return;
    }
    const field = $('body');
    const before = field.value;
    const selection = bodySelection();
    const [start, end] = selection;
    const edit = formattedRange(kind, before, start, end);
    if (!edit) return;
    field.focus({ preventScroll: true });
    field.setRangeText(edit.replacement, edit.from, edit.to);
    field.setSelectionRange(edit.selectFrom, edit.selectTo);
    recordBodyEdit('format', selection);
    editorChanged();
  }

  function snapshot() {
    const source = { id: article.id, version: article.version, body: $('body').value };
    return isSourceOnlyEditor() ? source :
      { ...metadata(), ...source, siteDraft: checkedState(), localDraft: currentIsLocalDraft };
  }

  function editorStillMatches(before) {
    if (!article || before.id !== article.id) return false;
    if (isSourceOnlyEditor()) return article?.id === before.id && before.body === $('body').value;
    const current = metadata();
    return article?.id === before.id && before.body === $('body').value && before.siteDraft === checkedState() &&
      before.title === current.title && before.summary === current.summary &&
      JSON.stringify(before.tags) === JSON.stringify(current.tags) && before.slug === current.slug &&
      JSON.stringify(before.categories) === JSON.stringify(current.categories) &&
      (before.date || '') === (current.date || '') &&
      JSON.stringify(before.authors || []) === JSON.stringify(current.authors || []) &&
      (before.coverAttachmentID || '') === (current.coverAttachmentID || '') &&
      before.isPrivate === current.isPrivate;
  }

  async function watchVersion(action) {
    try { return await action(); }
    catch (error) {
      if (error.status === 409 && article && token) {
        await openArticle(article.id);
        if (conflict) throw new Error(ui("另一端已保存更改。你的文字保留在编辑框，请对照两份版本。"));
      }
      throw error;
    }
  }

  async function save(options = {}) {
    const before = snapshot();
    if (new TextEncoder().encode(before.body).length > 1024 * 1024) {
      throw new Error(ui("正文超过 1 MiB，请缩短后保存。"));
    }
    if (!options.silent && article.slug != null && before.slug !== article.slug) {
      const change = await api('slug-preview', before);
      if (!editorStillMatches(before) || !window.confirm(change.from+' → '+change.to+ui("\n确认修改网址别名？"))) return;
    }

    const recovered = sourceCheckpoint;
    savingArticle = true;
    renderControls();
    let result;
    try { result = validateDoc(await watchVersion(() => api('save', before)), before.id); }
    finally { savingArticle = false; renderControls(); }
    recoveredForManualSave = false;
    if (recovered) void RepoPressWorkbenchStash.remove(recovered, before);
    if (sourceCheckpoint === recovered) sourceCheckpoint = null;
    if (article?.id !== before.id || !token) return;
    if (options.silent) {
      // Advance the persisted baseline without rebuilding panels, moving focus or replacing newer typing.
      if ($('metaDate').value === before.date) showLocalDate(result.date || '');
      article = {...result, _initialDate:result.date || '', _initialAuthorsText:(result.authors || []).join(', ')};
      const row = articles.find(item => item.id === result.id);
      if (row) Object.assign(row, {title:result.title, summary:result.summary, siteDraft:result.siteDraft});
      $('article-title').textContent = result.title;
      stash();
      renderList();
      renderControls();
      if (changed() && !editorStillMatches(before)) scheduleAutosave();
      return;
    }
    const newer = editorStillMatches(before) ? null : { ...snapshot(), version: result.version, reviewBeforeSave };
    showArticle(result, newer);
    if ($('search').value.trim()) searchArticles();
    notice(newer ? ui("刚才提交的版本已保存。编辑框中还有新的修改。") : options.silent ? ui("已自动保存到 Mac。") : ui("已保存到 Mac。"));
    recordTask(ui("保存文章"), ui("已完成"));
  }

  function asBase64(file) {
    return new Promise((resolve, reject) => {
      const reader = new FileReader();
      reader.onload = () => resolve(String(reader.result).split(',')[1]);
      reader.onerror = () => reject(new Error(ui("无法读取图片，请重新选择。")));
      reader.readAsDataURL(file);
    });
  }

  async function uploadInlineImage(file) {
    if (!file || !article || !token || conflict || busy || saveBusy || composing) return;
    const rawName = window.RepoPressAreas.imageUploadName(file);
    if (!rawName) {
      notice(ui("请选择不超过 6 MiB 的 PNG、JPEG、WebP、HEIC 或 HEIF 图片。"));
      return;
    }
    const field = $('body');
    const before = snapshot();
    const cursorOffset = field.selectionStart;
    saveBusy = true;
    renderControls();
    notice(ui("正在上传图片并插入正文…"));
    try {
      const data = await asBase64(file);
      const result = validateDoc(await watchVersion(() => api('image', {
        id: before.id,
        version: before.version,
        name: rawName,
        data,
        cursorOffset,
        bodyMarkdown: before.body,
        autoRename: true,
        localDraft: currentIsLocalDraft
      })), before.id);
      const insertedBody = typeof result.bodyMarkdown === 'string' ? result.bodyMarkdown : result.body;
      const bodyUnchangedWhileUploading = field.value === before.body;
      const current = snapshot();
      const local = { ...current, version:result.version, body:bodyUnchangedWhileUploading ? insertedBody : current.body };
      const copy = stashDiffersFromServer(local, result) ? local : null;
      showArticle({ ...result, body: insertedBody }, copy);
      if (bodyUnchangedWhileUploading && typeof result.cursorOffset === 'number') {
        field.focus({ preventScroll: true });
        field.setSelectionRange(result.cursorOffset, result.cursorOffset);
        renderCursor();
      }
      notice(bodyUnchangedWhileUploading ? ui("图片已保存到 Mac 并插入正文。") : ui("Mac 已插入图片。请对照 Mac 版本和你刚输入的文字。"));
      recordTask(ui("上传图片"), ui("已完成"));
    } catch (error) {
      notice(error.message);
      recordTask(ui("上传图片"), error.message, true);
    } finally {
      saveBusy = false;
      renderControls();
    }
  }

  function looksLikeDelimitedTable(text) {
    return Core.looksLikeDelimitedTable(text);
  }

  function revealEditorPanel(panel) {
    if (narrow.matches) {
      inspectorRequested = false;
      $('workspace').classList.add('editing');
      renderInspector();
    }
    panel.hidden = false;
    panel.scrollIntoView({ block: 'nearest' });
  }

  async function previewSite() {
    rememberPreviewPosition();
    const before = snapshot();
    const result = await watchVersion(() => api('site-preview', { id: before.id, version: before.version }));
    if (!editorStillMatches(before)) { notice(ui("正文有新修改，请保存后再生成站点实景。")); return; }
    if (!['image/png', 'image/jpeg'].includes(result.mimeType) || typeof result.image !== 'string' ||
        !result.image.length || !/^[a-zA-Z0-9+/]+=*$/.test(result.image)) throw new Error(ui("Mac 返回的站点截图无效，请重试。"));
    const image = document.createElement('img');
    image.src = 'data:' + result.mimeType + ';base64,' + result.image;
    image.alt = (result.title || article.title) + ui("的站点实景");
    clearPreview();
    $('preview-content').replaceChildren(image);
    if (result.interactiveURL && ['127.0.0.1','localhost','[::1]'].includes(location.hostname)) {
      const target = new URL(result.interactiveURL);
      if (target.protocol === 'http:' && ['127.0.0.1','localhost','[::1]'].includes(target.hostname)) {
        const link = document.createElement('a'); link.href = target.href; link.target = '_blank';
        link.rel = 'noopener noreferrer'; link.textContent = ui('打开可交互的站点预览');
        $('preview-content').prepend(link);
      }
    }
    $('preview-title').textContent = ui("站点实景");
    revealEditorPanel($('preview-panel'));
    notice();
  }

  const publish = Publish.connect({
    $,
    UI,
    ui,
    api,
    stored,
    remember,
    getToken: () => token,
    isOnline: () => online,
    getArticle: () => article,
    getArticleSiteID: () => articleSiteID,
    getCurrentSiteID: () => currentSiteID,
    getAreaRecoveryScope: () => areaRecoveryScope,
    isLocalDraft: () => currentIsLocalDraft,
    hasConflict: () => Boolean(conflict),
    getReviewBeforeSave: () => reviewBeforeSave,
    getActiveInspectorTab: () => activeInspectorTab,
    isNarrow: () => narrow.matches,
    changed,
    snapshot,
    editorStillMatches,
    watchVersion,
    validateDoc,
    showArticle,
    revealEditorPanel,
    recordTask,
    notice,
    openInspectorTab,
    hideInspectorOnNarrow: () => { inspectorRequested = false; renderInspector(); },
    jumpToHeading: (loc, len) => writing.jumpToHeading(loc, len),
    perform,
    openArticle
  });
  function transferDraftToSite() { return publish.transferDraftToSite(); }
  function preparePublish() { return publish.preparePublish(); }
  function confirmPublish() { return publish.confirmPublish(); }
  function renderPublishReceipt(receipt) { return publish.renderPublishReceipt(receipt); }
  function refreshPublishReceipt() { return publish.refreshPublishReceipt(); }
  function refreshPublishStatusOnly() { return publish.refreshPublishStatusOnly(); }
  function refreshPreflightAndStatus() { return publish.refreshPreflightAndStatus(); }

  async function toggleOutlinePanel() {
    const panel = $('outlinePanel');
    if (!panel || !article || busy || composing) return;
    if (!panel.hidden && !panel.classList.contains('hidden')) {
      writing.closeOutline();
      $('body').focus({ preventScroll: true });
      return;
    }
    await writing.showOutlinePanel();
  }

  $('pair-form').addEventListener('submit', event => {
    event.preventDefault();
    const code = $('pair-code').value.trim();
    if (code) perform(() => pair(code), ui("正在配对…"));
  });
  $('device-profile').addEventListener('click', () => {
    if (!deviceProfile) return;
    $('compact-tools').close();
    $('device-dialog-title').textContent = ui("设备资料");
    $('device-id-label').textContent = ui("设备编号");
    $('device-name-label').textContent = ui("设备名称");
    $('device-short-id').textContent = deviceProfile.id;
    $('device-name').value = deviceProfile.name;
    $('device-name-error').hidden = true;
    $('device-dialog').showModal();
  });
  $('close-device-dialog').addEventListener('click', () => $('device-dialog').close());
  $('device-name-form').addEventListener('submit', async event => {
    event.preventDefault();
    const save = $('save-device-name');
    const errorText = $('device-name-error');
    if (save.disabled) return;
    save.disabled = true;
    errorText.hidden = true;
    try {
      const result = await api('device', { name: $('device-name').value });
      updateDeviceProfile(result.device);
      $('device-dialog').close();
      renderControls();
    } catch (error) {
      errorText.textContent = error.status === 400
        ? ui("请输入不超过 40 个字符的单行设备名称。") : error.message;
      errorText.hidden = false;
    } finally { save.disabled = false; }
  });
  $('remember-device').addEventListener('click', () => perform(async () => {
    const warning = plainHTTP ? ui("HTTP 会明文传输工作区内容和长期设备凭据。仅在自己的可信局域网上记住此设备？") : ui("允许这台设备今后直接打开当前工作台？仅在自己的设备上启用。");
    if (!window.confirm(warning)) return;
    try {
      if (plainHTTP) {
        localStorage.setItem(deviceKeyName + '.check', '1');
        localStorage.removeItem(deviceKeyName + '.check');
      } else if (!deviceKey()) {
        localStorage.setItem(deviceKeyName, crypto.randomUUID());
      }
    } catch { throw new Error(ui("请允许 Safari 保存此站点的数据，再启用记住设备。")); }
    const result = await api('remember');
    updateDeviceProfile(result.device);
    if (plainHTTP) {
      if (!/^[0-9a-f]{64}$/.test(result.deviceKey)) throw new Error(ui("Mac 返回的设备凭据无效，请重新配对。"));
      try { localStorage.setItem(deviceKeyName, result.deviceKey); }
      catch { throw new Error(ui("此设备未能保存凭据，请重新配对。")); }
    }
    stopSSE();
    clearPlan();
    token = deviceSession;
    remember(tokenKey, token);
    startSSE();
    await api('areas', $('includeLocalToggle')?.checked ? { includeLocal: true } : {});
    notice(ui("已记住此设备。将当前地址加入 Safari 书签即可再次打开。"));
  }));
  $('close-session').addEventListener('click', () => perform(async () => {
    const panel = $('area-panel');
    panel.inert = true;
    try {
      if (!await areas.leaveAllowed()) return;
      stopSSE();
      await api('logout');
      areas.clearRecovery();
      try { localStorage.removeItem(deviceKeyName); } catch {}
      expired();
      notice(ui("已断开此设备的会话。"));
    } finally { panel.inert = false; }
  }));
  $('refresh').addEventListener('click', () => {
    if (initialWorkspacePending) void openInitialWorkspace();
    else void perform(refresh, ui("正在读取 Mac 工作区…"));
  });
  $('includeLocalToggle')?.addEventListener('change', () => perform(refresh, ui("正在读取 Mac 工作区…")));
  $('listGroupBy')?.addEventListener('change', renderList);
  $('draft-sort')?.addEventListener('change', renderList);
  $('writing-filter-pills')?.addEventListener('click', event => {
    const pill = event.target.closest('button[data-filter-scope]');
    if (!pill) return;
    $('article-filter').value = pill.dataset.filterScope;
    renderList();
  });
  for (const [id, property] of [['editor-size','--writing-size'],['editor-leading','--writing-leading']]) {
    const select = $(id), key = 'repopress.' + id;
    try {
      const saved = localStorage.getItem(key);
      if ([...select.options].some(option => option.value === saved)) select.value = saved;
    } catch {}
    function applyTypography() {
      document.documentElement.style.setProperty(property, select.value + (id === 'editor-size' ? 'px' : ''));
    }
    applyTypography();
    select.onchange = () => {
      applyTypography();
      try { localStorage.setItem(key,select.value); } catch {}
    };
  }
  try { $('autosave-mac').checked = localStorage.getItem('repopress.autosaveMac') !== '0'; } catch {}
  $('autosave-mac').onchange = () => {
    try { localStorage.setItem('repopress.autosaveMac', $('autosave-mac').checked ? '1' : '0'); } catch {}
    scheduleAutosave();
  };
  $('second-window').onclick = () => {
    if (article) window.open(location.pathname, '_blank');
  };
  async function readRecycleBin() {
    const {items} = await api('recycle-list');
    const rows = items.map(row => {
      const button = document.createElement('button');
      button.textContent = ui('恢复') + ' · ' + row.title;
      button.onclick = () => perform(async () => {
        if (!window.confirm(ui('恢复') + ' · ' + row.title + '？')) return;
        await api('recycle-restore',{id:row.id,version:row.version,confirmed:true});
        await list(); await readRecycleBin(); await openArticle(row.id);
      });
      return button;
    });
    $('recycled-list').replaceChildren(...(rows.length ? rows : [ui('回收站为空')]));
  }
  $('recycled-drafts').ontoggle = () => {
    if ($('recycled-drafts').open) readRecycleBin().catch(error => notice(error.message));
  };
  $('trash-draft').onclick = () => perform(async () => {
    if (!article || changed() || !window.confirm(ui('将此文章移到回收站？关联的仓库文件将加入待清理队列。'))) return;
    await api('trash',{id:article.id,version:article.version,confirmed:true});
    remember(scopedActiveKey(articleSiteID),null);
    clearPreview(); clearPlan(); article = null; conflict = null; remember(activeKey,null);
    await list(); await readRecycleBin(); renderControls(); showList();
  });
  $('format-more').onclick = () => {
    const expanded = $('format-toolbar').classList.toggle('expanded');
    $('format-more').setAttribute('aria-expanded', String(expanded));
  };
  function downloadMarkdown(text, name) {
    const link = document.createElement('a');
    link.href = URL.createObjectURL(new Blob([text], {type:'text/markdown;charset=utf-8'}));
    link.download = name.replace(/[\\/:*?"<>|]/g, '_');
    link.click();
    setTimeout(() => URL.revokeObjectURL(link.href), 10000);
  }
  $('export-body').onclick = () => {
    if (article) downloadMarkdown($('body').value, (metadata().title || 'article') + '.md');
  };
  $('export-md').onclick = () => perform(async () => {
    if (!article) return;
    const file = await api('export-markdown', snapshot());
    downloadMarkdown(file.markdown, file.filename);
  });

  const compactWidth = matchMedia('(max-width:650px)');
  const compactTools = $('compact-tools');
  const compactItems = ['workbench-language','pin-article','show-outline','device-profile','remember-device','close-session'].map(id => {
    const item = $(id), place = document.createComment(id);
    item.before(place);
    return {item,place};
  });
  const listMenus = document.querySelector('.article-list-menus');
  const listItems = [
    [$('article-filter'), $('compact-article-filters')], [document.querySelector('.list-options'), $('compact-article-filters')],
    [$('show-calendar'), $('compact-list-tools')], [$('recycled-drafts'), $('compact-list-tools')]
  ].map(([item, menu]) => {
    const place = document.createComment(item.id || item.className);
    item.before(place);
    return {item, menu, place};
  });
  function arrangeCompactTools() {
    listMenus.hidden = !compactWidth.matches;
    for (const {item, menu, place} of listItems) {
      if (compactWidth.matches) menu.append(item);
      else place.after(item);
    }
    $('compact-device-section').hidden = !compactWidth.matches;
    compactTools.close();
    for (const {item,place} of compactItems) {
      if (compactWidth.matches) $(['pin-article','show-outline'].includes(item.id) ? 'compact-article' : 'compact-device').append(item);
      else place.after(item);
    }
  }
  compactWidth.addEventListener('change', arrangeCompactTools);
  arrangeCompactTools();
  $('compact-open').onclick = () => {
    compactTools.showModal();
  };
  $('find-copies').onclick = () => {
    compactTools.close();
    void perform(() => openArticle(article.id,true));
  };
  $('article-history').onclick = () => {
    compactTools.close();
    openInspectorTab('info');
    $('version-panel').open = true;
    $('version-panel').querySelector('summary').focus();
    $('load-versions').click();
  };
  compactTools.addEventListener('click', event => {
    if (event.target.closest('#show-outline, #pin-article')) compactTools.close();
  }, true);
  $('compact-close').onclick = () => compactTools.close();
  window.addEventListener('workbench-disconnect', () => compactTools.close());
  const search = Search.connect({
    $,
    ui,
    areas,
    cap,
    inspectorTabAvailable,
    sourceOnly: workbenchSourceOnly,
    api,
    stored,
    remember,
    getToken: () => token,
    getArticle: () => article,
    getArticles: () => articles,
    hasConflict: () => Boolean(conflict),
    isBusy: () => busy || saveBusy,
    isSplitViewport: () => splitViewport.matches,
    getPinKey: () => pinKey,
    scopedActiveKey,
    readStash,
    hitForCopy,
    literalPattern,
    locateHit,
    stash,
    notice,
    perform,
    openArticle,
    toggleSplitPreview,
    toggleOutlinePanel,
    openInspectorTab,
    openFindBar: () => openEditorFindBar(false),
    openInlineTitle: () => startInlineTitleEdit(),
    get runFormatTypography() { return (editorCapabilities?.typography ?? workbenchIsLinux) ? runFormatTypography : undefined; },
    openDiagnosticsDialog: () => openDiagnosticsDialog(),
    openBacklinksDialog: () => openBacklinksDialog(),
    exportArticleHTML: printAfter => exportArticleHTML(printAfter),
    openTemplatesDialog: () => openTemplatesDialog(),
    openMetadataBatchDialog: () => openMetadataBatchDialog(),
    openEditorComfortDialog: () => openEditorComfortDialog()
  });
  function sizeFocusViewport() {
    const vv = window.visualViewport;
    if (vv) {
      document.documentElement.style.setProperty('--vvh', vv.height + 'px');
    }
    const workspace = $('workspace');
    if (!workspace?.classList.contains('focused-writing') || !vv) return;
    workspace.style.setProperty('--focus-height', vv.height + 'px');
    workspace.style.setProperty('--focus-top', vv.offsetTop + 'px');
  }
  sizeFocusViewport();
  window.visualViewport?.addEventListener('resize', sizeFocusViewport);
  window.visualViewport?.addEventListener('scroll', sizeFocusViewport);
  $('exit-focus').onclick = () => {
    $('focus-writing').click();
    $('focus-writing').focus();
  };
  $('focus-writing').onclick = () => {
    const focused = $('workspace').classList.toggle('focused-writing');
    $('focus-writing').setAttribute('aria-pressed',String(focused));
    if (focused) {
      sizeFocusViewport();
      $('body').focus({preventScroll:true});
    }
  };
  $('search').addEventListener('input', () => {
    listNavigationEpoch++;
    searchArticles();
  });
  $('search-retry').addEventListener('click', () => { $('search').focus(); searchArticles(); });
  $('search').addEventListener('keydown', event => {
    if (event.isComposing || !['Enter','ArrowDown'].includes(event.key)) return;
    const first = $('drafts').querySelector('button[data-id]');
    if (!first) return;
    event.preventDefault();
    if (event.key === 'Enter') first.click();
    else first.focus();
  });
  $('drafts').addEventListener('keydown', event => {
    if (event.isComposing || !['ArrowDown','ArrowUp'].includes(event.key)) return;
    const row = event.target.closest('li');
    if (!row) return;
    event.preventDefault();
    let cursor = event.key === 'ArrowDown' ? row.nextElementSibling : row.previousElementSibling;
    while (cursor && !cursor.querySelector('button[data-id]')) {
      cursor = event.key === 'ArrowDown' ? cursor.nextElementSibling : cursor.previousElementSibling;
    }
    if (cursor) cursor.querySelector('button[data-id]').focus();
    else if (event.key === 'ArrowUp') $('search').focus();
  });
  $('match-previous').addEventListener('click', () => moveBodyMatch(-1));
  $('match-next').addEventListener('click', () => moveBodyMatch(1));
  $('match-close').addEventListener('click', () => { closeBodyMatches(); $('body').focus(); });
  $('empty-new').onclick = () => $('new').click();
  $('article-filter').addEventListener('change', renderList);
  $('article-info').addEventListener('click', () => $('details-toggle').click());
  $('details-toggle').addEventListener('click', () => {
    $('workspace').classList.remove('focused-writing'); $('focus-writing').setAttribute('aria-pressed','false');
    if (!article) return;
    inspectorRequested = $('inspector').hidden;
    if (inspectorRequested && $('workspace').classList.contains('split-editing')) splitInspectorMode = 'open';
    if (inspectorRequested && narrow.matches) $('workspace').classList.add('editing');
    renderInspector();
    if (inspectorRequested && activeInspectorTab === 'preflight') void refreshPreflightAndStatus();
    if (inspectorRequested && !expanded.matches) $('details-close').focus();
  });
  $('details-close').addEventListener('click', () => {
    inspectorRequested = false;
    renderInspector();
    $('details-toggle').focus();
  });
  $('inspectorTabs')?.addEventListener('click', event => {
    const tabBtn = event.target.closest('button[data-inspector-tab]');
    if (tabBtn) switchInspectorTab(tabBtn.dataset.inspectorTab);
  });
  $('inspectorTabs')?.addEventListener('keydown', event => {
    const tabs = [...($('inspectorTabs')?.querySelectorAll('button[data-inspector-tab]') || [])].filter(button => !button.hidden);
    const idx = tabs.indexOf(event.target);
    if (idx < 0) return;
    let nextIdx = -1;
    if (event.key === 'ArrowRight') nextIdx = (idx + 1) % tabs.length;
    else if (event.key === 'ArrowLeft') nextIdx = (idx - 1 + tabs.length) % tabs.length;
    else if (event.key === 'Home') nextIdx = 0;
    else if (event.key === 'End') nextIdx = tabs.length - 1;
    if (nextIdx >= 0) {
      event.preventDefault();
      switchInspectorTab(tabs[nextIdx].dataset.inspectorTab, true);
    }
  });
  $('preflightRefresh')?.addEventListener('click', () => { void refreshPreflightAndStatus(); });
  $('publish-receipt-title').textContent = ui("本次发布结果");
  $('publish-receipt-refresh').textContent = ui("重新读取发布结果");
  $('publish-receipt-refresh').addEventListener('click', () => { void refreshPublishReceipt(); });
  $('publish-receipt-history').addEventListener('click', () => {
    const id = $('publish-receipt').dataset.id;
    if (id) void areas.select('site', { section: 'history', documentID: id });
  });
  $('outlineClose')?.addEventListener('click', () => {
    writing.closeOutline();
    $('body').focus({ preventScroll: true });
  });
  expanded.addEventListener('change', () => {
    inspectorRequested = expanded.matches;
    renderInspector();
  });
  narrow.addEventListener('change', () => {
    if (narrow.matches) inspectorRequested = false;
    renderInspector();
  });
  $('drafts').addEventListener('click', event => {
    const button = event.target.closest('button[data-id]');
    if (button) perform(async () => {
      const epoch = searchEpoch, hit = displayedHits.get(button);
      const stillViewing = await openArticle(button.dataset.id);
      if (stillViewing && epoch === searchEpoch) locateHit(hit);
    });
  });
  $('drafts').addEventListener('contextmenu', event => {
    const btn = event.target.closest('button[data-id]');
    if (!btn) return;
    const id = btn.dataset.id;
    const item = articles.find(row => row.id === id);
    if (!item) return;
    event.preventDefault();
    const isPinned = pins.includes(id);
    const entries = [
      { label: ui("打开"), action: () => perform(() => openArticle(id)) },
      { label: isPinned ? ui("取消固定") : ui("固定标签页"), action: () => togglePinID(id) },
      { label: ui("在新窗口编辑"), action: () => window.open(location.pathname, '_blank') },
      { separator: true },
      {
        label: ui("复制标题"),
        action: () => navigator.clipboard?.writeText(item.title || '').then(
          () => notice(ui("已复制文章标题。")),
          () => notice(ui("无法写入剪贴板。"))
        )
      }
    ];
    if (cap('recycleBin') && !item.localDraft && article?.id === id && !changed() && !conflict) {
      entries.push({ separator: true }, {
        label: ui("移到回收站"),
        danger: true,
        action: () => $('trash-draft').click()
      });
    }
    openWritingContextMenu(event.clientX, event.clientY, entries);
  });

  // Inline click-to-edit title synced with #edit-title
  let inlineTitleBefore = '';
  function startInlineTitleEdit() {
    if (!article || isSourceOnlyEditor() || busy || composing) return;
    const titleEl = $('article-title');
    const inlineInput = $('article-title-inline');
    if (!titleEl || !inlineInput) return;
    inlineTitleBefore = $('edit-title').value;
    inlineInput.value = inlineTitleBefore;
    titleEl.hidden = true;
    inlineInput.hidden = false;
    inlineInput.focus();
    inlineInput.select();
  }
  function finishInlineTitleEdit(revert = false, focusBody = false) {
    const titleEl = $('article-title');
    const inlineInput = $('article-title-inline');
    if (!titleEl || !inlineInput || inlineInput.hidden) return;
    const nextValue = revert ? inlineTitleBefore : inlineInput.value.trim();
    if ($('edit-title').value !== nextValue) {
      $('edit-title').value = nextValue;
      editorChanged();
    }
    titleEl.textContent = $('edit-title').value || ui("无标题文章");
    inlineInput.hidden = true;
    titleEl.hidden = false;
    if (focusBody) $('body').focus({ preventScroll: true });
  }
  $('article-title')?.addEventListener('click', startInlineTitleEdit);
  $('article-title')?.addEventListener('keydown', event => {
    if (event.key === 'Enter' || event.key === ' ') {
      event.preventDefault();
      startInlineTitleEdit();
    }
  });
  $('article-title-inline')?.addEventListener('input', () => {
    const val = $('article-title-inline').value;
    $('edit-title').value = val;
    $('article-title').textContent = val || ui("无标题文章");
    editorChanged();
  });
  $('article-title-inline')?.addEventListener('keydown', event => {
    if (event.isComposing) return;
    if (event.key === 'Enter') {
      event.preventDefault();
      finishInlineTitleEdit(false, true);
    } else if (event.key === 'Escape') {
      event.preventDefault();
      finishInlineTitleEdit(true, false);
      $('article-title').focus({ preventScroll: true });
    }
  });
  $('article-title-inline')?.addEventListener('blur', () => finishInlineTitleEdit(false, false));

  // Inline Find & Replace bar (⌘F / Ctrl+F)
  let editorFindMatches = [];
  let editorFindIndex = -1;
  let editorFindCase = false;
  let editorFindRegex = false;
  function buildEditorFindRegex(term) {
    if (!term) return null;
    const flags = editorFindCase ? 'g' : 'gi';
    const source = editorFindRegex ? term : term.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
    return new RegExp(source, flags);
  }
  function computeEditorFindMatches(jump = false) {
    const input = $('editor-find-input');
    const countEl = $('editor-find-count');
    if (!input || !countEl) return;
    const term = input.value;
    editorFindMatches = [];
    editorFindIndex = -1;
    if (!term) {
      countEl.textContent = '';
      return;
    }
    let rx;
    try {
      rx = buildEditorFindRegex(term);
    } catch {
      countEl.textContent = ui("正则无效");
      return;
    }
    const text = $('body').value;
    let match;
    while ((match = rx.exec(text)) !== null) {
      if (match[0].length === 0) {
        rx.lastIndex += 1;
        continue;
      }
      editorFindMatches.push({ start: match.index, length: match[0].length });
      if (editorFindMatches.length >= 2000) break;
    }
    if (!editorFindMatches.length) {
      countEl.textContent = ui("无匹配");
      return;
    }
    const caret = $('body').selectionStart;
    const nextIdx = editorFindMatches.findIndex(m => m.start >= caret);
    editorFindIndex = nextIdx >= 0 ? nextIdx : 0;
    countEl.textContent = (editorFindIndex + 1) + ' / ' + editorFindMatches.length;
    if (jump) {
      const hit = editorFindMatches[editorFindIndex];
      writing.jumpToHeading(hit.start, hit.length);
      input.focus({ preventScroll: true });
    }
  }
  function stepEditorFind(delta) {
    if (!editorFindMatches.length) {
      computeEditorFindMatches(true);
      return;
    }
    editorFindIndex = (editorFindIndex + delta + editorFindMatches.length) % editorFindMatches.length;
    const hit = editorFindMatches[editorFindIndex];
    $('editor-find-count').textContent = (editorFindIndex + 1) + ' / ' + editorFindMatches.length;
    writing.jumpToHeading(hit.start, hit.length);
  }
  function openEditorFindBar(showReplace = false) {
    if (!article) return;
    const bar = $('editor-find-bar');
    const input = $('editor-find-input');
    if (!bar || !input) return;
    bar.hidden = false;
    $('open-find')?.setAttribute('aria-expanded', 'true');
    if (showReplace) {
      $('editor-replace-row').hidden = false;
      $('editor-find-replace-toggle')?.setAttribute('aria-expanded', 'true');
    }
    const field = $('body');
    if (field && field.selectionStart !== field.selectionEnd) {
      const selected = field.value.slice(field.selectionStart, field.selectionEnd);
      if (selected.length <= 120 && !selected.includes('\n')) input.value = selected;
    }
    input.focus();
    input.select();
    computeEditorFindMatches(false);
  }
  function closeEditorFindBar(restoreFocus = true) {
    const bar = $('editor-find-bar');
    if (!bar || bar.hidden) return;
    bar.hidden = true;
    $('open-find')?.setAttribute('aria-expanded', 'false');
    editorFindMatches = [];
    editorFindIndex = -1;
    if ($('editor-find-count')) $('editor-find-count').textContent = '';
    if (restoreFocus && article) $('body').focus({ preventScroll: true });
  }
  $('editor-find-input')?.addEventListener('input', () => computeEditorFindMatches(true));
  $('editor-find-input')?.addEventListener('keydown', event => {
    if (event.isComposing) return;
    if (event.key === 'Enter') {
      event.preventDefault();
      stepEditorFind(event.shiftKey ? -1 : 1);
      $('editor-find-input').focus({ preventScroll: true });
    } else if (event.key === 'Escape') {
      event.preventDefault();
      closeEditorFindBar(true);
    }
  });
  $('editor-replace-input')?.addEventListener('keydown', event => {
    if (event.isComposing) return;
    if (event.key === 'Escape') {
      event.preventDefault();
      closeEditorFindBar(true);
    }
  });
  $('editor-find-prev')?.addEventListener('click', () => stepEditorFind(-1));
  $('editor-find-next')?.addEventListener('click', () => stepEditorFind(1));
  $('editor-find-close')?.addEventListener('click', () => closeEditorFindBar(true));
  $('editor-find-case')?.addEventListener('click', () => {
    editorFindCase = !editorFindCase;
    $('editor-find-case').setAttribute('aria-pressed', String(editorFindCase));
    $('editor-find-case').classList.toggle('is-active', editorFindCase);
    computeEditorFindMatches(true);
  });
  $('editor-find-regex')?.addEventListener('click', () => {
    editorFindRegex = !editorFindRegex;
    $('editor-find-regex').setAttribute('aria-pressed', String(editorFindRegex));
    $('editor-find-regex').classList.toggle('is-active', editorFindRegex);
    computeEditorFindMatches(true);
  });
  $('editor-find-replace-toggle')?.addEventListener('click', () => {
    const row = $('editor-replace-row');
    if (!row) return;
    row.hidden = !row.hidden;
    $('editor-find-replace-toggle').setAttribute('aria-expanded', String(!row.hidden));
    if (!row.hidden) $('editor-replace-input')?.focus();
  });
  $('editor-replace-one')?.addEventListener('click', () => {
    if (!article || busy || composing) return;
    if (!editorFindMatches.length) computeEditorFindMatches(false);
    if (!editorFindMatches.length) return notice(ui("本文没有匹配的文字。"));
    const hit = editorFindMatches[Math.max(0, editorFindIndex)];
    const field = $('body');
    const replacement = $('editor-replace-input').value;
    const beforeSel = bodySelection();
    field.setRangeText(replacement, hit.start, hit.start + hit.length, 'end');
    recordBodyEdit('replace', beforeSel);
    editorChanged();
    computeEditorFindMatches(true);
  });
  $('editor-replace-all')?.addEventListener('click', () => {
    if (!article || busy || composing) return;
    const term = $('editor-find-input').value;
    if (!term) return notice(ui("请输入要查找的文字。"));
    let rx;
    try { rx = buildEditorFindRegex(term); }
    catch { return notice(ui("正则无效")); }
    const field = $('body');
    const replacement = $('editor-replace-input').value;
    let count = 0;
    const nextBody = field.value.replace(rx, match => {
      if (!match.length) return match;
      count += 1;
      return replacement;
    });
    if (!count) return notice(ui("本文没有匹配的文字。"));
    if (new TextEncoder().encode(nextBody).length > 1024 * 1024) {
      return notice(ui("替换后的正文超过编辑上限。"));
    }
    const beforeSel = bodySelection();
    field.value = nextBody;
    recordBodyEdit('replace', beforeSel);
    editorChanged();
    computeEditorFindMatches(false);
    notice(ui("已替换 ") + count + ui(" 处匹配。"));
  });
  $('back-to-list').addEventListener('click', () => showList());
  $('new').addEventListener('click', () => {
    $('new-title').value = '';
    $('new-dialog').showModal();
    $('new-title').focus();
  });
  $('cancel-new').addEventListener('click', () => $('new-dialog').close());
  $('new-form').addEventListener('submit', event => {
    event.preventDefault();
    const title = $('new-title').value.trim();
    if (!title) return;
    $('new-dialog').close();
    perform(async () => {
      await saveBeforeArticleChange();
      const payload = { title, template:$('new-template').value || undefined };
      const requestKey = 'repopress.sourceCreate.' + currentSiteID;
      if (workbenchSourceOnly) {
        let pending;
        try { pending = JSON.parse(stored(requestKey)); } catch {}
        payload.requestID = pending?.title === title ? pending.requestID : crypto.randomUUID();
        remember(requestKey, JSON.stringify({ title, requestID: payload.requestID }));
      }
      const result = validateDoc(await api('create', payload), undefined);
      if (workbenchSourceOnly) remember(requestKey, null);
      stash();
      articles = [{ id: result.id, title: result.title }, ...articles.filter(item => item.id !== result.id)];
      $('search').value = '';
      searchArticles();
      $('article-filter').value = 'all';
      showArticle(result, null);
      $('body').focus();
      notice(ui("已在 Mac 创建草稿。"));
    }, ui("正在创建草稿…"));
  });

  const slashCommands = new Map([['/h1','h1'],['/h2','h2'],['/h3','h3'],['/quote','quote'],['/task','task'],['/list','bullet'],['/ol','numbered']]);
  $('body').addEventListener('keydown', event => {
    if (event.key !== 'Enter' || event.isComposing || composing || busy || !article) return;
    const field = $('body'), cursor = field.selectionStart;
    if (cursor !== field.selectionEnd) return;
    const start = field.value.lastIndexOf('\n',cursor-1)+1;
    const command = slashCommands.get(field.value.slice(start,cursor));
    if (!command || (field.value[cursor] && field.value[cursor] !== '\n')) return;
    event.preventDefault(); field.setRangeText('',start,cursor,'start');applyFormat(command);
  });
  $('body').addEventListener('input', event => {
    if (!composing && !event.isComposing && editHistory) {
      if (event.inputType === 'historyUndo' || event.inputType === 'historyRedo') {
        $('body').value = editHistory.text;
        if (beforeSelection) $('body').setSelectionRange(...beforeSelection);
        replayEdit(event.inputType === 'historyRedo');
      } else {
        recordBodyEdit(event.inputType, beforeSelection);
      }
      beforeSelection = null;
    }
    editorChanged();
  });
  $('body').addEventListener('paste', event => {
    if (workbenchSourceOnly || !article || !token || busy || composing) return;
    const clipboard = event.clipboardData;
    if (!clipboard) return;
    let imageFile = null;
    if (clipboard.items) {
      for (const item of clipboard.items) {
        if (item.kind === 'file' && item.type.startsWith('image/')) {
          imageFile = item.getAsFile();
          if (imageFile) break;
        }
      }
    }
    if (!imageFile && clipboard.files?.length) {
      imageFile = [...clipboard.files].find(f => f.type.startsWith('image/') || /\.(png|jpe?g|webp|heic|heif)$/i.test(f.name)) || null;
    }
    if (imageFile) {
      event.preventDefault();
      void uploadInlineImage(imageFile);
      return;
    }
    const text = clipboard.getData('text/plain');
    if (looksLikeDelimitedTable(text)) {
      event.preventDefault();
      const field = $('body');
      const sel = bodySelection();
      const [start, end] = sel;
      const beforeValue = field.value;
      const draftID = article.id;
      void api('editor/table-paste', {
        text,
        bodyMarkdown: beforeValue,
        location: start,
        length: end - start,
        selectionStart: start,
        selectionEnd: end
      }).then(result => {
        if (article?.id !== draftID || field.value !== beforeValue) return;
        field.focus({ preventScroll: true });
        if (result?.converted && typeof result.replacement === 'string') {
          const from = result.range?.location ?? start;
          const len = result.range?.length ?? (end - start);
          field.setRangeText(result.replacement, from, from + len, 'end');
          if (result.selection && typeof result.selection.location === 'number') {
            field.setSelectionRange(result.selection.location, result.selection.location + (result.selection.length || 0));
          }
          notice(ui("已自动转换为 Markdown 表格。"));
        } else {
          field.setRangeText(text, start, end, 'end');
        }
        recordBodyEdit('paste', sel);
        editorChanged();
      }).catch(() => {
        if (article?.id !== draftID || field.value !== beforeValue) return;
        field.focus({ preventScroll: true });
        field.setRangeText(text, start, end, 'end');
        recordBodyEdit('paste', sel);
        editorChanged();
      });
      return;
    }
    const trimmedPaste = (text || '').trim();
    if (/^https?:\/\/\S+$/i.test(trimmedPaste)) {
      let cleanURL = trimmedPaste;
      let cleanedTracking = false;
      try {
        const parsed = new URL(trimmedPaste);
        const stripRe = /^(?:utm_[a-z0-9_]+|fbclid|gclid|mc_cid|mc_eid|spm|igshid|si|ref_src|ref_url|_hsenc|_hsmi)$/i;
        for (const k of [...parsed.searchParams.keys()]) {
          if (stripRe.test(k)) {
            parsed.searchParams.delete(k);
            cleanedTracking = true;
          }
        }
        cleanURL = parsed.toString();
      } catch {}
      const field = $('body');
      const sel = bodySelection();
      const [start, end] = sel;
      const selected = field.value.slice(start, end);
      if (start !== end && !selected.includes('\n') && !/^https?:\/\//i.test(selected.trim())) {
        event.preventDefault();
        field.setRangeText('[' + selected + '](' + cleanURL + ')', start, end, 'end');
        recordBodyEdit('paste', sel);
        editorChanged();
        notice(cleanedTracking ? ui("已包裹为链接并清理追踪参数。") : ui("已包裹选中文字为链接。"));
      } else if (cleanedTracking) {
        event.preventDefault();
        field.setRangeText(cleanURL, start, end, 'end');
        recordBodyEdit('paste', sel);
        editorChanged();
        notice(ui("已清理链接追踪参数。"));
      }
    }
  });
  $('body').addEventListener('dragover', event => {
    if (!article || !token || busy) return;
    if (!workbenchSourceOnly && event.dataTransfer?.types?.includes('Files')) {
      event.preventDefault();
      $('body').classList.add('dragover');
    }
  });
  $('body').addEventListener('dragleave', () => {
    $('body').classList.remove('dragover');
  });
  $('body').addEventListener('drop', event => {
    $('body').classList.remove('dragover');
    if (!article || !token || busy) return;
    const files = [...(event.dataTransfer?.files || [])];
    if (workbenchSourceOnly && files.length) { event.preventDefault(); return; }
    const imageFile = files.find(f => f.type.startsWith('image/') || /\.(png|jpe?g|webp|heic|heif)$/i.test(f.name));
    if (imageFile) {
      event.preventDefault();
      void uploadInlineImage(imageFile);
    }
  });

  for (const event of ['selectionchange', 'select', 'click', 'keyup']) {
    $('body').addEventListener(event, renderCursor);
  }
  document.addEventListener('selectionchange', () => {
    if (document.activeElement === $('body')) renderCursor();
  });
  $('format-toolbar').addEventListener('mousedown', event => {
    if (event.target.closest('button[data-format], button[data-fmt], button[data-action]')) event.preventDefault();
  });
  $('format-toolbar').addEventListener('click', event => {
    const findBtn = event.target.closest('button[data-action="find"]');
    if (findBtn && !findBtn.disabled) {
      if ($('editor-find-bar') && !$('editor-find-bar').hidden) closeEditorFindBar(true);
      else openEditorFindBar(false);
      return;
    }
    const outlineBtn = event.target.closest('button[data-action="outline"]');
    if (outlineBtn && !outlineBtn.disabled) {
      void toggleOutlinePanel();
      return;
    }
    const button = event.target.closest('button[data-format], button[data-fmt]');
    if (button && !button.disabled) applyFormat(button.dataset.format || button.dataset.fmt);
  });
  $('format-toolbar').addEventListener('change', event => {
    if (!event.target.matches('select.format-choice')) return;
    const kind = event.target.value;
    event.target.selectedIndex = 0;
    applyFormat(kind);
  });
  $('body').addEventListener('beforeinput', event => {
    if (composing || event.isComposing) return;
    beforeSelection = bodySelection();
    if (event.cancelable && (event.inputType === 'historyUndo' || event.inputType === 'historyRedo')) {
      event.preventDefault();
      replayEdit(event.inputType === 'historyRedo');
    }
  });
  for (const id of ['edit-title', 'edit-summary', 'edit-tags','edit-slug','edit-categories', 'metaDate', 'metaAuthors', 'metaCover']) {
    if ($(id)) {
      $(id).addEventListener('input', () => {
        if (id === 'edit-title') {
          $('article-title').textContent = $('edit-title').value || ui("无标题文章");
        }
        editorChanged();
      });
      if ($(id).tagName === 'SELECT') $(id).addEventListener('change', editorChanged);
    }
  }
  $('replace-all').addEventListener('click', () => {
    const find = $('find-text').value;
    const field = $('body');
    if (!find) return notice(ui("请输入要查找的文字。"));
    const matches = field.value.split(find);
    if (matches.length === 1) return notice(ui("本文没有匹配的文字。"));
    const replacement = $('replace-text').value;
    if (field.value.length + (replacement.length - find.length) * (matches.length - 1) > 1024 * 1024)
      return notice(ui("替换后的正文超过编辑上限。"));
    if (!window.confirm(ui("替换本文中的 ") + (matches.length - 1) + ui(" 处匹配？"))) return;
    const selection = bodySelection();
    field.value = matches.join(replacement);
    recordBodyEdit('replace', selection);
    editorChanged();
  });
  $('create-version').addEventListener('click', () => perform(async () => {
    await api('snapshot', {id: article.id, version: article.version, localDraft: currentIsLocalDraft});
    notice(ui("已保存版本快照。"));
  }, ui("正在保存版本…")));
  $('replace-batch').addEventListener('click', () => perform(async () => {
    const targets = [...$('replace-targets').querySelectorAll('input:checked')].map(input => ({id: input.value}));
    const maximumTargets = editorCapabilities?.maximumReplaceTargets ?? (workbenchIsLinux ? 200 : 32);
    if (!targets.length || targets.length > maximumTargets) {
      throw new Error(maximumTargets === 200 ? ui("请选择 1–200 篇文章。") : ui("请选择 1–32 篇文章。"));
    }
    const query = $('find-text').value;
    if (!query) throw new Error(ui("请输入要查找的文字。"));
    const replacement = $('replace-text').value;
    const includeLocal = Boolean($('includeLocalToggle')?.checked);
    const regex = Boolean($('replace-regex')?.checked);
    const caseSensitive = $('replace-case') ? Boolean($('replace-case').checked) : true;
    const wholeWord = Boolean($('replace-whole-word')?.checked);
    const preview = await api('replace-preview', {query, replacement, targets, includeLocal, regex, caseSensitive, wholeWord});
    if (!preview.items.length) return notice(ui("所选文章没有需要替换的匹配。"));
    const listText = preview.items.map(row => row.title + ' · ' + row.count + ui(" 处")).join('\n');
    if (!window.confirm(ui("将「") + query + ui("」替换为「") + replacement + ui("」？") + '\n' + listText)) return;
    const confirmed = await api('replace-confirm', {
      query, replacement, includeLocal, regex, caseSensitive, wholeWord,
      targets: preview.items.map(({id, version}) => ({id, version}))
    });
    if (confirmed?.rollbackID) {
      const rbBtn = $('replace-rollback-btn');
      if (rbBtn) { rbBtn.dataset.rollbackId = confirmed.rollbackID; rbBtn.hidden = false; }
    }
    await openArticle(article.id);
    notice(ui("已替换并保存 ") + preview.items.length + ui(" 篇文章，原文可在版本历史中查看。"));
  }, ui("正在核对文章…")));

  // --- Enhanced Writing Tools, Private Flag, Comfort Preferences & Dialogs ---
  if (workbenchIsLinux && !workbenchSourceOnly && $('site-draft-option') && !$('private-article-option')) {
    const privLabel = document.createElement('label');
    privLabel.id = 'private-article-option';
    privLabel.className = $('site-draft-option').className || 'draft-toggle';
    const privInput = document.createElement('input');
    privInput.id = 'article-private';
    privInput.type = 'checkbox';
    privInput.addEventListener('change', editorChanged);
    privLabel.append(privInput, document.createTextNode(' ' + ui("私密文章（不发往云端 AI）")));
    $('site-draft-option').after(privLabel);
  }

  if (workbenchIsLinux && !workbenchSourceOnly && $('replace-batch') && !$('replace-regex')) {
    const optsRow = document.createElement('div');
    optsRow.className = 'replace-options-row';
    const makeOpt = (id, label, checked = false) => {
      const lb = document.createElement('label');
      lb.className = 'inline-check';
      const cb = document.createElement('input');
      cb.type = 'checkbox';
      cb.id = id;
      cb.checked = checked;
      lb.append(cb, document.createTextNode(' ' + label));
      return lb;
    };
    optsRow.append(
      makeOpt('replace-regex', ui("正则"), false),
      makeOpt('replace-case', ui("区分大小写"), true),
      makeOpt('replace-whole-word', ui("整词"), false)
    );
    $('replace-batch').before(optsRow);
    const rbBtn = document.createElement('button');
    rbBtn.type = 'button';
    rbBtn.id = 'replace-rollback-btn';
    rbBtn.textContent = ui("回滚上次批量替换");
    rbBtn.onclick = () => perform(async () => {
      let rollbackID = rbBtn.dataset.rollbackId;
      if (!rollbackID) {
        const listRes = await api('replace-rollbacks', {});
        rollbackID = listRes?.rollbacks?.[0]?.id;
      }
      if (!rollbackID) return notice(ui("暂无可回滚的批量替换记录。"));
      if (!window.confirm(ui("确定回滚最近一次批量替换？"))) return;
      const res = await api('replace-rollback', { rollbackID });
      if (res.conflicts?.length) {
        notice(res.conflicts.map(item => item.title + ' · ' +
          (item.reasonCode === 'missing' ? ui("文件已不存在") : ui("文件在批量替换后又被修改"))).join('\n'));
        return;
      }
      delete rbBtn.dataset.rollbackId;
      if (article?.id) await openArticle(article.id);
      notice(ui("已回滚 ") + (res.restored || 0) + ui(" 篇文章。"));
    }, ui("正在回滚批量替换…"));
    $('replace-batch').after(rbBtn);
  }

  function applyEditorComfort() {
    let theme = 'system', font = 'sans', width = 'standard', typewriter = false;
    try {
      theme = localStorage.getItem('repopress.editorTheme') || 'system';
      font = localStorage.getItem('repopress.editorFont') || 'sans';
      width = localStorage.getItem('repopress.editorWidth') || 'standard';
      typewriter = localStorage.getItem('repopress.typewriter') === '1';
    } catch {}
    document.documentElement.dataset.editorTheme = theme;
    document.documentElement.dataset.editorFont = font;
    const widthMap = { narrow: '62ch', standard: '74ch', wide: '92ch' };
    document.documentElement.style.setProperty('--writing-measure', widthMap[width] || '74ch');
    document.documentElement.dataset.typewriter = typewriter ? '1' : '0';
  }
  if (workbenchIsLinux && !workbenchSourceOnly) applyEditorComfort();

  let typewriterTimer = 0;
  function maybeTypewriterScroll() {
    if (document.documentElement.dataset.typewriter !== '1') return;
    const field = $('body');
    if (!field || document.activeElement !== field || field.scrollHeight <= field.clientHeight) return;
    clearTimeout(typewriterTimer);
    typewriterTimer = setTimeout(() => {
      if (document.activeElement !== field || document.documentElement.dataset.typewriter !== '1') return;
      const lineH = parseFloat(getComputedStyle(field).lineHeight) || 26;
      const targetTop = Math.max(0, writing.caretLineTop(field.selectionStart) - field.clientHeight * 0.42);
      if (Math.abs(field.scrollTop - targetTop) > lineH * 2) {
        field.scrollTop = targetTop;
      }
    }, 60);
  }
  $('body')?.addEventListener('keyup', maybeTypewriterScroll);
  $('body')?.addEventListener('input', maybeTypewriterScroll);

  function createWritingModal(id, titleText) {
    document.getElementById(id)?.remove();
    const dlg = document.createElement('dialog');
    dlg.id = id;
    dlg.className = 'writing-tool-dialog';
    const hdr = document.createElement('div');
    hdr.className = 'section-heading';
    const h2 = document.createElement('h2');
    h2.textContent = titleText;
    const closeBtn = document.createElement('button');
    closeBtn.type = 'button';
    closeBtn.textContent = ui("关闭");
    closeBtn.onclick = () => dlg.close();
    hdr.append(h2, closeBtn);
    dlg.append(hdr);
    dlg.addEventListener('click', e => { if (e.target === dlg) dlg.close(); });
    dlg.addEventListener('close', () => dlg.remove());
    document.body.append(dlg);
    return dlg;
  }

  function runFormatTypography() {
    if (!article || conflict || workbenchSourceOnly) return;
    void perform(async () => {
      const field = $('body');
      const before = snapshot();
      const res = await api('editor/format-typography', { bodyMarkdown: before.body });
      if (!editorStillMatches(before)) return;
      if (!res?.changed || typeof res.formatted !== 'string') {
        notice(ui("当前排版已规范，无需调整。"));
        return;
      }
      const sel = bodySelection();
      field.value = res.formatted;
      recordBodyEdit('typography', sel);
      editorChanged();
      notice(ui("已完成中英文排版优化。"));
    }, ui("正在优化排版…"));
  }

  function diagnosticMessage(issue) {
    switch (issue.kind) {
      case 'headingSkip': return ui("标题层级跳跃") + ' · H' + issue.previousLevel + ' → H' + issue.level;
      case 'duplicateHeading': return ui("重复标题") + ' · ' + issue.detail;
      case 'missingAlt': return ui("图片缺少替代文字") + ' · ' + issue.detail;
      case 'chineseOrderedList': return ui("有序列表应使用英文句点");
      case 'bareURL': return ui("未格式化的链接") + ' · ' + issue.detail;
      case 'brokenWikilink': return ui("未找到双链目标") + ' · ' + issue.detail;
      case 'unclosedFence': return ui("代码围栏未闭合");
      case 'undefinedFootnote': return ui("缺少脚注定义") + ' · [^' + issue.detail + ']';
      default: return issue.message;
    }
  }

  function openDiagnosticsDialog() {
    if (!article || workbenchSourceOnly) return;
    void perform(async () => {
      const field = $('body');
      const dlg = createWritingModal('diagnostics-dialog', ui("Markdown 文档诊断"));
      const bodyBox = document.createElement('div');
      bodyBox.className = 'writing-tool-body';
      dlg.append(bodyBox);
      async function refreshDiag() {
        const before = snapshot();
        const res = await api('editor/diagnostics', { bodyMarkdown: before.body });
        if (!dlg.isConnected || !editorStillMatches(before)) return;
        const issues = Array.isArray(res?.issues) ? res.issues : [];
        diagnosedSource = before.body;
        diagnosticLines = new Set(issues.map(issue => issue.line));
        scheduleColorSource(before.body);
        bodyBox.replaceChildren();
        if (!issues.length) {
          const ok = document.createElement('p');
          ok.className = 'muted';
          ok.textContent = ui("未发现格式、标题层级、链接或脚注问题。");
          bodyBox.append(ok);
          return;
        }
        const ul = document.createElement('ul');
        ul.className = 'writing-tool-list';
        for (const issue of issues) {
          const li = document.createElement('li');
          li.className = 'writing-tool-row';
          const info = document.createElement('div');
          const badge = document.createElement('span');
          badge.className = 'status-badge ' + (issue.severity === 'error' ? 'is-error' : 'is-warn');
          badge.textContent = ui("第 ") + issue.line + ui(" 行");
          const msg = document.createElement('span');
          msg.textContent = ' ' + diagnosticMessage(issue);
          info.append(badge, msg);
          const acts = document.createElement('div');
          acts.className = 'writing-tool-actions';
          const jumpBtn = document.createElement('button');
          jumpBtn.type = 'button';
          jumpBtn.textContent = ui("定位");
          jumpBtn.onclick = () => {
            dlg.close();
            const lines = field.value.split('\n');
            let off = 0;
            for (let k = 0; k < Math.max(0, issue.line - 1) && k < lines.length; k++) off += lines[k].length + 1;
            writing.jumpToHeading(off, (lines[issue.line - 1] || '').length);
          };
          acts.append(jumpBtn);
          if (issue.quickFix?.range && typeof issue.quickFix.replacement === 'string') {
            const fixBtn = document.createElement('button');
            fixBtn.type = 'button';
            fixBtn.textContent = ui("一键修复");
            fixBtn.onclick = () => {
              if (!editorStillMatches(before)) return;
              bodyBox.replaceChildren();
              const { location, length } = issue.quickFix.range;
              const sel = bodySelection();
              field.setRangeText(issue.quickFix.replacement, location, location + length, 'end');
              recordBodyEdit('quickfix', sel);
              editorChanged();
              void refreshDiag().catch(error => notice(error.message, true));
            };
            acts.append(fixBtn);
          }
          li.append(info, acts);
          ul.append(li);
        }
        bodyBox.append(ul);
      }
      await refreshDiag();
      dlg.showModal();
    }, ui("正在诊断文章…"));
  }

  function openBacklinksDialog() {
    if (!article || workbenchSourceOnly) return;
    void perform(async () => {
      const res = await api('editor/backlink', { id: article.id });
      const dlg = createWritingModal('backlinks-dialog', ui("文章双向链接"));
      const wrap = document.createElement('div');
      wrap.className = 'writing-tool-body';
      const renderSection = (heading, items) => {
        const sec = document.createElement('section');
        const h3 = document.createElement('h3');
        h3.textContent = heading + ' (' + items.length + ')';
        sec.append(h3);
        if (!items.length) {
          const p = document.createElement('p');
          p.className = 'muted';
          p.textContent = ui("暂无关联文章。");
          sec.append(p);
        } else {
          const ul = document.createElement('ul');
          ul.className = 'writing-tool-list';
          for (const item of items) {
            const li = document.createElement('li');
            const btn = document.createElement('button');
            btn.type = 'button';
            btn.className = 'writing-tool-link';
            btn.textContent = item.title + (item.excerpt ? ' · ' + item.excerpt : '');
            btn.onclick = () => { dlg.close(); void perform(() => openArticle(item.id)); };
            li.append(btn);
            ul.append(li);
          }
          sec.append(ul);
        }
        return sec;
      };
      wrap.append(
        renderSection(ui("引用本文的文章"), res.incoming || []),
        renderSection(ui("本文链接的文章"), res.outgoing || [])
      );
      dlg.append(wrap);
      dlg.showModal();
    }, ui("正在扫描双向链接…"));
  }

  function exportArticleHTML(printAfter = false) {
    if (!article || workbenchSourceOnly) return;
    // Reserve the window within the user gesture so saving/rendering cannot
    // consume the browser's transient popup activation.
    const printWindow = printAfter ? window.open('', '_blank') : null;
    if (printWindow) printWindow.opener = null;
    void perform(async () => {
      let res;
      try { res = await api('export-html', snapshot()); }
      catch (error) { printWindow?.close(); throw error; }
      const blob = new Blob([res.html || ''], { type: 'text/html;charset=utf-8' });
      const url = URL.createObjectURL(blob);
      if (printWindow && !printWindow.closed) {
        printWindow.location.replace(url);
        const started = Date.now();
        const ready = setInterval(() => {
          if (printWindow.closed || Date.now() - started > 30000) { clearInterval(ready); return; }
          try {
            if (printWindow.location.href !== url || printWindow.document.readyState !== 'complete') return;
            clearInterval(ready);
            printWindow.print();
          } catch { clearInterval(ready); }
        }, 100);
      } else {
        if (printAfter) notice(ui("浏览器拦截了打印窗口，已改为下载 HTML 文件。"));
        const a = document.createElement('a');
        a.href = url;
        a.download = (res.filename || 'article.html').replace(/[\\/:*?"<>|]/g, '_');
        a.click();
      }
      setTimeout(() => URL.revokeObjectURL(url), 60000);
    }, ui("正在生成 HTML…"));
  }

  function openTemplatesDialog() {
    if (workbenchSourceOnly) return;
    void perform(async () => {
      const dlg = createWritingModal('templates-dialog', ui("自定义模板与 / 片段"));
      const wrap = document.createElement('div');
      wrap.className = 'writing-tool-body';
      const listBox = document.createElement('div');
      const form = document.createElement('form');
      form.className = 'writing-tool-form';
      const kindSel = document.createElement('select');
      kindSel.append(new Option(ui("新建文章模板"), 'template'), new Option(ui("/ 斜杠插入片段"), 'snippet'));
      const titleIn = document.createElement('input');
      titleIn.type = 'text'; titleIn.required = true; titleIn.placeholder = ui("名称（如：周报模板 / 警示框）");
      const keyIn = document.createElement('input');
      keyIn.type = 'text'; keyIn.placeholder = ui("触发短码（片段用，如 weekly）");
      const bodyIn = document.createElement('textarea');
      bodyIn.rows = 5; bodyIn.required = true; bodyIn.placeholder = ui("Markdown 内容…");
      const saveBtn = document.createElement('button');
      saveBtn.type = 'submit'; saveBtn.textContent = ui("保存模板 / 片段");
      form.append(kindSel, titleIn, keyIn, bodyIn, saveBtn);

      async function reload() {
        const data = await api('templates', {});
        listBox.replaceChildren();
        const items = [...(data.templates || []).filter(t => t.custom), ...(data.snippets || [])];
        if (!items.length) {
          const empty = document.createElement('p');
          empty.className = 'muted';
          empty.textContent = ui("暂无自定义模板或片段。");
          listBox.append(empty);
          return;
        }
        const ul = document.createElement('ul');
        ul.className = 'writing-tool-list';
        for (const item of items) {
          const li = document.createElement('li');
          li.className = 'writing-tool-row';
          const span = document.createElement('span');
          span.textContent = (item.kind === 'snippet' ? '[/' + item.key + '] ' : '[' + ui("模板") + '] ') + item.title;
          const del = document.createElement('button');
          del.type = 'button'; del.textContent = ui("删除");
          del.onclick = async () => {
            await api('template-delete', { id: item.id });
            await reload();
            await list();
          };
          li.append(span, del);
          ul.append(li);
        }
        listBox.append(ul);
      }

      form.onsubmit = async e => {
        e.preventDefault();
        await api('template-save', {
          kind: kindSel.value,
          title: titleIn.value.trim(),
          key: keyIn.value.trim(),
          body: bodyIn.value
        });
        titleIn.value = ''; keyIn.value = ''; bodyIn.value = '';
        await reload();
        await list();
        notice(ui("已保存自定义模板 / 片段。"));
      };

      wrap.append(listBox, form);
      dlg.append(wrap);
      await reload();
      dlg.showModal();
    }, ui("正在读取模板…"));
  }

  function openMetadataBatchDialog() {
    if (workbenchSourceOnly) return;
    const dlg = createWritingModal('metadata-batch-dialog', ui("批量标签与分类维护"));
    const form = document.createElement('form');
    form.className = 'writing-tool-form';
    const note = document.createElement('p');
    note.className = 'muted';
    note.textContent = ui("将对当前站点全部文章（或在批量替换面板勾选的文章）执行标签/分类维护，修改前自动创建快照。");
    const addTagsIn = document.createElement('input'); addTagsIn.placeholder = ui("新增标签（逗号分隔）");
    const remTagsIn = document.createElement('input'); remTagsIn.placeholder = ui("移除标签（逗号分隔）");
    const renFromIn = document.createElement('input'); renFromIn.placeholder = ui("重命名标签：原名称");
    const renToIn = document.createElement('input'); renToIn.placeholder = ui("重命名标签：新名称");
    const addCatsIn = document.createElement('input'); addCatsIn.placeholder = ui("新增分类（逗号分隔）");
    const remCatsIn = document.createElement('input'); remCatsIn.placeholder = ui("移除分类（逗号分隔）");
    const runBtn = document.createElement('button'); runBtn.type = 'submit'; runBtn.textContent = ui("执行批量维护");
    form.append(note, addTagsIn, remTagsIn, renFromIn, renToIn, addCatsIn, remCatsIn, runBtn);
    form.onsubmit = e => {
      e.preventDefault();
      const splitCSV = v => String(v || '').split(/[,，\n]/).map(s => s.trim()).filter(Boolean);
      const checkedIDs = [...($('replace-targets')?.querySelectorAll('input:checked') || [])].map(i => i.value);
      dlg.close();
      void perform(async () => {
        const res = await api('metadata-batch', {
          ids: checkedIDs,
          addTags: splitCSV(addTagsIn.value),
          removeTags: splitCSV(remTagsIn.value),
          renameTagFrom: renFromIn.value.trim(),
          renameTagTo: renToIn.value.trim(),
          addCategories: splitCSV(addCatsIn.value),
          removeCategories: splitCSV(remCatsIn.value)
        });
        await list();
        if (article?.id) await openArticle(article.id);
        notice(ui("已批量更新 ") + (res.updated || 0) + ui(" 篇文章的标签/分类。"));
      }, ui("正在批量维护标签与分类…"));
    };
    dlg.append(form);
    dlg.showModal();
  }

  function openEditorComfortDialog() {
    const dlg = createWritingModal('comfort-dialog', ui("写作外观与字数目标"));
    const form = document.createElement('form');
    form.className = 'writing-tool-form';
    const themeSel = document.createElement('select');
    themeSel.append(new Option(ui("主题：跟随系统"), 'system'), new Option(ui("主题：暖色纸张"), 'warm-paper'), new Option(ui("主题：深色护眼"), 'dark'));
    const fontSel = document.createElement('select');
    fontSel.append(new Option(ui("字体：系统无衬线"), 'sans'), new Option(ui("字体：出版衬线体"), 'serif'), new Option(ui("字体：等宽代码体"), 'mono'));
    const widthSel = document.createElement('select');
    widthSel.append(new Option(ui("行宽：窄栏 (62ch)"), 'narrow'), new Option(ui("行宽：标准 (74ch)"), 'standard'), new Option(ui("行宽：宽栏 (92ch)"), 'wide'));
    const twLabel = document.createElement('label');
    twLabel.className = 'inline-check';
    const twCheck = document.createElement('input');
    twCheck.type = 'checkbox';
    twLabel.append(twCheck, document.createTextNode(' ' + ui("打字机模式（光标居中滚动）")));
    const goalIn = document.createElement('input');
    goalIn.type = 'number'; goalIn.min = '0'; goalIn.step = '100';
    goalIn.placeholder = ui("当前文章字数目标（0 为关闭）");
    try {
      themeSel.value = localStorage.getItem('repopress.editorTheme') || 'system';
      fontSel.value = localStorage.getItem('repopress.editorFont') || 'sans';
      widthSel.value = localStorage.getItem('repopress.editorWidth') || 'standard';
      twCheck.checked = localStorage.getItem('repopress.typewriter') === '1';
      if (article?.id) goalIn.value = localStorage.getItem('repopress.wordGoal.' + article.id) || '';
    } catch {}
    const saveBtn = document.createElement('button');
    saveBtn.type = 'submit'; saveBtn.textContent = ui("应用设置");
    form.append(themeSel, fontSel, widthSel, twLabel, goalIn, saveBtn);
    form.onsubmit = e => {
      e.preventDefault();
      try {
        localStorage.setItem('repopress.editorTheme', themeSel.value);
        localStorage.setItem('repopress.editorFont', fontSel.value);
        localStorage.setItem('repopress.editorWidth', widthSel.value);
        localStorage.setItem('repopress.typewriter', twCheck.checked ? '1' : '0');
        if (article?.id) {
          const g = Math.max(0, Math.floor(Number(goalIn.value) || 0));
          if (g > 0) localStorage.setItem('repopress.wordGoal.' + article.id, String(g));
          else localStorage.removeItem('repopress.wordGoal.' + article.id);
        }
      } catch {}
      applyEditorComfort();
      measuredBody = undefined;
      renderStatistics();
      dlg.close();
      notice(ui("已更新写作外观设置。"));
    };
    dlg.append(form);
    dlg.showModal();
  }

  if (workbenchIsLinux && !workbenchSourceOnly && $('version-panel') && !$('writing-tools-panel')) {
    const details = document.createElement('details');
    details.id = 'writing-tools-panel';
    details.className = 'inspector-section';
    const summary = document.createElement('summary');
    summary.textContent = ui("写作增强工具");
    const grid = document.createElement('div');
    grid.className = 'writing-tools-grid';
    const actions = [
      [ui("中英文排版"), runFormatTypography],
      [ui("文档诊断"), openDiagnosticsDialog],
      [ui("双向链接"), openBacklinksDialog],
      [ui("导出 HTML"), () => exportArticleHTML(false)],
      [ui("打印 / PDF"), () => exportArticleHTML(true)],
      [ui("模板与片段"), openTemplatesDialog],
      [ui("批量标签维护"), openMetadataBatchDialog],
      [ui("外观与目标"), openEditorComfortDialog]
    ];
    for (const [label, fn] of actions) {
      const btn = document.createElement('button');
      btn.type = 'button';
      btn.textContent = label;
      btn.onclick = fn;
      grid.append(btn);
    }
    details.append(summary, grid);
    $('version-panel').after(details);
  }
  async function compareVersion() {
    const id = article.id, version = article.version, snapshot = $('version-list').value;
    delete $('version-diff').dataset.snapshot;
    $('version-diff').textContent = '';
    const result = await api('version-diff', {id, version, snapshot, localDraft:currentIsLocalDraft});
    if (article?.id !== id || article.version !== version || $('version-list').value !== snapshot) return;
    $('version-diff').dataset.snapshot = snapshot;
    // The API describes changes since the snapshot. Show the effect of replacing today's text.
    const marks = {added: '− ', removed: '+ ', unchanged: '  '};
    $('version-diff').textContent = [ui("替换后") + " · " + ui("新增 ") + result.removed + ui(" 行，删除 ") + result.added + ui(" 行"),
      ...result.fields.map(field => ui("已修改 · ") + field),
      ...result.lines.map(line => line.kind === 'skipped' ? '… ' + line.text + ui(" 行 …") : marks[line.kind] + line.text)].join('\n');
  }
  $('load-versions').addEventListener('click', () => perform(async () => {
    const result = await api('versions', {id: article.id, version: article.version, localDraft: currentIsLocalDraft});
    $('version-list').replaceChildren(...result.versions.map(v => new Option(new Date(v.at).toLocaleString(document.documentElement.lang) + ' · ' + v.reason, v.id)));
    $('restore-version').hidden = $('version-list').hidden = !result.versions.length;
    if (result.versions.length) await compareVersion();
    else $('version-diff').textContent = ui("这篇文章还没有历史版本。");
  }, ui("正在读取版本…")));
  $('restore-version').onclick = () => perform(async () => {
    if (!window.confirm(ui("恢复所选版本？当前内容将先保存为快照。"))) return;
    const result = await api('version-restore',{id:article.id,version:article.version,snapshot:$('version-list').value,localDraft:currentIsLocalDraft});
    showArticle(validateDoc(result,article.id),null);
    notice(ui("已恢复所选版本。"));
  });
  $('version-list').addEventListener('change', () => perform(compareVersion, ui("正在对比版本…")));
  $('site-draft').addEventListener('change', editorChanged);
  $('body').addEventListener('compositionstart', () => {
    beforeSelection = bodySelection();
    composing = true;
    renderControls();
  });
  $('body').addEventListener('compositionend', () => {
    composing = false;
    recordBodyEdit('composition', beforeSelection);
    beforeSelection = null;
    editorChanged();
    processPairingLink();
  });
  $('save').addEventListener('click', () => perform(save, ui("正在保存到 Mac…")));
  document.addEventListener('keydown', event => {
    if ((event.metaKey || event.ctrlKey) && !event.shiftKey && !event.altKey && event.key.toLowerCase() === 'k' && token) {
      event.preventDefault();
      if (!search.isOpen() && !document.querySelector('dialog[open]')) search.openSearch('workspace');
      return;
    }
    if ((event.metaKey || event.ctrlKey) && !event.altKey && event.key === '/' && token) {
      event.preventDefault();
      if (!document.querySelector('dialog[open]')) search.openShortcuts();
      return;
    }
    if (event.key === 'Escape' && $('taskCenterPanel') && !$('taskCenterPanel').classList.contains('hidden')) {
      event.preventDefault();
      $('taskCenterPanel').classList.add('hidden');
      $('taskCenterBtn')?.setAttribute('aria-expanded', 'false');
      $('taskCenterBtn')?.focus();
      return;
    }
    if (event.key === 'Escape' && $('outlinePanel') && !$('outlinePanel').hidden && !$('outlinePanel').classList.contains('hidden')) {
      event.preventDefault();
      writing.closeOutline();
      (document.querySelector('[data-action="outline"]') || $('body'))?.focus({ preventScroll: true });
      return;
    }
    if (event.key === 'Escape' && writingContextMenu) {
      event.preventDefault();
      dismissWritingContextMenu();
      return;
    }
    if (!areas.writing || event.isComposing || composing) return;
    if (event.key === 'Escape' && $('editor-find-bar') && !$('editor-find-bar').hidden) {
      event.preventDefault();
      closeEditorFindBar(true);
      return;
    }
    if (event.key === 'Escape' && $('workspace').classList.contains('focused-writing')) {
      event.preventDefault();
      $('focus-writing').click();
      return;
    }
    if (event.key === 'Escape' && !$('inspector').hidden && !expanded.matches) {
      event.preventDefault();
      $('details-close').click();
      return;
    }
    const key = event.key.toLowerCase();
    if ((event.metaKey || event.ctrlKey) && !event.altKey && article && key === 'f') {
      event.preventDefault();
      openEditorFindBar(event.shiftKey);
      return;
    }
    if ((event.metaKey || event.ctrlKey) && event.shiftKey && !event.altKey && article && key === 'p') {
      event.preventDefault();
      toggleSplitPreview();
      return;
    }
    if ((event.metaKey || event.ctrlKey) && !event.altKey && document.activeElement === $('body')) {
      if (key === 'z' || (key === 'y' && event.ctrlKey)) {
        event.preventDefault();
        replayEdit(key === 'y' || event.shiftKey);
        return;
      }
      if (!event.shiftKey && key === 'b') { event.preventDefault(); applyFormat('bold'); return; }
      if (!event.shiftKey && key === 'i') { event.preventDefault(); applyFormat('italic'); return; }
      if (!event.shiftKey && key === 'e') { event.preventDefault(); applyFormat('code'); return; }
      if (event.shiftKey && key === 'x') { event.preventDefault(); applyFormat('strike'); return; }
      if (event.shiftKey && key === 'k') { event.preventDefault(); applyFormat('link'); return; }
    }
    if ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === 's' && article) {
      event.preventDefault();
      if (!event.isComposing && !$('save').disabled) $('save').click();
    }
  });
  $('merge').addEventListener('click', () => {
    if (!conflict) return;
    const latest = conflict;
    const merged = { ...snapshot(), version: latest.version, sourceCheckpoint, recoveredForManualSave };
    showArticle(latest, merged);
    notice(ui("已采用你的编辑结果，请核对后保存。"));
  });
  $('use-remote').addEventListener('click', () => {
    if (conflict && window.confirm(ui("用 Mac 当前版本替换本标签页的编辑内容？"))) {
      showArticle(conflict, null);
      notice(ui("已采用 Mac 版本。"));
    }
  });
  $('upload').addEventListener('click', () => $('image-file').click());
  $('image-file').addEventListener('change', () => {
    const file = $('image-file').files[0];
    $('image-file').value = '';
    if (file) void uploadInlineImage(file);
  });
  let previewReturn;
  function rememberPreviewPosition() {
    if (!article) return;
    const field = $('body'), desk = field.closest('.desk');
    previewReturn = {id:article.id, value:field.value, start:field.selectionStart, end:field.selectionEnd,
      editorTop:field.scrollTop, deskTop:desk.scrollTop, pageTop:window.scrollY, focus:document.activeElement};
  }
  function restorePreviewPosition(wasSplit) {
    const pos = previewReturn;
    previewReturn = null;
    if (!pos || pos.id !== article?.id || wasSplit) return;
    const field = $('body'), desk = field.closest('.desk');
    const focus = pos.focus?.isConnected && pos.focus !== document.body && pos.focus.getClientRects().length &&
      !((narrow.matches || matchMedia('(pointer:coarse)').matches) && pos.focus.matches('textarea,input,[contenteditable]')) ? pos.focus : $('preview');
    focus.focus({preventScroll:true});
    if (field.value === pos.value) field.setSelectionRange(pos.start,pos.end);
    desk.scrollTop = pos.deskTop;
    window.scrollTo(window.scrollX,pos.pageTop);
    field.scrollTop = pos.editorTop;
  }
  $('preview').addEventListener('click', () => {
    const closing = writing.live, wasSplit = $('workspace').classList.contains('split-editing');
    if (!closing) rememberPreviewPosition();
    writing.togglePreview();
    if (!writing.live && splitPreviewRequested) {
      splitPreviewRequested = false;
      try { localStorage.setItem(splitPreviewKey, '0'); } catch {}
      syncSplitPreviewUI();
    }
    if (closing) restorePreviewPosition(wasSplit);
  });
  $('split-preview')?.addEventListener('click', toggleSplitPreview);
  new ResizeObserver(() => {
    if ($('workspace').classList.contains('split-editing')) renderInspector();
  }).observe($('editor'));
  splitViewport.addEventListener('change', applySplitPreviewState);
  matchMedia('(min-width:900px)').addEventListener('change', syncSplitPreviewUI);
  $('site-preview').addEventListener('click', () => perform(previewSite, ui("正在 Mac 上生成站点实景…")));
  $('close-preview').addEventListener('click', () => {
    const wasSplit = $('workspace').classList.contains('split-editing');
    clearPreview();
    if (splitPreviewRequested) {
      splitPreviewRequested = false;
      try { localStorage.setItem(splitPreviewKey, '0'); } catch {}
      syncSplitPreviewUI();
    }
    if (wasSplit) $('split-preview').focus({preventScroll:true});
    restorePreviewPosition(wasSplit);
  });
  $('transfer-draft').textContent = ui("加入当前站点");
  $('transfer-draft').addEventListener('click', () => perform(transferDraftToSite));
  $('prepare').addEventListener('click', () => perform(preparePublish, ui("正在准备单篇发布清单…")));
  $('cancel-publish').addEventListener('click', clearPlan);
  $('acknowledge').addEventListener('change', renderControls);
  $('confirm-publish').addEventListener('click', () => perform(confirmPublish, ui("正在提交并推送，请等待 Mac 的结果…")));

  $('create-translation')?.addEventListener('click', () => {
    if (!article || conflict) return;
    const sourceID = article.id;
    const targetLanguage = $('translationLang')?.value || 'en';
    void perform(async () => {
      await saveBeforeArticleChange();
      const result = await api('create-translation', {
        id: sourceID,
        targetLanguage,
        localDraft: currentIsLocalDraft
      });
      const created = result?.draft && typeof result.draft === 'object' ? result.draft : result;
      const doc = validateDoc(created, undefined);
      await list();
      if (articles.some(item => item.id === doc.id)) {
        await openArticle(doc.id);
      } else {
        articles = [{
          id: doc.id,
          title: doc.title,
          localDraft: Boolean(doc.isLocalDraft ?? doc.localDraft)
        }, ...articles.filter(item => item.id !== doc.id)];
        showArticle(doc, null);
      }
      recordTask(ui("创建译文草稿"), ui("已完成"));
      notice(ui("已创建译文草稿。"));
    }, ui("正在创建译文草稿…"));
  });

  $('taskCenterBtn')?.addEventListener('click', () => {
    const panel = $('taskCenterPanel');
    if (!panel) return;
    const hidden = panel.classList.toggle('hidden');
    $('taskCenterBtn').setAttribute('aria-expanded', String(!hidden));
    if (!hidden) $('taskCenterClear')?.focus();
  });
  $('taskCenterClear')?.addEventListener('click', () => {
    taskFeed.length = 0;
    renderTaskCenter();
  });
  document.addEventListener('click', event => {
    const panel = $('taskCenterPanel');
    const btn = $('taskCenterBtn');
    if (!panel || panel.classList.contains('hidden')) return;
    if (panel.contains(event.target) || btn?.contains(event.target)) return;
    panel.classList.add('hidden');
    btn?.setAttribute('aria-expanded', 'false');
  });

  async function returnedToPage() {
    if (document.visibilityState !== 'visible' || !token || checkingAreas || busy || composing) return;
    if (!transport.isSSEActive()) startSSE();
    if (initialWorkspacePending) {
      await openInitialWorkspace();
      return;
    }
    if (hasAreaList) {
      checkingAreas = true;
      try {
        const result = await api('areas', $('includeLocalToggle')?.checked ? { includeLocal: true } : {});
        if (!busy && !composing && token) {
          if (result.capabilities && typeof result.capabilities === 'object') capabilities = result.capabilities;
          areas.setAvailable(result.areas);
        }
      } catch (error) { if (!busy && !composing) notice(error.message); }
      finally { checkingAreas = false; renderControls(); }
    }
    await refreshOnReturn();
  }
  $('review-copy').onclick = () => perform(() => openArticle(article.id,true));
  window.addEventListener('offline', markOffline);
  window.addEventListener('online', () => {
    renderControls();
    if (reviewBeforeSave && article && token && areas.writing && !document.querySelector('dialog[open]')) {
      void perform(() => openArticle(article.id,true));
    } else void returnedToPage();
  });
  window.addEventListener('pagehide', () => { stash(); stopSSE(); });
  window.addEventListener('pageshow', event => {
    if (event.persisted) void returnedToPage();
  });
  document.addEventListener('visibilitychange', () => {
    if (document.visibilityState === 'hidden') stash();
    else void returnedToPage();
  });
  window.addEventListener('focus', () => { void returnedToPage(); });
  window.addEventListener('hashchange', receivePairingLink);
  window.addEventListener('beforeunload', event => {
    const pendingMemoryCopy = [...failedWrites].some(key => key.startsWith(recoveryPrefix) && memory.get(key));
    if (changed() || areas.dirty || pendingMemoryCopy) {
      stash();
      event.preventDefault();
      event.returnValue = '';
    }
  });

  window.workbenchBridge = {
    getSiteID: () => currentSiteID,
    getCurrentDraftId: () => article?.id ?? null,
    getIsLocalDraft: () => currentIsLocalDraft,
    getBodyEl: () => $('body'),
    getPreviewEl: () => $('preview-content'),
    getTitleEl: () => $('edit-title'),
    getSummaryEl: () => $('edit-summary'),
    getTagsEl: () => $('edit-tags'),
    getSlugEl: () => $('edit-slug'),
    getToken: () => token,
    markDirty: () => editorChanged(),
    renderPreview: () => {
      if (writing.live) writing.changed(false);
      else writing.togglePreview();
    },
    applyTableEdit(replacementOrResult, from, length, selStart, selEnd) {
      if (!article) return false;
      const isObj = replacementOrResult && typeof replacementOrResult === 'object';
      const replacement = isObj ? replacementOrResult.replacement : replacementOrResult;
      if (typeof replacement !== 'string') return false;
      const startArg = isObj ? replacementOrResult.range?.location : from;
      const lenArg = isObj ? replacementOrResult.range?.length : length;
      const nextSelStart = isObj ? replacementOrResult.selection?.location : selStart;
      const nextSelLen = isObj ? (replacementOrResult.selection?.length || 0) : undefined;
      const field = $('body');
      const beforeSel = bodySelection();
      const start = typeof startArg === 'number' ? startArg : field.selectionStart;
      const len = typeof lenArg === 'number' ? lenArg : (field.selectionEnd - start);
      field.focus({ preventScroll: true });
      if (replacement.length > 0 || len > 0) {
        field.setRangeText(replacement, start, start + len, 'end');
        recordBodyEdit('table', beforeSel);
        editorChanged();
      }
      if (typeof nextSelStart === 'number') {
        const clampedStart = Math.max(0, Math.min(field.value.length, nextSelStart));
        const clampedEnd = typeof nextSelLen === 'number'
          ? Math.max(clampedStart, Math.min(field.value.length, clampedStart + nextSelLen))
          : (typeof selEnd === 'number' ? Math.max(clampedStart, Math.min(field.value.length, selEnd)) : clampedStart);
        field.setSelectionRange(clampedStart, clampedEnd);
        renderCursor();
      }
      return true;
    },
    openInspectorTab,
    toggleSplitPreview,
    recordTask,
    openDraftById: id => perform(() => openArticle(id)),
    applyAIProposal(proposal) {
      if (!article || !proposal) return false;
      const bodyEl = $('body');
      const sel = bodySelection();
      const nextTitle = proposal.proposedTitle ?? proposal.title;
      const nextSummary = proposal.proposedSummary ?? proposal.summary;
      const nextTags = proposal.proposedTags ?? proposal.tags;
      const nextSlug = proposal.proposedSlug ?? proposal.slug;
      const nextBody = proposal.proposedBodyMarkdown ?? proposal.bodyMarkdown ?? proposal.body;
      if (typeof nextTitle === 'string') $('edit-title').value = nextTitle;
      if (typeof nextSummary === 'string') $('edit-summary').value = nextSummary;
      if (Array.isArray(nextTags)) {
        $('edit-tags').value = nextTags.join('\n');
        renderTaxonomy(document.querySelector('[data-taxonomy=tags]'));
      }
      if (typeof nextSlug === 'string') $('edit-slug').value = nextSlug;
      if (typeof nextBody === 'string' && nextBody !== bodyEl.value) {
        bodyEl.value = nextBody;
        recordBodyEdit('ai', sel);
      }
      editorChanged();
      notice(ui("已应用 AI 修改建议，请核对后保存。"));
      return true;
    },
    insertTextAtCursor(text) {
      if (!article || typeof text !== 'string' || !text.length) return false;
      const bodyEl = $('body');
      if (!bodyEl || bodyEl.readOnly || bodyEl.disabled) return false;
      const sel = bodySelection();
      const start = bodyEl.selectionStart;
      const end = bodyEl.selectionEnd;
      bodyEl.focus({ preventScroll: true });
      bodyEl.setRangeText(text, start, end, 'end');
      recordBodyEdit('ai', sel);
      editorChanged();
      renderCursor();
      notice(ui("已插入到正文光标处。"));
      return true;
    },
    renderMarkdown: Core.markdownToHTML,
    openShortcuts: () => search.openShortcuts(),
    call(path, payload = {}, signal = undefined) {
      const clean = String(path || '').replace(/^\/?api\//, '').replace(/^\/+/, '');
      return api(clean, payload, signal);
    },
    setAIBusy(value) { aiBusy = Boolean(value); },
    getAIBusy: () => aiBusy,
    ui,
    safePreview,
    hasCapability: cap
  };

  initSplitters();
  renderTaskCenter();
  renderControls();
  if (!token && deviceKey() && !new URLSearchParams(location.hash.slice(1)).has('code')) {
    token = deviceSession;
  }
  if (token) {
    initialWorkspacePending = true;
    void openInitialWorkspace().finally(startSSE);
  }
  receivePairingLink();
})();
