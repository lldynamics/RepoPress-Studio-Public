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
  let activeArticleScope = '';
  let statusRequestID = 0;
  let currentProposal = null;
  let proposalSelection = { title: true, summary: true, slug: true, tags: true, body: true };
  let pendingAIImages = [];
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
    const knowledgeSelect = el('ai-knowledge-policy');
    if (knowledgeSelect) knowledgeSelect.value = 'automatic';
  });

  function readKnowledgePolicy() {
    const wrap = el('ai-knowledge-wrap');
    const select = el('ai-knowledge-policy');
    const libraryAvailable = window.workbenchAreas?.available?.('library') !== false;
    if (wrap) wrap.hidden = !libraryAvailable;
    if (!select || !libraryAvailable) return 'off';
    const value = select.value;
    return value === 'automatic' || value === 'pinnedOnly' || value === 'off' ? value : 'off';
  }

  function restoreKnowledgePolicy() {
    const select = el('ai-knowledge-policy');
    if (!select) return;
    try {
      const saved = sessionStorage.getItem('repopress.ai.knowledgePolicy');
      if (saved === 'off' || saved === 'automatic' || saved === 'pinnedOnly') {
        select.value = saved;
      }
    } catch {}
    readKnowledgePolicy();
  }

  function normalizeCitations(raw) {
    if (!Array.isArray(raw)) return [];
    const seen = new Set();
    const out = [];
    for (const item of raw) {
      if (!item || typeof item !== 'object') continue;
      const documentID = typeof item.documentID === 'string' ? item.documentID.trim() : '';
      const id = typeof item.id === 'string' && item.id.trim() ? item.id.trim() : ('K' + (out.length + 1));
      const title = typeof item.title === 'string' ? item.title.trim() : '';
      if (!documentID || !title || seen.has(id + ':' + documentID)) continue;
      seen.add(id + ':' + documentID);
      out.push({
        id,
        documentID,
        title,
        locator: typeof item.locator === 'string' ? item.locator.trim() : '',
        excerpt: typeof item.excerpt === 'string' ? item.excerpt.trim() : ''
      });
      if (out.length >= 10) break;
    }
    return out;
  }

  function readDraftContext() {
    const bridge = window.workbenchBridge;
    const bridged = bridge?.getCurrentDraft?.() || bridge?.getDocument?.() || {};
    const bodyEl = el('body');
    const titleEl = el('title') || el('edit-title');
    const summaryEl = el('summary') || el('edit-summary');
    const tagsEl = el('tags') || el('edit-tags');

    let draftId = bridged.id || '';
    if (typeof bridge?.getCurrentDraftId === 'function') {
      draftId = bridge.getCurrentDraftId() || '';
      if (!draftId) return { id: undefined, siteID: bridge.getSiteID?.() || '', bodyMarkdown: '', title: '', summary: '', slug: '', tags: [] };
    } else if (!draftId) {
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
      id: draftId || undefined,
      siteID: bridge?.getSiteID?.() || '',
      slug: bridge?.getSlugEl?.()?.value || el('edit-slug')?.value || '',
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
    if (bridge && typeof bridge.api === 'function') return bridge.api(route, payload, signal);
    if (bridge && typeof bridge.call === 'function') {
      try {
        return await bridge.call(route, payload, signal);
      } catch (error) {
        if (error?.name === 'AbortError' || signal?.aborted) throw error;
        if (error?.status === 415 || error?.status === 404) {
          return bridge.call('/api/' + route, payload, signal);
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
        headers[location.protocol === 'http:' && !['localhost', '127.0.0.1', '[::1]'].includes(location.hostname) ? 'X-RepoPress-LAN-Device' : 'X-RepoPress-Device'] = device;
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

    if (document.documentElement.dataset.workbenchHost === 'linux' &&
        (!statusState.configured || (!statusState.enabled && statusState.requiresAPIKey && !statusState.hasAPIKey))) {
      statusEl.classList.add('is-warning');
      statusEl.textContent = ui('请在服务器的 workbench.json 中配置 AI 模型和凭据。');
      return;
    }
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
    const imageButton = el('ai-attach-image-btn');
    if (imageButton) imageButton.disabled = disabled;
    if (actionsEl) {
      for (const btn of actionsEl.querySelectorAll('button')) {
        btn.disabled = disabled;
      }
    }
    el('ai-conversation').disabled = busy;
    el('ai-new').disabled = busy || conversations(chatBase(activeDraftKey)).ids.length >= 24;
    if (el('ai-save-copy')) {
      el('ai-load-history').disabled = busy || !activeDraftKey;
      el('ai-save-copy').disabled = busy || !activeDraftKey || !completedMessages(getHistory(activeDraftKey)).length;
    }
    const clearBtn = el('ai-clear');
    if (clearBtn) {
      clearBtn.disabled = busy || getHistory(activeDraftKey).length === 0;
    }
    const knowledgeSelect = el('ai-knowledge-policy');
    if (knowledgeSelect) knowledgeSelect.disabled = busy;
    readKnowledgePolicy();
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

  function renderAssistantMarkdown(text, target) {
    if (typeof window.workbenchBridge?.renderMarkdown === 'function' &&
        typeof window.workbenchBridge?.safePreview === 'function') {
      target.classList.add('is-markdown');
      target.replaceChildren(window.workbenchBridge.safePreview(window.workbenchBridge.renderMarkdown(text)));
      return;
    }
    target.classList.remove('is-markdown');
    target.textContent = text;
  }

  function ensureConversationClearButton() {
    let btn = el('ai-clear');
    const loadBtn = el('ai-load-history');
    if (!btn && loadBtn?.parentElement) {
      btn = document.createElement('button');
      btn.type = 'button';
      btn.id = 'ai-clear';
      btn.className = 'text-button';
      btn.textContent = ui("清空对话");
      btn.addEventListener('click', () => {
        if (busy) return;
        const history = getHistory(activeDraftKey);
        if (!history.length) return;
        history.length = 0;
        persistHistory(history);
        dismissProposal();
        renderChatLog();
        scheduleBudgetUpdate();
      });
      loadBtn.after(btn);
    }
    return btn;
  }

  function completedMessages(history) {
    return history.filter(m => !m.error && !m.streaming && ['user', 'assistant'].includes(m.role) && m.content?.trim())
      .map(({ role, content }) => ({ role, content }));
  }

  function bindServerConversationCopies(loadButton) {
    const saveButton = document.createElement('button');
    saveButton.id = 'ai-save-copy';
    saveButton.type = 'button';
    saveButton.textContent = ui('保存对话副本');
    loadButton.textContent = ui('已存对话');
    loadButton.after(saveButton);

    async function manage(save) {
      const ctx = readDraftContext(), siteID = window.workbenchBridge?.getSiteID();
      if (busy || !ctx.id || !siteID) return;
      const base = chatBase(ctx.id);
      const current = () => window.workbenchBridge?.getToken() && chatBase(readDraftContext().id) === base;
      const scope = { id: ctx.id, localDraft: ctx.localDraft, siteID, confirmed: true };
      busy = true;
      syncControlsDisabled();
      try {
        if (save) {
          const messages = completedMessages(getHistory(ctx.id));
          if (!messages.length) return renderStatus(ui('当前对话没有可保存的消息。'));
          if (!window.confirm(ui('保存到服务器后，已配对的设备可以载入此副本。继续吗？'))) return;
          await callAPI('ai/history-save', { ...scope, messages });
          if (current()) renderStatus(ui('已保存对话副本。'));
          return;
        }
        const { items } = await callAPI('ai/history', scope);
        if (!current()) return;
        if (!items.length) return renderStatus(ui('这篇文章还没有已存对话。'));
        const dialog = document.createElement('dialog');
        dialog.className = 'ai-saved-copies';
        const title = document.createElement('h3');
        title.textContent = ui('已存对话');
        dialog.setAttribute('aria-label', title.textContent);
        const select = document.createElement('select');
        select.setAttribute('aria-label', title.textContent);
        for (const item of items) select.add(new Option(item.title + ' · ' + new Date(item.createdAt).toLocaleString(), item.id));
        const actions = document.createElement('div');
        actions.className = 'area-actions';
        function button(label, handler) {
          const b = document.createElement('button');
          b.type = 'button'; b.textContent = label; b.onclick = handler; actions.append(b);
        }
        button(ui('载入副本'), () => {
          dialog.close();
          if (!current()) return;
          const item = items.find(i => i.id === select.value);
          const threads = conversations(base);
          const json = JSON.stringify(item.messages);
          try {
            const localMessages = id => chatHistories.get(base + '.' + id) || JSON.parse(sessionStorage.getItem(base + '.' + id) || '[]');
            let key = threads.ids.find(id => JSON.stringify(completedMessages(localMessages(id))) === json);
            if (!key) {
              key = threads.ids.find(id => localMessages(id).length === 0);
              if (!key) {
                if (threads.ids.length >= 24) return renderStatus(ui('本标签页的对话数量已达上限。'));
                key = 'copy-' + Date.now() + '-' + Math.random().toString(36).slice(2);
                threads.ids.push(key);
              }
              sessionStorage.setItem(base + '.' + key, json);
              chatHistories.set(base + '.' + key, item.messages);
              (threads.names ||= {})[key] = item.title;
            }
            threads.active = key;
            sessionStorage.setItem(base, JSON.stringify(threads));
            dismissProposal(); renderChatLog(); scheduleBudgetUpdate();
          } catch { renderStatus(ui('浏览器空间不足，无法载入副本。')); }
        });
        button(ui('删除服务器副本'), async () => {
          if (!current()) { dialog.close(); return; }
          if (!window.confirm(ui('删除所选服务器副本？已载入浏览器的对话仍可使用。'))) return;
          const copyID = select.value;
          dialog.close();
          try { await callAPI('ai/history-remove', { ...scope, copyID }); if (current()) renderStatus(ui('已删除对话副本。')); }
          catch (error) { if (current()) renderStatus(error.message); }
        });
        button(ui('取消'), () => dialog.close());
        dialog.append(title, select, actions);
        dialog.addEventListener('close', () => dialog.remove(), { once: true });
        document.body.append(dialog);
        dialog.showModal();
      } catch (error) { if (current()) renderStatus(error.message); }
      finally { busy = false; syncControlsDisabled(); }
    }
    loadButton.onclick = () => manage(false);
    saveButton.onclick = () => manage(true);
  }

  function ensureSelectionBanner() {
    let banner = el('aiSelectionBanner');
    const panel = el('inspectorPanelAI');
    if (!banner && panel) {
      banner = document.createElement('div');
      banner.id = 'aiSelectionBanner';
      banner.className = 'ai-selection-banner';
      banner.hidden = true;
      const form = el('aiChatForm');
      if (form && form.parentElement === panel) panel.insertBefore(banner, form);
      else panel.append(banner);
    }
    return banner;
  }

  function updateSelectionBanner() {
    const banner = ensureSelectionBanner();
    if (!banner) return;
    const bodyEl = el('body');
    const hasSelection = Boolean(bodyEl && bodyEl.selectionEnd > bodyEl.selectionStart);
    if (!hasSelection) {
      banner.hidden = true;
      banner.replaceChildren();
      return;
    }
    const len = bodyEl.selectionEnd - bodyEl.selectionStart;
    const text = document.createElement('span');
    text.textContent = ui("已选中 ") + len + ui(" 字 · AI 将优先处理选段");
    const clearSel = document.createElement('button');
    clearSel.type = 'button';
    clearSel.className = 'text-button';
    clearSel.textContent = ui("清除选区");
    clearSel.addEventListener('click', () => {
      if (bodyEl) {
        const end = bodyEl.selectionEnd;
        bodyEl.setSelectionRange(end, end);
        updateSelectionBanner();
        scheduleBudgetUpdate();
      }
    });
    banner.replaceChildren(text, clearSel);
    banner.hidden = false;
  }

  function renderChatLog() {
    renderConversations();
    ensureConversationClearButton();
    const logEl = el('aiChatLog');
    if (!logEl) return;
    const history = getHistory(activeDraftKey);
    const nodes = history.map((entry, idx) => {
      const item = document.createElement('div');
      item.className = 'ai-chat-message ' + (entry.role === 'user' ? 'ai-chat-user' : entry.error ? 'ai-chat-error' : 'ai-chat-assistant');
      if (entry.streaming) item.classList.add('is-streaming');
      if (entry.streamID) item.dataset.streamId = entry.streamID;
      const roleEl = document.createElement('span');
      roleEl.className = 'ai-chat-role';
      roleEl.textContent = entry.role === 'user' ? ui("我") : (entry.title || ui("AI 助手"));
      const bodyEl = document.createElement('div');
      bodyEl.className = 'ai-chat-body';
      if (entry.role !== 'user' && !entry.error && !entry.streaming && entry.content) {
        renderAssistantMarkdown(entry.content, bodyEl);
      } else {
        bodyEl.textContent = entry.streaming && !entry.content ? ui("正在思考…") : entry.content;
      }
      item.append(roleEl, bodyEl);
      const citations = normalizeCitations(entry.citations);
      if (citations.length && entry.role !== 'user' && !entry.error) {
        const citeBar = document.createElement('div');
        citeBar.className = 'ai-chat-citations';
        citeBar.setAttribute('aria-label', ui("资料库引用来源"));
        const heading = document.createElement('span');
        heading.className = 'ai-chat-citations-label';
        heading.textContent = ui("引用资料");
        citeBar.append(heading);
        for (const cite of citations) {
          const chip = document.createElement('button');
          chip.type = 'button';
          chip.className = 'ai-citation-chip';
          chip.textContent = '[' + cite.id + '] ' + cite.title;
          const tipParts = [cite.title, cite.locator, cite.excerpt].filter(Boolean);
          if (tipParts.length) chip.title = tipParts.join(' · ').slice(0, 220);
          chip.addEventListener('click', () => {
            if (window.workbenchAreas?.available?.('library') === false) {
              renderStatus(ui("当前工作区未启用资料库。"));
              return;
            }
            void window.workbenchAreas?.select?.('library', { documentID: cite.documentID });
          });
          citeBar.append(chip);
        }
        item.append(citeBar);
      }
      if (entry.role !== 'user' && !entry.streaming) {
        const msgActions = document.createElement('div');
        msgActions.className = 'ai-msg-actions';
        if (!entry.error && entry.content) {
          const copyBtn = document.createElement('button');
          copyBtn.type = 'button';
          copyBtn.className = 'text-button ai-msg-action-btn';
          copyBtn.textContent = ui("复制");
          copyBtn.addEventListener('click', () => {
            navigator.clipboard?.writeText(entry.content).then(
              () => {
                copyBtn.textContent = ui("已复制");
                setTimeout(() => { if (copyBtn.isConnected) copyBtn.textContent = ui("复制"); }, 1400);
              },
              () => renderStatus(ui("无法写入剪贴板。"))
            );
          });
          msgActions.append(copyBtn);
          if (typeof window.workbenchBridge?.insertTextAtCursor === 'function') {
            const insertBtn = document.createElement('button');
            insertBtn.type = 'button';
            insertBtn.className = 'text-button ai-msg-action-btn';
            insertBtn.textContent = ui("插入正文");
            insertBtn.addEventListener('click', () => {
              window.workbenchBridge.insertTextAtCursor(entry.content);
            });
            msgActions.append(insertBtn);
          }
        } else if (entry.error) {
          const prevUser = history.slice(0, idx).reverse().find(m => m.role === 'user' && m.content);
          if (prevUser) {
            const retryBtn = document.createElement('button');
            retryBtn.type = 'button';
            retryBtn.className = 'text-button ai-msg-action-btn';
            retryBtn.textContent = ui("重试");
            retryBtn.addEventListener('click', () => { if (!busy) void sendChat(prevUser.content); });
            msgActions.append(retryBtn);
          }
        }
        if (msgActions.childElementCount) item.append(msgActions);
      }
      return item;
    });
    logEl.replaceChildren(...nodes);
    logEl.scrollTop = logEl.scrollHeight;
    syncControlsDisabled();
  }

  function computeBodyDiffData(currentBody, proposedBody) {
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
    const header = (typeof document !== 'undefined' && document.documentElement?.lang === 'en')
      ? ('Changes from line ' + (prefix + 1) + ': −' + removed.length + ' / +' + added.length + ' lines')
      : (ui("变更范围：第 ") + (prefix + 1) + ui(" 行起，删去 ") + removed.length + ui(" 行，新增 ") + added.length + ui(" 行"));
    return { prefix, removed, added, header };
  }

  function buildStructuredDiffElement(currentBody, proposedBody) {
    const { removed, added, header } = computeBodyDiffData(currentBody, proposedBody);
    const wrap = document.createElement('div');
    wrap.className = 'ai-diff-view';
    const hunk = document.createElement('div');
    hunk.className = 'ai-diff-hunk';
    hunk.textContent = header;
    wrap.append(hunk);
    let expanded = false;
    const linesBox = document.createElement('div');
    linesBox.className = 'ai-diff-lines';
    const hasMore = removed.length > 6 || added.length > 8;
    const expandBtn = document.createElement('button');
    expandBtn.type = 'button';
    expandBtn.className = 'text-button ai-diff-expand';
    function drawLines() {
      const nodes = [];
      const remSlice = expanded ? removed : removed.slice(0, 6);
      const addSlice = expanded ? added : added.slice(0, 8);
      for (const line of remSlice) {
        const elLine = document.createElement('div');
        elLine.className = 'ai-diff-line is-del';
        elLine.textContent = '− ' + line;
        nodes.push(elLine);
      }
      if (!expanded && removed.length > 6) {
        const more = document.createElement('div');
        more.className = 'ai-diff-line is-ellipsis';
        more.textContent = '…';
        nodes.push(more);
      }
      for (const line of addSlice) {
        const elLine = document.createElement('div');
        elLine.className = 'ai-diff-line is-add';
        elLine.textContent = '+ ' + line;
        nodes.push(elLine);
      }
      if (!expanded && added.length > 8) {
        const more = document.createElement('div');
        more.className = 'ai-diff-line is-ellipsis';
        more.textContent = '…';
        nodes.push(more);
      }
      linesBox.replaceChildren(...nodes);
      expandBtn.textContent = expanded ? ui("收起差异") : ui("展开全部差异");
    }
    drawLines();
    wrap.append(linesBox);
    if (hasMore) {
      expandBtn.addEventListener('click', () => { expanded = !expanded; drawLines(); });
      wrap.append(expandBtn);
    }
    return wrap;
  }

  function hasProposalContent(payload) {
    if (!payload || typeof payload !== 'object') return false;
    return Boolean(
      (typeof payload.proposedTitle === 'string' && payload.proposedTitle.trim()) ||
      (typeof payload.proposedSummary === 'string' && payload.proposedSummary.trim()) ||
      (typeof payload.proposedSlug === 'string' && payload.proposedSlug.trim()) ||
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
      container.classList.add('hidden');
    }
  }

  function proposalStillCurrent(original) {
    const now = readDraftContext();
    return original?.id && original.siteID === now.siteID && original.id === now.id &&
      original.bodyMarkdown === now.bodyMarkdown && original.title === now.title &&
      original.slug === now.slug && original.summary === now.summary && JSON.stringify(original.tags) === JSON.stringify(now.tags);
  }

  function applyProposal() {
    if (!currentProposal) return;
    if (!proposalStillCurrent(currentProposal.original)) {
      dismissProposal();
      renderStatus(ui("文章或预览已变化，请重新生成。"));
      return;
    }
    const proposal = {};
    if (proposalSelection.title && typeof currentProposal.proposedTitle === 'string' && currentProposal.proposedTitle.trim()) {
      proposal.proposedTitle = currentProposal.proposedTitle;
    }
    if (proposalSelection.summary && typeof currentProposal.proposedSummary === 'string' && currentProposal.proposedSummary.trim()) {
      proposal.proposedSummary = currentProposal.proposedSummary;
    }
    if (proposalSelection.slug && typeof currentProposal.proposedSlug === 'string' && currentProposal.proposedSlug.trim()) {
      proposal.proposedSlug = currentProposal.proposedSlug;
    }
    if (proposalSelection.tags && Array.isArray(currentProposal.proposedTags) && currentProposal.proposedTags.length) {
      proposal.proposedTags = currentProposal.proposedTags;
    }
    if (proposalSelection.body && typeof currentProposal.proposedBodyMarkdown === 'string' && currentProposal.proposedBodyMarkdown.length) {
      proposal.proposedBodyMarkdown = currentProposal.proposedBodyMarkdown;
    }
    if (!hasProposalContent(proposal)) return;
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
    if (proposal.proposedSlug) {
      const slug = el('slug') || el('edit-slug');
      if (slug) {
        slug.value = proposal.proposedSlug;
        slug.dispatchEvent(new Event('input', { bubbles: true }));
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

  function renderProposal(payload, original) {
    const container = el('aiProposal');
    if (!container) return;
    if (!hasProposalContent(payload) || !proposalStillCurrent(original)) {
      dismissProposal();
      return;
    }
    currentProposal = {
      original,
      proposedTitle: payload.proposedTitle,
      proposedSummary: payload.proposedSummary,
      proposedSlug: payload.proposedSlug,
      proposedTags: payload.proposedTags,
      proposedBodyMarkdown: payload.proposedBodyMarkdown
    };
    const availableFields = [];
    const hasTitle = typeof payload.proposedTitle === 'string' && Boolean(payload.proposedTitle.trim());
    const hasSummary = typeof payload.proposedSummary === 'string' && Boolean(payload.proposedSummary.trim());
    const hasSlug = typeof payload.proposedSlug === 'string' && Boolean(payload.proposedSlug.trim());
    const hasTags = Array.isArray(payload.proposedTags) && payload.proposedTags.length > 0;
    const hasBody = typeof payload.proposedBodyMarkdown === 'string' && payload.proposedBodyMarkdown.length > 0;
    proposalSelection = { title: hasTitle, summary: hasSummary, slug: hasSlug, tags: hasTags, body: hasBody };
    if (hasTitle) availableFields.push('title');
    if (hasSummary) availableFields.push('summary');
    if (hasSlug) availableFields.push('slug');
    if (hasTags) availableFields.push('tags');
    if (hasBody) availableFields.push('body');
    const showCheckboxes = availableFields.length > 1;

    const card = document.createElement('div');
    card.className = 'ai-proposal-card';

    const header = document.createElement('div');
    header.className = 'ai-proposal-header';
    header.textContent = payload.summaryNote ? ui(payload.summaryNote) : ui("AI 修改建议（需确认后应用）");
    card.append(header);

    const applyBtn = document.createElement('button');
    applyBtn.type = 'button';
    applyBtn.className = 'primary';
    applyBtn.textContent = ui("应用建议");
    applyBtn.addEventListener('click', applyProposal);

    function syncApplyEnabled() {
      applyBtn.disabled = !availableFields.some(k => proposalSelection[k]);
    }

    function appendField(fieldKey, labelText, valueNodeOrText) {
      const row = document.createElement('div');
      row.className = 'ai-proposal-field';
      if (showCheckboxes) {
        const label = document.createElement('label');
        label.className = 'ai-proposal-label is-selectable';
        const cb = document.createElement('input');
        cb.type = 'checkbox';
        cb.checked = true;
        cb.dataset.proposalField = fieldKey;
        cb.addEventListener('change', () => {
          proposalSelection[fieldKey] = cb.checked;
          row.classList.toggle('is-unchecked', !cb.checked);
          syncApplyEnabled();
        });
        label.append(cb, document.createTextNode(' ' + labelText));
        row.append(label);
      } else {
        const label = document.createElement('div');
        label.className = 'ai-proposal-label';
        label.textContent = labelText;
        row.append(label);
      }
      if (typeof valueNodeOrText === 'string') {
        const val = document.createElement('div');
        val.className = 'ai-proposal-value';
        val.textContent = valueNodeOrText;
        row.append(val);
      } else {
        row.append(valueNodeOrText);
      }
      card.append(row);
    }

    if (hasTitle) appendField('title', ui("建议标题"), payload.proposedTitle);
    if (hasSummary) appendField('summary', ui("建议摘要"), payload.proposedSummary);
    if (hasSlug) appendField('slug', ui("建议网址别名"), payload.proposedSlug);
    if (hasTags) appendField('tags', ui("建议标签"), payload.proposedTags.join('、'));
    if (hasBody) {
      const ctx = readDraftContext();
      appendField('body', ui("建议正文对比"), buildStructuredDiffElement(ctx.bodyMarkdown, payload.proposedBodyMarkdown));
    }

    const actions = document.createElement('div');
    actions.className = 'ai-proposal-actions';
    const ignoreBtn = document.createElement('button');
    ignoreBtn.type = 'button';
    ignoreBtn.textContent = ui("忽略");
    ignoreBtn.addEventListener('click', dismissProposal);

    actions.append(applyBtn, ignoreBtn);
    card.append(actions);
    container.replaceChildren(card);
    container.hidden = false;
    container.classList.remove('hidden');
  }

  async function refreshStatus() {
    if (!el('inspectorPanelAI') && !el('aiStatus')) return statusState;
    const requestID = ++statusRequestID;
    try {
      const latest = await callAPI('ai/status', { grade: el('ai-grade')?.value || 'standard' });
      if (requestID !== statusRequestID) return statusState;
      statusState = latest;
      renderStatus();
    } catch (error) {
      if (requestID !== statusRequestID) return statusState;
      statusState = null;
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
    if (busy || !statusState?.enabled) return;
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
        grade: el('ai-grade')?.value || 'standard',
        id: ctx.id,
        localDraft: ctx.localDraft,
        isPrivate: Boolean(el('article-private')?.checked),
        bodyMarkdown: ctx.bodyMarkdown,
        title: ctx.title,
        summary: ctx.summary,
        selectedText: ctx.selectedText,
        selectionStart: ctx.selectionStart,
        selectionEnd: ctx.selectionEnd,
        ...(pendingAIImages.length ? { images: pendingAIImages.slice(0, 4) } : {})
      }, activeAbortController?.signal);
      if (runToken !== activeRunToken) return;
      pendingAIImages = [];
      updateImageBadge();
      const text = result.content || result.reply || '';
      if (text) {
        const suffix = result.redactedSecrets ? '\n\n> ' + ui("已自动脱敏 ") + result.redactedSecrets + ui(" 处敏感凭据后发往云端模型。") : '';
        appendHistory(history, { role: 'assistant', title: result.title || label || action, content: text + suffix });
        renderChatLog();
      }
      if (readDraftContext().id === ctx.id && getHistory(activeDraftKey) === history) renderProposal(result, ctx);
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
    titleEl.textContent = item.custom ? item.title : ui(item.title || '');
    btn.append(titleEl);
    if (item.summary) {
      const summaryEl = document.createElement('small');
      summaryEl.textContent = item.custom ? item.summary : ui(item.summary);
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
        const prompt = item.custom ? item.promptText : ui(item.promptText);
        inputEl.value = current.trim()
          ? current.replace(/\s*$/, '\n') + prompt
          : prompt;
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
      heading.textContent = ui(sec.title || '');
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
    if (busy || !statusState?.enabled) return;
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
    const knowledgePolicy = readKnowledgePolicy();
    const streamEntry = { role: 'assistant', content: '', streamID, streaming: true };

    appendHistory(history, { role: 'user', content: prompt });
    appendHistory(history, streamEntry);
    activeStream = { streamID, entry: streamEntry, history, draftID: ctx.id, original: ctx, finalized: false };
    renderChatLog();
    if (el('aiChatInput')) el('aiChatInput').value = '';
    scheduleBudgetUpdate();

    const runToken = ++activeRunToken;
    activeAbortController = typeof AbortController === 'function' ? new AbortController() : null;
    busy = true;
    syncControlsDisabled();
    renderStatus(ui("正在等待 AI 回复…"));
    try {
      const chatPayload = {
        prompt,
        grade: el('ai-grade')?.value || 'standard',
        id: document.documentElement.dataset.workbenchHost === 'linux' || includeContext ? ctx.id : '',
        localDraft: ctx.localDraft,
        isPrivate: Boolean(el('article-private')?.checked),
        title: includeContext ? ctx.title : '',
        bodyMarkdown: includeContext ? ctx.bodyMarkdown : '',
        selectedText: includeContext ? ctx.selectedText : '',
        selectionStart: includeContext ? ctx.selectionStart : undefined,
        selectionEnd: includeContext ? ctx.selectionEnd : undefined,
        messages: priorMessages,
        knowledgePolicy,
        structuredProposal: Boolean(el('ai-structured-proposal')?.checked),
        ...(pendingAIImages.length ? { images: pendingAIImages.slice(0, 4) } : {}),
        stream: true,
        streamID
      };
      const result = await callAPI('ai/chat', chatPayload, activeAbortController?.signal);
      if (runToken !== activeRunToken) return;
      pendingAIImages = [];
      updateImageBadge();
      const replyText = result?.reply || result?.content || streamEntry.content || '';
      const redactNote = result?.redactedSecrets ? '\n\n> ' + ui("已自动脱敏 ") + result.redactedSecrets + ui(" 处敏感凭据后发往云端模型。") : '';
      streamEntry.content = replyText + redactNote;
      const citations = normalizeCitations(result?.citations);
      if (citations.length) streamEntry.citations = citations;
      streamEntry.streaming = false;
      persistHistory(history);
      if (activeStream?.streamID === streamID) {
        activeStream.finalized = true;
        activeStream = null;
      }
      renderChatLog();
      if (readDraftContext().id === ctx.id && getHistory(activeDraftKey) === history) renderProposal(result, ctx);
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
    const nextScope = chatBase(nextKey);
    if (nextKey !== activeDraftKey || nextScope !== activeArticleScope) {
      activeDraftKey = nextKey;
      activeArticleScope = nextScope;
      pendingAIImages = [];
      updateImageBadge();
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
    const wasNearBottom = (logEl.scrollHeight - logEl.scrollTop - logEl.clientHeight) < 72;
    bodyEl.textContent = text || ui("正在思考…");
    if (wasNearBottom) logEl.scrollTop = logEl.scrollHeight;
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
        const citations = normalizeCitations(data.citations);
        if (citations.length) activeStream.entry.citations = citations;
        activeStream.entry.streaming = false;
        activeStream.finalized = true;
        persistHistory(activeStream.history);
        renderChatLog();
        if (readDraftContext().id === activeStream.draftID && getHistory(activeDraftKey) === activeStream.history) {
          renderProposal(data, activeStream.original);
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
    restoreKnowledgePolicy();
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
    if (document.documentElement.dataset.workbenchHost === 'linux') {
      bindServerConversationCopies(el('ai-load-history'));
      mountLinuxAITools();
    }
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
      bodyInput.addEventListener('input', () => { updateSelectionBanner(); scheduleBudgetUpdate(); });
      for (const ev of ['select', 'mouseup', 'pointerup', 'keyup']) {
        bodyInput.addEventListener(ev, () => { updateSelectionBanner(); scheduleBudgetUpdate(); });
      }
      document.addEventListener('selectionchange', () => {
        if (document.activeElement === bodyInput) {
          updateSelectionBanner();
          scheduleBudgetUpdate();
        }
      });
    }
    ensureConversationClearButton();
    ensureSelectionBanner();
    updateSelectionBanner();
    const contextCheck = el('ai-context');
    if (contextCheck && contextCheck.dataset.aiBudgetBound !== '1') {
      contextCheck.dataset.aiBudgetBound = '1';
      contextCheck.addEventListener('change', scheduleBudgetUpdate);
    }
    const gradeSelect = el('ai-grade');
    if (gradeSelect && gradeSelect.dataset.aiBudgetBound !== '1') {
      gradeSelect.dataset.aiBudgetBound = '1';
      gradeSelect.addEventListener('change', () => {
        statusState = null;
        syncControlsDisabled();
        void refreshStatus();
        scheduleBudgetUpdate();
      });
    }
    const knowledgeSelect = el('ai-knowledge-policy');
    if (knowledgeSelect && knowledgeSelect.dataset.aiBound !== '1') {
      knowledgeSelect.dataset.aiBound = '1';
      knowledgeSelect.addEventListener('change', () => {
        try { sessionStorage.setItem('repopress.ai.knowledgePolicy', knowledgeSelect.value); } catch {}
        scheduleBudgetUpdate();
      });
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

  function updateImageBadge() {
    const btn = el('ai-attach-image-btn');
    if (btn) btn.textContent = pendingAIImages.length ? ui("已附图片") + ' (' + pendingAIImages.length + ')' : ui("附带图片");
  }

  function openLinuxAIModal(id, titleText) {
    const opener = document.activeElement;
    document.getElementById(id)?.remove();
    const dlg = document.createElement('dialog');
    dlg.id = id;
    dlg.className = 'writing-tool-dialog';
    const titleID = id + '-title';
    dlg.setAttribute('aria-labelledby', titleID);
    const hdr = document.createElement('div');
    hdr.className = 'section-heading';
    const h2 = document.createElement('h2');
    h2.id = titleID;
    h2.textContent = titleText;
    const closeBtn = document.createElement('button');
    closeBtn.type = 'button';
    closeBtn.textContent = ui("关闭");
    closeBtn.onclick = () => dlg.close();
    hdr.append(h2, closeBtn);
    dlg.append(hdr);
    dlg.addEventListener('click', e => { if (e.target === dlg) dlg.close(); });
    dlg.addEventListener('close', () => {
      dlg.remove();
      if (opener && typeof opener.focus === 'function' && opener.isConnected) {
        opener.focus({ preventScroll: true });
      }
    });
    document.body.append(dlg);
    return dlg;
  }

  function mountLinuxAITools() {
    const statusEl = el('aiStatus');
    if (!statusEl || el('aiLinuxToolsBar')) return;
    const bar = document.createElement('div');
    bar.id = 'aiLinuxToolsBar';
    bar.className = 'area-actions';

    const styleBtn = document.createElement('button');
    styleBtn.type = 'button';
    styleBtn.className = 'text-button';
    styleBtn.textContent = ui("写作风格");
    styleBtn.onclick = async () => {
      try {
        const cur = await callAPI('ai/style', {});
        const dlg = openLinuxAIModal('ai-style-dialog', ui("站点写作风格（自动注入 AI）"));
        const form = document.createElement('form');
        form.className = 'writing-tool-form';
        const presetSel = document.createElement('select');
        for (const [k, label] of [
          ['default', ui("默认")], ['technical', ui("技术工程")], ['essay', ui("随笔专栏")],
          ['newsletter', ui("通讯简报")], ['academic', ui("学术严谨")], ['concise', ui("极简克制")]
        ]) presetSel.append(new Option(label, k));
        presetSel.value = cur.preset || 'default';
        const toneIn = document.createElement('input'); toneIn.placeholder = ui("语气（如：克制、客观、有洞察）"); toneIn.value = cur.tone || '';
        const audIn = document.createElement('input'); audIn.placeholder = ui("目标读者（如：全栈工程师与独立开发者）"); audIn.value = cur.audience || '';
        const glossIn = document.createElement('input'); glossIn.placeholder = ui("优先术语表（逗号分隔）"); glossIn.value = (cur.glossary || []).join(', ');
        const avoidIn = document.createElement('input'); avoidIn.placeholder = ui("禁用词/表达（逗号分隔）"); avoidIn.value = (cur.avoid || []).join(', ');
        const extraIn = document.createElement('textarea'); extraIn.rows = 3; extraIn.placeholder = ui("补充写作规范…"); extraIn.value = cur.extraGuidance || '';
        const saveBtn = document.createElement('button'); saveBtn.type = 'submit'; saveBtn.className = 'primary'; saveBtn.textContent = ui("保存写作风格");
        form.append(presetSel, toneIn, audIn, glossIn, avoidIn, extraIn, saveBtn);
        form.onsubmit = async e => {
          e.preventDefault();
          await callAPI('ai/style-save', {
            preset: presetSel.value, tone: toneIn.value, audience: audIn.value,
            glossary: glossIn.value, avoid: avoidIn.value, extraGuidance: extraIn.value
          });
          dlg.close();
          renderStatus(ui("已保存站点写作风格。"));
        };
        dlg.append(form);
        dlg.showModal();
      } catch (err) { renderStatus(err.message); }
    };

    const promptBtn = document.createElement('button');
    promptBtn.type = 'button';
    promptBtn.className = 'text-button';
    promptBtn.textContent = ui("自定义提示词");
    promptBtn.onclick = async () => {
      try {
        const dlg = openLinuxAIModal('ai-prompts-dialog', ui("管理自定义 AI 提示词"));
        const listBox = document.createElement('div');
        const form = document.createElement('form');
        form.className = 'writing-tool-form';
        const scopeSel = document.createElement('select');
        for (const [k, label] of [['writing', ui("写作起草")], ['editing', ui("润色编辑")], ['publishing', ui("发布检查")], ['distribution', ui("分发传播")], ['maintenance', ui("维护归档")]]) {
          scopeSel.append(new Option(label, k));
        }
        const tIn = document.createElement('input'); tIn.required = true; tIn.placeholder = ui("提示词名称");
        const sIn = document.createElement('input'); sIn.placeholder = ui("简介（可选）");
        const pIn = document.createElement('textarea'); pIn.required = true; pIn.rows = 4; pIn.placeholder = ui("提示词正文…");
        const saveBtn = document.createElement('button'); saveBtn.type = 'submit'; saveBtn.className = 'primary'; saveBtn.textContent = ui("保存提示词");
        form.append(scopeSel, tIn, sIn, pIn, saveBtn);

        let editingID;
        async function reloadPrompts() {
          const data = await callAPI('ai/templates', { scope: 'all' });
          const customSec = (data.promptSections || []).find(s => s.prompts?.some(p => p.custom));
          const items = (customSec?.prompts || []).filter(p => p.custom);
          listBox.replaceChildren();
          if (!items.length) {
            const p = document.createElement('p'); p.className = 'muted'; p.textContent = ui("暂无自定义提示词。"); listBox.append(p);
          } else {
            const ul = document.createElement('ul'); ul.className = 'writing-tool-list';
            for (const item of items) {
              const li = document.createElement('li'); li.className = 'writing-tool-row';
              const span = document.createElement('span'); span.textContent = item.title;
              const del = document.createElement('button'); del.type = 'button'; del.textContent = ui("删除");
              const edit = document.createElement('button'); edit.type = 'button'; edit.textContent = ui("编辑");
              edit.onclick = () => {
                editingID = item.id;
                scopeSel.value = item.scope; tIn.value = item.title; sIn.value = item.summary; pIn.value = item.promptText;
                tIn.focus();
              };
              del.onclick = async () => {
                await callAPI('ai/prompt-remove', { id: item.id });
                if (editingID === item.id) { editingID = undefined; form.reset(); }
                await reloadPrompts();
                if (isTemplatePanelOpen()) void loadTemplates();
              };
              li.append(span, edit, del); ul.append(li);
            }
            listBox.append(ul);
          }
        }
        form.onsubmit = async e => {
          e.preventDefault();
          await callAPI('ai/prompt-save', { id: editingID, scope: scopeSel.value, title: tIn.value, summary: sIn.value, promptText: pIn.value });
          editingID = undefined;
          form.reset();
          await reloadPrompts();
          if (isTemplatePanelOpen()) void loadTemplates();
        };
        dlg.append(listBox, form);
        await reloadPrompts();
        dlg.showModal();
      } catch (err) { renderStatus(err.message); }
    };

    const usageBtn = document.createElement('button');
    usageBtn.type = 'button';
    usageBtn.className = 'text-button';
    usageBtn.textContent = ui("用量统计");
    usageBtn.onclick = async () => {
      try {
        const u = await callAPI('ai/usage', { days: 30 });
        const dlg = openLinuxAIModal('ai-usage-dialog', ui("AI 用量统计（近 30 天）"));
        const p = document.createElement('p');
        p.textContent = ui("请求 ") + u.requests + ui(" 次 · 输入 ") + u.inputTokens + ui(" tokens · 输出 ") + u.outputTokens + ' tokens';
        dlg.append(p);
        if ((u.byModel || []).length) {
          const ul = document.createElement('ul'); ul.className = 'writing-tool-list';
          for (const m of u.byModel) {
            const li = document.createElement('li'); li.className = 'writing-tool-row';
            li.textContent = m.provider + ' / ' + m.model + ' · ' + m.requests + ui(" 次 · ") + (m.inputTokens + m.outputTokens) + ' tokens';
            ul.append(li);
          }
          dlg.append(ul);
        }
        dlg.showModal();
      } catch (err) { renderStatus(err.message); }
    };

    const fileInput = document.createElement('input');
    fileInput.type = 'file';
    fileInput.accept = '.png,.jpg,.jpeg,.webp,.heic,.heif,image/png,image/jpeg,image/webp,image/heic,image/heif';
    fileInput.hidden = true;
    fileInput.onchange = async () => {
      const f = fileInput.files?.[0];
      fileInput.value = '';
      if (!f) return;
      const prepared = window.RepoPressAreas?.prepareImageUpload
        ? await window.RepoPressAreas.prepareImageUpload(f, { maxBytes: 4 * 1024 * 1024, convertHEIC: true, maxDimension: 2048 })
        : (f.size <= 4 * 1024 * 1024 ? { file: f, mimeType: f.type || 'image/png', compressed: false } : null);
      if (!prepared) { renderStatus(ui("图片不能超过 4 MiB，或浏览器暂不支持转换此 HEIC 图片。")); return; }
      const imageScope = chatBase(readDraftContext().id);
      const b64 = window.RepoPressAreas?.fileToBase64
        ? await window.RepoPressAreas.fileToBase64(prepared.file)
        : await new Promise((resolve, reject) => {
          const reader = new FileReader();
          reader.onload = () => resolve(String(reader.result || '').split(',')[1] || '');
          reader.onerror = () => reject(new Error(ui("无法读取图片。")));
          reader.readAsDataURL(prepared.file);
        });
      if (b64 && chatBase(readDraftContext().id) === imageScope) {
        pendingAIImages = [...pendingAIImages.slice(-3), { mimeType: prepared.mimeType || 'image/jpeg', data: b64 }];
        updateImageBadge();
        if (prepared.compressed) renderStatus(ui("已自动压缩并附带图片。"));
      }
    };
    const imgBtn = document.createElement('button');
    imgBtn.type = 'button';
    imgBtn.id = 'ai-attach-image-btn';
    imgBtn.className = 'text-button';
    imgBtn.textContent = ui("附带图片");
    imgBtn.onclick = () => fileInput.click();

    const testBtn = document.createElement('button');
    testBtn.type = 'button';
    testBtn.id = 'ai-test-connection-btn';
    testBtn.className = 'text-button';
    testBtn.textContent = ui("测试连接");
    testBtn.onclick = async () => {
      if (testBtn.disabled) return;
      testBtn.disabled = true;
      renderStatus(ui("正在测试 AI 连接…"));
      try {
        const res = await callAPI('ai/test', { grade: el('ai-grade')?.value || 'standard' });
        renderStatus(ui("AI 连接正常：") + res.provider + ' / ' + res.model + '（' + res.latencyMs + ' ms）');
      } catch (err) {
        renderStatus(ui("AI 连接测试失败：") + err.message);
      } finally {
        testBtn.disabled = false;
      }
    };

    const batchBtn = document.createElement('button');
    batchBtn.type = 'button';
    batchBtn.id = 'ai-batch-maintenance-btn';
    batchBtn.className = 'text-button';
    batchBtn.textContent = ui("批量维护");
    batchBtn.onclick = async () => {
      try {
        const listRes = await callAPI('list', {});
        const drafts = (listRes?.drafts || []).filter(d => !d.localDraft && !d.isLocalDraft);
        const dlg = openLinuxAIModal('ai-batch-dialog', ui("AI 批量维护"));
        if (!drafts.length) {
          const empty = document.createElement('p');
          empty.className = 'muted';
          empty.textContent = ui("当前站点暂无可维护的文章。");
          dlg.append(empty);
          dlg.showModal();
          return;
        }
        const taskSel = document.createElement('select');
        for (const [k, label] of [
          ['missingSummary', ui("补全缺失摘要")],
          ['suggestTags', ui("批量推荐标签")],
          ['seoMetadata', ui("SEO 摘要与标签")],
          ['terminologyReview', ui("术语一致性审查（只读）")],
          ['internalLinksReview', ui("站内互链建议审查（只读）")]
        ]) taskSel.append(new Option(label, k));

        const hint = document.createElement('p');
        hint.className = 'muted';
        hint.textContent = ui("最多单次选择 20 篇文章；私密文章不会发往云端模型，应用前会自动创建版本快照。");

        const toolbar = document.createElement('div');
        toolbar.className = 'area-actions';
        const autoSelectBtn = document.createElement('button');
        autoSelectBtn.type = 'button';
        autoSelectBtn.textContent = ui("自动勾选缺失项");
        const clearBtn = document.createElement('button');
        clearBtn.type = 'button';
        clearBtn.textContent = ui("清空选择");
        const runBtn = document.createElement('button');
        runBtn.type = 'button';
        runBtn.className = 'primary';
        runBtn.textContent = ui("生成 AI 维护建议");
        toolbar.append(taskSel, autoSelectBtn, clearBtn, runBtn);

        const listBox = document.createElement('div');
        listBox.className = 'writing-tool-list';
        listBox.style.maxHeight = '220px';
        listBox.style.overflow = 'auto';
        const checks = new Map();
        for (const d of drafts) {
          const row = document.createElement('label');
          row.className = 'writing-tool-row';
          row.style.justifyContent = 'flex-start';
          row.style.gap = '8px';
          const chk = document.createElement('input');
          chk.type = 'checkbox';
          chk.value = d.id;
          checks.set(d.id, { chk, draft: d });
          const tagsEmpty = !Array.isArray(d.tags) || !d.tags.length;
          const summaryEmpty = !String(d.summary || '').trim();
          const badges = [];
          if (summaryEmpty) badges.push(ui("缺摘要"));
          if (tagsEmpty) badges.push(ui("缺标签"));
          if (d.isPrivate) badges.push(ui("私密"));
          const txt = document.createElement('span');
          txt.textContent = d.title + (badges.length ? ' [' + badges.join(' · ') + ']' : '');
          row.append(chk, txt);
          listBox.append(row);
        }

        const applyAutoSelect = () => {
          const task = taskSel.value;
          const isReview = task === 'terminologyReview' || task === 'internalLinksReview';
          let count = 0;
          for (const { chk, draft } of checks.values()) {
            const needSummary = !String(draft.summary || '').trim();
            const needTags = !Array.isArray(draft.tags) || !draft.tags.length;
            const match = isReview
              ? !draft.isPrivate
              : (task === 'missingSummary'
                ? needSummary
                : (task === 'suggestTags' ? needTags : (needSummary || needTags)));
            if (match && count < 20) { chk.checked = true; count++; }
            else chk.checked = false;
          }
        };
        applyAutoSelect();
        taskSel.onchange = applyAutoSelect;
        autoSelectBtn.onclick = applyAutoSelect;
        clearBtn.onclick = () => { for (const { chk } of checks.values()) chk.checked = false; };

        const resultBox = document.createElement('div');
        resultBox.className = 'writing-tool-form';

        runBtn.onclick = async () => {
          const articleIDs = [...checks.values()].filter(x => x.chk.checked).map(x => x.draft.id);
          if (!articleIDs.length) {
            resultBox.replaceChildren(Object.assign(document.createElement('p'), { className: 'muted', textContent: ui("请先勾选至少 1 篇文章。") }));
            return;
          }
          if (articleIDs.length > 20) {
            resultBox.replaceChildren(Object.assign(document.createElement('p'), { className: 'muted', textContent: ui("单次最多处理 20 篇文章，请减少勾选数量。") }));
            return;
          }
          runBtn.disabled = true;
          resultBox.replaceChildren(Object.assign(document.createElement('p'), { className: 'muted', textContent: ui("正在调用 AI 生成批量建议，请稍候…") }));
          try {
            const preview = await callAPI('ai/batch-preview', {
              task: taskSel.value,
              articleIDs,
              grade: el('ai-grade')?.value || 'standard'
            });
            resultBox.replaceChildren();
            const meta = document.createElement('p');
            meta.className = 'muted';
            meta.textContent = ui("使用模型：") + preview.provider + ' / ' + preview.model
              + ' · ' + ui("生成 ") + (preview.items || []).length + ui(" 项")
              + ((preview.skipped || []).length ? ' · ' + ui("跳过 ") + preview.skipped.length + ui(" 项") : '');
            resultBox.append(meta);

            if ((preview.skipped || []).length) {
              const skipList = document.createElement('ul');
              skipList.className = 'writing-tool-list';
              const reasonText = r => ({
                'private-cloud-blocked': ui("私密文章禁止发往云端模型"),
                'empty-body': ui("正文为空"),
                'not-found': ui("文章不存在"),
                'ai-error': ui("AI 请求失败")
              }[r] || r);
              for (const s of preview.skipped) {
                const li = document.createElement('li');
                li.className = 'writing-tool-row';
                li.textContent = (s.title || s.id) + ' — ' + reasonText(s.reason) + (s.error ? '：' + s.error : '');
                skipList.append(li);
              }
              resultBox.append(skipList);
            }

            const items = preview.items || [];
            if (!items.length) {
              const none = document.createElement('p');
              none.className = 'muted';
              none.textContent = ui("没有可应用的修改建议。");
              resultBox.append(none);
              return;
            }

            if (preview.mode === 'review') {
              const reviewList = document.createElement('div');
              reviewList.className = 'writing-tool-list';
              reviewList.style.maxHeight = '320px';
              reviewList.style.overflow = 'auto';
              for (const item of items) {
                const card = document.createElement('div');
                card.className = 'writing-tool-row';
                card.style.flexDirection = 'column';
                card.style.alignItems = 'stretch';
                card.style.gap = '6px';
                const head = document.createElement('div');
                head.style.display = 'flex';
                head.style.justifyContent = 'space-between';
                head.style.alignItems = 'center';
                head.style.gap = '8px';
                const strong = document.createElement('strong');
                strong.textContent = item.title;
                const actions = document.createElement('div');
                actions.className = 'area-actions';
                const openBtn = document.createElement('button');
                openBtn.type = 'button';
                openBtn.textContent = ui("打开文章");
                openBtn.onclick = () => {
                  dlg.close();
                  window.workbenchBridge?.openDraftById?.(item.id);
                };
                const copyBtn = document.createElement('button');
                copyBtn.type = 'button';
                copyBtn.textContent = ui("复制报告");
                copyBtn.onclick = () => {
                  navigator.clipboard?.writeText('## ' + item.title + '\n\n' + (item.reviewMarkdown || ''))
                    .then(() => renderStatus(ui("已复制审查报告。")), () => renderStatus(ui("无法写入剪贴板。")));
                };
                actions.append(openBtn, copyBtn);
                head.append(strong, actions);
                card.append(head);
                const bodyWrap = document.createElement('div');
                bodyWrap.className = 'prose';
                if (typeof window.workbenchBridge?.renderMarkdown === 'function' && typeof window.workbenchBridge?.safePreview === 'function') {
                  bodyWrap.replaceChildren(window.workbenchBridge.safePreview(window.workbenchBridge.renderMarkdown(item.reviewMarkdown || '')));
                } else {
                  const pre = document.createElement('pre');
                  pre.style.whiteSpace = 'pre-wrap';
                  pre.textContent = item.reviewMarkdown || '';
                  bodyWrap.append(pre);
                }
                card.append(bodyWrap);
                reviewList.append(card);
              }
              const copyAllBtn = document.createElement('button');
              copyAllBtn.type = 'button';
              copyAllBtn.textContent = ui("复制全部审查报告");
              copyAllBtn.onclick = () => {
                const combined = items.map(it => '## ' + it.title + '\n\n' + (it.reviewMarkdown || '')).join('\n\n---\n\n');
                navigator.clipboard?.writeText(combined)
                  .then(() => renderStatus(ui("已复制全部审查报告。")), () => renderStatus(ui("无法写入剪贴板。")));
              };
              resultBox.append(reviewList, copyAllBtn);
              return;
            }

            const applyChecks = [];
            const previewList = document.createElement('div');
            previewList.className = 'writing-tool-list';
            previewList.style.maxHeight = '260px';
            previewList.style.overflow = 'auto';
            for (const item of items) {
              const card = document.createElement('div');
              card.className = 'writing-tool-row';
              card.style.flexDirection = 'column';
              card.style.alignItems = 'stretch';
              card.style.gap = '4px';
              const head = document.createElement('label');
              head.style.display = 'flex';
              head.style.alignItems = 'center';
              head.style.gap = '6px';
              const chk = document.createElement('input');
              chk.type = 'checkbox';
              chk.checked = Boolean(item.changed);
              chk.disabled = !item.changed;
              applyChecks.push({ chk, item });
              const strong = document.createElement('strong');
              strong.textContent = item.title;
              head.append(chk, strong);
              card.append(head);
              if (item.summaryChanged) {
                const p = document.createElement('div');
                p.className = 'muted';
                p.textContent = ui("摘要：") + (item.currentSummary || ui("（空）")) + ' → ' + item.proposedSummary;
                card.append(p);
              }
              if (item.tagsChanged) {
                const p = document.createElement('div');
                p.className = 'muted';
                p.textContent = ui("标签：") + ((item.currentTags || []).join(', ') || ui("（空）")) + ' → ' + (item.proposedTags || []).join(', ');
                card.append(p);
              }
              if (!item.changed) {
                const p = document.createElement('div');
                p.className = 'muted';
                p.textContent = ui("无变化");
                card.append(p);
              }
              previewList.append(card);
            }
            resultBox.append(previewList);

            const applyBtn = document.createElement('button');
            applyBtn.type = 'button';
            applyBtn.className = 'primary';
            applyBtn.textContent = ui("确认应用所选修改");
            applyBtn.onclick = async () => {
              const chosen = applyChecks.filter(x => x.chk.checked).map(({ item }) => ({
                id: item.id,
                version: item.version,
                ...(item.summaryChanged ? { summary: item.proposedSummary } : {}),
                ...(item.tagsChanged ? { tags: item.proposedTags } : {})
              }));
              if (!chosen.length) {
                renderStatus(ui("未勾选任何可应用的修改。"));
                return;
              }
              applyBtn.disabled = true;
              try {
                const applied = await callAPI('ai/batch-apply', { confirmed: true, items: chosen });
                const updatedIDs = (applied.updated || []).map(u => u.id);
                if (typeof window.workbenchBridge?.refreshDrafts === 'function') {
                  await window.workbenchBridge.refreshDrafts(updatedIDs);
                }
                const msg = ui("AI 批量维护完成：已更新 ") + (applied.updated || []).length + ui(" 篇")
                  + ((applied.skipped || []).length ? ui("，跳过 ") + applied.skipped.length + ui(" 篇") : '') + '。';
                renderStatus(msg);
                dlg.close();
              } catch (err) {
                applyBtn.disabled = false;
                renderStatus(err.message);
              }
            };
            resultBox.append(applyBtn);
          } catch (err) {
            resultBox.replaceChildren(Object.assign(document.createElement('p'), { className: 'muted', textContent: err.message }));
          } finally {
            runBtn.disabled = false;
          }
        };

        dlg.append(hint, toolbar, listBox, resultBox);
        dlg.showModal();
      } catch (err) { renderStatus(err.message); }
    };

    const structLabel = document.createElement('label');
    structLabel.className = 'inline-check';
    const structCheck = document.createElement('input');
    structCheck.type = 'checkbox';
    structCheck.id = 'ai-structured-proposal';
    structLabel.append(structCheck, document.createTextNode(' ' + ui("结构化改写")));

    bar.append(styleBtn, promptBtn, usageBtn, testBtn, batchBtn, imgBtn, structLabel, fileInput);
    statusEl.after(bar);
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
    readDraftContext,
    renderProposal,
    onDraftChanged,
    onSSEEvent,
    getState: () => ({ status: statusState, busy, hasProposal: Boolean(currentProposal) })
  };
})();
