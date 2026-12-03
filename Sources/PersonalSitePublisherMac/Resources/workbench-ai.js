'use strict';

window.workbenchAI = (() => {
  const ui = key => {
    if (typeof window.ui === 'function') return window.ui(key);
    if (window.workbenchBridge && typeof window.workbenchBridge.ui === 'function') {
      return window.workbenchBridge.ui(key);
    }
    return key;
  };

  const QUICK_ACTIONS = [
    { id: 'polish', label: () => ui("润色全文") },
    { id: 'proofread', label: () => ui("校对错别字") },
    { id: 'summarize', label: () => ui("生成摘要") },
    { id: 'seo', label: () => ui("SEO 建议") },
    { id: 'tags', label: () => ui("提取标签") },
    { id: 'outline', label: () => ui("生成大纲") },
    { id: 'translate_en', label: () => ui("翻译英文") }
  ];

  const el = id => document.getElementById(id);

  let statusState = null;
  let busy = false;
  let initialized = false;
  let activeDraftKey = '';
  let currentProposal = null;
  let activeStream = null;
  let budgetTimer = 0;
  let budgetRequestID = 0;
  let lastServerMaxTokens = 0;
  let templateTimer = 0;
  let templateRequestID = 0;
  const handledSSEEvents = typeof WeakSet === 'function' ? new WeakSet() : null;
  const chatHistories = new Map();

  function persistHistory(history) {
    for (const [key, value] of chatHistories) {
      if (value === history) {
        try { sessionStorage.setItem(key, JSON.stringify(history)); } catch {}
        break;
      }
    }
  }

  function chatBase(draftKey) {
    return 'repopress.ai.' + (window.workbenchBridge?.getSiteID?.() || '') + '.' + (draftKey || 'general');
  }
  function conversations(base) {
    try {
      const value = JSON.parse(sessionStorage.getItem(base));
      if (value?.ids?.includes(value.active)) return value;
    } catch {}
    return {ids:['1'],active:'1'};
  }
  function renderConversations() {
    const select = el('ai-conversation'), base = chatBase(activeDraftKey), state = conversations(base);
    select.replaceChildren(...state.ids.map((id,index) => new Option(state.names?.[id] || ui('对话') + ' ' + (index+1),id)));
    select.value = state.active;
    function switchTo(id) {
      state.active = id;
      try { sessionStorage.setItem(base,JSON.stringify(state)); } catch {}
      dismissProposal(); renderChatLog();
    }
    select.onchange = () => { if (!busy) switchTo(select.value); };
    select.disabled = busy;
    el('ai-new').disabled = busy || state.ids.length >= 24;
    el('ai-new').onclick = () => {
      if (busy || state.ids.length >= 24) return;
      const id = String(Date.now()); state.ids.push(id); switchTo(id);
    };
  }
  function getHistory(draftKey) {
    const base = chatBase(draftKey);
    const threads = conversations(base);
    const key = base + '.' + threads.active;
    let list = chatHistories.get(key);
    if (!list) {
      try { list = JSON.parse(sessionStorage.getItem(key)); } catch {}
      if (!Array.isArray(list)) list = [];
      chatHistories.set(key, list);
    }
    return list;
  }

  function appendHistory(history, entry) {
    history.push(entry);
    while (history.length > 40 || (history.length > 1 && JSON.stringify(history).length > 160000)) history.shift();
    for (const [key, value] of chatHistories) {
      if (value === history) { try { sessionStorage.setItem(key,JSON.stringify(history)); } catch {} break; }
    }
  }
  window.addEventListener('workbench-disconnect', () => {
    clearTimeout(budgetTimer);
    clearTimeout(templateTimer);
    budgetRequestID++;
    templateRequestID++;
    lastServerMaxTokens = 0;
    activeStream = null;
    chatHistories.clear();
    try {
      for (const key of Object.keys(sessionStorage)) if (key.startsWith('repopress.ai.')) sessionStorage.removeItem(key);
    } catch {}
    activeDraftKey = ''; currentProposal = null;
    el('aiChatLog')?.replaceChildren();
    const budgetBar = el('aiBudgetBar');
    if (budgetBar) {
      budgetBar.textContent = '';
      budgetBar.classList.remove('is-warning');
    }
    const tplPanel = el('aiTemplatePanel');
    if (tplPanel) {
      tplPanel.hidden = true;
      tplPanel.classList.add('hidden');
    }
    const tplToggle = el('aiTemplateToggle');
    if (tplToggle) tplToggle.setAttribute('aria-expanded', 'false');
  });

  function readDraftContext() {
    const bridge = window.workbenchBridge;
    const bridged = bridge?.getCurrentDraft?.() || bridge?.getDocument?.() || {};
    const bodyEl = el('body');
    const titleEl = el('title') || el('edit-title');
    const summaryEl = el('summary') || el('edit-summary');
    const tagsEl = el('tags') || el('edit-tags');

    let draftId = bridged.id || '';
    if (!draftId) {
      try { draftId = sessionStorage.getItem('repopress.article') || ''; } catch {}
    }

    const bodyMarkdown = typeof bridged.bodyMarkdown === 'string'
      ? bridged.bodyMarkdown
      : (typeof bridged.body === 'string' ? bridged.body : (bodyEl ? bodyEl.value : ''));

    let selectedText = '';
    let selectionStart;
    let selectionEnd;
    if (bodyEl && bodyEl.selectionStart !== bodyEl.selectionEnd) {
      selectionStart = bodyEl.selectionStart;
      selectionEnd = bodyEl.selectionEnd;
      selectedText = bodyEl.value.slice(selectionStart, selectionEnd);
    } else if (typeof bridged.selectedText === 'string') {
      selectedText = bridged.selectedText;
      if (Number.isInteger(bridged.selectionStart) && Number.isInteger(bridged.selectionEnd)) {
        selectionStart = bridged.selectionStart;
        selectionEnd = bridged.selectionEnd;
      }
    }

    const title = typeof bridged.title === 'string'
      ? bridged.title
      : (titleEl ? titleEl.value : (el('article-title')?.textContent || ''));
    const summary = typeof bridged.summary === 'string'
      ? bridged.summary
      : (summaryEl ? summaryEl.value : '');

    let tags = Array.isArray(bridged.tags) ? bridged.tags : [];
    if (!tags.length && tagsEl && tagsEl.value) {
      tags = tagsEl.tagName === 'TEXTAREA'
        ? tagsEl.value.split('\n').map(s => s.trim()).filter(Boolean)
        : tagsEl.value.split(',').map(s => s.trim()).filter(Boolean);
    }

    return {
      id: bridge?.getCurrentDraftId?.() || draftId || undefined,
      localDraft: Boolean(bridge?.getIsLocalDraft?.() || bridged.localDraft || bridged.isLocalDraft),
      bodyMarkdown,
      title,
      summary,
      tags,
      selectedText: selectedText || undefined,
      selectionStart,
      selectionEnd
    };
  }

  let activeAbortController = null;
  let activeRunToken = 0;

  function cancelActiveRequest() {
    if (!busy) return;
    activeRunToken++;
    try { activeAbortController?.abort(); } catch {}
    activeAbortController = null;
    if (activeStream) {
      activeStream.entry.streaming = false;
      activeStream.entry.content = activeStream.entry.content || ui("已停止生成。");
      activeStream.finalized = true;
      persistHistory(activeStream.history);
      activeStream = null;
    }
    busy = false;
    syncControlsDisabled();
    renderChatLog();
    renderStatus(ui("已停止 AI 请求。"));
  }

  async function callAPI(route, payload = {}, signal = undefined) {
    const bridge = window.workbenchBridge;
    if (bridge && typeof bridge.api === 'function') return bridge.api(route, payload);
    if (bridge && typeof bridge.call === 'function') {
      try {
        return await bridge.call(route, payload);
      } catch (error) {
        if (error?.status === 415 || error?.status === 404) {
          return bridge.call('/api/' + route, payload);
        }
        throw error;
      }
    }
    let token = null;
    try { token = sessionStorage.getItem('repopress.session'); } catch {}
    if (!token) throw new Error(ui("请重新配对这台设备。"));
    const headers = { 'Content-Type': 'application/json' };
    if (token !== 'remembered-device') headers.Authorization = 'Bearer ' + token;
    try {
      const device = localStorage.getItem('repopress.rememberedBrowser');
      if (device && token === 'remembered-device') {
        headers[location.protocol === 'http:' ? 'X-RepoPress-LAN-Device' : 'X-RepoPress-Device'] = device;
      }
    } catch {}
    const response = await fetch('/api/' + route.replace(/^\/?api\//, ''), {
      method: 'POST', headers, body: JSON.stringify(payload), cache: 'no-store',
      credentials: 'same-origin', redirect: 'error', referrerPolicy: 'no-referrer', signal
    });
    const result = await response.json();
    if (!response.ok) {
      const error = new Error(typeof result?.error === 'string' ? ui(result.error) : ui("Mac 无法完成这个操作。"));
      error.status = response.status;
      throw error;
    }
    return result;
  }

  function renderStatus(messageOverride = '') {
    const statusEl = el('aiStatus');
    if (!statusEl) return;

    statusEl.className = 'ai-status';
    if (messageOverride) {
      statusEl.classList.add('is-busy');
      statusEl.textContent = messageOverride;
      return;
    }
    if (!statusState) {
      statusEl.textContent = ui("正在读取 AI 状态…");
      return;
    }

    const provider = statusState.provider || '';
    const model = statusState.model || '';
    const modelLabel = [provider, model].filter(Boolean).join(' · ');

    if (!statusState.configured) {
      statusEl.classList.add('is-warning');
      statusEl.textContent = statusState.hasAPIKey === false && statusState.requiresAPIKey
        ? ui("尚未填写 API Key，请在 Mac 的 AI 设置中配置。")
        : ui("尚未配置 AI 模型，请在 Mac 设置中完成配置。");
      return;
    }
    if (!statusState.consentGranted) {
      statusEl.classList.add('is-warning');
      statusEl.textContent = (modelLabel ? modelLabel + ' · ' : '') + ui("需先在 Mac 中授权 AI 数据共享。");
      return;
    }
    if (statusState.busy || statusState.chatRunning || statusState.actionRunning) {
      statusEl.classList.add('is-busy');
      statusEl.textContent = statusState.message || ui("Mac 正在处理 AI 请求…");
      return;
    }

    statusEl.classList.add('is-ready');
    const modeLabel = statusState.isLocal ? ui("本地模型") : ui("云端模型");
    statusEl.textContent = modeLabel + (modelLabel ? ' · ' + modelLabel : '');
  }

  function syncControlsDisabled() {
    const ready = Boolean(statusState?.enabled);
    const disabled = busy || !ready;
    const actionsEl = el('aiActions');
    if (actionsEl) {
      for (const btn of actionsEl.querySelectorAll('button')) {
        btn.disabled = disabled;
      }
    }
    el('ai-conversation').disabled = busy;
    el('ai-new').disabled = busy || conversations(chatBase(activeDraftKey)).ids.length >= 24;
    const inputEl = el('aiChatInput');
    const sendEl = el('aiChatSend');
    const stopEl = el('aiChatStop');
    if (inputEl) inputEl.disabled = busy;
    if (sendEl) sendEl.disabled = disabled;
    if (stopEl) {
      stopEl.hidden = !busy;
      stopEl.disabled = !busy;
    }
  }

  function renderActions() {
    const actionsEl = el('aiActions');
    if (!actionsEl) return;
    if (actionsEl.dataset.aiBound !== '1') {
      actionsEl.dataset.aiBound = '1';
      actionsEl.addEventListener('click', event => {
        const btn = event.target.closest('button[data-ai-action]');
        if (btn && !btn.disabled) {
          void runAction(btn.dataset.aiAction, btn.textContent.trim());
        }
      });
    }
    if (actionsEl.childElementCount > 0) {
      syncControlsDisabled();
      return;
    }
    const buttons = QUICK_ACTIONS.map(item => {
      const btn = document.createElement('button');
      btn.type = 'button';
      btn.className = 'ai-action-btn';
      btn.dataset.aiAction = item.id;
      btn.textContent = item.label();
      return btn;
    });
    actionsEl.replaceChildren(...buttons);
    syncControlsDisabled();
  }

  function renderChatLog() {
    renderConversations();
    const logEl = el('aiChatLog');
    if (!logEl) return;
    const history = getHistory(activeDraftKey);
    const nodes = history.map(entry => {
      const item = document.createElement('div');
      item.className = 'ai-chat-message ' + (entry.role === 'user' ? 'ai-chat-user' : entry.error ? 'ai-chat-error' : 'ai-chat-assistant');
      if (entry.streaming) item.classList.add('is-streaming');
      if (entry.streamID) item.dataset.streamId = entry.streamID;
      const roleEl = document.createElement('span');
      roleEl.className = 'ai-chat-role';
      roleEl.textContent = entry.role === 'user' ? ui("我") : (entry.title || ui("AI 助手"));
      const bodyEl = document.createElement('div');
      bodyEl.className = 'ai-chat-body';
      bodyEl.textContent = entry.streaming && !entry.content ? ui("正在思考…") : entry.content;
      item.append(roleEl, bodyEl);
      return item;
    });
    logEl.replaceChildren(...nodes);
    logEl.scrollTop = logEl.scrollHeight;
  }

  function buildBodyDiffPreview(currentBody, proposedBody) {
    const oldLines = (currentBody || '').split('\n');
    const newLines = (proposedBody || '').split('\n');
    let prefix = 0;
    while (prefix < oldLines.length && prefix < newLines.length && oldLines[prefix] === newLines[prefix]) {
      prefix++;
    }
    let oldEnd = oldLines.length;
    let newEnd = newLines.length;
    while (oldEnd > prefix && newEnd > prefix && oldLines[oldEnd - 1] === newLines[newEnd - 1]) {
      oldEnd--;
      newEnd--;
    }
    const removed = oldLines.slice(prefix, oldEnd);
    const added = newLines.slice(prefix, newEnd);
    const lines = [];
    if (typeof document !== 'undefined' && document.documentElement?.lang === 'en') {
      lines.push('Changes from line ' + (prefix + 1) + ': −' + removed.length + ' / +' + added.length + ' lines');
    } else {
      lines.push(ui("变更范围：第 ") + (prefix + 1) + ui(" 行起，删去 ") + removed.length + ui(" 行，新增 ") + added.length + ui(" 行"));
    }
    for (const line of removed.slice(0, 6)) lines.push('− ' + line);
    if (removed.length > 6) lines.push('…');
    for (const line of added.slice(0, 8)) lines.push('+ ' + line);
    if (added.length > 8) lines.push('…');
    return lines.join('\n');
  }

  function hasProposalContent(payload) {
    if (!payload || typeof payload !== 'object') return false;
    return Boolean(
      (typeof payload.proposedTitle === 'string' && payload.proposedTitle.trim()) ||
      (typeof payload.proposedSummary === 'string' && payload.proposedSummary.trim()) ||
      (Array.isArray(payload.proposedTags) && payload.proposedTags.length > 0) ||
      (typeof payload.proposedBodyMarkdown === 'string' && payload.proposedBodyMarkdown.length > 0)
    );
  }

  function dismissProposal() {
    currentProposal = null;
    const container = el('aiProposal');
    if (container) {
      container.replaceChildren();
      container.hidden = true;
    }
  }

  function applyProposal() {
    if (!currentProposal) return;
    const proposal = currentProposal;
    const bridge = window.workbenchBridge;
    if (bridge && typeof bridge.applyAIProposal === 'function') {
      bridge.applyAIProposal(proposal);
      dismissProposal();
      return;
    }

    if (typeof proposal.proposedTitle === 'string' && proposal.proposedTitle.trim()) {
      const titleField = el('title') || el('edit-title');
      if (titleField) {
        titleField.value = proposal.proposedTitle;
        titleField.dispatchEvent(new Event('input', { bubbles: true }));
      }
    }
    if (typeof proposal.proposedSummary === 'string' && proposal.proposedSummary.trim()) {
      const summaryField = el('summary') || el('edit-summary');
      if (summaryField) {
        summaryField.value = proposal.proposedSummary;
        summaryField.dispatchEvent(new Event('input', { bubbles: true }));
      }
    }
    if (Array.isArray(proposal.proposedTags) && proposal.proposedTags.length) {
      const tagsField = el('tags') || el('edit-tags');
      if (tagsField) {
        tagsField.value = tagsField.tagName === 'TEXTAREA'
          ? proposal.proposedTags.join('\n')
          : proposal.proposedTags.join(', ');
        tagsField.dispatchEvent(new Event('input', { bubbles: true }));
      }
    }
    if (typeof proposal.proposedBodyMarkdown === 'string' && proposal.proposedBodyMarkdown.length) {
      const bodyField = el('body');
      if (bodyField) {
        bodyField.value = proposal.proposedBodyMarkdown;
        bodyField.dispatchEvent(new Event('input', { bubbles: true }));
      }
    }
    bridge?.markDirty?.();
    dismissProposal();
  }

  function renderProposal(payload) {
    const container = el('aiProposal');
    if (!container) return;
    if (!hasProposalContent(payload)) {
      dismissProposal();
      return;
    }
    currentProposal = {
      proposedTitle: payload.proposedTitle,
      proposedSummary: payload.proposedSummary,
      proposedTags: payload.proposedTags,
      proposedBodyMarkdown: payload.proposedBodyMarkdown
    };
    const card = document.createElement('div');
    card.className = 'ai-proposal-card';

    const header = document.createElement('div');
    header.className = 'ai-proposal-header';
    header.textContent = payload.summaryNote || ui("AI 修改建议（需确认后应用）");
    card.append(header);

    function appendField(labelText, valueText, isDiff = false) {
      const row = document.createElement('div');
      row.className = 'ai-proposal-field';
      const label = document.createElement('div');
      label.className = 'ai-proposal-label';
      label.textContent = labelText;
      const val = document.createElement(isDiff ? 'pre' : 'div');
      val.className = isDiff ? 'ai-proposal-diff' : 'ai-proposal-value';
      val.textContent = valueText;
      row.append(label, val);
      card.append(row);
    }

    if (typeof payload.proposedTitle === 'string' && payload.proposedTitle.trim()) {
      appendField(ui("建议标题"), payload.proposedTitle);
    }
    if (typeof payload.proposedSummary === 'string' && payload.proposedSummary.trim()) {
      appendField(ui("建议摘要"), payload.proposedSummary);
    }
    if (Array.isArray(payload.proposedTags) && payload.proposedTags.length) {
      appendField(ui("建议标签"), payload.proposedTags.join('、'));
    }
    if (typeof payload.proposedBodyMarkdown === 'string' && payload.proposedBodyMarkdown.length) {
      const ctx = readDraftContext();
      appendField(ui("建议正文对比"), buildBodyDiffPreview(ctx.bodyMarkdown, payload.proposedBodyMarkdown), true);
    }

    const actions = document.createElement('div');
    actions.className = 'ai-proposal-actions';
    const applyBtn = document.createElement('button');
    applyBtn.type = 'button';
    applyBtn.className = 'primary';
    applyBtn.textContent = ui("应用建议");
    applyBtn.addEventListener('click', applyProposal);

    const ignoreBtn = document.createElement('button');
    ignoreBtn.type = 'button';
    ignoreBtn.textContent = ui("忽略");
    ignoreBtn.addEventListener('click', dismissProposal);

    actions.append(applyBtn, ignoreBtn);
    card.append(actions);
    container.replaceChildren(card);
    container.hidden = false;
  }

  async function refreshStatus() {
    if (!el('inspectorPanelAI') && !el('aiStatus')) return statusState;
    try {
      statusState = await callAPI('ai/status', {});
      renderStatus();
    } catch (error) {
      const statusEl = el('aiStatus');
      if (statusEl) {
        statusEl.className = 'ai-status is-warning';
        statusEl.textContent = error.message || ui("无法获取 AI 状态。");
      }
    } finally {
      syncControlsDisabled();
    }
    return statusState;
  }

  async function runAction(action, label) {
    if (busy) return;
    const ctx = readDraftContext();
    activeDraftKey = ctx.id || '';
    const history = getHistory(activeDraftKey);
    const runToken = ++activeRunToken;
    activeAbortController = typeof AbortController === 'function' ? new AbortController() : null;
    busy = true;
    syncControlsDisabled();
    renderStatus(ui("正在运行 AI 操作…"));
    try {
      const result = await callAPI('ai/action', {
        action,
        id: ctx.id,
        localDraft: ctx.localDraft,
        bodyMarkdown: ctx.bodyMarkdown,
        title: ctx.title,
        summary: ctx.summary,
        selectedText: ctx.selectedText,
        selectionStart: ctx.selectionStart,
        selectionEnd: ctx.selectionEnd
      }, activeAbortController?.signal);
      if (runToken !== activeRunToken) return;
      const text = result.content || result.reply || '';
      if (text) {
        appendHistory(history, { role: 'assistant', title: result.title || label || action, content: text });
        renderChatLog();
      }
      if (readDraftContext().id === ctx.id && getHistory(activeDraftKey) === history) renderProposal(result);
      window.workbenchBridge?.recordTask?.(label || ui("AI 操作"), ui("已完成"));
      renderStatus();
      return result;
    } catch (error) {
      if (runToken !== activeRunToken || error?.name === 'AbortError') return;
      appendHistory(history, { role: 'assistant', error: true, title: label || ui("AI 请求失败"), content: error.message });
      renderChatLog();
      renderStatus();
    } finally {
      if (runToken === activeRunToken) {
        activeAbortController = null;
        busy = false;
        syncControlsDisabled();
      }
    }
  }

  function ensureBudgetBar() {
    let bar = el('aiBudgetBar');
    const panel = el('inspectorPanelAI');
    if (!bar && panel) {
      bar = document.createElement('div');
      bar.id = 'aiBudgetBar';
      bar.className = 'ai-budget-bar';
      bar.setAttribute('role', 'status');
      const form = el('aiChatForm');
      if (form && form.parentElement === panel) panel.insertBefore(bar, form);
      else panel.append(bar);
    }
    return bar;
  }

  function buildBudgetPayload() {
    const ctx = readDraftContext();
    const includeContext = el('ai-context')?.checked ?? true;
    const prompt = (el('aiChatInput')?.value ?? '').trim();
    const history = getHistory(ctx.id || '');
    const priorMessages = history
      .filter(entry => !entry.error && !entry.streaming && (entry.role === 'user' || entry.role === 'assistant'))
      .slice(-10)
      .map(entry => ({ role: entry.role, content: entry.content }));
    return {
      grade: el('ai-grade')?.value || 'standard',
      id: includeContext ? ctx.id : undefined,
      localDraft: ctx.localDraft,
      bodyMarkdown: includeContext ? ctx.bodyMarkdown : '',
      selectedText: includeContext ? ctx.selectedText : undefined,
      prompt: prompt || undefined,
      messages: priorMessages
    };
  }

  function estimateClientBudget() {
    if (!isPanelVisible()) return;
    const bar = ensureBudgetBar();
    if (!bar) return;
    const payload = buildBudgetPayload();
    const historyChars = payload.messages.reduce((sum, item) => sum + (item.content?.length || 0), 0);
    const chars = (payload.bodyMarkdown?.length || 0)
      + (payload.selectedText?.length || 0)
      + (payload.prompt?.length || 0)
      + historyChars;
    const estTokens = chars > 0 ? Math.max(1, Math.ceil(chars / 2.5)) : 0;
    if (lastServerMaxTokens > 0) {
      bar.textContent = ui("上下文约 ") + estTokens + ' / ' + lastServerMaxTokens + ' tokens';
      bar.classList.toggle('is-warning', estTokens / lastServerMaxTokens >= 0.8);
    } else {
      bar.textContent = ui("上下文约 ") + estTokens + ' tokens（' + chars + ui(" 字") + '）';
      bar.classList.remove('is-warning');
    }
  }

  async function refreshBudget() {
    if (!isPanelVisible()) return;
    const bar = ensureBudgetBar();
    if (!bar) return;
    const requestID = ++budgetRequestID;
    try {
      const result = await callAPI('ai/budget', buildBudgetPayload());
      if (requestID !== budgetRequestID || !isPanelVisible()) return;
      const est = Number(result?.estimatedTokens ?? 0);
      const max = Number(result?.maxContextTokens ?? 0);
      if (max > 0) lastServerMaxTokens = max;
      const warn = Boolean(result?.warning);
      bar.textContent = est + ' / ' + max + ' tokens' + (warn ? ' · ' + ui("接近上限") : '');
      bar.classList.toggle('is-warning', warn);
    } catch {
      // Keep client-side estimate if budget endpoint is unavailable.
    }
  }

  function scheduleBudgetUpdate() {
    clearTimeout(budgetTimer);
    if (!isPanelVisible()) return;
    estimateClientBudget();
    budgetTimer = setTimeout(() => { void refreshBudget(); }, 400);
  }

  function isTemplatePanelOpen() {
    const panel = el('aiTemplatePanel');
    return Boolean(panel && !panel.hidden && !panel.classList.contains('hidden'));
  }

  function ensureTemplateUI() {
    const aiPanel = el('inspectorPanelAI');
    if (!aiPanel) return { toggle: el('aiTemplateToggle'), panel: el('aiTemplatePanel') };
    let toggle = el('aiTemplateToggle');
    let panel = el('aiTemplatePanel');
    const anchor = el('aiBudgetBar') || el('aiChatForm');

    if (!toggle) {
      toggle = document.createElement('button');
      toggle.id = 'aiTemplateToggle';
      toggle.type = 'button';
      toggle.className = 'ai-template-toggle';
      toggle.setAttribute('aria-expanded', 'false');
      toggle.setAttribute('aria-controls', 'aiTemplatePanel');
      toggle.textContent = ui("提示词模板库");
      if (anchor && anchor.parentElement === aiPanel) aiPanel.insertBefore(toggle, anchor);
      else aiPanel.append(toggle);
    }

    if (!panel) {
      panel = document.createElement('section');
      panel.id = 'aiTemplatePanel';
      panel.className = 'ai-template-panel hidden';
      panel.hidden = true;
      panel.setAttribute('aria-label', ui("提示词模板库"));
      if (toggle.nextSibling) aiPanel.insertBefore(panel, toggle.nextSibling);
      else aiPanel.append(panel);
    }

    if (!panel.querySelector('[data-template-list]')) {
      const controls = document.createElement('div');
      controls.className = 'ai-template-controls';
      const scopeSelect = document.createElement('select');
      scopeSelect.dataset.templateScope = '1';
      scopeSelect.setAttribute('aria-label', ui("模板分类"));
      const scopes = [
        ['all', ui("全部")],
        ['writing', ui("写作起草")],
        ['editing', ui("润色编辑")],
        ['publishing', ui("发布检查")],
        ['distribution', ui("分发传播")],
        ['maintenance', ui("维护归档")]
      ];
      scopeSelect.replaceChildren(...scopes.map(([val, label]) => new Option(label, val)));

      const queryInput = document.createElement('input');
      queryInput.type = 'search';
      queryInput.dataset.templateQuery = '1';
      queryInput.placeholder = ui("筛选提示词模板…");
      queryInput.setAttribute('aria-label', ui("筛选提示词模板…"));

      controls.append(scopeSelect, queryInput);

      const list = document.createElement('div');
      list.className = 'ai-template-list';
      list.dataset.templateList = '1';

      panel.replaceChildren(controls, list);
    }

    if (toggle.dataset.aiBound !== '1') {
      toggle.dataset.aiBound = '1';
      toggle.addEventListener('click', () => {
        const nextOpen = !isTemplatePanelOpen();
        panel.hidden = !nextOpen;
        panel.classList.toggle('hidden', !nextOpen);
        toggle.setAttribute('aria-expanded', String(nextOpen));
        if (nextOpen) void loadTemplates();
      });
    }

    const scopeEl = panel.querySelector('[data-template-scope]');
    if (scopeEl && scopeEl.dataset.aiBound !== '1') {
      scopeEl.dataset.aiBound = '1';
      scopeEl.addEventListener('change', () => {
        if (isTemplatePanelOpen()) void loadTemplates();
      });
    }

    const queryEl = panel.querySelector('[data-template-query]');
    if (queryEl && queryEl.dataset.aiBound !== '1') {
      queryEl.dataset.aiBound = '1';
      queryEl.addEventListener('input', () => {
        clearTimeout(templateTimer);
        if (!isTemplatePanelOpen()) return;
        templateTimer = setTimeout(() => { void loadTemplates(); }, 200);
      });
    }

    return { toggle, panel };
  }

  function createTemplateButton(item) {
    const btn = document.createElement('button');
    btn.type = 'button';
    btn.className = 'ai-template-item';
    const titleEl = document.createElement('strong');
    titleEl.textContent = item.title || '';
    btn.append(titleEl);
    if (item.summary) {
      const summaryEl = document.createElement('small');
      summaryEl.textContent = item.summary;
      btn.append(summaryEl);
    }
    btn.addEventListener('click', () => {
      if (item.actionKind) {
        void runAction(item.actionKind, item.title);
        return;
      }
      const inputEl = el('aiChatInput');
      if (inputEl && typeof item.promptText === 'string') {
        const current = inputEl.value;
        inputEl.value = current.trim()
          ? current.replace(/\s*$/, '\n') + item.promptText
          : item.promptText;
        inputEl.dispatchEvent(new Event('input', { bubbles: true }));
        inputEl.focus();
      }
    });
    return btn;
  }

  function renderTemplates(data) {
    const panel = el('aiTemplatePanel');
    const list = panel?.querySelector('[data-template-list]') || panel;
    if (!list) return;
    const fragments = [];
    const spotlight = Array.isArray(data?.spotlightActions) ? data.spotlightActions : [];
    if (spotlight.length) {
      const section = document.createElement('div');
      section.className = 'ai-template-section';
      const heading = document.createElement('div');
      heading.className = 'ai-template-heading';
      heading.textContent = ui("快捷动作");
      section.append(heading);
      for (const action of spotlight) section.append(createTemplateButton(action));
      fragments.push(section);
    }
    const sections = Array.isArray(data?.promptSections) ? data.promptSections : [];
    for (const sec of sections) {
      const prompts = Array.isArray(sec?.prompts) ? sec.prompts : [];
      if (!prompts.length) continue;
      const section = document.createElement('div');
      section.className = 'ai-template-section';
      const heading = document.createElement('div');
      heading.className = 'ai-template-heading';
      heading.textContent = sec.title || '';
      section.append(heading);
      for (const item of prompts) section.append(createTemplateButton(item));
      fragments.push(section);
    }
    if (!fragments.length) {
      const empty = document.createElement('p');
      empty.className = 'ai-template-empty';
      empty.textContent = ui("没有匹配的提示词模板。");
      fragments.push(empty);
    }
    if (list === panel) panel.replaceChildren(...fragments);
    else list.replaceChildren(...fragments);
  }

  async function loadTemplates() {
    const { panel } = ensureTemplateUI();
    if (!panel || !isTemplatePanelOpen()) return;
    const list = panel.querySelector('[data-template-list]') || panel;
    const scope = panel.querySelector('[data-template-scope]')?.value || 'all';
    const query = (panel.querySelector('[data-template-query]')?.value || '').trim();
    const requestID = ++templateRequestID;
    const loading = document.createElement('p');
    loading.className = 'ai-template-empty';
    loading.textContent = ui("正在加载提示词模板…");
    if (list === panel) panel.replaceChildren(loading);
    else list.replaceChildren(loading);
    try {
      const result = await callAPI('ai/templates', { scope, query });
      if (requestID !== templateRequestID || !isTemplatePanelOpen()) return;
      renderTemplates(result);
    } catch (error) {
      if (requestID !== templateRequestID || !isTemplatePanelOpen()) return;
      const err = document.createElement('p');
      err.className = 'ai-template-empty';
      err.textContent = error.message || ui("无法加载提示词模板。");
      if (list === panel) panel.replaceChildren(err);
      else list.replaceChildren(err);
    }
  }

  async function sendChat(rawPrompt) {
    if (busy) return;
    const prompt = (rawPrompt ?? el('aiChatInput')?.value ?? '').trim();
    if (!prompt) return;
    const ctx = readDraftContext();
    activeDraftKey = ctx.id || '';
    const history = getHistory(activeDraftKey);
    const priorMessages = history
      .filter(entry => !entry.error && !entry.streaming && (entry.role === 'user' || entry.role === 'assistant'))
      .slice(-10)
      .map(entry => ({ role: entry.role, content: entry.content }));

    const streamID = typeof crypto !== 'undefined' && typeof crypto.randomUUID === 'function'
      ? crypto.randomUUID()
      : (Date.now() + '-' + Math.random().toString(36).slice(2));
    const includeContext = el('ai-context')?.checked ?? true;
    const streamEntry = { role: 'assistant', content: '', streamID, streaming: true };

    appendHistory(history, { role: 'user', content: prompt });
    appendHistory(history, streamEntry);
    activeStream = { streamID, entry: streamEntry, history, draftID: ctx.id, finalized: false };
    renderChatLog();
    if (el('aiChatInput')) el('aiChatInput').value = '';
    scheduleBudgetUpdate();

    const runToken = ++activeRunToken;
    activeAbortController = typeof AbortController === 'function' ? new AbortController() : null;
    busy = true;
    syncControlsDisabled();
    renderStatus(ui("正在等待 AI 回复…"));
    try {
      const result = await callAPI('ai/chat', {
        prompt,
        grade: el('ai-grade')?.value || 'standard',
        id: includeContext ? ctx.id : '',
        localDraft: ctx.localDraft,
        bodyMarkdown: includeContext ? ctx.bodyMarkdown : '',
        selectedText: includeContext ? ctx.selectedText : '',
        selectionStart: includeContext ? ctx.selectionStart : undefined,
        selectionEnd: includeContext ? ctx.selectionEnd : undefined,
        messages: priorMessages,
        stream: true,
        streamID
      }, activeAbortController?.signal);
      if (runToken !== activeRunToken) return;
      const replyText = result?.reply || result?.content || streamEntry.content || '';
      streamEntry.content = replyText;
      streamEntry.streaming = false;
      persistHistory(history);
      if (activeStream?.streamID === streamID) {
        activeStream.finalized = true;
        activeStream = null;
      }
      renderChatLog();
      if (readDraftContext().id === ctx.id && getHistory(activeDraftKey) === history) renderProposal(result);
      window.workbenchBridge?.recordTask?.(ui("AI 对话"), ui("已完成"));
      renderStatus();
      scheduleBudgetUpdate();
      return result;
    } catch (error) {
      if (runToken !== activeRunToken || error?.name === 'AbortError') return;
      streamEntry.streaming = false;
      streamEntry.error = true;
      streamEntry.title = ui("AI 请求失败");
      streamEntry.content = error.message || streamEntry.content || ui("AI 请求失败");
      persistHistory(history);
      if (activeStream?.streamID === streamID) activeStream = null;
      renderChatLog();
      renderStatus();
    } finally {
      if (runToken === activeRunToken) {
        activeAbortController = null;
        busy = false;
        syncControlsDisabled();
      }
    }
  }

  function isPanelVisible(panel = el('inspectorPanelAI')) {
    const inspector = el('inspector');
    return Boolean(
      panel && !panel.hidden && !panel.classList.contains('hidden') && (!inspector || !inspector.hidden)
    );
  }

  function onDraftChanged() {
    const ctx = readDraftContext();
    const nextKey = ctx.id || '';
    if (nextKey !== activeDraftKey) {
      activeDraftKey = nextKey;
      dismissProposal();
      renderChatLog();
    }
    if (isPanelVisible()) {
      void refreshStatus();
      scheduleBudgetUpdate();
    }
  }

  function updateStreamingMessageDOM(streamID, text) {
    const logEl = el('aiChatLog');
    if (!logEl) return false;
    const msgEl = [...logEl.children].find(node => node.dataset?.streamId === streamID);
    const bodyEl = msgEl?.querySelector('.ai-chat-body');
    if (!bodyEl) return false;
    bodyEl.textContent = text || ui("正在思考…");
    logEl.scrollTop = logEl.scrollHeight;
    return true;
  }

  function onSSEEvent(eventName, data) {
    if (eventName === 'ai-stream' && data && activeStream && data.streamID === activeStream.streamID) {
      if (data.kind === 'delta') {
        if (typeof data.content === 'string') {
          activeStream.entry.content = data.content;
        } else if (typeof data.delta === 'string') {
          activeStream.entry.content += data.delta;
        }
        if (!updateStreamingMessageDOM(activeStream.streamID, activeStream.entry.content)) {
          renderChatLog();
        }
        return;
      }
      if (data.kind === 'done') {
        if (typeof data.content === 'string' && data.content) activeStream.entry.content = data.content;
        else if (typeof data.reply === 'string' && data.reply) activeStream.entry.content = data.reply;
        activeStream.entry.streaming = false;
        activeStream.finalized = true;
        persistHistory(activeStream.history);
        renderChatLog();
        if (readDraftContext().id === activeStream.draftID && getHistory(activeDraftKey) === activeStream.history) {
          renderProposal(data);
        }
        return;
      }
      if (data.kind === 'error') {
        activeStream.entry.streaming = false;
        activeStream.entry.error = true;
        activeStream.entry.title = ui("AI 请求失败");
        activeStream.entry.content = data.message || activeStream.entry.content || ui("AI 请求失败");
        activeStream.finalized = true;
        persistHistory(activeStream.history);
        renderChatLog();
        return;
      }
    }
    if ((!eventName || eventName === 'ai' || eventName === 'ai-status' || eventName === 'settings' || eventName === 'drafts') && isPanelVisible()) {
      void refreshStatus();
      scheduleBudgetUpdate();
    }
  }

  function handleSSECustomEvent(event) {
    if (handledSSEEvents && event && typeof event === 'object') {
      if (handledSSEEvents.has(event)) return;
      handledSSEEvents.add(event);
    }
    const evName = event?.detail?.event || event?.detail?.type;
    const data = event?.detail?.data;
    onSSEEvent(evName, data);
  }

  function bind() {
    const panel = el('inspectorPanelAI');
    if (!panel || initialized) return;
    initialized = true;

    ensureTemplateUI();
    ensureBudgetBar();
    renderActions();
    renderChatLog();

    el('ai-load-history').onclick = async () => {
      const ctx = readDraftContext(), base = chatBase(ctx.id);
      if (busy || !ctx.id) return;
      busy = true; syncControlsDisabled();
      try {
        const {items} = await callAPI('ai/history',{id:ctx.id,localDraft:ctx.localDraft,confirmed:true});
        if (!window.workbenchBridge?.getToken() || base !== chatBase(readDraftContext().id)) return;
        const state = conversations(base);
        state.names ||= {};
        for (const item of items) {
          const key = 'mac-' + item.id;
          if (!state.ids.includes(key)) state.ids.push(key);
          state.names[key] = item.title;
          const messages = item.messages.filter(message=>['user','assistant'].includes(message.role));
          chatHistories.set(base+'.'+key,messages);
          sessionStorage.setItem(base+'.'+key,JSON.stringify(messages));
        }
        if (items.length) state.active = 'mac-' + items[0].id;
        sessionStorage.setItem(base,JSON.stringify(state));
        renderChatLog(); renderStatus(items.length ? '' : ui('Mac 没有这篇文章的对话。'));
        scheduleBudgetUpdate();
      } catch (error) { renderStatus(error.message); }
      finally { busy = false; syncControlsDisabled(); }
    };
    const chatForm = el('aiChatForm');
    if (chatForm && chatForm.dataset.aiBound !== '1') {
      chatForm.dataset.aiBound = '1';
      chatForm.addEventListener('submit', event => {
        event.preventDefault();
        void sendChat();
      });
    }

    const chatInput = el('aiChatInput');
    if (chatInput && chatInput.dataset.aiBudgetBound !== '1') {
      chatInput.dataset.aiBudgetBound = '1';
      chatInput.addEventListener('input', scheduleBudgetUpdate);
      chatInput.addEventListener('keydown', event => {
        if ((event.metaKey || event.ctrlKey) && event.key === 'Enter' && !event.isComposing) {
          event.preventDefault();
          void sendChat();
        }
      });
    }
    const stopBtn = el('aiChatStop');
    if (stopBtn && stopBtn.dataset.aiBound !== '1') {
      stopBtn.dataset.aiBound = '1';
      stopBtn.addEventListener('click', cancelActiveRequest);
    }
    const bodyInput = el('body');
    if (bodyInput && bodyInput.dataset.aiBudgetBound !== '1') {
      bodyInput.dataset.aiBudgetBound = '1';
      bodyInput.addEventListener('input', scheduleBudgetUpdate);
    }
    const contextCheck = el('ai-context');
    if (contextCheck && contextCheck.dataset.aiBudgetBound !== '1') {
      contextCheck.dataset.aiBudgetBound = '1';
      contextCheck.addEventListener('change', scheduleBudgetUpdate);
    }
    const gradeSelect = el('ai-grade');
    if (gradeSelect && gradeSelect.dataset.aiBudgetBound !== '1') {
      gradeSelect.dataset.aiBudgetBound = '1';
      gradeSelect.addEventListener('change', scheduleBudgetUpdate);
    }

    const observer = new MutationObserver(() => {
      if (isPanelVisible(panel)) {
        void refreshStatus();
        scheduleBudgetUpdate();
      }
    });
    observer.observe(panel, { attributes: true, attributeFilter: ['hidden', 'class', 'aria-hidden'] });
    const inspector = el('inspector');
    if (inspector) {
      observer.observe(inspector, { attributes: true, attributeFilter: ['hidden', 'class', 'aria-hidden'] });
    }

    window.addEventListener('workbench:draft-opened', onDraftChanged);
    document.addEventListener('workbench:draft-changed', onDraftChanged);
    window.addEventListener('workbench:sse', handleSSECustomEvent);
    document.addEventListener('workbench:sse', handleSSECustomEvent);
    document.addEventListener('click', event => {
      const tab = event.target?.closest?.('[aria-controls="inspectorPanelAI"], [data-inspector-tab="ai"]');
      if (tab) setTimeout(() => {
        if (isPanelVisible(panel)) {
          void refreshStatus();
          scheduleBudgetUpdate();
        }
      }, 0);
    });

    if (isPanelVisible(panel)) {
      void refreshStatus();
      scheduleBudgetUpdate();
    }
  }

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', bind);
  } else {
    bind();
  }

  return {
    refreshStatus,
    runAction,
    sendChat,
    applyProposal,
    dismissProposal,
    onDraftChanged,
    onSSEEvent,
    getState: () => ({ status: statusState, busy, hasProposal: Boolean(currentProposal) })
  };
})();
