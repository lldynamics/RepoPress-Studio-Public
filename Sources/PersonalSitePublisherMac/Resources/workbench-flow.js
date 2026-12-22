'use strict';

(() => {
  function visibleRow(list) {
    const row = list.querySelector('[aria-current="page"]');
    if (!row || !list.clientHeight) return false;
    const a = list.getBoundingClientRect(), b = row.getBoundingClientRect();
    return b.bottom > a.top && b.top < a.bottom;
  }

  function followRow(list) {
    const row = list.querySelector('[aria-current="page"]');
    if (!row || !list.clientHeight) return;
    const a = list.getBoundingClientRect(), b = row.getBoundingClientRect();
    // Only scroll the article list. Never move the document or steal the caret.
    if (b.top < a.top) list.scrollTop += b.top - a.top;
    else if (b.bottom > a.bottom) list.scrollTop += b.bottom - a.bottom;
  }

  function gitLabel(state, ui) {
    if (state === 'noRepository') return ui('Git 发布不可用 · 仓库未初始化');
    if (state === 'disabled') return ui('Git 发布不可用 · 服务端未允许推送');
    if (state === 'configured') return ui('已配置 Git 推送 · 发布前请检查具体文章');
    return '';
  }

  function showGitState(el, state, ui) {
    const label = gitLabel(state, ui);
    if (label) el.append(node('p', label, 'git-readiness'));
  }

  function node(tag, text, cls) {
    const el = document.createElement(tag);
    if (text) el.textContent = text;
    if (cls) el.className = cls;
    return el;
  }

  function field(label, input) {
    const item = node('label', label);
    item.append(input);
    return item;
  }

  function button(label, action, cls) {
    const el = node('button', label, cls);
    el.type = 'button';
    el.onclick = action;
    return el;
  }

  function read(key, fallback) {
    try { return JSON.parse(localStorage.getItem(key) || 'null') ?? fallback; }
    catch { return fallback; }
  }

  function write(key, value) {
    try {
      if (value === null) localStorage.removeItem(key);
      else localStorage.setItem(key, JSON.stringify(value));
      return true;
    } catch { return false; }
  }

  // A completed request must never drop a newer edit made while it was in flight.
  function withoutSent(items, sent) {
    const i = items.findIndex(item => JSON.stringify(item) === JSON.stringify(sent));
    return i < 0 ? items : items.slice(0, i).concat(items.slice(i + 1));
  }

  function captureQueue(ctx) {
    const { api, ui, notice, scope } = ctx;
    const key = () => 'repopress.offlineCaptureQueue.' + scope();
    const entries = k => {
      const rows = read(k, []);
      return Array.isArray(rows) ? rows : [];
    };
    let syncing = false;
    function enqueue(item) {
      const rows = entries(key());
      if (!scope() || rows.length >= 20) return false;
      return write(key(), [...rows, { ...item, savedAt: Date.now(), uid: crypto.randomUUID?.() || String(Math.random()) }]);
    }
    async function flush() {
      const k = key(), session = ctx.session();
      if (!ctx.nas || !session || !scope() || !navigator.onLine || syncing) return;
      const valid = () => session === ctx.session() && key() === k;
      syncing = true;
      let synced = 0;
      try {
        for (const item of entries(k)) {
          if (!valid()) return;
          try {
            const folderID = item.folderID || null, tags = item.tags || [];
            const clip = item.mode === 'clip' && item.url;
            const preview = clip ? await api('library/import-preview', { kind:'webpage', url:item.url, folderID }) : null;
            if (!valid()) return;
            if (preview?.ticket) await api('library/import-confirm', { ticket:preview.ticket, folderID, tags, confirmed:true });
            else await api('library/create', {
              title:item.title || (clip ? item.url : ''), folderID, tags,
              body:clip ? [item.body, item.url].filter(Boolean).join('\n\n') : item.body || ''
            });
            const remaining = withoutSent(entries(k), item);
            if (!write(k, remaining.length ? remaining : null)) {
              notice(ui('已提交，但无法更新本机队列，请先核对资料库。'), true);
              return;
            }
            synced++;
          } catch { /* Keep both temporary failures and rejected items for review. */ }
        }
        if (valid() && synced) notice(ui('已同步离线收集的 ') + synced + ui(' 条资料。'));
      } finally { syncing = false; }
    }
    return { enqueue, flush, list: () => entries(key()) };
  }

  function connect(ctx) {
    const { $, ui, modal, notice, api } = ctx;
    const capture = captureQueue(ctx);
    const panel = $('sync-center');
    const host = document.querySelector('.site-context');
    const details = () => {
      const dlg = modal('site-identity', $('site-name').textContent);
      dlg.append(node('p', $('connection').textContent), node('p', location.host));
      dlg.showModal();
    };
    host.onclick = details;
    host.onkeydown = e => {
      if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); details(); }
    };

    function showPending() {
      panel.replaceChildren();
      panel.hidden = !ctx.session();
      if (panel.hidden) return;
      const reader = window.RepoPressAreas.offlineReader;
      const state = ctx.state();
      const queue = capture.list(), pending = reader.pendingReadingStates();
      const copies = state.rows.filter(r => ctx.readStash(r.id) || (state.current?.id === r.id && (state.dirty || state.conflict)));
      const count = queue.length + pending.length + copies.length;
      panel.append(node('strong', ui('本机待同步') + ' · ' + count));
      const open = (id, review) => {
        $('taskCenterBtn').click();
        void ctx.open(id, review);
      };
      for (const row of copies) {
        const action = state.current?.id === row.id && state.conflict ? ui('处理冲突') : ui('核对离线修改');
        panel.append(button(action + ' · ' + row.title, () => open(row.id, true)));
      }
      if (queue.length) {
        panel.append(button(ui('重试离线收集') + ' · ' + queue.length, async e => {
          e.currentTarget.disabled = true;
          await capture.flush();
          showPending();
        }));
        for (const entry of queue) {
          panel.append(button(entry.title || entry.url || ui('离线收集'), () => {
            const dlg = modal('capture-copy', ui('离线收集'));
            const body = node('textarea');
            body.value = [entry.title, entry.body, entry.url].filter(Boolean).join('\n\n');
            body.readOnly = true;
            dlg.append(body); dlg.showModal();
          }));
        }
      }
      if (pending.length) panel.append(button(ui('重试阅读状态') + ' · ' + pending.length, async e => {
        e.currentTarget.disabled = true;
        const session = ctx.session();
        try {
          const res = await reader.flushReadingStates(patch => {
            if (!session || session !== ctx.session()) throw new Error();
            return api('reading/state', patch);
          });
          if (session === ctx.session() && res.remaining) notice(ui('仍有未同步的阅读状态。'), true);
        } finally { showPending(); }
      }));
      if (ctx.nas && entriesFromEarlierVersion()) {
        panel.append(button(ui('查看旧版未同步收集'), () => {
          const dlg = modal('old-captures', ui('旧版收集未绑定站点，请核对后手动导入。'));
          const body = node('textarea');
          body.readOnly = true;
          body.value = JSON.stringify(read('repopress.offlineCaptureQueue', []), null, 2);
          dlg.append(body); dlg.showModal();
        }));
      }
    }
    function entriesFromEarlierVersion() {
      return read('repopress.offlineCaptureQueue', []).length > 0;
    }
    window.addEventListener('workbench-disconnect', () => {
      panel.replaceChildren();
      for (const id of ['capture-copy','old-captures','site-identity']) $(id)?.close();
    });
    return { capture, showPending };
  }

  function renderCard(button, item, local, siteDraft, hit, summary, formatDate, fieldLabels, ui) {
      const isDirtyItem = Boolean(local);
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
        chip.textContent = siteDraft ? ui("网站草稿") : item.articleState === 'published' ? ui('已发布') :
          item.publicationStage === 'deployed' ? ui('部署已确认') : item.articleState === 'pushed' ? ui('已推送') :
          item.publicationStage === 'pendingChanges' ? ui('有更新待发布') :
          item.articleState === 'ready' ? ui('待发布') : ui("正式文章");
        meta.append(chip);
      }
      if (local?.isPrivate ?? item.isPrivate) {
        const badge = document.createElement('span');
        badge.className = 'draft-status-chip';
        badge.textContent = ui('私密文章');
        meta.append(badge);
      }
      const shortDate = formatDate(item.updatedAt || item.date);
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
  }

  function repeatedTitles(rows) {
    const seen = new Set(), repeated = new Set();
    for (const row of rows) {
      const title = (row.title || '').trim().normalize();
      if (seen.has(title)) repeated.add(title);
      seen.add(title);
    }
    return repeated;
  }

  const exported = { field, renderCard, repeatedTitles, connect, visibleRow, followRow, node, button, gitLabel, showGitState, read, write, withoutSent, captureQueue };
  if (typeof window !== 'undefined') window.RepoPressFlow = exported;
  if (typeof module !== 'undefined') module.exports = exported;
})();
