'use strict';

(() => {
  // Match the field shortcuts understood by the Mac workspace. A search
  // without a field keeps the original literal phrase (including spaces).
  function articleSearch(query, sourceOnly = false) {
    const core = typeof window === 'undefined' ? require('./workbench-core.js') : window.RepoPressCore;
    const fields = sourceOnly ? { body:'body' } : { category:'categories', tag:'tags', body:'body' };
    const terms = [];
    let fieldQuery = false, word = '', closing = '', literal = false;
    function finish() {
      if (!word) return;
      const excluded = !literal && /^-[^-]/u.test(word);
      const raw = excluded ? word.slice(1) : word;
      const key = !literal && /^(category|tag|body):/iu.exec(raw);
      const field = key && fields[key[1].toLowerCase()];
      if (field) fieldQuery = true;
      const text = field ? raw.slice(key[0].length).trim() : raw;
      if (text) terms.push({field, excluded, pattern:core.literalPattern(text)});
      word = '';
    }
    for (const ch of query.includes(':') ? query : '') {
      if (closing) {
        if (ch === closing) closing = '';
        else word += ch;
      } else if (ch === '"' || ch === '“') {
        if (!word) literal = true;
        closing = ch === '"' ? '"' : '”';
      } else if (/\s/u.test(ch)) {
        finish();
        literal = false;
      } else word += ch;
    }
    finish();
    const plain = fieldQuery ? null : core.literalPattern(query);
    const criteria = plain ? [{pattern:plain}] : terms;
    function match(doc) {
      if (!criteria.length) return null;
      const values = sourceOnly ? {title:doc.title, body:doc.body} : {
        title:doc.title, summary:doc.summary, tags:doc.tags, categories:doc.categories, slug:doc.slug, body:doc.body
      };
      function find({field, pattern}) {
        for (const name of field ? [field] : Object.keys(values)) {
          const value = values[name];
          if (!value?.length) continue;
          const text = Array.isArray(value) ? value.join(' · ') : value;
          // Match individual tags, but keep UTF-16 offsets in the joined display string.
          let offset = 0;
          for (const part of field && Array.isArray(value) ? value : [text]) {
            pattern.lastIndex = 0;
            const result = pattern.exec(part);
            if (result) {
              const start = offset + result.index;
              return {field:name, match:result[0], start,
                snippet:text.slice(Math.max(0, start - 45), start + result[0].length + 65)};
            }
            offset += part.length + ' · '.length;
          }
        }
        return null;
      }
      let hit;
      for (const term of criteria) {
        const found = find(term);
        if (term.excluded ? found : !found) return null;
        if (found && (!hit || found.field === 'body')) hit = found;
      }
      return hit || {field:'title', match:'', start:0, snippet:(doc.title || '').slice(0, 80)};
    }
    function matchCopy(original, copy) {
      if (!copy) return original;
      return plain ? core.hitForCopy(original, copy, plain) : match(copy);
    }
    return {match, matchCopy};
  }

  function appendSearchPrefix(query, prefix) {
    const previous = query.trim().replace(/(?:^|\s)-?(?:category|tag|body):$/iu, '').trimEnd();
    return previous ? previous + ' ' + prefix : prefix;
  }

  function editorHint(ui, completions, library, images) {
    const hints = [ui('输入 / 插入块')];
    if (completions) hints.push(ui('[[ 关联文章'));
    if (completions && library) hints.push(ui('@ 引用资料库'));
    if (images) hints.push(ui('拖入或粘贴图片'));
    return hints.join(' · ');
  }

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
      if (value !== null && globalThis.window?.RepoPressPairingFence?.active() === false) return false;
      if (value === null) localStorage.removeItem(key);
      else localStorage.setItem(key, JSON.stringify(value));
      return true;
    } catch { return false; }
  }

  // Keep replaceable, clean downloads in their own key. Automatic refresh,
  // retention and opt-out never write to the user's manual/edited shelf.
  function recentArticles(ctx, key) {
    const limits = [3, 5, 10, 20];
    const trusted = () => !ctx.sourceOnly && !!ctx.scope() && ctx.rememberedDevice();
    const storage = () => key('offline.auto');
    // A missing key is an empty shelf. Unreadable existing data must never
    // be treated as an empty shelf and overwritten by a new edit.
    const manual = () => window.RepoPressOffline.readShelf(key('offline'));
    const empty = { limit:0, items:[] };
    function current() {
      const data = trusted() && read(storage(), null);
      if (!limits.includes(data?.limit) || !Array.isArray(data.items)) return empty;
      return { limit:data.limit, items:data.items.filter(item =>
        item && typeof item.id === 'string' && typeof item.version === 'string' &&
        typeof item.title === 'string' && typeof item.text === 'string').slice(0, data.limit) };
    }

    function store(limit, items) {
      return trusted() && write(storage(), limit ? { limit, items:items.slice(0, limit) } : null);
    }

    function sync(reason, choice) {
      if (!trusted()) return false;
      const prior = current();
      const limit = choice ?? prior.limit;
      if (choice === 0) return store(0, []);
      if (!limits.includes(limit)) return 'unchanged';
      const state = ctx.state(), doc = state.current;
      const rows = reason === 'list' ? new Map(state.rows.map(row => [row.id, row])) : null;
      const pinned = manual();
      const visible = row => row?.isPrivate === false && !row.localDraft && !row.isLocalDraft && !row.sourceOnly;
      // Both hosts return all readable site articles, even with a review
      // filter. A missing row may now be private or no longer accessible.
      const kept = prior.items.filter(item => (!pinned || !Object.hasOwn(pinned, item.id)) &&
        (!rows || visible(rows.get(item.id))) && (doc?.id !== item.id || visible(doc)));
      const removed = kept.length !== prior.items.length;
      const row = doc && !rows && state.rows.find(item => item.id === doc.id);
      const clean = ['open','save','enable'].includes(reason) && state.writing && state.online &&
        pinned && navigator.onLine && !state.dirty && !state.conflict && ctx.cleanArticle() &&
        visible(doc) && visible(row) && doc.isLocalDraft === false && !doc.filePending &&
        doc.id && doc.version && typeof doc.body === 'string' && typeof doc.title === 'string' &&
        (!row.version || row.version === doc.version) && !ctx.readStash(doc.id) && !Object.hasOwn(pinned, doc.id);
      if (clean && (kept[0]?.id !== doc.id || kept[0].version !== doc.version)) {
        const copy = { id:doc.id, title:doc.title, version:doc.version, text:doc.body };
        const next = [copy, ...kept.filter(item => item.id !== doc.id)];
        if (store(limit, next)) return true;
        // If the browser is short on space, prefer the newest articles.
        // Only a successful atomic replacement can evict an older copy.
        let low = 1, high = Math.min(next.length, limit) - 1;
        while (low <= high) {
          const count = Math.floor((low + high) / 2);
          if (store(limit, next.slice(0, count))) low = count + 1;
          else high = count - 1;
        }
        if (low > 1) return 'limited';
        // Never keep a now-inaccessible article just because a new one
        // exceeds quota. Other usable copies can stay on this browser.
        if (removed || choice !== undefined) {
          const updated = store(limit, kept);
          if (removed && !updated) write(storage(), null);
        }
        return false;
      }
      if (!removed && limit === prior.limit) return pinned ? 'unchanged' : false;
      if (store(limit, kept)) return !!pinned;
      if (removed) write(storage(), null);
      return false;
    }

    function remove(item) {
      const { limit, items } = current();
      const copy = items.find(entry => entry.id === item.id);
      if (!copy) return true;
      if (copy.version !== item.version || copy.text !== item.text) return false;
      return store(limit, items.filter(entry => entry !== copy));
    }

    function forgetDevice(remembered) {
      if (!remembered || ctx.sourceOnly) return;
      try {
        // A revoked credential can be refused before the very first list.
        // In that case no device ID is available for this browser origin.
        const device = readDevice(ctx.scope());
        const prefix = 'repopress.studio.offline.auto.';
        for (const name of Object.keys(localStorage)) {
          if (name.startsWith(prefix) && (!device || readDevice(name.slice(prefix.length)) === device)) {
            localStorage.removeItem(name);
          }
        }
      } catch { /* Browser storage may be disabled. */ }
    }

    function readDevice(scope) {
      try { return JSON.parse(scope)?.[2]; } catch { return null; }
    }

    return { limits, trusted, manual, current, sync, remove, forgetDevice };
  }

  // A completed request must never drop a newer edit made while it was in flight.
  function withoutSent(items, sent) {
    const i = items.findIndex(item => JSON.stringify(item) === JSON.stringify(sent));
    return i < 0 ? items : items.slice(0, i).concat(items.slice(i + 1));
  }

  function captureQueue(ctx) {
    const { api, ui, notice, scope } = ctx;
    const prefix = 'repopress.offlineCaptureQueue.', key = () => prefix + scope();
    const fence = () => globalThis.window?.RepoPressPairingFence;
    const active = () => fence()?.active() !== false;
    const entries = k => {
      try {
        const raw = localStorage.getItem(k), rows = raw == null ? [] : JSON.parse(raw);
        return Array.isArray(rows) && rows.every(row => row && typeof row === 'object' && !Array.isArray(row)) ? rows : null;
      } catch { return null; }
    };
    const newID = () => crypto.randomUUID?.() || (crypto.getRandomValues
      ? Array.from(crypto.getRandomValues(new Uint32Array(4))).join('-') : String(Math.random()));
    const same = (a, b) => ['mode', 'title', 'body', 'url', 'folderID', 'tags'].every(
      field => JSON.stringify(a[field]) === JSON.stringify(b[field]));
    const prepare = (item, prior) => ({ ...item, operationID: item.operationID || item.uid ||
      (prior && same(item, prior) ? prior.operationID : newID()) });
    // Legacy rows already have a uid. For older rows without one, derive a
    // stable migration key even if two tabs read the same old list at once.
    function upgrade(row, index, source) {
      if (row.operationID || row.uid) return prepare(row);
      let hash = 0;
      for (const ch of source + JSON.stringify(row)) hash = (Math.imul(hash, 31) + ch.codePointAt(0)) >>> 0;
      return { ...row, operationID: 'legacy-' + hash + '-' + index };
    }
    function enqueue(item) {
      if (!active() || !scope()) return false;
      const rows = entries(key()), request = prepare(item);
      if (!rows) return false;
      const prior = rows.find(row => (row.operationID || row.uid) === request.operationID);
      if (prior) return same(prior, request);
      if (rows.length >= 20) return false;
      return write(key(), [...rows, { ...request, savedAt: item.savedAt ?? Date.now(), uid: item.uid || request.operationID }]);
    }
    function recover(source, row) {
      const target = key();
      const owned = () => active() && key() === target && typeof source === 'string' &&
        globalThis.window?.RepoPressOffline?.source?.(ctx, source)?.type === 'note';
      if (!owned()) return false;
      const rows = entries(source);
      if (!rows) return false;
      const index = rows.findIndex(entry => JSON.stringify(entry) === JSON.stringify(row));
      if (index < 0) return false;
      // Assign every row its original position before removing any. Even two
      // identical captures without legacy UIDs must remain separate notes.
      const batch = rows.map((entry, i) => upgrade(entry, i, source));
      const [item] = batch.splice(index, 1);
      if (!enqueue(item) || !owned() || JSON.stringify(entries(source)) !== JSON.stringify(rows)) return false;
      if (!entries(target)?.some(entry => (entry.operationID || entry.uid) === item.operationID && same(entry, item))) return false;
      return owned() && write(source, batch.length ? batch : null);
    }
    function create(item) {
      const clip = item.mode === 'clip' && item.url;
      return api('library/create', {
        operationID: item.operationID, title: item.title || (clip ? item.url : ''),
        folderID: item.folderID || null, tags: item.tags || [],
        body: clip ? [item.body, item.url].filter(Boolean).join('\n\n') : item.body || ''
      });
    }
    let syncing = false;
    async function flush() {
      const k = key(), session = ctx.session(), current = fence()?.capture() ?? (() => true);
      const valid = () => current() && session === ctx.session() && key() === k;
      if (!ctx.nas || !session || !scope() || !navigator.onLine || syncing || !valid()) return;
      syncing = true;
      let synced = 0, rejected = false;
      try {
        const rows = entries(k);
        if (!rows) return;
        const batch = rows.map((row, i) => upgrade(row, i, k));
        if (rows.some(row => !row.operationID) && (!valid() || !write(k, batch))) return;
        for (const item of batch) {
          if (!valid()) return;
          try {
            const folderID = item.folderID || null, tags = item.tags || [];
            const clip = item.mode === 'clip' && item.url;
            const preview = clip ? await api('library/import-preview', { kind:'webpage', url:item.url, folderID }) : null;
            if (!valid()) return;
            if (preview?.ticket) await api('library/import-confirm', { ticket:preview.ticket, folderID, tags, confirmed:true });
            else await create(item);
            if (!valid()) return;
            const latest = entries(k);
            if (!latest) return;
            const remaining = withoutSent(latest, item);
            if (remaining === latest) continue;
            if (!write(k, remaining.length ? remaining : null)) {
              notice(ui('已提交，但无法更新本机队列，请先核对资料库。'), true);
              return;
            }
            synced++;
          } catch (error) {
            if (error?.status === 409 || error?.status === 410) rejected = true;
          }
        }
        if (valid() && rejected) notice(ui('部分离线收集未能同步，已保留本机副本。请核对资料库。'), true);
        else if (valid() && synced) notice(ui('已同步离线收集的 ') + synced + ui(' 条资料。'));
      } finally { syncing = false; }
    }
    return { prepare, create, enqueue, recover, flush, list: () => active() && scope() ? entries(key()) || [] : [] };
  }

  function connect(ctx) {
    const { $, ui, modal, notice, api } = ctx;
    const search = $('search'), tokens = $('article-query-tokens');
    // Keep the group available while tabbing between the field and its buttons.
    const inSearch = target => target === search || tokens.contains(target);
    const filters = search.closest('.list-filters');
    // A blur on mousedown must not move the tapped result out from under the pointer.
    let pressingList = false;
    const showTokens = target => {
      if (inSearch(target)) tokens.hidden = false;
      else if (!pressingList) tokens.hidden = true;
    };
    const endPress = () => {
      if (!pressingList) return;
      pressingList = false;
      // Let the click finish even in a WebView with no scheduled paint.
      setTimeout(() => showTokens(document.activeElement), 0);
    };
    filters.closest('.library').addEventListener('mousedown', () => { pressingList = !tokens.hidden; }, true);
    window.addEventListener('mouseup', endPress, true);
    window.addEventListener('blur', endPress);
    filters.addEventListener('focusin', event => showTokens(event.target));
    filters.addEventListener('focusout', event => showTokens(event.relatedTarget));
    for (const chip of tokens.querySelectorAll('button')) {
      chip.hidden = ctx.sourceOnly && chip.dataset.prefix !== 'body:';
      // Cancelling pointerdown also suppresses the click from a tap in WebKit.
      chip.addEventListener('mousedown', event => {
        if (document.activeElement === search) event.preventDefault();
      });
      chip.onclick = () => {
        search.value = appendSearchPrefix(search.value, chip.dataset.prefix);
        search.focus({preventScroll:true});
        search.setSelectionRange(search.value.length, search.value.length);
        search.dispatchEvent(new Event('input', {bubbles:true}));
      };
    }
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
      const session = ctx.session(), scope = ctx.scope();
      const paired = window.RepoPressPairingFence?.capture() ?? (() => true);
      const valid = () => paired() && session && session === ctx.session() && scope === ctx.scope();
      panel.hidden = !valid();
      if (panel.hidden) return;
      const reader = window.RepoPressAreas.offlineReader;
      const state = ctx.state();
      const queue = capture.list(), pending = reader.pendingReadingStates();
      const copies = state.rows.filter(r => ctx.readStash(r.id) || (state.current?.id === r.id && (state.dirty || state.conflict)));
      const offline = window.RepoPressOffline.pending(ctx, copies);
      const count = queue.length + pending.length + offline.count;
      panel.append(node('strong', ui('本机待同步') + ' · ' + count));
      const open = (id, review) => {
        if (!valid()) return;
        $('taskCenterBtn').click();
        void ctx.open(id, review);
      };
      for (const row of copies) {
        const action = state.current?.id === row.id && state.conflict ? ui('处理冲突') : ui('核对离线修改');
        panel.append(button(action + ' · ' + row.title, () => open(row.id, true)));
      }
      if (offline.edits || offline.unreadable) {
        const label = offline.unreadable ? ui('无法读取本机副本，请先复制当前正文。') : ui('核对离线书架') + ' · ' + offline.edits;
        panel.append(button(label, () => {
          if (!valid()) return;
          $('taskCenterBtn').click();
          window.workbenchStudio?.offline();
        }));
      }
      window.RepoPressOffline.addRecovery(ctx, panel, capture, showPending);
      if (queue.length) {
        panel.append(button(ui('重试离线收集') + ' · ' + queue.length, async e => {
          if (!valid()) return;
          e.currentTarget.disabled = true;
          await capture.flush();
          if (valid()) showPending();
        }));
        for (const entry of queue) {
          panel.append(button(entry.title || entry.url || ui('离线收集'), () => {
            if (!valid()) return;
            const dlg = modal('capture-copy', ui('离线收集'));
            const body = node('textarea');
            body.value = [entry.title, entry.body, entry.url].filter(Boolean).join('\n\n');
            body.readOnly = true;
            dlg.append(body); dlg.showModal();
          }));
        }
      }
      if (pending.length) panel.append(button(ui('重试阅读状态') + ' · ' + pending.length, async e => {
        if (!valid()) return;
        e.currentTarget.disabled = true;
        try {
          const res = await reader.flushReadingStates(patch => {
            if (!valid()) throw new Error();
            return api('reading/state', patch);
          });
          if (valid() && res.remaining) notice(ui('仍有未同步的阅读状态。'), true);
        } finally { if (valid()) showPending(); }
      }));
      if (ctx.nas && entriesFromEarlierVersion()) {
        panel.append(button(ui('查看旧版未同步收集'), () => {
          if (!valid()) return;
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
      for (const id of ['capture-copy','old-captures','site-identity','offline-recovery']) $(id)?.close();
    });
    function updateEditorHint(full) {
      const hint = editorHint(ui, full && ctx.cap('completions'), !$('library-nav').hidden, full && ctx.cap('mediaUpload'));
      if ($('body').placeholder !== hint) $('body').placeholder = hint;
    }
    return { capture, showPending, updateEditorHint };
  }

  function renderCard(button, {item, local, siteDraft, hit, summary, date, origin}, fieldLabels, ui) {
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
      if (date) {
        const timeSpan = document.createElement('span');
        timeSpan.className = 'draft-card-time';
        timeSpan.textContent = date;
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
      if (origin) button.append(node('small', origin, 'draft-origin'));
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

  const exported = { articleSearch, appendSearchPrefix, editorHint, field, renderCard, repeatedTitles,
    connect, visibleRow, followRow, node, button, gitLabel, showGitState, read, write, recentArticles, withoutSent, captureQueue };
  if (typeof window !== 'undefined') window.RepoPressFlow = exported;
  if (typeof module !== 'undefined') module.exports = exported;
})();
