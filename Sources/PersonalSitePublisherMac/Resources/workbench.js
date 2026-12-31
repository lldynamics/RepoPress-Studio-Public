'use strict';

(() => {
  const $ = id => document.getElementById(id);
  const sessionPrefix = workbenchSourceOnly ? 'repopress.standalone.' : 'repopress.';
  const activeKey = sessionPrefix + 'article';
  const activeSiteKey = sessionPrefix + 'article-site';
  const localVisibilityKey = sessionPrefix + 'localDraftSite';
  const scopedActiveKey = site => site ? activeKey + '.' + site : activeKey;
  const Core = window.RepoPressCore;
  const UI = window.RepoPressUI;
  const Transport = window.RepoPressTransport;
  const Recovery = window.RepoPressRecovery;
  const Publish = window.RepoPressPublish;
  const Search = window.RepoPressSearch;
  const pairing = window.RepoPressPairingFence = window.RepoPressPairing.createFence(window);
  const sessionStore = Core.createSessionStore(undefined, pairing);
  const { stored, remember } = sessionStore;
  const RepoPressWorkbenchStash = window.RepoPressWorkbenchStash = Core.createStash({ fence: pairing });

  function safePreview(html, image, link) {
    if (typeof window.RepoPressWriting?.safePreview === 'function') {
      const imgFn = typeof image === 'function' ? image : node => document.createTextNode(node.getAttribute('alt') || '');
      const linkFn = typeof link === 'function' ? link : node => document.createTextNode(node.textContent || '');
      return window.RepoPressWriting.safePreview(html, imgFn, linkFn);
    }
    return Core.fallbackSafePreview(html, image, link);
  }
  if (window.RepoPressWriting && typeof window.RepoPressWriting.safePreview !== 'function') {
    window.RepoPressWriting.safePreview = (html, image, link) => Core.fallbackSafePreview(html, image, link);
  }

  const sessionContext = { host:window, prefix:sessionPrefix, store:sessionStore, pairing, stash:RepoPressWorkbenchStash };
  const browserSession = window.RepoPressSession.connect(sessionContext);
  const { deviceSession, deviceKey, plainHTTP, tabID } = browserSession;
  let token = browserSession.savedToken;
  const pairingGuide = window.RepoPressTools.pairingGuide({ $, ui, sessionPrefix });
  if (document.documentElement.dataset.workbenchHost === 'linux' && 'serviceWorker' in navigator) {
    window.addEventListener('load', () => {
      navigator.serviceWorker.register('/sw.js', { scope: '/' }).catch(() => {});
    }, { once: true });
  }
  let articles = [];
  let writingHandoff = null;
  let article = null;
  let articleSiteID = '';
  let currentIsLocalDraft = false;
  let currentSiteID = '';
  let areaRecoveryScope = null;
  let writingListRequest = 0;
  let needsWritingSiteRefresh = false;
  let refreshingWritingSite = false;
  let conflict = null;
  let conflictBase = null;
  let mergedForManualSave = false;
  let busy = false;
  let saveBusy = false;
  let aiBusy = false;
  let composing = false;
  let online = false;
  let reviewBeforeSave = false;
  let recoveredForManualSave = false;
  let savingArticle = false;
  let checkingForeground = false;
  let draftRefreshPending = false, draftRefreshRunning = false;
  let draftRefreshTimer;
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
  let metrics = Core.writingMetrics('');
  let editorRevision = 0;

  const versionHistory = window.RepoPressVersions.connect({
    $, ui, perform, api, notice, document, capturePairing: pairing.capture,
    allowPartial: workbenchIsLinux && !workbenchSourceOnly, restorePreview: Recovery.restorePreview,
    state: () => ({ article, token, site: currentSiteID, articleSite: articleSiteID,
      localDraft: currentIsLocalDraft, composing, conflict, revision: editorRevision }),
    confirm: message => window.confirm(message),
    snapshot, changed, editorStillMatches, queueDraftRefresh, validateDoc, showArticle,
    preserveEdits() {
      reviewBeforeSave = true;
      clearTimeout(autosaveTimer);
      stash();
    }
  });
  const canEditBody = () => token && article && areas.writing && !$('editor').hidden && !busy && !needsWritingSiteRefresh && !refreshingWritingSite;
  const writing = window.RepoPressWriting.connect({
    api, articles: () => articles, reveal: revealEditorPanel, refreshStatus: renderControls, canEdit: canEditBody,
    canFetchCompletions: () => !isSourceOnlyEditor() && cap('completions') && online && navigator.onLine,
    slashCandidates: trigger => editorTools.slashCandidates(trigger),
    applyCompletion: edit => applyBodyEdit(edit, 'completion'),
    getDocument: () => ({ id: article.id, version: article.version, body: $('body').value, localDraft: currentIsLocalDraft, attachments: article.attachments })
  });
  const areas = window.RepoPressAreas.connect({
    onLeaveWriting: () => { resetComparison(); $('workspace').classList.remove('focused-writing', 'split-editing'); $('focus-writing').setAttribute('aria-pressed','false'); clearPreview(); writing.closeOutline(); writing.closeCompletionPopover(); },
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

  const bodyEdits = window.RepoPressEvents.createHistory({
    $, Core, writing, editorChanged,
    opened: () => { editorRevision++; },
    canReplay: () => article && !composing && !busy,
    updateMetrics(previous, text, step) {
      if (metrics.text === previous) metrics = Core.writingMetrics(text, metrics, step);
    }
  });
  const { bodySelection, openHistory, recordBodyEdit, replayEdit } = bodyEdits;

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

  let comparedID = null, comparedRevision = null;
  const comparison = UI.connectComparison({
    $, ui, candidates: () => articles.filter(row => row.id !== article?.id),
    core: Core, choose: compareArticle, swap: swapComparison, refresh: () => compareArticle(comparedID),
    close() {
      resetComparison();
      applySplitPreviewState();
      $('compare-article').focus({ preventScroll: true });
    }
  });

  function resetComparison() {
    comparedID = comparedRevision = null;
    comparison.reset();
  }

  function displayComparison(doc, top) {
    clearPreview();
    writing.closeOutline();
    comparedID = doc.id;
    comparedRevision = { version: doc.version, updatedAt: doc.updatedAt };
    splitInspectorMode = 'auto';
    if (narrow.matches) {
      $('workspace').classList.add('editing');
      inspectorRequested = false;
    }
    syncSplitPreviewUI();
    $('compare-refresh').classList.remove('is-active');
    comparison.show(doc, top);
  }

  function compareArticle(id) {
    const row = articles.find(item => item.id === id);
    if (!row || !article || article.id === id || conflict || !splitViewport.matches) return;
    void perform(async () => {
      const session = token, site = currentSiteID, primary = article.id, navigation = listNavigationEpoch;
      const doc = validateDoc(await api('open', row.localDraft ? { id, localDraft: true } : { id }), id);
      if (session !== token || site !== currentSiteID || article?.id !== primary || conflict ||
          !areas.writing || !splitViewport.matches || navigation !== listNavigationEpoch ||
          !articles.some(item => item.id === id)) return;
      displayComparison(doc, comparedID === id ? $('compare-body').scrollTop : 0);
    }, ui('正在读取对照文章…'));
  }

  function swapComparison() {
    if (!comparedID || !article || conflict || changed()) return;
    void perform(async () => {
      const previous = article, top = $('body').scrollTop, referenceTop = $('compare-body').scrollTop;
      if (!await openArticle(comparedID) || conflict || !splitViewport.matches ||
          !articles.some(row => row.id === previous.id)) return;
      $('body').scrollTop = referenceTop;
      displayComparison(previous, top);
    });
  }

  function syncSplitPreviewUI(dirty = changed()) {
    if (comparedID && (!token || !article || !areas.writing || conflict || !splitViewport.matches)) resetComparison();
    const compare = $('compare-article');
    compare.hidden = !splitViewport.matches || !article;
    compare.disabled = busy || saveBusy || composing || Boolean(conflict) || !articles.some(row => row.id !== article?.id);
    const label = comparedID ? ui('更换对照') : ui('对照文章');
    if (compare.textContent !== label) compare.textContent = label;
    $('compare-refresh').disabled = compare.disabled || !comparedID;
    $('compare-swap').disabled = busy || saveBusy || composing || !comparedID || dirty;
    $('compare-swap').title = $('compare-swap').disabled ? ui('请先保存当前文章再交换。') : ui('交换编辑与对照文章');
    $('editorSplitter').setAttribute('aria-label', comparedID ? ui('调整双文档分栏') : ui('调整编辑与预览分栏'));
    const canSplit = Boolean(!workbenchSourceOnly && cap('preview') && token && article && areas.writing && splitViewport.matches);
    const active = Boolean(!comparedID && splitPreviewRequested && canSplit && !conflict);
    if (!active && !comparedID) splitInspectorMode = 'auto';
    $('workspace').classList.toggle('split-editing', active || Boolean(comparedID));
    const btn = $('split-preview');
    if (btn) {
      const stacked = innerWidth < 900 && splitViewport.matches;
      const label = stacked ? ui("上下对照") : ui("并排预览");
      btn.textContent = label;
      $('editorSplitter').setAttribute('aria-orientation', stacked ? 'horizontal' : 'vertical');
      btn.setAttribute('aria-pressed', String(active && writing.live));
      btn.hidden = workbenchSourceOnly || !cap('preview') || !splitViewport.matches;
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
    splitPreviewRequested = Boolean(comparedID) || !splitPreviewRequested;
    if (comparedID) resetComparison();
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
    window.RepoPressTools.initSplitters($);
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
    const visible = Boolean(token && article && !$('editor').hidden && inspectorRequested && splitInspectorMode !== 'folded' &&
      (!narrow.matches || $('workspace').classList.contains('editing')));
    $('workspace').classList.toggle('inspector-open', visible);
    $('inspector').hidden = !visible;
    $('article-info').setAttribute('aria-expanded', String(visible));
    $('details-toggle').disabled = !article || $('editor').hidden;
    $('details-toggle').setAttribute('aria-expanded', String(visible));
    $('detail-title').textContent = article?.title || '—';
    $('detail-summary').textContent = article?.summary || '—';
    $('detail-tags').textContent = Array.isArray(article?.tags) ? article.tags.join('、') || '—' : '—';
    const date = Date.parse(article?.updatedAt);
    $('detail-date').textContent = Number.isFinite(date) ? new Date(date).toLocaleString(document.documentElement.lang) : '—';
  }

  let editorTools;
  let headings = [], headingTimer, headingArticleID, currentHeading;
  function rebuildHeadings() {
    clearTimeout(headingTimer);
    headingTimer = null;
    headings = Core.headingIndex($('body').value);
    renderCursor();
  }

  function updateHeadings(text) {
    clearTimeout(headingTimer);
    const available = text && !workbenchSourceOnly && cap('outline');
    if (!available || headingArticleID !== article?.id) {
      headings = [];
      currentHeading = null;
      $('current-heading').hidden = true;
    }
    headingArticleID = article?.id;
    headingTimer = available ? setTimeout(rebuildHeadings, 180) : null;
  }
  function renderCursor() {
    const field = $('body');
    const cursor = field.selectionDirection === 'backward' ? field.selectionStart : field.selectionEnd;
    const pos = Core.findLineColumn(metrics.lineStarts, cursor);
    $('cursor-position').textContent = article ? ui("行 ") + pos.line + ui("，列 ") + pos.column : '—';
    editorTools?.updatePasteHint(canEditBody() && !composing && !conflict, online && navigator.onLine, isSourceOnlyEditor());
    if (headingTimer) return;
    const path = Core.headingPath(headings, cursor);
    if (path.at(-1) === currentHeading) return;
    currentHeading = path.at(-1);
    const button = $('current-heading');
    button.hidden = !currentHeading;
    button.textContent = currentHeading?.title || '';
    button.title = path.map(item => item.title).join(' › ');
    button.setAttribute('aria-label', ui('当前章节') + ' · ' + button.title);
  }

  $('current-heading').onclick = event => {
    if (headingTimer) rebuildHeadings();
    if (!currentHeading) return;
    const rect = event.currentTarget.getBoundingClientRect();
    const path = Core.headingPath(headings, currentHeading?.start);
    openWritingContextMenu(rect.left, rect.bottom, [
      ...path.map(item => ({ label: item.title, checked: item === currentHeading,
        action: () => { if (headings.includes(item)) writing.jumpToHeading(item.start, item.length); } })),
      { separator: true }, { label: ui('文章大纲'), action: () => $('show-outline').click() }
    ]);
  };

  let diagnosedSource = null, diagnosticLines = new Set();
  const sourceHighlight = window.RepoPressEditor.connectSourceHighlight($('body'), $('source-colors'));
  function scheduleColorSource(text) {
    sourceHighlight.update(text, diagnosedSource === text ? diagnosticLines : null);
  }
  function renderStatistics() {
    const text = article ? $('body').value : null;
    if (measuredBody !== text) {
      measuredBody = text;
      updateHeadings(text);
      scheduleColorSource(text || '');
      if (!$('editor-find-bar').hidden) invalidateEditorFindMatches();
      if (metrics.text !== (text || '')) metrics = Core.writingMetrics(text || '');
      const { count } = metrics;
      let goalSuffix = '';
      if (text !== null && article?.id) {
        let goal = Number(article.wordGoal || 0);
        if (!goal) {
          try { goal = Number(localStorage.getItem('repopress.wordGoal.' + article.id) || 0); } catch {}
        }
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
    ($('drafts').querySelector('[aria-current="page"]') || $('drafts').querySelector('button[data-id]') || $('search')).focus();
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
      categories: $('edit-categories').value === (article.categories || []).join('\n') ? (article.categories || []) :
        $('edit-categories').value.split('\n').map(s => s.trim()).filter(Boolean),
      title: $('edit-title').value,
      summary: $('edit-summary').value,
      tags: $('edit-tags').value === (article.tags || []).join('\n') ? (article.tags || []) :
        $('edit-tags').value.split('\n').map(tag => tag.trim()).filter(Boolean)
    };
    if (authorsEl) {
      out.authors = authorsEl.value === authorsInitial ? (article.authors || []) : Core.parseAuthorsInput(authorsEl.value);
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

  let sourceCheckpoint = null;

  function changed() {
    return Boolean(article && stashDiffersFromServer(snapshot(), article));
  }

  const checkpoints = window.RepoPressSession.createCheckpoints(sessionContext, {
    currentSite: () => currentSiteID, onStatus: renderControls,
    capture() {
      if (!article) return null;
      const draft = snapshot();
      return {
        dirty: stashDiffersFromServer(draft, article),
        copy: { ...draft, siteId:articleSiteID, sourceCheckpoint, reviewBeforeSave, recoveredForManualSave, mergedForManualSave }
      };
    }
  });
  const { readStash, ownCheckpointKey, flush:stash } = checkpoints;

  function clearPlan() {
    publish.clearPlan();
  }

  function clearPreview() {
    writing.resetPreview();
  }

  const formatBar = $('format-toolbar');
  const renderFormatControls = window.RepoPressEditor.connectFormatControls(formatBar);
  const outlineAction = formatBar.querySelector('button[data-action="outline"]');
  const areaButtons = $('workspace').querySelectorAll('.rail button[data-area]');
  function renderControls() {
    const dirty = changed();
    const blocked = busy || saveBusy || !token || composing || needsWritingSiteRefresh || refreshingWritingSite;
    window.workbenchStudio?.syncHome(blocked,article);
    const areaDisabled = busy || saveBusy || !token || composing;
    for (const button of areaButtons) {
      if (button.disabled !== areaDisabled) button.disabled = areaDisabled;
    }
    refreshWritingSiteWhenIdle();
    if (draftRefreshPending && !blocked) scheduleDraftRefresh();
    $('connection').textContent = !token ? ui("未配对") : online ? ui("已连接 Mac") : ui("等待连接 Mac");
    $('connection').parentElement.dataset.online = String(online && Boolean(token));
    const stages = {draft:ui("草稿"), ready:ui("待发布"), pendingChanges:ui("有更新待发布"),
      pushed:ui('已推送'), deployed:ui('部署已确认'),
      waitingForDeployment:ui("正在等待网站部署"), verifyingArticle:ui("正在核验文章版本"),
      verifiedOnline:ui("已上线"), needsAttention:ui("发布需要核对")};
    const stage = stages[article?.publicationStage];
    $('publication-stage').hidden = !stage || currentIsLocalDraft ||
      (article?.publicationStage === 'draft' && $('site-draft').checked);
    $('publication-stage').textContent = stage && dirty ? ui('已保存版本') + ' · ' + stage : (stage || '');
    $('article-kind').hidden = Boolean(stage && !currentIsLocalDraft && !$('site-draft').checked) || typeof article?.siteDraft !== 'boolean' && !currentIsLocalDraft;
    $('article-kind').textContent = currentIsLocalDraft ? ui("本地草稿") : $('site-draft').checked ? ui("网站草稿") : ui("正式文章");
    const { profile:deviceProfile, canRemember } = browserSession;
    $('device-profile').hidden = !token || !deviceProfile;
    $('device-profile').textContent = deviceProfile?.id || '';
    $('device-profile').title = ui("设备资料");
    $('device-profile').setAttribute('aria-label', ui("设备资料"));
    $('device-profile').disabled = blocked;
    $('resume-writing').disabled = blocked || dirty || Boolean(conflict) || publish.hasPlan();
    $('remember-device').hidden = !token || !canRemember || token === deviceSession;
    $('remember-device').disabled = blocked;
    pairingGuide.render({
      connected: Boolean(token) && online && !initialWorkspacePending, canRemember,
      remembered: token === deviceSession, blocked, writing: areas.writing
    });
    $('pin-article').disabled = $('editor').hidden || !areas.writing || !pinKey;
    $('reopen-tab').disabled = blocked;
    const activeTab = $('pinned-tabs').querySelector('[aria-current]')?.parentElement;
    if (activeTab) activeTab.dataset.dirty = String(dirty);
    $('offline-copies').hidden = !article || (online && navigator.onLine && !reviewBeforeSave && !recoveredForManualSave);
    $('offline-copies').disabled = blocked;
    const saveTime = $('save-time');
    const saved = article?.updatedAt ? new Date(article.updatedAt) : null;
    saveTime.hidden = !saved || !Number.isFinite(saved.getTime());
    if (!saveTime.hidden && saveTime.dateTime !== article.updatedAt) {
      saveTime.dateTime = article.updatedAt;
      saveTime.textContent = ui('最近保存') + ' ' + saved.toLocaleTimeString(document.documentElement.lang, { hour:'2-digit', minute:'2-digit' });
      saveTime.title = saved.toLocaleString(document.documentElement.lang);
    }
    $('export-md').disabled = blocked || !article || Boolean(conflict);
    $('export-body').disabled = !article;
    $('close-session').hidden = !token;
    $('close-session').disabled = busy;
    $('pair-panel').hidden = Boolean(token);
    $('workspace').hidden = !token;
    $('workbench-toolbar').hidden = !token;
    renderStatistics();
    renderFormatControls(blocked || !article, bodyEdits.current);
    if (outlineAction) outlineAction.disabled = blocked || !article || Boolean(conflict);
    const findAction = $('open-find');
    if (findAction) findAction.disabled = blocked || !article;
    $('show-outline').disabled = $('preview').disabled = blocked || $('editor').hidden || Boolean(conflict);
    $('preview').hidden = !cap('preview');
    $('show-outline').hidden = !cap('outline');
    if (outlineAction) outlineAction.hidden = !cap('outline');
    if ($('split-preview')) $('split-preview').disabled = blocked || !article || Boolean(conflict);
    if ($('translationLang')) $('translationLang').disabled = blocked || !article || Boolean(conflict);
    if ($('create-translation')) $('create-translation').disabled = blocked || !article || Boolean(conflict);
    syncSplitPreviewUI(dirty);
    $('trash-draft').disabled = blocked || !article || dirty || currentIsLocalDraft || Boolean(conflict);
    $('trash-draft').hidden = !cap('recycleBin');
    $('recycled-drafts').hidden = !cap('recycleBin');
    $('version-panel').hidden = !cap('snapshots');
    $('article-history').hidden = !cap('snapshots');
    $('history-recycle').hidden = !cap('recycleBin');
    const localOpt = document.querySelector('.include-local-option');
    if (localOpt) localOpt.hidden = workbenchSourceOnly || !cap('localDrafts');
    $('includeLocalToggle').disabled = $('more-filters').disabled = $('article-filter').disabled = blocked;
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
    $('save').disabled = blocked || $('editor').hidden || (!dirty && !article.filePending) || Boolean(conflict);
    $('upload').disabled = blocked || !article || Boolean(conflict);
    $('upload').hidden = !cap('mediaUpload');
    if (article && !$('body').value) flow.updateEditorHint(!isSourceOnlyEditor() && online && navigator.onLine);
    $('prepare').hidden = !cap('singlePublish');
    $('site-preview').hidden = Boolean(capabilities && capabilities.sitePreview !== true);
    for (const id of ['site-preview', 'prepare']) {
      $(id).disabled = blocked || $('editor').hidden || dirty || Boolean(conflict);
    }
    versionHistory.update(blocked, dirty);
    $('replace-batch').disabled = blocked || !article || dirty;
    $('editor-replace-one').disabled = $('editor-replace-all').disabled = blocked || !article;
    $('transfer-draft').hidden = !currentIsLocalDraft;
    $('transfer-draft').disabled = blocked || !article || dirty || Boolean(conflict);
    $('prepare').disabled ||= currentIsLocalDraft || article?.siteDraft === true;
    $('prepare').title = currentIsLocalDraft ? ui("仅本地草稿不能直接发布，请先转为站点文章。") :
      article?.siteDraft ? ui("取消网站草稿并保存后可准备发布。") : '';
    $('merge').disabled = $('use-remote').disabled = blocked || !conflict;
    $('preview-merge').hidden = !conflictBase;
    $('preview-merge').disabled = blocked || !conflict || !conflictBase;
    $('conflict').hidden = !conflict;
    const recoverySite = currentSiteID || (!token && stored(activeSiteKey)) || '';
    const recoveryID = stored(scopedActiveKey(recoverySite)) || stored(activeKey);
    const recovery = (!article || !token) ? readStash(recoveryID,recoverySite) : null;
    $('recovery-panel').hidden = !recovery;
    $('recovery-body').value = recovery?.body || '';
    $('recovery-title').textContent = recovery?.title || ui("恢复副本");
    $('history-copies').disabled = $('find-copies').disabled = $('article-history').disabled = $('editor').hidden || !areas.writing || blocked;
    $('review-copy').hidden = !article || !reviewBeforeSave || !dirty;
    $('review-copy').disabled = blocked;
    $('project-save-state').hidden = !article?.filePending;
    $('save').disabled ||= reviewBeforeSave && dirty;
    if (article) {
      const { status, dot: dotState } = Publish.savePresentation({
        article, local: currentIsLocalDraft, linux: workbenchIsLinux, dirty, composing,
        offline: !online || !navigator.onLine, conflict, saving: savingArticle,
        pendingCheckpoint: checkpoints.pending,
        checkpointFailed: checkpoints.failed(article.id, articleSiteID),
        review: reviewBeforeSave, merged: mergedForManualSave, recovered: recoveredForManualSave
      }, ui);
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
    const origin = document.activeElement;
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
    menu.addEventListener('keydown', event => {
      if (event.key === 'Escape' || event.key === 'Tab') {
        event.stopPropagation();
        dismissWritingContextMenu();
        origin?.focus({ preventScroll: true });
        return;
      }
      const buttons = [...menu.querySelectorAll('button:not(:disabled)')];
      const index = buttons.indexOf(event.target);
      const next = { ArrowDown: index + 1, ArrowUp: index - 1, Home: 0, End: buttons.length - 1 }[event.key];
      if (!Number.isInteger(next)) return;
      event.preventDefault();
      buttons[(next + buttons.length) % buttons.length]?.focus();
    });
    menu.querySelector('button:not(:disabled)')?.focus();
  }
  document.addEventListener('pointerdown', event => {
    if (writingContextMenu && !writingContextMenu.contains(event.target)) dismissWritingContextMenu();
  });
  window.addEventListener('resize', dismissWritingContextMenu);
  window.addEventListener('workbench-disconnect', dismissWritingContextMenu);

  const formatShortDraftDate = Core.formatShortDate;

  let pinKey = '';
  let pins = [], openTabs = [], closedTabs = [];
  const tabPositions = new Map();

  function storedIDs(key) {
    if (!key) return [];
    try {
      const ids = JSON.parse(stored(key));
      return Array.isArray(ids) ? [...new Set(ids.filter(id => typeof id === 'string'))] : [];
    } catch { return []; }
  }

  function saveTabs() {
    if (!pinKey) return;
    remember(pinKey, JSON.stringify(pins));
    remember(pinKey + '.open', JSON.stringify(openTabs));
    remember(pinKey + '.closed', JSON.stringify(closedTabs));
  }

  function togglePinID(id) {
    if (!id || !pinKey) return;
    pins = pins.includes(id) ? pins.filter(item => item !== id) : [...pins, id];
    if (!openTabs.includes(id)) openTabs.push(id);
    saveTabs();
    renderList();
  }

  function moveTab(id, target) {
    if (pins.includes(id) !== pins.includes(target)) return;
    if (pins.includes(id)) pins = Core.moveWritingTab(pins, id, target);
    else openTabs = Core.moveWritingTab(openTabs, id, target);
    saveTabs();
    renderPins();
  }

  function reopenTab() {
    const id = closedTabs.findLast(id => !openTabs.includes(id) && articles.some(row => row.id === id));
    if (id) selectTab(id);
  }
  $('reopen-tab').onclick = reopenTab;

  function selectTab(id) {
    if (window.workbenchStudio.resume(id)) return;
    if (id === article?.id) {
      $('body').focus({ preventScroll: true });
      return;
    }
    void perform(() => openArticle(id));
  }

  function closeTabs(ids) {
    if (!ids.length) return;
    void perform(async () => {
      const closing = new Set(ids);
      if (closing.has(article?.id)) {
        if (changed() || conflict || publish.hasPlan() || aiBusy) {
          notice(ui('请先保存修改或完成当前操作，再关闭标签页。'));
          return;
        }
        const tabs = Core.writingTabs(articles, pins, openTabs, article.id);
        const index = tabs.indexOf(article.id);
        const next = [...tabs.slice(index + 1), ...tabs.slice(0, index).reverse()].find(id => !closing.has(id));
        if (next) {
          if (!await openArticle(next)) return;
        } else {
          remember(scopedActiveKey(articleSiteID), null);
          remember(activeKey, null);
          clearWritingEditor();
          showList();
        }
      }
      pins = pins.filter(id => !closing.has(id));
      closedTabs = [...closedTabs.filter(id => !closing.has(id)), ...closing].slice(-20);
      openTabs = openTabs.filter(id => !closing.has(id));
      for (const id of closing) tabPositions.delete(id);
      saveTabs();
      renderList();
    });
  }

  function renderPins(tabCopies) {
    const pinned = new Set(pins);
    const ids = Core.writingTabs(articles, pins, openTabs, article?.id);
    const rows = new Map(articles.map(item => [item.id, item]));
    $('reopen-tab').hidden = !closedTabs.some(id => !openTabs.includes(id) && rows.has(id));
    const items = ids.map(id => {
      const active = id === article?.id;
      const local = active ? null : readStash(id);
      if (!active) tabCopies?.set(id, local);
      return {
        id, active, pinned: pinned.has(id),
        dirty: active ? changed() : Boolean(local),
        title: (active ? $('article-title').textContent : local?.title ?? rows.get(id)?.title) || ui('无标题文章')
      };
    });
    UI.renderWritingTabs($('pinned-tabs'), items, {
      select: selectTab, close: closeTabs, pin: togglePinID, move: moveTab,
      menu(event, item) {
        const unpinned = ids.filter(id => !pinned.has(id));
        const others = unpinned.filter(id => id !== item.id);
        openWritingContextMenu(event.clientX, event.clientY, [
          { label: item.pinned ? ui('取消固定') : ui('固定标签页'), disabled: !pinKey, action: () => togglePinID(item.id) },
          ...comparisonEntry(item.id),
          { separator: true },
          { label: ui('关闭标签页'), action: () => closeTabs([item.id]) },
          { label: ui('重新打开已关闭标签页'), disabled: $('reopen-tab').hidden, action: reopenTab },
          { label: ui('关闭其他未固定标签页'), disabled: !others.length, action: () => closeTabs(others) },
          { label: ui('关闭全部未固定标签页'), disabled: !unpinned.length, action: () => closeTabs(unpinned) },
          ...(item.pinned && pins.length > 1 ? [{
            label: ui('关闭其他固定标签'), action: () => closeTabs(pins.filter(id => id !== item.id))
          }] : [])
        ]);
      }
    }, ui);
    $('pin-article').textContent = pinned.has(article?.id) ? ui('取消固定') : ui('固定标签页');
    $('pin-article').setAttribute('aria-pressed', String(pinned.has(article?.id)));
    return pinned;
  }

  function comparisonEntry(id) {
    if (!article || id === article.id || !splitViewport.matches || conflict) return [];
    return [{ label: ui('在另一栏对照'), action: () => compareArticle(id) }];
  }

  $('pin-article').onclick = () => togglePinID(article?.id);

  function setCompactHeading(compact) {
    $('editor').classList.toggle('compact-heading', compact);
    $('compact-heading').setAttribute('aria-pressed', String(compact));
    $('compact-heading').textContent = compact ? ui('展开标题区') : ui('紧凑视图');
  }
  setCompactHeading(stored(sessionPrefix + 'compactHeading') === '1');
  $('compact-heading').onclick = () => {
    const compact = !$('editor').classList.contains('compact-heading');
    remember(sessionPrefix + 'compactHeading', compact ? '1' : '0');
    setCompactHeading(compact);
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
      window.workbenchStudio.agenda(entry.day,detail);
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
      if (window.workbenchStudio.reviews(entry.day).length) {
        cell.classList.add('review-day');
        cell.setAttribute('aria-label',cell.getAttribute('aria-label')+' · '+ui('计划复查'));
      }
      cell.onclick = () => { for (const other of grid.querySelectorAll('button')) other.removeAttribute('aria-current');
        cell.setAttribute('aria-current','date'); dayDetail(entry); };
      grid.append(cell);
    }
    const today = new Date();
    const index = month === Core.localMonth(today) ? today.getDate() - 1 : 0;
    grid.querySelectorAll('button')[index]?.click();
  }
  let writingStatsDays = 180;
  async function loadWritingStats() {
    if (!workbenchIsLinux || workbenchSourceOnly) return;
    const dlg = $('calendar-dialog');
    if (!dlg) return;
    let host = $('writing-stats-section');
    if (!host) {
      host = document.createElement('section');
      host.id = 'writing-stats-section';
      host.className = 'writing-stats-section';
      dlg.append(host);
    }
    host.replaceChildren(Object.assign(document.createElement('p'), { className: 'muted', textContent: ui("正在汇总写作统计…") }));
    try {
      const data = await api('writing-stats', { days: writingStatsDays });
      host.replaceChildren();
      const hdr = document.createElement('div');
      hdr.className = 'writing-stats-header';
      const title = document.createElement('h3');
      title.textContent = ui("写作统计与热力图");
      const rangeSel = document.createElement('select');
      rangeSel.setAttribute('aria-label', ui("统计时间范围"));
      for (const [d, label] of [[90, ui("近 90 天")], [180, ui("近 180 天")], [365, ui("近 365 天")]]) {
        rangeSel.append(new Option(label, String(d)));
      }
      rangeSel.value = String(writingStatsDays);
      rangeSel.onchange = () => {
        writingStatsDays = Number(rangeSel.value) || 180;
        void loadWritingStats();
      };
      hdr.append(title, rangeSel);
      host.append(hdr);

      const s = data.summary || {};
      const kpis = document.createElement('div');
      kpis.className = 'writing-stats-kpis';
      const metric = (label, value) => {
        const card = document.createElement('div');
        card.className = 'writing-stats-kpi';
        const val = document.createElement('strong');
        val.textContent = value;
        const lbl = document.createElement('span');
        lbl.className = 'muted';
        lbl.textContent = label;
        card.append(val, lbl);
        return card;
      };
      kpis.append(
        metric(ui("站点总字数"), Number(s.totalWords || 0).toLocaleString()),
        metric(ui("当前连续天数"), (s.currentStreakDays || 0) + ui(" 天") + (s.longestStreakDays ? ' / ' + ui("最长 ") + s.longestStreakDays + ui(" 天") : '')),
        metric(ui("活跃写作天数"), (s.activeDays || 0) + ui(" 天（保存 ") + (s.totalSaves || 0) + ui(" 次）")),
        metric(ui("文章与目标"), (s.totalArticles || 0) + ui(" 篇") + (s.goalsSetCount ? ' · ' + ui("达标 ") + s.goalsMetCount + '/' + s.goalsSetCount : ''))
      );
      host.append(kpis);

      const heatWrap = document.createElement('div');
      heatWrap.className = 'writing-heatmap-wrap';
      const heatGrid = document.createElement('div');
      heatGrid.className = 'writing-heatmap-grid';
      heatGrid.setAttribute('role', 'list');
      heatGrid.setAttribute('aria-label', ui("写作活跃热力图"));
      const dayReadout = document.createElement('p');
      dayReadout.className = 'muted writing-heatmap-readout';
      dayReadout.textContent = ui("点击或悬停色块查看当日写作活动。");
      for (const cellData of (data.heatmap || [])) {
        const cell = document.createElement('button');
        cell.type = 'button';
        cell.className = 'writing-heatmap-cell level-' + (cellData.level || 0);
        const info = cellData.day + ' · ' + ui("保存 ") + cellData.saves + ui(" 次")
          + ' · +' + cellData.added + ' / -' + cellData.removed
          + (cellData.articles ? ' · ' + ui("发表 ") + cellData.articles + ui(" 篇") : '');
        cell.title = info;
        cell.setAttribute('aria-label', info);
        cell.onclick = () => {
          dayReadout.textContent = info;
          const m = cellData.day.slice(0, 7);
          if ($('calendar-month').value !== m) {
            $('calendar-month').value = m;
            void loadCalendar();
          }
        };
        heatGrid.append(cell);
      }
      heatWrap.append(heatGrid);
      host.append(heatWrap, dayReadout);

      const topList = data.topArticles || [];
      if (topList.length) {
        const topHead = document.createElement('h4');
        topHead.textContent = ui("近期高频编辑文章");
        const ul = document.createElement('ul');
        ul.className = 'writing-tool-list';
        for (const item of topList) {
          const li = document.createElement('li');
          li.className = 'writing-tool-row';
          const info = document.createElement('span');
          info.textContent = item.title + ui(" · 保存 ") + item.saves + ui(" 次（+") + item.added + '/-' + item.removed + '）';
          li.append(info);
          if (item.exists) {
            const openBtn = document.createElement('button');
            openBtn.type = 'button';
            openBtn.textContent = ui("打开");
            openBtn.onclick = () => { dlg.close(); perform(() => openArticle(item.id)); };
            li.append(openBtn);
          }
          ul.append(li);
        }
        host.append(topHead, ul);
      }
    } catch (err) {
      host.replaceChildren(Object.assign(document.createElement('p'), { className: 'muted', textContent: err.message }));
    }
  }
  $('show-calendar').onclick = () => perform(async () => {
    $('calendar-month').value ||= Core.localMonth(new Date());
    await loadCalendar();
    void loadWritingStats();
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

  const {literalPattern} = Core;
  const copySearch = query => window.RepoPressFlow.articleSearch(query, workbenchSourceOnly).matchCopy;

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
  function syncWritingFilterPills() {
    const bar = $('writing-filter-pills');
    if (!bar) return;
    const scope = $('article-filter').value || 'all';
    const more = $('more-filters');
    const pills = [...bar.querySelectorAll('button[data-filter-scope]')];
    const active = !pills.some(pill => !pill.hidden && pill.dataset.filterScope === scope);
    more.textContent = active ? $('article-filter').selectedOptions[0].textContent : ui('更多筛选');
    more.title = more.textContent;
    more.setAttribute('aria-pressed', String(active));
    more.hidden = workbenchSourceOnly;
    for (const pill of pills) {
      const matched = pill.dataset.filterScope === scope;
      pill.classList.toggle('is-active', matched);
      pill.setAttribute('aria-pressed', String(matched));
    }
  }

  function localVisibilityScope() {
    return currentSiteID && JSON.stringify([currentSiteID, areaRecoveryScope, browserSession.profile?.id]);
  }

  function setLocalVisibility(visible) {
    $('includeLocalToggle').checked = visible;
    remember(localVisibilityKey, visible ? localVisibilityScope() : null);
    if (!visible && $('article-filter').value === 'localOnly') $('article-filter').value = 'all';
  }

  function selectedReviewFilter() {
    const option = $('article-filter').selectedOptions[0];
    return option?.hasAttribute('data-review') && !option.hidden ? option.value : undefined;
  }

  function applyWritingFilter(scope) {
    $('article-filter').value = scope;
    const requestLocal = scope === 'localOnly' && !$('includeLocalToggle').checked;
    if (requestLocal || selectedReviewFilter()) {
      if (requestLocal) setLocalVisibility(true);
      void perform(async () => {
        try { await list(); }
        catch (error) {
          if (requestLocal) setLocalVisibility(false);
          $('article-filter').value = 'all';
          renderList();
          throw error;
        }
      }, ui('正在读取 Mac 工作区…'));
    } else renderList();
  }

  $('more-filters').onclick = event => {
    const rect = event.currentTarget.getBoundingClientRect();
    const filter = $('article-filter');
    openWritingContextMenu(rect.left, rect.bottom, [...filter.options].filter(option => !option.hidden).map(option => ({
      label: option.textContent, checked: option.selected, action: () => applyWritingFilter(option.value)
    })));
  };

  function showWritingHandoff(position) {
    const row = Core.writingHandoffRow(position, articles, browserSession.profile?.id);
    writingHandoff = row ? { ...position, siteID: currentSiteID } : null;
    const resume = $('resume-writing');
    resume.hidden = !row;
    $('resume-title').textContent = row ? ui("继续写作") + ' · ' + (row.title || ui("无标题文章")) : '';
    $('resume-detail').textContent = row ? (position.deviceName || position.deviceID || ui("其他设备")) +
      ' · ' + new Date(position.savedAt).toLocaleString(undefined, { dateStyle: 'short', timeStyle: 'short' }) : '';
    if (row && position.heading) $('resume-detail').textContent += ' · ' + position.heading;
    resume.title = row ? $('resume-title').textContent + ' · ' + $('resume-detail').textContent : '';
  }

  async function resumeWriting() {
    const position = writingHandoff;
    if (!position || position.siteID !== currentSiteID || changed() || conflict || publish.hasPlan()) return;
    const opened = await openArticle(position.id);
    if (!opened || position.siteID !== currentSiteID || !token || changed() || conflict || reviewBeforeSave) return;
    const target = Core.writingHandoffTarget(position, article, $('body').value);
    if (!target) {
      showWritingHandoff(null);
      notice(ui("文章版本已变化，已打开当前版本。"));
      return;
    }
    writing.jumpToHeading(target.caret, 0);
    notice(ui("已回到上次保存的位置") + (target.heading ? ' · ' + target.heading : ''));
  }

  function renderList() {
    const visibleRow = window.RepoPressFlow.visibleRow($('drafts'));
    const repeated = window.RepoPressFlow.repeatedTitles(articles);
    const rows = UI.writingRows($('drafts'), currentSiteID, (button, data) => {
      if (data.hit) displayedHits.set(button, data.hit);
      window.RepoPressFlow.renderCard(button, data, fieldLabels, ui);
    });
    // Share only this render's tab reads, including missing copies.
    const tabCopies = new Map();
    const pinned = renderPins(tabCopies);
    syncWritingFilterPills();
    const filter = $('search').value.trim();
    const matchCopy = filter && copySearch(filter);
    const scope = $('article-filter').value;
    const sortBy = $('draft-sort')?.value || 'updatedDesc';
    const groupBy = $('listGroupBy')?.value || 'none';
    const activeFilters = [scope !== 'all', sortBy !== 'updatedDesc', groupBy !== 'none', $('includeLocalToggle').checked].filter(Boolean).length;
    $('compact-article-filters').querySelector('summary').textContent = ui("筛选") + (activeFilters ? ' (' + activeFilters + ')' : '');
    const entries = [];
    const totals = { all: articles.length, siteDraft: 0, article: 0, ready: 0, published: 0, pushed: 0 };
    for (const item of articles) {
      const local = item.id === article?.id ? (changed() ? snapshot() : null)
        : tabCopies.has(item.id) ? tabCopies.get(item.id) : readStash(item.id);
      const summary = local?.summary ?? item.summary ?? '';
      const siteDraft = local?.siteDraft ?? item.siteDraft;
      if (!item.localDraft && siteDraft === true) totals.siteDraft++;
      if (!item.localDraft && siteDraft === false) {
        totals.article++;
        if (['ready','published','pushed'].includes(item.articleState)) totals[item.articleState]++;
      }
      if (!Core.matchesWritingFilter(scope, item, local, pinned.has(item.id))) continue;
      const hit = filter && !searchPending && !searchError && matchCopy(searchHits.get(item.id), local);
      if (filter && !hit) continue;
      const origin = repeated.has((item.title || '').trim().normalize())
        ? (item.relativePath || item.path || item.route || item.folder || ui('无目录')) + ' · ' + item.id.slice(-6) : '';
      const date = formatShortDraftDate(item.updatedAt || item.date);
      const li = rows.card({item, local, siteDraft, hit, summary, origin, date}, item.id === article?.id);
      entries.push({ item, li, local });
    }
    tabCopies.clear();
    for (const pill of $('writing-filter-pills').querySelectorAll('[data-filter-scope]')) {
      pill.dataset.count = totals[pill.dataset.filterScope];
    }
    entries.sort((a, b) => Core.compareWritingRows(a, b, sortBy));
    const domRows = [];
    if (groupBy === 'none') {
      for (const entry of entries) domRows.push(entry.li);
    } else {
      const groups = new Map();
      for (const entry of entries) {
        const key = Core.groupKeyForArticle(entry.item, groupBy, ui);
        if (!groups.has(key)) groups.set(key, []);
        groups.get(key).push(entry.li);
      }
      for (const [label, groupItems] of groups) {
        domRows.push(rows.header(label), ...groupItems);
      }
    }
    rows.apply(domRows);
    if (visibleRow) window.RepoPressFlow.followRow($('drafts'));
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

  // The conflict view carries the newest body but exposes the local version
  // to snapshot(). Keep the real ancestor separately for refreshes of that view.
  function mergeBaseFor(copy, latest) {
    const base = conflict ? conflictBase : article;
    return base && copy && articleSiteID === currentSiteID && (!copy.siteId || copy.siteId === currentSiteID) &&
      base.id === latest.id && copy.id === base.id && base.version === copy.version &&
      latest.version !== base.version ? base : null;
  }

  function showArticle(value, copy) {
    publish?.trackArticle?.(value.id);
    const ancestor = mergeBaseFor(copy, value);
    const switching = article?.id !== value.id || articleSiteID !== currentSiteID;
    if (switching) {
      if (article) tabPositions.set(article.id, { selection: bodySelection(), top: $('body').scrollTop, version: article.version });
      if (currentIsLocalDraft && article?.id === value.previousID && articleSiteID === currentSiteID) {
        // Moving a NAS draft into a site gives it a file-based identifier.
        const remap = ids => [...new Set(ids.map(id => id === value.previousID ? value.id : id))];
        pins = remap(pins);
        openTabs = remap(openTabs);
        tabPositions.delete(value.previousID);
        const row = articles.find(item => item.id === value.previousID);
        if (row) row.id = value.id;
        saveTabs();
      }
      if (!openTabs.includes(value.id)) {
        closedTabs = closedTabs.filter(id => id !== value.id);
        openTabs.push(value.id);
        saveTabs();
      }
      if (comparedID === value.id) resetComparison();
      diagnosedSource = null;
      diagnosticLines.clear();
      measuredBody = undefined;
    }
    sourceCheckpoint = copy?.checkpoint && copy.checkpoint.key !== ownCheckpointKey(value.id,currentSiteID)
      ? copy.checkpoint : copy?.sourceCheckpoint ?? null;
    reviewBeforeSave = Boolean(copy?.reviewBeforeSave);
    recoveredForManualSave = Boolean(copy?.recoveredForManualSave);
    mergedForManualSave = Boolean(copy?.mergedForManualSave);
    closeBodyMatches();
    const keepPreview = writing.live && article?.id === value.id;
    if (!keepPreview) clearPreview();
    writing.closeOutline();
    clearPlan();
    clearTimeout(autosaveTimer);
    conflict = null;
    conflictBase = null;
    $('remote-body').textContent = '';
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
    // Image insertion and version restore can return a document without a Git comparison.
    if (workbenchIsLinux && !currentIsLocalDraft && value.siteDraft === false && !value.publicationStage &&
        !$('article-filter').querySelector('option[value="pushed"]').hidden) schedulePublicationRefresh();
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
    versionHistory.reset();
    $('edit-title').value = copy?.title ?? value.title;
    $('edit-slug').value = copy?.slug ?? value.slug ?? '';
    $('edit-categories').value = (copy?.categories ?? value.categories ?? []).join('\n');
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
      if (row.version) row.version = value.version;
      row.title = value.title;
      if (value.route) row.route = value.route;
      if (typeof value.summary === 'string') row.summary = value.summary;
      if (typeof value.siteDraft === 'boolean') row.siteDraft = value.siteDraft;
      row.articleState = value.articleState;
      row.publicationStage = value.publicationStage;
      if (typeof value.isPrivate === 'boolean') row.isPrivate = value.isPrivate;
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
    $('site-draft-option').hidden = currentIsLocalDraft || typeof value.siteDraft !== 'boolean';
    const nextBody = copy?.body ?? copy?.bodyMarkdown ?? value.body;
    if ($('body').value !== nextBody) $('body').value = nextBody;
    if (comparedID) comparison.changed();
    openHistory(value.id, $('body').value);
    $('site-draft').checked = copy?.siteDraft ?? value.siteDraft ?? false;
    if ($('private-article-option') && $('article-private')) {
      $('private-article-option').hidden = Boolean(currentIsLocalDraft || value.sourceOnly || workbenchSourceOnly);
      $('article-private').checked = Boolean(copy?.isPrivate ?? value.isPrivate);
    }
    if (copy && changed() && copy.version !== value.version) {
      conflict = value;
      conflictBase = ancestor;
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
    if (switching) {
      const position = tabPositions.get(value.id);
      const restore = position && position.version === article.version;
      $('body').setSelectionRange(...(restore ? position.selection : [0, 0]));
      $('body').scrollTop = restore ? position.top : 0;
      renderCursor();
    }
    window.dispatchEvent(new CustomEvent('workbench:draft-opened', {
      detail: { id: article.id, title: article.title, localDraft: currentIsLocalDraft, article, restored: !!copy }
    }));
    if (activeInspectorTab === 'preflight' && !$('inspector').hidden) {
      void refreshPreflightAndStatus();
    }
  }

  const transport = Transport.createTransport({
    capturePairing: pairing.capture,
    standalone: workbenchIsLinux,
    getToken: () => pairing.active() ? token : null,
    getSiteID: () => currentSiteID,
    getTabID: () => tabID,
    getDeviceKey: deviceKey,
    plainHTTP,
    deviceSession,
    isOnline: () => online,
    setOnline: value => { online = value; },
    onExpired: () => lifecycle.expire(),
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

  function startSSE() { transport.startSSE(); }
  async function api(path, payload = {}, signal = undefined) {
    const current = pairing.capture(path === 'pair');
    if (!current()) throw new Error(ui("浏览器会话已更改。"));
    const result = await transport.api(path, payload, signal);
    if (!current()) throw new Error(ui("浏览器会话已更改。"));
    return result;
  }

  let publicationRefreshTimer;
  function schedulePublicationRefresh() {
    clearTimeout(publicationRefreshTimer);
    if (!token || !areas.writing) return;
    const current = article, session = token, site = currentSiteID;
    publicationRefreshTimer = setTimeout(async () => {
      try {
        if (session !== token || site !== currentSiteID || !areas.writing) return;
        await list();
        if (!current || current !== article || currentIsLocalDraft || session !== token || site !== currentSiteID) return;
        const doc = await api('open',{id:current.id});
        if (session === token && site === currentSiteID && article === current && doc.version === current.version) {
          Publish.updateProgress(article, doc);
          renderControls();
        }
      } catch { /* The next workspace refresh reloads the article and its status. */ }
    }, 350);
  }
  // Multiple notifications, including those arriving during IME input or a save,
  // should result in one list refresh as soon as it is safe to read again.
  function queueDraftRefresh() {
    if (!token || !areas.writing) return;
    draftRefreshPending = true;
    scheduleDraftRefresh();
  }

  function scheduleDraftRefresh() {
    if (draftRefreshTimer || draftRefreshRunning || checkingForeground || busy || saveBusy || composing ||
        needsWritingSiteRefresh || refreshingWritingSite || !areas.writing || !token) return;
    draftRefreshTimer = setTimeout(async () => {
      draftRefreshTimer = null;
      if (!draftRefreshPending || busy || saveBusy || composing || checkingForeground ||
          !token || !areas.writing || needsWritingSiteRefresh || refreshingWritingSite) return;
      draftRefreshRunning = true;
      draftRefreshPending = false;
      const session = token, site = currentSiteID;
      try {
        await list();
        if (session === token && site === currentSiteID) await refreshOnReturn();
      } catch (error) {
        if (session === token && site === currentSiteID) notice(error.message, true);
      } finally {
        draftRefreshRunning = false;
        if (draftRefreshPending) scheduleDraftRefresh();
      }
    }, 100);
  }

  function handleSSEEvent(event, data) {
    if (event === 'site-changed' && data?.siteID && data.siteID !== currentSiteID && token) {
      queueWritingSiteRefresh();
    }
    window.dispatchEvent(new CustomEvent('workbench:sse', { detail: { event, data } }));
    if (!token) return;
    if (event === 'drafts-changed') {
      queueDraftRefresh();
    } else if (event === 'site-changed') {
      if (!needsWritingSiteRefresh && !refreshingWritingSite) queueDraftRefresh();
    } else if (event === 'publish-status') {
      if (!data?.running) schedulePublicationRefresh();
      if (!busy && areas.writing) void refreshPublishReceipt();
      if (data?.phase !== 'deploymentChecked') {
        const statusText = data?.message || data?.phase || (data?.running ? ui("进行中") : ui("已更新"));
        recordTask(ui("发布状态"), statusText, data?.status === 'error' || data?.failed === true);
      }
      if (activeInspectorTab === 'preflight' && !$('inspector').hidden) {
        void refreshPublishStatusOnly();
      }
    } else if (event === 'health-changed') {
      if (activeInspectorTab === 'preflight' && !$('inspector').hidden) {
        void refreshPreflightAndStatus();
      }
    }
  }

  function resetWorkspace() {
    draftRefreshPending = false;
    clearTimeout(draftRefreshTimer);
    draftRefreshTimer = null;
    setLocalVisibility(false);
    tabPositions.clear();
    openTabs = [];
    closedTabs = [];
    pins = [];
    pinKey = '';
    search.reset();
    $('workspace').classList.remove('focused-writing', 'split-editing');
    $('taskCenterPanel')?.classList.add('hidden');
    $('taskCenterBtn')?.setAttribute('aria-expanded', 'false');
    taskFeed.length = 0;
    renderTaskCenter();
    searchPending = false; searchError = '';
    hasAreaList = false;
    capabilities = null;
    editorCapabilities = null;
    initialWorkspacePending = false;
    publish.trackArticle(null);
    online = false;
    currentIsLocalDraft = false;
    currentSiteID = '';
    areaRecoveryScope = null;
    articleSiteID = '';
    writingListRequest++;
    needsWritingSiteRefresh = false;
    clearWritingEditor();
    renderPublishReceipt(null);
    articles = [];
    showWritingHandoff(null);
    searchEpoch++; clearTimeout(searchTimer); searchHits.clear();
    inspectorRequested = expanded.matches;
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
    finally {
      busy = false;
      if (progress && $('notice').textContent === ui(progress)) notice();
      renderControls();
      processPairingLink();
    }
  }

  async function list() {
    const request = ++writingListRequest;
    const includeLocal = Boolean($('includeLocalToggle')?.checked);
    let preferenceEpoch = environment.preferences.epoch;
    const result = await api('list', { includeLocal, writingSync:true, reviewFilter:selectedReviewFilter() });
    if (request !== writingListRequest) return;
    if (!Array.isArray(result?.drafts)) throw new Error(ui("无法读取文章列表，请刷新重试。"));
    if (!$('new-dialog').open) {
      $('new-template').replaceChildren(new Option(ui("空白文章"),''), ...(result.templates || []).map(t=>new Option(t.title,t.id)));
    }
    browserSession.acceptList(result);
    editorCapabilities = result.editorCapabilities || null;
    capabilities = result.capabilities && typeof result.capabilities === 'object' ? result.capabilities : null;
    hasAreaList = Array.isArray(result.areas);
    const nextSiteID = result.siteID || '';
    const nextRecoveryScope = typeof result.recoveryScope === 'string' && /^[a-f0-9]{64}$/.test(result.recoveryScope)
      ? result.recoveryScope : null;
    if ((currentSiteID && nextSiteID && currentSiteID !== nextSiteID) ||
        (areaRecoveryScope && areaRecoveryScope !== nextRecoveryScope)) {
      areas.reset();
      changeWritingSite(nextSiteID);
      preferenceEpoch = environment.preferences.epoch;
    } else currentSiteID = nextSiteID;
    areaRecoveryScope = nextRecoveryScope;
    publish.trackArticle(article?.id);
    areas.setAvailable(result.areas);
    const nextPinKey = result.siteID ? 'repopress.pins.' + result.siteID : '';
    if (pinKey !== nextPinKey) {
      pinKey = nextPinKey;
      pins = storedIDs(pinKey);
      openTabs = storedIDs(pinKey && pinKey + '.open');
      closedTabs = storedIDs(pinKey && pinKey + '.closed').slice(-20);
      // Confirm the paired workspace before requesting any local-only content on reload.
      const restoreLocal = Boolean(currentSiteID && !workbenchSourceOnly && cap('localDrafts') &&
        stored(localVisibilityKey) === localVisibilityScope());
      $('includeLocalToggle').checked = restoreLocal;
      if (restoreLocal !== includeLocal) return list();
    }
    for (const box of taxonomyEditors) {
      const key = box.dataset.taxonomy;
      const options = [...new Set([...(result[key] || []), ...box.querySelector('textarea').value.split('\n')])].filter(Boolean);
      box.querySelector('datalist').replaceChildren(...options.map(term => new Option(term,term)));
    }
    articles = result.drafts.filter(item => typeof item?.id === 'string' && typeof item.title === 'string');
    window.workbenchStudio?.syncOffline('list');
    environment.preferences.fromList(result.writingPreferences, preferenceEpoch);
    if (comparedID) {
      const row = articles.find(item => item.id === comparedID);
      if (!row) resetComparison();
      else if (row.version ? row.version !== comparedRevision.version : row.updatedAt !== comparedRevision.updatedAt) {
        $('compare-version').textContent = ui('对照文章有新版本');
        $('compare-refresh').classList.add('is-active');
      }
    }
    const hasPushBaseline = result.hasPushBaseline === true;
    const hasState = hasPushBaseline || articles.some(row => row.articleState);
    const filter = $('article-filter');
    for (const pill of $('writing-filter-pills').querySelectorAll('[data-filter-scope]')) {
      const scope = pill.dataset.filterScope;
      if (scope === 'article') pill.hidden = hasState;
      if (scope === 'ready') pill.hidden = !hasState;
      if (scope === 'published') pill.hidden = !hasState || hasPushBaseline;
      if (scope === 'pushed') pill.hidden = !hasPushBaseline;
    }
    for (const option of filter.options) {
      if (option.hasAttribute('data-review')) option.hidden = !result.reviewFilters?.includes(option.value);
      if (option.value === 'ready') option.hidden = !hasState;
      if (option.value === 'published') option.hidden = !hasState || hasPushBaseline;
      if (option.value === 'pushed') option.hidden = !hasPushBaseline;
      if (option.value === 'private') option.hidden = !workbenchIsLinux || workbenchSourceOnly;
      if (option.value === 'localOnly') option.hidden = !cap('localDrafts') || workbenchSourceOnly;
    }
    if (filter.selectedOptions[0]?.hidden) filter.value = 'all';
    showWritingHandoff(result.handoff);
    $('search').placeholder = ui('当前站点全文搜索');
    $('site-name').textContent = typeof result.siteName === 'string' && result.siteName.trim() ? result.siteName : ui("当前站点");
    if ($('search').value.trim()) searchArticles();
    else renderList();
    renderControls();
  }

  function changeWritingSite(site) {
    environment.preferences.clear();
    setLocalVisibility(false);
    clearTimeout(autosaveTimer);
    if (changed()) {
      reviewBeforeSave = true;
      stash();
      if (checkpoints.failed(article.id, articleSiteID)) {
        notice(ui("修改仅在内存中，请先复制正文再离开"));
      }
    }
    currentSiteID = site;
    showWritingHandoff(null);
    tabPositions.clear();
    pinKey = '';
    pins = [];
    openTabs = [];
    closedTabs = [];
    clearWritingEditor();
  }

  function clearWritingEditor() {
    versionHistory.reset();
    resetComparison();
    clearTimeout(autosaveTimer);
    checkpoints.cancel();
    articleSiteID = '';
    article = conflict = conflictBase = sourceCheckpoint = null;
    currentIsLocalDraft = reviewBeforeSave = recoveredForManualSave = false;
    clearPlan();
    clearPreview();
    writing.closeOutline();
    closeBodyMatches();
    closeEditorFindBar(false);
    recovery.close();
    bodyEdits.clear();
    $('body').value = '';
    $('article-title').textContent = $('remote-body').textContent = '';
    $('workspace').classList.remove('editing', 'focused-writing');
    $('focus-writing').setAttribute('aria-pressed', 'false');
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
    mergeBaseFor,
    readStash,
    stashDiffersFromServer,
    ownCheckpointKey,
    getOpenArticleID: () => article?.id || null,
    notice,
    rotateWriterID: checkpoints.rotateWriterID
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
    if (!forceReview && window.workbenchStudio.resume(id)) return true;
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
    if (resolved.cancelled || !stillViewing() || !pairing.active()) return false;
    showArticle(result, resolved.copy);
    return true;
  }

  async function refresh() {
    const keepListVisible = narrow.matches && article && !$('workspace').classList.contains('editing');
    const keepHome = article && !$('empty-editor').hidden;
    await list();
    if (keepHome && article) return;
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

  const environment = {
    $, ui, api, notice, modal:createWritingModal, cap, perform, readStash, stash,
    recoveryScope: () => areaRecoveryScope,
    rememberedDevice: () => token === deviceSession && browserSession.canRemember && !!deviceKey() && !!browserSession.profile?.id && !!areaRecoveryScope,
    cleanArticle: () => articleSiteID === currentSiteID && !currentIsLocalDraft && !needsWritingSiteRefresh &&
      !composing && !sourceCheckpoint && !reviewBeforeSave && !recoveredForManualSave && !mergedForManualSave,
    refreshControls:renderControls, sourceOnly:workbenchSourceOnly,
    filter:applyWritingFilter, search:searchArticles, format:applyFormat, activeTab:openInspectorTab,
    setCompactHeading, setLocalVisibility, list, renderList, snapshot, editorStillMatches,
    session: () => pairing.active() ? token : null, scope: localVisibilityScope, nas:workbenchIsNAS, full:workbenchIsLinux && !workbenchSourceOnly,
    state: () => ({ rows:articles, current:article, site:currentSiteID, dirty:changed(), conflict, online,
      busy:busy || saveBusy || composing, writing:areas.writing, private:article?.isPrivate }),
    select: (name, options) => areas.select(name, options),
    stageCopy(text) {
      showArticle(article, {...snapshot(),body:text,recoveredForManualSave:true});
      stash();
    },
    async open(id, review = false) {
      if (!token || busy || saveBusy || composing) return;
      if (!areas.writing) await areas.select('writing', { refresh:false });
      if (areas.writing && articles.some(row => row.id === id)) {
        if (id === article?.id && conflict) return revealEditorPanel($('conflict'));
        await perform(() => openArticle(id, review));
      }
    }
  };
  environment.preferences = window.RepoPressTools.writingPreferences(environment);
  const flow = window.RepoPressFlow.connect(environment);
  const flushOfflineCaptureQueue = () => flow.capture.flush();

  async function readPendingSharedCapture(current) {
    if (!current() || typeof caches === 'undefined') return null;
    try {
      const cache = await caches.open('repopress-pending-share-v1');
      if (!current()) return null;
      const hit = await cache.match('/_pending_share');
      if (!current() || !hit) return null;
      const payload = await hit.json();
      if (!current()) return null;
      await cache.delete('/_pending_share');
      return current() && payload && typeof payload === 'object' ? payload : null;
    } catch { return null; }
  }

  async function openCapture() {
    if (!workbenchIsNAS || location.pathname !== '/capture' || $('nas-capture')) return;
    const current = window.RepoPressPairingFence?.capture() ?? (() => true);
    if (!current()) return;
    const params = new URLSearchParams(location.search || location.hash.slice(1));
    const shared = params.get('shared') === '1' ? await readPendingSharedCapture(current) : null;
    if (!current() || $('nas-capture')) return;
    const initTitle = (shared?.title || params.get('title') || '').slice(0, 200);
    const initURL = (shared?.url || params.get('url') || '').trim();
    const initText = shared?.text || params.get('text') || '';
    const sharedFiles = Array.isArray(shared?.files) ? shared.files : [];

    const dialog = document.createElement('dialog');
    const live = () => current() && dialog.open;
    dialog.id = 'nas-capture';
    dialog.className = 'library-dialog nas-capture-dialog';
    const heading = document.createElement('h2');
    heading.textContent = ui('收集到资料库');
    dialog.setAttribute('aria-label', heading.textContent);

    const header = document.createElement('div');
    header.className = 'library-dialog-header';
    const closeX = document.createElement('button');
    closeX.type = 'button';
    closeX.className = 'icon-button';
    closeX.textContent = '×';
    closeX.setAttribute('aria-label', ui('关闭'));
    closeX.onclick = () => dialog.close();
    header.append(heading, closeX);

    const content = document.createElement('div');
    content.className = 'library-dialog-body area-form';

    let modeSelect = null;
    if (/^https?:\/\//i.test(initURL)) {
      const modeLabel = document.createElement('label');
      modeLabel.textContent = ui('保存方式');
      modeSelect = document.createElement('select');
      modeSelect.append(
        new Option(ui('剪藏网页正文'), 'clip'),
        new Option(ui('保存为纯笔记'), 'note')
      );
      modeLabel.append(modeSelect);
      content.append(modeLabel);
    }

    const titleLabel = document.createElement('label');
    titleLabel.textContent = ui('标题');
    const title = document.createElement('input');
    title.maxLength = 200;
    title.setAttribute('aria-label', ui('标题'));
    title.value = initTitle;
    titleLabel.append(title);

    const folderLabel = document.createElement('label');
    folderLabel.textContent = ui('目标文件夹');
    const folderSelect = document.createElement('select');
    folderSelect.append(new Option(ui('未分类'), ''));
    folderLabel.append(folderSelect);
    if (token && navigator.onLine) {
      void api('library/collections').then(col => {
        if (!live()) return;
        for (const f of (col?.folders || [])) {
          folderSelect.append(new Option(f.displayPath || f.name, f.id));
        }
      }).catch(() => {});
    }

    const tagsLabel = document.createElement('label');
    tagsLabel.textContent = ui('标签（逗号分隔）');
    const tagsInput = document.createElement('input');
    tagsInput.placeholder = ui('例如：灵感, 摘录');
    tagsLabel.append(tagsInput);

    const bodyLabel = document.createElement('label');
    bodyLabel.textContent = ui('正文');
    const body = document.createElement('textarea');
    body.setAttribute('aria-label', ui('正文'));
    body.rows = 7;
    body.value = [initText, initURL].filter(Boolean).join('\n\n');
    bodyLabel.append(body);

    const filesNote = document.createElement('p');
    filesNote.className = 'muted';
    filesNote.hidden = !sharedFiles.length;
    if (sharedFiles.length) {
      filesNote.textContent = ui('已附带分享文件：') + sharedFiles.map(f => f.name).join('、');
    }

    const status = document.createElement('p');
    status.setAttribute('role', 'status');
    status.className = 'muted';

    // Optional Voice-to-Note recording button (reuses NAS whisper.cpp)
    let voiceBtn = null;
    let activeRecorder = null;
    let activeStream = null;
    let voiceTimer = 0;
    const stopVoiceStream = () => {
      clearInterval(voiceTimer);
      voiceTimer = 0;
      if (activeStream) {
        for (const t of activeStream.getTracks()) t.stop();
        activeStream = null;
      }
      activeRecorder = null;
    };
    if (typeof MediaRecorder !== 'undefined' && navigator.mediaDevices?.getUserMedia) {
      voiceBtn = document.createElement('button');
      voiceBtn.type = 'button';
      voiceBtn.textContent = ui('语音速记');
      voiceBtn.onclick = async () => {
        if (!live()) return;
        if (activeRecorder && activeRecorder.state === 'recording') {
          activeRecorder.stop();
          return;
        }
        try {
          activeStream = await navigator.mediaDevices.getUserMedia({ audio: true });
          if (!live()) { stopVoiceStream(); return; }
          const chunks = [];
          const preferred = ['audio/mp4', 'audio/webm;codecs=opus', 'audio/webm', 'audio/ogg'].find(t => MediaRecorder.isTypeSupported?.(t));
          const recorder = preferred ? new MediaRecorder(activeStream, { mimeType: preferred }) : new MediaRecorder(activeStream);
          activeRecorder = recorder;
          const startedAt = Date.now();
          voiceBtn.textContent = ui('停止录音') + ' 00:00';
          voiceTimer = setInterval(() => {
            if (!live()) { stopVoiceStream(); return; }
            const sec = Math.floor((Date.now() - startedAt) / 1000);
            voiceBtn.textContent = ui('停止录音') + ' ' + String(Math.floor(sec / 60)).padStart(2, '0') + ':' + String(sec % 60).padStart(2, '0');
          }, 500);
          recorder.ondataavailable = e => { if (live() && e.data?.size) chunks.push(e.data); };
          recorder.onstop = async () => {
            if (!live() || activeRecorder !== recorder) return;
            const blob = new Blob(chunks, { type: recorder.mimeType || 'audio/webm' });
            stopVoiceStream();
            voiceBtn.textContent = ui('正在转写…');
            voiceBtn.disabled = true;
            try {
              const data = window.RepoPressAreas?.fileToBase64 ? await window.RepoPressAreas.fileToBase64(blob) : await asBase64(blob);
              if (!live()) return;
              const res = await api('library/voice-note', { data, confirmed: true, createNote: false });
              if (!live()) return;
              const transcript = res.plainText || res.markdown || '';
              if (transcript) {
                body.value = body.value.trim() ? (body.value.trimEnd() + '\n\n' + transcript) : transcript;
                status.textContent = ui('语音转写已插入正文。');
              }
            } catch (err) {
              if (live()) status.textContent = err.message || ui('语音转写失败。');
            } finally {
              if (live()) {
                voiceBtn.disabled = false;
                voiceBtn.textContent = ui('语音速记');
              }
            }
          };
          recorder.start();
        } catch (err) {
          stopVoiceStream();
          if (live()) status.textContent = err.message || ui('无法访问麦克风。');
        }
      };
    }

    const actionsRow = document.createElement('div');
    actionsRow.className = 'button-row library-dialog-actions';
    const cancel = document.createElement('button');
    cancel.type = 'button';
    cancel.textContent = ui('取消');
    cancel.onclick = () => dialog.close();
    const save = document.createElement('button');
    save.type = 'button';
    save.className = 'primary';
    save.textContent = ui('保存笔记');
    let pendingRequest;
    save.onclick = async () => {
      if (!live() || save.disabled) return;
      const mode = modeSelect?.value || 'note';
      if (!(body.value.trim() || title.value.trim() || sharedFiles.length || (mode === 'clip' && initURL))) return;
      const tags = tagsInput.value.split(/[,，]/).map(s => s.trim()).filter(Boolean);
      const folderID = folderSelect.value || null;
      const session = token, scope = localVisibilityScope();
      const valid = () => live() && token === session && localVisibilityScope() === scope;
      const request = flow.capture.prepare({
        mode, title: title.value, body: body.value, url: initURL, folderID, tags
      }, pendingRequest);
      pendingRequest = request;
      const controls = [save, cancel, closeX, title, body, tagsInput, folderSelect, modeSelect, voiceBtn].filter(Boolean);
      const enabled = controls.filter(control => !control.disabled);
      for (const control of enabled) control.disabled = true;
      let targetID = null;
      try {
        if (!navigator.onLine || !online) throw Object.assign(new Error('offline'), { offline: true });
        for (const sf of sharedFiles) {
          const preview = await api('library/import-preview', { name: sf.name, data: sf.dataBase64, folderID });
          if (!valid()) return;
          if (preview?.ticket) {
            const confirmed = await api('library/import-confirm', { ticket: preview.ticket, folderID, tags, confirmed: true });
            if (!valid()) return;
            targetID = confirmed?.id || targetID;
          }
        }
        if (mode === 'clip' && initURL) {
          status.textContent = ui('正在抓取网页正文…');
          const preview = await api('library/import-preview', { kind: 'webpage', url: initURL, folderID });
          if (!valid()) return;
          const confirmed = await api('library/import-confirm', { ticket: preview.ticket, folderID, tags, confirmed: true });
          targetID = confirmed?.id || targetID;
        } else if (request.body.trim() || request.title.trim() || !sharedFiles.length) {
          const created = await flow.capture.create(request);
          targetID = created?.id || targetID;
        }
      } catch (error) {
        if (!valid()) return;
        if (error?.offline || !navigator.onLine || !error?.status) {
          if (sharedFiles.length || !flow.capture.enqueue(request)) {
            status.textContent = ui('无法离线保存附件或队列已满，请保留内容并联网重试。');
            return;
          }
          dialog.close();
          notice(ui('当前离线，已加入本地收集队列，恢复联网后将自动同步。'));
        } else {
          status.textContent = error.message;
        }
        return;
      } finally {
        if (live()) {
          for (const control of enabled) control.disabled = false;
          if (!valid()) status.textContent = ui('工作区已切换。');
        }
      }
      if (!valid()) return;
      dialog.close();
      notice(ui('笔记已保存到 Mac。'));
      // A failed navigation after an acknowledged creation is not a failed save.
      if (targetID) {
        try { await areas.select('library', { documentID: targetID }); }
        catch (error) { if (current() && token === session) notice(error.message, true); }
      }
    };
    if (voiceBtn) actionsRow.append(voiceBtn);
    actionsRow.append(cancel, save);

    content.append(titleLabel, folderLabel, tagsLabel, bodyLabel, filesNote, status, actionsRow);
    dialog.oncancel = e => { if (save.disabled) e.preventDefault(); };
    const disconnect = event => {
      if (!event.detail?.explicit) return;
      stopVoiceStream();
      dialog.close();
      dialog.remove();
    };
    window.addEventListener('workbench-disconnect', disconnect);
    dialog.onclose = () => {
      window.removeEventListener('workbench-disconnect', disconnect);
      stopVoiceStream();
      if (current()) history.replaceState(history.state, '', '/');
      dialog.remove();
    };
    dialog.append(header, content);
    document.body.append(dialog);
    dialog.showModal();
    title.focus();
  }

  async function loadInitialWorkspace() {
    const session = token;
    if (workbenchIsNAS && location.pathname === '/capture') {
      void openCapture();
    }
    await refresh();
    if (session === token) {
      initialWorkspacePending = false;
      void openCapture();
      void flushOfflineCaptureQueue();
    }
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
        if (Publish.updateProgress(current, value)) { renderControls(); await list(); }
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
    editorRevision++;
    closeBodyMatches();
    clearPlan();
    writing.changed(composing);
    if ((!online || !navigator.onLine) && changed()) reviewBeforeSave = true;
    checkpoints.schedule($('body')?.value?.length || 0);
    if (($('search').value.trim() || $('article-filter').value !== 'all') && !composing) {
      clearTimeout(localSearchTimer);
      localSearchTimer = setTimeout(renderList, 140);
    }
    scheduleAutosave();
    renderControls();
  }

  function formattedRange(kind, text, start, end) {
    if (kind === 'comment') return window.RepoPressEditor.commentRange(text, start, end);
    return Core.formattedRange(kind, text, start, end, ui, window.RepoPressWriting?.formatLines);
  }

  function applyFormat(kind) {
    if (composing || busy || !token || !article) return;
    if (kind === 'undo' || kind === 'redo') {
      replayEdit(kind === 'redo');
      return;
    }
    const [start, end] = bodySelection();
    const edit = formattedRange(kind, $('body').value, start, end);
    if (!edit) return;
    writing.closeCompletionPopover();
    applyBodyEdit(edit, 'format');
  }

  function applyBodyEdit(edit, kind) {
    const field = $('body'), selection = bodySelection();
    field.focus({ preventScroll: true });
    field.setRangeText(edit.replacement, edit.from, edit.to);
    field.setSelectionRange(edit.selectFrom, edit.selectTo);
    recordBodyEdit(kind, selection);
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
    const bodyField = $('body');
    if (!isSourceOnlyEditor()) {
      before.caret = bodyField.selectionDirection === 'backward' ? bodyField.selectionStart : bodyField.selectionEnd;
    }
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
    recoveredForManualSave = mergedForManualSave = false;
    if (recovered) void RepoPressWorkbenchStash.remove(recovered, before);
    if (sourceCheckpoint === recovered) sourceCheckpoint = null;
    if (article?.id !== before.id || !token) return;
    if (writingHandoff) showWritingHandoff(null);
    publish.afterSave(result);
    if (selectedReviewFilter()) void list().catch(error => notice(error.message, true));
    if (options.silent) {
      // Advance the persisted baseline without rebuilding panels, moving focus or replacing newer typing.
      if ($('metaDate').value === before.date) showLocalDate(result.date || '');
      article = {...result, _initialDate:result.date || '', _initialAuthorsText:(result.authors || []).join(', ')};
      const row = articles.find(item => item.id === result.id);
      if (row) Object.assign(row, { title: result.title, summary: result.summary, siteDraft: result.siteDraft,
        articleState: result.articleState, publicationStage: result.publicationStage,
        isPrivate: result.isPrivate, date: result.date, updatedAt: result.updatedAt, version: result.version });
      $('article-title').textContent = result.title;
      stash();
      window.workbenchStudio?.syncOffline('save');
      renderList();
      renderControls();
      if (result.activityRecordingFailed) notice(ui("正文已保存，但未能记录编辑统计。"));
      if (changed() && !editorStillMatches(before)) scheduleAutosave();
      return;
    }
    const newer = editorStillMatches(before) ? null : { ...snapshot(), version: result.version, reviewBeforeSave };
    showArticle(result, newer);
    if ($('search').value.trim()) searchArticles();
    const savedMessage = result.isLocalDraft ? ui("已保存到本地草稿。")
      : (workbenchIsLinux ? ui("已写入站点文件。") : ui("已保存到 Mac。"));
    notice(newer ? ui("刚才提交的版本已保存。编辑框中还有新的修改。")
      : result.activityRecordingFailed ? ui("正文已保存，但未能记录编辑统计。") : savedMessage);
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
    const request = snapshot(), site = localVisibilityScope(), session = token;
    let prepared;
    try { prepared = await window.workbenchAssets.prepare(file); }
    catch (error) { notice(error.message, true); return; }
    if (session !== token || site !== localVisibilityScope() || !editorStillMatches(request) || conflict || busy || saveBusy || composing) return;
    const rawName = prepared?.name, uploadBlob = prepared?.file;
    if (!rawName) {
      notice(ui("请选择不超过 6 MiB 的 PNG、JPEG、WebP、HEIC 或 HEIF 图片。"));
      return;
    }
    const field = $('body');
    const before = snapshot();
    const cursorOffset = field.selectionStart;
    saveBusy = true;
    renderControls();
    notice(prepared?.compressed ? ui("已自动压缩大图，正在上传并插入正文…") : ui("正在上传图片并插入正文…"));
    try {
      const data = await asBase64(uploadBlob);
      const autoWebP = workbenchIsLinux && window.workbenchAssets.settings().format === 'original' && window.workbenchAssets.webp();
      const result = validateDoc(await watchVersion(() => api('image', {
        id: before.id,
        version: before.version,
        name: rawName,
        data,
        cursorOffset,
        bodyMarkdown: before.body,
        autoRename: true,
        localDraft: currentIsLocalDraft,
        autoWebP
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

  async function uploadInlineImages(files) {
    for (const file of files) {
      if (!article || !token || conflict || busy || composing) break;
      await uploadInlineImage(file);
    }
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
    getToken: () => pairing.active() ? token : null,
    isOnline: () => online,
    getArticle: () => article,
    getArticleSiteID: () => articleSiteID,
    getCurrentSiteID: () => currentSiteID,
    getAreaRecoveryScope: () => areaRecoveryScope,
    isLocalDraft: () => currentIsLocalDraft,
    hasConflict: () => Boolean(conflict),
    getReviewBeforeSave: () => reviewBeforeSave,
    canPush: () => cap("singlePublish"), getActiveInspectorTab: () => activeInspectorTab,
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

  const lifecycle = browserSession.bind(environment, {
    areas, transport, checkpoints, pairingGuide, clearPlan, returnedToPage, reset:resetWorkspace,
    get token() { return token; }, set token(value) { token = value; },
    get busy() { return busy || saveBusy || composing || checkingForeground; },
    get dirty() { return changed(); },
    open(restored) {
      initialWorkspacePending = true;
      if (restored) return openInitialWorkspace();
      renderControls();
      return loadInitialWorkspace();
    }
  });
  const { processPairingLink } = lifecycle;
  $('device-profile').addEventListener('click', () => {
    const deviceProfile = browserSession.profile;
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
      browserSession.updateDeviceProfile(result.device);
      $('device-dialog').close();
      renderControls();
    } catch (error) {
      errorText.textContent = error.status === 400
        ? ui("请输入不超过 40 个字符的单行设备名称。") : error.message;
      errorText.hidden = false;
    } finally { save.disabled = false; }
  });
  $('refresh').addEventListener('click', () => {
    if (initialWorkspacePending) void openInitialWorkspace();
    else void perform(refresh, ui("正在读取 Mac 工作区…"));
  });
  $('includeLocalToggle')?.addEventListener('change', () => {
    setLocalVisibility($('includeLocalToggle').checked);
    void perform(list, ui('正在读取 Mac 工作区…'));
  });
  $('listGroupBy')?.addEventListener('change', renderList);
  $('draft-sort')?.addEventListener('change', renderList);
  $('writing-filter-pills')?.addEventListener('click', event => {
    const pill = event.target.closest('button[data-filter-scope]');
    if (!pill) return;
    applyWritingFilter(pill.dataset.filterScope);
  });
  function rememberInspectorSection(section) {
    const key = sessionPrefix + 'inspector.' + section.dataset.section;
    try {
      const preference = localStorage.getItem(key);
      if (preference !== null) section.open = preference === '1';
    } catch {}
    section.addEventListener('toggle', () => {
      try { localStorage.setItem(key, section.open ? '1' : '0'); } catch {}
    });
  }
  $('inspectorPanelInfo').querySelectorAll('details[data-section]').forEach(rememberInspectorSection);
  for (const [id, property] of [['editor-size','--writing-size'],['editor-leading','--writing-leading']]) {
    const select = $(id), key = 'repopress.' + id;
    try {
      const saved = localStorage.getItem(key);
      if ([...select.options].some(option => option.value === saved)) select.value = saved;
    } catch {}
    function applyTypography() {
      document.documentElement.style.setProperty(property, select.value + (id === 'editor-size' ? 'px' : ''));
      sourceHighlight.layout();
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
      button.disabled = Boolean(row.fileMissing);
      button.textContent = (row.fileMissing ? ui('缺少文件，请恢复完整备份') : ui('恢复')) + ' · ' + row.title;
      const target = {id:row.id, version:row.version};
      const restore = async asCopy => {
        const restored = await api('recycle-restore',{...target, confirmed:true, asCopy});
        await list(); await readRecycleBin(); await openArticle(restored?.id || row.id);
      };
      button.onclick = () => perform(async () => {
        const comparison = row.supportsComparison && await api('recycle-compare',target);
        if (!comparison?.occupied) {
          if (window.confirm(ui('恢复') + ' · ' + row.title + '？')) await restore(false);
          return;
        }
        const dialog = document.createElement('dialog');
        dialog.setAttribute('aria-label', row.title);
        for (const [label, text] of [[ui('原路径已有文章'), comparison.current], [ui('回收站版本'), comparison.recycled]]) {
          const heading = document.createElement('h3'), content = document.createElement('pre');
          heading.textContent = label; content.textContent = text; content.className = 'area-reading-text';
          dialog.append(heading, content);
        }
        const cancel = document.createElement('button'), copy = document.createElement('button');
        cancel.textContent = ui('取消'); cancel.onclick = () => dialog.close();
        copy.textContent = ui('另存为新文件，保留原文');
        copy.onclick = () => { dialog.close(); perform(() => restore(true)); };
        dialog.onclose = () => dialog.remove();
        dialog.append(cancel, copy); document.body.append(dialog); dialog.showModal();
      });
      return button;
    });
    $('recycled-list').replaceChildren(...(rows.length ? rows : [ui('回收站为空')]));
  }
  $('recycled-drafts').ontoggle = () => {
    if ($('recycled-drafts').open) readRecycleBin().catch(error => notice(error.message));
  };
  $('trash-draft').onclick = () => perform(async () => {
    if (!article || changed()) return;
    let confirmMsg = ui('将此文章移到回收站？关联的仓库文件将加入待清理队列。');
    if (workbenchIsLinux && !workbenchSourceOnly && !currentIsLocalDraft) {
      try {
        const impact = await api('unpublish-impact', { id: article.id });
        if (impact?.affectedCount > 0) {
          const names = impact.incoming.slice(0, 5).map(item => '「' + item.title + '」').join('、');
          confirmMsg = ui('注意：当前站点有 ') + impact.affectedCount + ui(' 篇文章链接到了本文（') + names + (impact.affectedCount > 5 ? ui(' 等') : '') + ui('）。移入回收站会导致这些站内链接失效，仍要继续？');
        }
      } catch {}
    }
    if (!window.confirm(confirmMsg)) return;
    const removing = article;
    await api('trash',{id:article.id,version:article.version,confirmed:true});
    if (article !== removing) return;
    if (changed() || composing) {
      reviewBeforeSave = true;
      stash();
      queueDraftRefresh();
      notice(ui('文章已移入回收站，刚输入的内容仍在编辑器中，请先复制或导出。'));
      return;
    }
    remember(scopedActiveKey(articleSiteID),null);
    pins = pins.filter(id => id !== article.id);
    openTabs = openTabs.filter(id => id !== article.id);
    tabPositions.delete(article.id);
    saveTabs();
    clearWritingEditor();
    remember(activeKey,null);
    await list(); await readRecycleBin(); renderControls(); showList();
  });
  window.RepoPressTools.personalize(environment);
  window.workbenchStudio = window.RepoPressStudio.connect(environment);
  window.RepoPressNotebook = window.RepoPressNotebook.connect(environment);
  window.workbenchAssets = window.RepoPressAssets.connect(environment);
  editorTools = window.RepoPressEditor.connect(environment);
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
  const compactDeviceWidth = matchMedia('(max-width:899px)');
  const compactTools = $('compact-tools');
  const compactItems = ['workbench-language','pin-article','show-outline','device-profile','remember-device','close-session'].map(id => {
    const item = $(id), place = document.createComment(id);
    item.before(place);
    return {item,place};
  });
  const listMenus = document.querySelector('.article-list-menus');
  const listItems = [
    [$('article-filter'), $('compact-article-filters')], [document.querySelector('.list-options'), $('compact-article-filters')],
    [$('studio-home-button'), $('compact-list-tools')], [$('saved-views'), $('compact-list-tools')],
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
    $('compact-device-section').hidden = !compactDeviceWidth.matches;
    compactTools.close();
    for (const {item,place} of compactItems) {
      const deviceAction = item.id === 'device-profile' || item.id === 'remember-device';
      if (compactWidth.matches || (deviceAction && compactDeviceWidth.matches)) {
        $(['pin-article','show-outline'].includes(item.id) ? 'compact-article' : 'compact-device').append(item);
      } else place.after(item);
    }
  }
  compactWidth.addEventListener('change', arrangeCompactTools);
  compactDeviceWidth.addEventListener('change', arrangeCompactTools);
  arrangeCompactTools();
  $('inspector-sheet-toggle')?.addEventListener('click', () => {
    const active = $('workspace').classList.toggle('inspector-sheet');
    const toggle = $('inspector-sheet-toggle');
    toggle.setAttribute('aria-pressed', String(active));
    toggle.textContent = active ? ui("全屏详情") : ui("半屏对照");
  });
  $('details-close')?.addEventListener('click', () => {
    $('workspace').classList.remove('inspector-sheet');
    const toggle = $('inspector-sheet-toggle');
    if (toggle) { toggle.setAttribute('aria-pressed', 'false'); toggle.textContent = ui("半屏对照"); }
  });
  $('compact-open').onclick = () => {
    compactTools.showModal();
  };
  $('find-copies').onclick = () => {
    compactTools.close();
    void perform(() => openArticle(article.id,true));
  };
  $('history-copies').onclick = () => $('find-copies').click();
  $('history-recycle').onclick = () => {
    if (compactWidth.matches) $('compact-list-tools').closest('details')?.setAttribute('open', '');
    $('recycled-drafts').open = true;
    $('recycled-drafts').querySelector('summary').focus();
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
    $, ui, areas, cap, preferences:environment.preferences,
    inspectorTabAvailable,
    sourceOnly: workbenchSourceOnly,
    api,
    stored,
    remember,
    getToken: () => pairing.active() ? token : null,
    getArticle: () => $('editor').hidden ? null : article,
    getArticles: () => articles,
    createLocalDraft: () => createArticleDialog(true),
    hasConflict: () => Boolean(conflict),
    isBusy: () => busy || saveBusy,
    isSplitViewport: () => splitViewport.matches,
    getPinKey: () => pinKey,
    scopedActiveKey,
    readStash,
    copySearch,
    locateHit,
    stash,
    notice,
    perform,
    openArticle,
    toggleSplitPreview,
    toggleOutlinePanel,
    openInspectorTab,
    openFindBar: () => openEditorFindBar(true),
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
      document.documentElement.style.setProperty('--vv-top', vv.offsetTop + 'px');
      const active = document.activeElement;
      const isEditable = Boolean(active && (active.tagName === 'TEXTAREA' || active.tagName === 'INPUT' || active.isContentEditable));
      const keyboardOpen = window.innerWidth <= 959 && isEditable && (window.innerHeight - vv.height) > 130;
      document.body.classList.toggle('mobile-keyboard-open', keyboardOpen);
      document.body.classList.toggle('mobile-body-keyboard', keyboardOpen && active === $('body'));
    } else {
      document.body.classList.remove('mobile-keyboard-open', 'mobile-body-keyboard');
    }
    const workspace = $('workspace');
    if (!workspace?.classList.contains('focused-writing') || !vv) return;
    workspace.style.setProperty('--focus-height', vv.height + 'px');
    workspace.style.setProperty('--focus-top', vv.offsetTop + 'px');
  }
  sizeFocusViewport();
  window.visualViewport?.addEventListener('resize', sizeFocusViewport);
  window.visualViewport?.addEventListener('scroll', sizeFocusViewport);
  document.addEventListener('focusin', () => setTimeout(sizeFocusViewport, 50));
  document.addEventListener('focusout', () => setTimeout(sizeFocusViewport, 80));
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
  $('article-filter').addEventListener('change', () => applyWritingFilter($('article-filter').value));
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
  $('resume-writing').addEventListener('click', () => perform(resumeWriting));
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
      ...comparisonEntry(id),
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

  const { startInlineTitleEdit, invalidateEditorFindMatches, openEditorFindBar, closeEditorFindBar } =
    window.RepoPressEvents.connect({
      $, document, Core, ui, writing, notice, editorChanged, isSourceOnlyEditor, canEditBody,
      edits: bodyEdits, paste: window.RepoPressInput.paste, api, pairing, workbenchSourceOnly,
      uploadInlineImage, uploadInlineImages, renderControls, renderCursor, processPairingLink,
      state: () => ({ article, busy, saveBusy, composing, editorRevision, articleSiteID, currentSiteID, token, conflict }),
      setComposing: value => { composing = value; }
    });
  $('back-to-list').addEventListener('click', () => showList());
  function createArticleDialog(localOnly = false) {
    if ($('new').disabled) return;
    $('new-local-option').hidden = workbenchSourceOnly || !cap('localDrafts');
    $('new-local').checked = localOnly && !$('new-local-option').hidden;
    $('new-dialog-title').textContent = $('new-local-option').hidden ? ui('新建站点文章') : ui('新建文章');
    $('new-title').value = '';
    $('new-dialog').showModal();
    $('new-title').focus();
  }
  $('new').addEventListener('click', () => createArticleDialog());
  $('cancel-new').addEventListener('click', () => $('new-dialog').close());
  $('new-form').addEventListener('submit', event => {
    event.preventDefault();
    const title = $('new-title').value.trim();
    if (!title) return;
    const localDraft = $('new-local').checked;
    const template = $('new-template').value || undefined;
    $('new-dialog').close();
    perform(async () => {
      await saveBeforeArticleChange();
      const payload = { title, template };
      if (localDraft) payload.localDraft = true;
      const requestKey = 'repopress.sourceCreate.' + currentSiteID;
      if (workbenchSourceOnly) {
        let pending;
        try { pending = JSON.parse(stored(requestKey)); } catch {}
        payload.requestID = pending?.title === title ? pending.requestID : crypto.randomUUID();
        remember(requestKey, JSON.stringify({ title, requestID: payload.requestID }));
      }
      const result = validateDoc(await api('create', payload), undefined);
      if (workbenchSourceOnly) remember(requestKey, null);
      if (localDraft) setLocalVisibility(true);
      stash();
      articles = [{ id: result.id, title: result.title }, ...articles.filter(item => item.id !== result.id)];
      $('search').value = '';
      searchArticles();
      $('article-filter').value = 'all';
      showArticle(result, null);
      $('body').focus();
      notice(localDraft ? ui('已创建仅本地草稿，尚未加入站点。') : ui("已在 Mac 创建草稿。"));
      if (localDraft) await list();
    }, ui("正在创建草稿…"));
  });

  $('format-toolbar').addEventListener('mousedown', event => {
    if (event.target.closest('button[data-format], button[data-fmt], button[data-action]')) event.preventDefault();
  });
  $('format-toolbar').addEventListener('pointerdown', event => {
    if (event.isPrimary && event.target.closest('button[data-format], button[data-fmt], button[data-action]')) event.preventDefault();
  });
  function openInsertBlockDialog(triggerEl) {
    if (!article || !token || busy || composing) return;
    const draft = article, site = articleSiteID, revision = editorRevision;
    const paired = pairing.capture();
    window.RepoPressBlocks.open({
      field: $('body'), Core, ui, notice, recordBodyEdit, editorChanged, renderCursor,
      current: () => paired() && draft === article && site === articleSiteID &&
        revision === editorRevision && !busy && !composing && !conflict
    }, triggerEl);
  }

  $('format-toolbar').addEventListener('click', event => {
    const insertBlockBtn = event.target.closest('button[data-action="insert-block"]');
    if (insertBlockBtn && !insertBlockBtn.disabled) {
      openInsertBlockDialog(insertBlockBtn);
      return;
    }
    const quickAI = event.target.closest('button[data-action="quick-ai"]');
    if (quickAI && !quickAI.disabled) {
      if (inspectorTabAvailable('ai')) openInspectorTab('ai');
      else openInspectorTab('info');
      return;
    }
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
    await list();
    if (article?.id && !changed() && !conflict) await openArticle(article.id);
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
      await list();
      if (article?.id && !changed() && !conflict) await openArticle(article.id);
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
    sourceHighlight.layout();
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
    const {node,button} = window.RepoPressFlow;
    const dlg = node('dialog', null, 'writing-tool-dialog');
    dlg.id = id;
    const hdr = node('div', null, 'section-heading');
    hdr.append(node('h2', titleText), button(ui("关闭"), () => dlg.close()));
    dlg.setAttribute('aria-label', titleText);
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
        let revoked = false;
        const revokeNow = () => {
          if (revoked) return;
          revoked = true;
          URL.revokeObjectURL(url);
        };
        printWindow.location.replace(url);
        const started = Date.now();
        const ready = setInterval(() => {
          if (printWindow.closed || Date.now() - started > 30000) { clearInterval(ready); revokeNow(); return; }
          try {
            if (printWindow.location.href !== url || printWindow.document.readyState !== 'complete') return;
            clearInterval(ready);
            printWindow.addEventListener('afterprint', revokeNow, { once: true });
            printWindow.print();
          } catch { clearInterval(ready); revokeNow(); }
        }, 100);
        setTimeout(revokeNow, 60000);
      } else {
        if (printAfter) notice(ui("浏览器拦截了打印窗口，已改为下载 HTML 文件。"));
        const a = document.createElement('a');
        a.href = url;
        a.download = (res.filename || 'article.html').replace(/[\\/:*?"<>|]/g, '_');
        a.click();
        setTimeout(() => URL.revokeObjectURL(url), 60000);
      }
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
    const site = currentSiteID, session = token;
    const note = document.createElement('p');
    note.className = 'muted';
    note.textContent = ui('选择要修改的文章，最多 200 篇。确认后会先保存快照。');
    const scope = document.createElement('select');
    scope.setAttribute('aria-label', ui('修改范围'));
    scope.append(new Option(ui('勾选文章'), 'selected'), new Option(ui('全部站点文章'), 'all'));
    const targets = document.createElement('div');
    targets.className = 'metadata-targets';
    const selected = new Set([...$('replace-targets').querySelectorAll('input:checked')].map(input => input.value));
    for (const row of articles) {
      const label = document.createElement('label');
      const box = document.createElement('input');
      box.type = 'checkbox';
      box.value = row.id;
      box.checked = selected.has(row.id);
      label.append(box, row.title + (row.localDraft ? ' · ' + ui('本地草稿') : row.route ? ' · ' + row.route : ''));
      targets.append(label);
    }
    scope.onchange = () => { targets.hidden = scope.value === 'all'; };
    const addTagsIn = document.createElement('input'); addTagsIn.placeholder = ui("新增标签（逗号分隔）");
    const remTagsIn = document.createElement('input'); remTagsIn.placeholder = ui("移除标签（逗号分隔）");
    const renFromIn = document.createElement('input'); renFromIn.placeholder = ui("重命名标签：原名称");
    const renToIn = document.createElement('input'); renToIn.placeholder = ui("重命名标签：新名称");
    const addCatsIn = document.createElement('input'); addCatsIn.placeholder = ui("新增分类（逗号分隔）");
    const remCatsIn = document.createElement('input'); remCatsIn.placeholder = ui("移除分类（逗号分隔）");
    const runBtn = document.createElement('button');
    runBtn.type = 'submit';
    runBtn.textContent = ui('预览修改');
    const review = document.createElement('section');
    const message = document.createElement('p');
    message.setAttribute('role', 'status');
    for (const input of [addTagsIn, remTagsIn, renFromIn, renToIn, addCatsIn, remCatsIn]) {
      input.setAttribute('aria-label', input.placeholder);
    }
    form.append(note, scope, targets, addTagsIn, remTagsIn, renFromIn, renToIn, addCatsIn, remCatsIn, runBtn);
    const live = () => dlg.open && session === token && site === currentSiteID;
    form.onsubmit = async event => {
      event.preventDefault();
      if (!live() || runBtn.disabled) return;
      const split = value => value.split(/[,，\n]/u).map(v => v.trim()).filter(Boolean);
      const ids = targets.hidden ? [] : [...targets.querySelectorAll('input:checked')].map(input => input.value);
      const count = scope.value === 'selected' ? ids.length : articles.filter(row => !row.localDraft).length;
      if (!count || count > 200) {
        message.textContent = ui('请勾选 1 至 200 篇文章。');
        return;
      }
      if (!!renFromIn.value.trim() !== !!renToIn.value.trim()) {
        message.textContent = ui('重命名时请同时填写原名称和新名称。');
        return;
      }
      const payload = { scope: scope.value, ids, addTags: split(addTagsIn.value), removeTags: split(remTagsIn.value),
        renameTagFrom: renFromIn.value.trim(), renameTagTo: renToIn.value.trim(),
        addCategories: split(addCatsIn.value), removeCategories: split(remCatsIn.value) };
      form.inert = runBtn.disabled = true;
      message.textContent = ui('正在核对文章…');
      try {
        const preview = await api('metadata-batch', { ...payload, preview: true });
        if (!live()) return;
        if (!preview.updated) { message.textContent = ui('没有需要修改的文章。'); return; }
        message.textContent = '';
        form.hidden = true;
        const summary = document.createElement('h3');
        summary.textContent = scope.selectedOptions[0].textContent + ' · ' + preview.updated + ui(' 篇');
        const changes = document.createElement('div');
        changes.className = 'metadata-targets';
        for (const item of preview.items) {
          const line = document.createElement('p');
          const values = list => list?.join('、') || '—';
          line.textContent = [item.title,
            ui('标签') + '  ' + values(item.beforeTags) + ' → ' + values(item.tags),
            ui('分类') + '  ' + values(item.beforeCategories) + ' → ' + values(item.categories)].join('\n');
          changes.append(line);
        }
        const back = document.createElement('button'), confirm = document.createElement('button');
        back.textContent = ui('返回修改');
        confirm.textContent = ui('确认批量修改');
        confirm.className = 'primary';
        back.onclick = () => { form.hidden = false; review.replaceChildren(); message.textContent = ''; runBtn.focus(); };
        confirm.onclick = async () => {
          if (!live() || confirm.disabled) return;
          back.disabled = confirm.disabled = true;
          try {
            const result = await api('metadata-batch', { ...payload, expected: preview.digest, confirmed: true });
            if (session !== token || site !== currentSiteID) return;
            dlg.close();
            queueDraftRefresh();
            notice(ui("已批量更新 ") + result.updated + ui(" 篇文章的标签/分类。"));
          } catch (error) {
            message.textContent = error.status === 409 ? ui('文章已变化，请返回重新预览。') : error.message;
            back.disabled = false;
          }
        };
        review.replaceChildren(summary, changes, back, confirm);
        back.focus();
      } catch (error) { message.textContent = error.message; }
      finally { form.inert = runBtn.disabled = false; }
    };
    dlg.append(form, review, message);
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
    const webpLabel = document.createElement('label');
    webpLabel.className = 'inline-check';
    const webpCheck = document.createElement('input');
    webpCheck.type = 'checkbox';
    webpLabel.append(webpCheck, document.createTextNode(' ' + ui("上传图片自动转为 WebP（需宿主机支持）")));
    const goalIn = document.createElement('input');
    goalIn.type = 'number'; goalIn.min = '0'; goalIn.step = '100';
    goalIn.placeholder = ui("当前文章字数目标（0 为关闭）");
    try {
      themeSel.value = localStorage.getItem('repopress.editorTheme') || 'system';
      fontSel.value = localStorage.getItem('repopress.editorFont') || 'sans';
      widthSel.value = localStorage.getItem('repopress.editorWidth') || 'standard';
      twCheck.checked = localStorage.getItem('repopress.typewriter') === '1';
      webpCheck.checked = window.workbenchAssets.webp();
      if (article?.id) {
        goalIn.value = String(article.wordGoal || localStorage.getItem('repopress.wordGoal.' + article.id) || '');
      }
    } catch {}
    const saveBtn = document.createElement('button');
    saveBtn.type = 'submit'; saveBtn.textContent = ui("应用设置");
    form.append(themeSel, fontSel, widthSel, twLabel, webpLabel, goalIn, saveBtn);
    form.onsubmit = e => {
      e.preventDefault();
      let newGoal = 0;
      try {
        localStorage.setItem('repopress.editorTheme', themeSel.value);
        localStorage.setItem('repopress.editorFont', fontSel.value);
        localStorage.setItem('repopress.editorWidth', widthSel.value);
        localStorage.setItem('repopress.typewriter', twCheck.checked ? '1' : '0');
        window.workbenchAssets.setWebp(webpCheck.checked);
        if (article?.id) {
          newGoal = Math.max(0, Math.floor(Number(goalIn.value) || 0));
          article.wordGoal = newGoal;
          if (newGoal > 0) localStorage.setItem('repopress.wordGoal.' + article.id, String(newGoal));
          else localStorage.removeItem('repopress.wordGoal.' + article.id);
        }
      } catch {}
      if (workbenchIsLinux && !workbenchSourceOnly && article?.id && token) {
        void api('word-goal', { id: article.id, wordGoal: newGoal }).catch(() => {});
      }
      applyEditorComfort();
      measuredBody = undefined;
      renderStatistics();
      dlg.close();
      notice(ui("已更新写作外观设置。"));
    };
    dlg.append(form);
    dlg.showModal();
  }

  async function copyRichTextFormat(preset) {
    if (!article || workbenchSourceOnly) return;
    await perform(async () => {
      const snap = snapshot();
      const res = await api('export-richtext', {
        title: snap.title || article.title || '',
        body: snap.body || '',
        preset
      });
      const html = res?.html || '';
      const plain = res?.plainText || snap.body || '';
      let copied = false;
      if (navigator.clipboard?.write && typeof ClipboardItem === 'function') {
        try {
          await navigator.clipboard.write([new ClipboardItem({
            'text/html': new Blob([html], { type: 'text/html' }),
            'text/plain': new Blob([plain], { type: 'text/plain' })
          })]);
          copied = true;
        } catch {}
      }
      if (!copied && navigator.clipboard?.writeText) {
        await navigator.clipboard.writeText(html);
        copied = true;
      }
      const label = preset === 'zhihu' ? ui("知乎富文本") : ui("公众号富文本");
      const extra = preset === 'wechat' && res?.externalLinksCount
        ? ui("（已转换 ") + res.externalLinksCount + ui(" 条外链为文末参考链接）")
        : '';
      notice(copied ? (ui("已复制") + label + extra + '。') : ui("无法写入剪贴板。"));
    }, ui("正在生成富文本…"));
  }

  function openSlugRedirectDialog() {
    if (!article || isSourceOnlyEditor() || currentIsLocalDraft) {
      notice(ui("仅站点文章支持网址别名改名联动。"));
      return;
    }
    const review = versionHistory.beginSlugReview({ preview: 'slug-impact', apply: 'slug-apply' });
    if (!review) {
      notice(ui("请先保存当前文章，再执行网址别名改名与引用联动。"));
      return;
    }
    const { node, field, button } = window.RepoPressFlow;
    const dlg = createWritingModal('slug-redirect-dialog', ui("网址别名改名与内链联动"));
    const bodyBox = node('div', null, 'writing-tool-body');
    const slugIn = node('input');
    slugIn.value = $('edit-slug').value || article.slug || '';
    slugIn.autocapitalize = 'off';
    const resultBox = node('div', null, 'writing-tool-body');
    dlg.addEventListener('close', review.invalidate);
    slugIn.oninput = () => { review.invalidate(); resultBox.replaceChildren(); };

    const runPreview = async () => {
      resultBox.replaceChildren();
      const impact = await review.preview(slugIn.value.trim());
      if (!impact || !dlg.open) return;
      resultBox.append(node('p', ui("路径变化：") + impact.oldRoute + ' → ' + impact.newRoute));
      if (impact.unchanged) {
        resultBox.append(node('p', ui("新旧访问路径相同，无需重定向或更新引用。"), 'muted'));
        return;
      }
      const checkbox = (text, disabled = false) => {
        const label = node('label', null, 'inline-check');
        const input = node('input');
        input.type = 'checkbox';
        input.disabled = disabled;
        input.checked = !disabled;
        label.append(input, document.createTextNode(' ' + text));
        return { label, input };
      };
      const alias = checkbox(ui("在 Front Matter 自动写入旧路径 aliases 重定向"));
      resultBox.append(alias.label);
      const refChecks = [];
      if (impact.impactedArticles.length) {
        const ul = node('ul', null, 'writing-tool-list');
        for (const item of impact.impactedArticles) {
          const li = node('li', null, 'writing-tool-row');
          const text = item.title + ' (' + item.matchCount + ui(" 处引用") + ')' +
            (item.sourceOnly ? ui("（请先修复文章头部）") : '');
          const { label, input } = checkbox(text, item.sourceOnly);
          input.value = item.id;
          refChecks.push(input);
          li.append(label);
          ul.append(li);
        }
        resultBox.append(node('p', ui("检测到以下 ") + impact.impactedArticles.length +
          ui(" 篇文章引用了旧路径（勾选自动更新）：")), ul);
      } else {
        resultBox.append(node('p', ui("未发现其他文章引用旧路径。"), 'muted'));
      }
      resultBox.append(button(ui("确认改名并同步引用"), () => perform(async () => {
        const selected = refChecks.filter(c => c.checked && !c.disabled).map(c => c.value);
        resultBox.replaceChildren();
        const applied = await review.apply(impact, slugIn.value.trim(), alias.input.checked, selected);
        dlg.close();
        if (!applied) return;
        notice(ui("已完成改名") + (applied.aliasAdded ? ui("并写入重定向别名") : '') +
          (applied.updatedReferences?.length ? (ui("，联动更新 ") + applied.updatedReferences.length + ui(" 篇文章引用")) : '') + '。');
      }, ui("正在应用改名与引用更新…")), 'primary'));
    };

    const previewBtn = button(ui("检查改名影响"), () => perform(runPreview, ui("正在扫描全站引用…")));
    bodyBox.append(field(ui("新网址别名（Slug）"), slugIn), previewBtn, resultBox);
    dlg.append(bodyBox);
    dlg.showModal();
    slugIn.focus();
  }

  if (workbenchIsLinux && !workbenchSourceOnly && $('version-panel') && !$('writing-tools-panel')) {
    const details = document.createElement('details');
    details.id = 'writing-tools-panel';
    details.dataset.section = 'tools';
    rememberInspectorSection(details);
    details.className = 'inspector-section';
    const summary = document.createElement('summary');
    summary.textContent = ui("写作增强工具");
    const grid = document.createElement('div');
    grid.className = 'writing-tools-grid';
    const actions = [
      [ui("中英文排版"), runFormatTypography],
      [ui("文档诊断"), openDiagnosticsDialog],
      [ui("双向链接"), openBacklinksDialog],
      [ui("复制公众号格式"), () => copyRichTextFormat('wechat')],
      [ui("复制知乎格式"), () => copyRichTextFormat('zhihu')],
      [ui("网址别名改名"), openSlugRedirectDialog],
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
  $('site-draft').addEventListener('change', () => {
    editorChanged();
    if (workbenchIsLinux && !workbenchSourceOnly && article && !currentIsLocalDraft && article.siteDraft === false && $('site-draft').checked && token) {
      const docID = article.id;
      void api('unpublish-impact', { id: docID }).then(impact => {
        if (article?.id !== docID || !$('site-draft').checked) return;
        if (impact?.affectedCount > 0) {
          const names = impact.incoming.slice(0, 4).map(item => '「' + item.title + '」').join('、');
          notice(ui('提醒：站内有 ') + impact.affectedCount + ui(' 篇文章引用了本文（') + names + (impact.affectedCount > 4 ? ui(' 等') : '') + ui('），改为草稿可能影响内链。'));
        }
      }).catch(() => {});
    }
  });
  $('save').addEventListener('click', () => perform(save, ui("正在保存到 Mac…")));
  document.addEventListener('keydown', event => {
    if (event.defaultPrevented || event.isComposing || composing || document.querySelector('dialog[open]')) return;
    const editing = canEditBody() && document.activeElement === $('body') && !$('body').readOnly && !$('body').disabled;
    const action = token && window.RepoPressEditor.shortcutAction(event, editing);
    if (action) {
      event.preventDefault();
      if (event.repeat) return;
      if (action === 'palette') search.openSearch('workspace');
      else if (action === 'shortcuts') search.openShortcuts();
      else applyFormat(action);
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
    if (!areas.writing || $('editor').hidden || event.isComposing || composing) return;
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
    }
    if ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === 's' && article) {
      event.preventDefault();
      if (!event.isComposing && !$('save').disabled) $('save').click();
    }
  });
  $('preview-merge').addEventListener('click', async () => {
    if (!conflict || !conflictBase || $('preview-merge').disabled) return;
    const latest = conflict, base = conflictBase, before = snapshot();
    const merged = await recovery.previewMerge(base, before, latest);
    if (!merged || !token || conflict !== latest || conflictBase !== base) return;
    if (!editorStillMatches(before) || $('preview-merge').disabled) {
      notice(ui("编辑内容已变化，请重新预览合并。"));
      return;
    }
    showArticle(latest, { ...merged, sourceCheckpoint, recoveredForManualSave: true, mergedForManualSave: true });
    notice(ui("合并结果已载入，请核对后手动保存。"));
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
    const files = [...($('image-file').files || [])];
    $('image-file').value = '';
    if (files.length) void uploadInlineImages(files);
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
    if (comparedID) { resetComparison(); syncSplitPreviewUI(); }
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
  matchMedia('(min-width:900px)').addEventListener('change', () => syncSplitPreviewUI());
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
    if (!hidden) { flow.showPending(); $('taskCenterClear')?.focus(); }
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


  function sameBaselineDocument(a, b) {
    if (!a || !b) return false;
    if (a.version !== b.version) return false;
    const fields = Array.isArray(Recovery.COPY_FIELDS) ? Recovery.COPY_FIELDS : ['body', 'title', 'summary', 'slug', 'tags', 'categories', 'authors', 'date', 'cover', 'siteDraft', 'private'];
    for (const key of fields) {
      const av = a[key] ?? '';
      const bv = b[key] ?? '';
      if (Array.isArray(av) || Array.isArray(bv)) {
        if (JSON.stringify(av) !== JSON.stringify(bv)) return false;
      } else if (av !== bv) {
        return false;
      }
    }
    return true;
  }

  async function tryResumeAfterTransientOffline() {
    if (!reviewBeforeSave || !article || !token || !areas.writing || conflict || recoveredForManualSave || mergedForManualSave) {
      return false;
    }
    const base = article;
    const session = token;
    const site = currentSiteID;
    const allowLocal = Boolean(currentIsLocalDraft);
    const serverDoc = validateDoc(await api('open', allowLocal ? { id: base.id, localDraft: true } : { id: base.id }), base.id);
    if (session !== token || site !== currentSiteID || article !== base) return true;
    if (sameBaselineDocument(serverDoc, base)) {
      reviewBeforeSave = false;
      stash();
      renderControls();
      notice(ui("网络已恢复，可继续保存。"));
      if ($('autosave-mac').checked && changed()) scheduleAutosave();
      return true;
    }
    return false;
  }

  async function returnedToPage() {
    if (document.visibilityState !== 'visible' || !token || checkingAreas || busy || composing) return;
    const wasHiddenMs = browserSession.takeHiddenDuration();
    if (!transport.isSSEActive()) startSSE();
    else if (wasHiddenMs >= 15000) transport.reconnectSSEIfStale(15000);
    else transport.reconnectSSEIfStale(35000);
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
  $('offline-copies').onclick = () => {
    if (!article) return;
    if (online && navigator.onLine) return $('find-copies').click();
    // The last opened version is available even if the server cannot be reached.
    const dialog = createWritingModal('offline-review', ui('离线副本'));
    const saved = document.createElement('pre'), local = document.createElement('pre');
    const copy = snapshot();
    UI.renderCopyComparison(saved, local, article, copy, Recovery.COPY_FIELDS, ui, Core.diffLineWindow);
    const download = document.createElement('button');
    download.textContent = ui('仅导出正文');
    download.onclick = () => downloadMarkdown(copy.body, (copy.title || article.title || 'article') + '.md');
    dialog.append(ui('已保存版本'), saved, ui('离线副本'), local, download);
    dialog.showModal();
  };
  $('review-copy').onclick = () => perform(() => openArticle(article.id,true));
  window.addEventListener('offline', markOffline);
  window.addEventListener('online', () => {
    renderControls();
    if (token) {
      transport.reconnectSSEIfStale(5000);
      void flushOfflineCaptureQueue();
    }
    if (reviewBeforeSave && article && token && areas.writing && !document.querySelector('dialog[open]')) {
      void perform(async () => {
        const autoResumed = await tryResumeAfterTransientOffline();
        if (!autoResumed) await openArticle(article.id, true);
      });
    } else void returnedToPage();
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
    getToken: () => pairing.active() ? token : null,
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
    refreshDrafts: async (updatedIDs = []) => {
      await list();
      if (article && !changed() && Array.isArray(updatedIDs) && updatedIDs.includes(article.id)) {
        await openArticle(article.id);
      }
    },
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
  lifecycle.start();
})();
