'use strict';

(() => {
  function node(tag, text, className) {
    const item = document.createElement(tag);
    if (text) item.textContent = text;
    if (className) item.className = className;
    return item;
  }

  function button(text, action, className) {
    const item = node('button', text, className);
    item.type = 'button';
    item.addEventListener('click', action);
    return item;
  }

  function field(label, input) {
    const item = node('label', label);
    item.append(input);
    return item;
  }

  let audioDock = null;
  let queue = [];
  let playing = null;
  function enqueueAudio(title,url,ui) {
    if (!/^https:\/\//i.test(url)) return;
    if (!audioDock) {
      const dock = node('aside','','podcast-player'), player = node('audio'), label = node('span');
      player.controls = true; player.preload = 'none';
      const advance = () => {
        playing = queue.shift();
        if (!playing) { dismiss(); return; }
        player.src = playing.url;
        label.textContent = playing.title;
        player.play().catch(()=>{});
      };
      const dismiss = () => {
        queue = []; playing = null; player.pause(); player.removeAttribute('src'); player.load();
        dock.remove(); audioDock = null;
        window.removeEventListener('workbench-disconnect',dismiss);
      };
      player.onended = advance;
      dock.append(label,player,button(ui('下一首'),advance),button(ui('关闭'),dismiss));
      document.body.append(dock); audioDock = {advance,label};
      window.addEventListener('workbench-disconnect',dismiss);
    }
    queue.push({title,url});
    if (!playing) audioDock.advance();
    else audioDock.label.textContent = playing.title + ' · ' + ui('待播') + ' ' + queue.length;
  }

  function escapeHTML(value) {
    return String(value)
      .replace(/&/g, '&amp;')
      .replace(/</g, '&lt;')
      .replace(/>/g, '&gt;')
      .replace(/"/g, '&quot;');
  }

  function inlineMarkdownHTML(text) {
    const codeTokens = [];
    let rendered = escapeHTML(text).replace(/`([^`]+)`/g, (_, code) => {
      const index = codeTokens.push('<code>' + code + '</code>') - 1;
      return '\u0000CODE' + index + '\u0000';
    });
    rendered = rendered
      .replace(/!\[([^\]]*)\]\(([^)\s]+)\)/g, (_, alt, src) => '<img alt="' + alt + '" src="' + src + '">')
      .replace(/\[([^\]]+)\]\(([^)\s]+)\)/g, (_, label, href) => '<a href="' + href + '">' + label + '</a>')
      .replace(/\*\*([^*]+)\*\*/g, '<strong>$1</strong>')
      .replace(/__([^_]+)__/g, '<strong>$1</strong>')
      .replace(/~~([^~]+)~~/g, '<del>$1</del>')
      .replace(/(^|[^*])\*([^*]+)\*(?!\*)/g, '$1<em>$2</em>')
      .replace(/(^|[^_])_([^_]+)_(?!_)/g, '$1<em>$2</em>');
    return rendered.replace(/\u0000CODE(\d+)\u0000/g, (_, index) => codeTokens[Number(index)]);
  }

  function markdownToHTML(markdown) {
    const lines = String(markdown || '').replace(/\r\n?/g, '\n').split('\n');
    const blocks = [];
    let index = 0;
    while (index < lines.length) {
      const line = lines[index];
      if (!line.trim()) { index++; continue; }
      const fence = /^```([^\n]*)$/.exec(line.trim());
      if (fence) {
        const codeLines = [];
        index++;
        while (index < lines.length && !/^```\s*$/.test(lines[index].trim())) {
          codeLines.push(lines[index]);
          index++;
        }
        if (index < lines.length) index++;
        blocks.push('<pre><code>' + escapeHTML(codeLines.join('\n')) + '</code></pre>');
        continue;
      }
      const heading = /^(#{1,6})\s+(.+?)\s*#*$/.exec(line);
      if (heading) {
        const level = heading[1].length;
        blocks.push('<h' + level + '>' + inlineMarkdownHTML(heading[2]) + '</h' + level + '>');
        index++;
        continue;
      }
      if (/^(?:[-*_]\s*){3,}$/.test(line.trim())) {
        blocks.push('<hr>');
        index++;
        continue;
      }
      if (/^>\s?/.test(line)) {
        const quoteLines = [];
        while (index < lines.length && /^>\s?/.test(lines[index])) {
          quoteLines.push(lines[index].replace(/^>\s?/, ''));
          index++;
        }
        blocks.push('<blockquote><p>' + quoteLines.map(inlineMarkdownHTML).join('<br>') + '</p></blockquote>');
        continue;
      }
      if (/^[-+*]\s+/.test(line)) {
        const items = [];
        while (index < lines.length && /^[-+*]\s+/.test(lines[index])) {
          const itemText = lines[index].replace(/^[-+*]\s+/, '');
          items.push('<li>' + inlineMarkdownHTML(itemText) + '</li>');
          index++;
        }
        blocks.push('<ul>' + items.join('') + '</ul>');
        continue;
      }
      if (/^\d+[.)]\s+/.test(line)) {
        const items = [];
        while (index < lines.length && /^\d+[.)]\s+/.test(lines[index])) {
          const itemText = lines[index].replace(/^\d+[.)]\s+/, '');
          items.push('<li>' + inlineMarkdownHTML(itemText) + '</li>');
          index++;
        }
        blocks.push('<ol>' + items.join('') + '</ol>');
        continue;
      }
      const paraLines = [];
      while (
        index < lines.length &&
        lines[index].trim() &&
        !/^(?:```|#{1,6}\s+|>\s?|[-+*]\s+|\d+[.)]\s+|(?:[-*_]\s*){3,}$)/.test(lines[index])
      ) {
        paraLines.push(lines[index]);
        index++;
      }
      blocks.push('<p>' + paraLines.map(inlineMarkdownHTML).join('<br>') + '</p>');
    }
    return blocks.join('');
  }

  function safeExternalLink(source, base) {
    try {
      const raw = source.getAttribute('href') || '';
      const url = base ? new URL(raw, base) : new URL(raw);
      if (!['http:', 'https:'].includes(url.protocol) || url.username || url.password) throw Error();
      const link = node('a', source.textContent || url.href);
      link.href = url.href;
      link.target = '_blank';
      link.rel = 'noopener noreferrer';
      return link;
    } catch {
      return node('span', source.textContent);
    }
  }

  function renderMarkdownSafe(markdown, target) {
    const html = typeof window.workbenchBridge?.renderMarkdown === 'function'
      ? window.workbenchBridge.renderMarkdown(markdown)
      : markdownToHTML(markdown);
    if (typeof window.workbenchBridge?.safePreview === 'function') {
      target.replaceChildren(window.workbenchBridge.safePreview(html));
      return;
    }
    if (window.RepoPressWriting?.safePreview) {
      target.replaceChildren(window.RepoPressWriting.safePreview(
        html,
        img => {
          const alt = img.getAttribute('alt') || '';
          return node('span', alt ? '[' + alt + ']' : '');
        },
        source => safeExternalLink(source)
      ));
      return;
    }
    target.replaceChildren(node('pre', markdown, 'area-reading-text'));
  }

  let activeSelection = null;
  document.addEventListener('selectionchange', () => {
    if (activeSelection?.element.isConnected) activeSelection.capture();
    else activeSelection = null;
  });

  function disclosureButton(label, className, target) {
    const toggle = button(label, () => {
      toggle.setAttribute('aria-expanded', String(toggle.getAttribute('aria-expanded') !== 'true'));
    }, className);
    toggle.setAttribute('aria-controls', target.id);
    toggle.setAttribute('aria-expanded', 'false');
    return toggle;
  }

  function reader(ctx, area) {
    const isLibrary = area === 'library';
    const toolbar = node('header', '', 'area-toolbar');
    const columns = node('div', '', 'area-columns');
    const list = node('section', '', 'area-list');
    const rows = node('div');
    const detail = node('section', '', 'area-detail');
    const listTitle = node('h2', isLibrary ? ui("资料") : ui("订阅文章"));
    const searchForm = node('form', '', 'area-actions');
    const search = node('input');
    const searchButton = node('button', ui("搜索"));
    const scope = node('select');
    const mode = node('select');
    const collection = node('select');
    const filters = node('details', '', 'library-filters');
    const libraryTools = node('details');
    const libraryActions = node('div', '', 'area-form');
    libraryTools.append(node('summary', ui("更多工具")), libraryActions);
    const filterSummary = node('summary', ui("筛选"));
    let readingFilterToggle;
    const author = node('select'), tag = node('select'), dateRange = node('select');
    const selectedDocuments = new Set();
    const batch = node('div', '', 'area-actions');
    const selectDocuments = button(ui("选择"), () => {
      selecting = !selecting;
      selectedDocuments.clear();
      updateBatch();
    });
    const moveSelected = button(ui("将所选资料移到回收站"), () => run(() => moveToTrash([...selectedDocuments])));
    let selecting = false;
    const tools = node('details');
    const controls = node('div', '', 'area-form');
    tools.append(node('summary', isLibrary ? ui("导入资料") : ui("管理订阅")), controls);
    const address = node('input');
    address.type = 'url';
    address.placeholder = 'https://…';
    controls.append(field(isLibrary ? ui("网页地址") : ui("RSS / Atom 地址"), address));
    const nav = node('div', '', 'area-actions');
    const previous = button(ui("上一页"), () => run(() => loadList(Math.max(0, offset - pageSize))));
    const next = button(ui("下一页"), () => run(() => loadList(offset + pageSize)));
    let query = '';
    let offset = 0;
    let pageSize = 0;
    let feedIDs = new Set();
    let current = null;
    let dirty = false;
    let busy = false;
    let noteEditor = null;

    search.type = 'search';
    search.maxLength = 250;
    search.placeholder = isLibrary ? ui("搜索标题、标签或摘要") : ui("搜索订阅文章");
    search.setAttribute('aria-label', search.placeholder);
    searchButton.type = 'submit';
    searchForm.append(search, searchButton);
    searchForm.addEventListener('submit', event => {
      event.preventDefault();
      query = search.value.trim();
      run(() => loadList(0));
    });
    toolbar.append(node('h1', isLibrary ? ui("资料库") : ui("阅读")), searchForm);
    if (isLibrary) {
      ctx.protectRecovery();
      ctx.beforeLeave(() => run(mayReplace));
      mode.append(new Option(ui("标题、标签或摘要"), 'metadata'), new Option(ui("全文与语义相关度"), 'related'));
      mode.setAttribute('aria-label', ui("搜索方式"));
      mode.addEventListener('change', () => { query = search.value.trim(); run(() => loadList(0)); });
      const options = node('div', '', 'area-form');
      filters.append(filterSummary, options);
      options.append(field(ui("搜索方式"), mode));
      toolbar.append(filters);
      scope.setAttribute('aria-label', ui("资料文件夹"));
      scope.onchange = () => run(() => loadList(0));
      options.append(field(ui("资料文件夹"), scope));
      collection.setAttribute('aria-label', ui("筛选智能集合"));
      collection.onchange = () => run(() => loadList(0));
      options.append(field(ui("筛选智能集合"), collection));
      libraryActions.append(button(ui("管理智能集合"), () => replace(manageCollections)));
      libraryActions.append(button(ui("资料回收站"), () => replace(showTrash)));
      batch.append(selectDocuments, moveSelected);
      updateBatch();
      const files = node('input');
      files.type = 'file';
      files.accept = '.pdf,.txt,.md';
      controls.append(button(ui("预览网页"), () => run(() => importPreview({url: address.value.trim()}))),
        field(ui("PDF、Markdown 或文本（最多 6 MiB）"), files));
      files.addEventListener('change', () => {
        const file = files.files[0];
        files.value = '';
        if (!file) return;
        run(async () => {
          if (file.size > 6 * 1024 * 1024) throw new Error(ui("文件超过 6 MiB。"));
          const data = await new Promise((resolve, reject) => {
            const reader = new FileReader();
            reader.onload = () => resolve(reader.result.split(',')[1]);
            reader.onerror = () => reject(new Error(ui("无法读取文件。")));
            reader.readAsDataURL(file);
          });
          await importPreview({name: file.name, data});
        });
      });
      toolbar.append(button(ui("新建笔记"), () => replace(showNewNote)));
    } else {
      scope.setAttribute('aria-label', ui("订阅与阅读筛选"));
      scope.addEventListener('change', () => run(() => loadList(0)));
      const options = node('div', '', 'reading-filter-options');
      options.id = 'reading-filter-options';
      readingFilterToggle = disclosureButton(ui("筛选"), 'reading-filter-toggle', options);
      toolbar.append(readingFilterToggle, options);
      options.append(scope);
      author.setAttribute('aria-label', ui("作者"));
      tag.setAttribute('aria-label', ui("标签"));
      dateRange.setAttribute('aria-label', ui("日期"));
      dateRange.append(new Option(ui("不限日期"), 'all'), new Option(ui("今天"), 'today'),
        new Option(ui("近 7 天"), 'lastSevenDays'), new Option(ui("近 30 天"), 'lastThirtyDays'));
      for (const control of [author, tag, dateRange]) control.onchange = () => run(() => loadList(0));
      options.append(author, tag, dateRange, button(ui("清除筛选"), () => run(async () => {
        query = search.value = author.value = tag.value = '';
        dateRange.value = 'all';
        await loadList(0);
      })));
      const opml = node('input'); opml.type = 'file'; opml.accept = '.opml,.xml';
      opml.onchange = () => run(async () => {
        const file = opml.files[0]; opml.value = '';
        if (!file || !window.confirm(ui('导入这些订阅？'))) return;
        if (file.size > 262144) throw Error(ui('OPML 文件超过 256 KiB。'));
        await call('opml-import',{xml:await file.text(),confirmed:true}); await loadList(0);
      });
      controls.append(field(ui('导入 OPML'),opml),button(ui('导出 OPML'),() => run(async () => {
        const {xml} = await call('opml-export');
        const link = node('a'); link.href = URL.createObjectURL(new Blob([xml],{type:'application/xml'}));
        link.download = 'subscriptions.opml'; link.click(); setTimeout(()=>URL.revokeObjectURL(link.href),10000);
      })));
      const selectedFeed = () => {
        if (!feedIDs.has(scope.value)) throw new Error(ui("请先在筛选菜单选择具体订阅。"));
        return scope.value;
      };
      controls.append(button(ui("添加订阅"), () => run(async () => {
        const result = await call('feed-add', {url: address.value.trim()});
        await loadList(0);
        scope.value = result.id;
        await loadList(0);
        ctx.notice(ui("订阅已保存。点「刷新订阅」读取最新文章。"));
      })), button(ui("更改所选订阅地址"), () => run(async () => {
        const feedID = selectedFeed();
        if (!window.confirm(ui("更改「") + scope.selectedOptions[0].text + ui("」的地址？"))) return;
        await call('feed-update', {feedID, url: address.value.trim()});
        await loadList(0);
        ctx.notice(ui("已更新订阅地址。"));
      })), button(ui("移除所选订阅"), () => run(async () => {
        const feedID = selectedFeed();
        if (!window.confirm(ui("移除「") + scope.selectedOptions[0].text + ui("」及其本地文章、收藏和高亮？"))) return;
        await call('feed-remove', {feedID, confirmed: true});
        current = null;
        detail.replaceChildren();
        scope.value = 'all';
        await loadList(0);
        ctx.notice(ui("订阅已移除。"));
      })));
      toolbar.append(button(ui("刷新订阅"), () => run(async () => {
        const selected = feedIDs.has(scope.value);
        const result = await call('feed-refresh', selected ? {feedID: scope.value} : {});
        await loadList(0);
        ctx.notice(result.message);
      })));
    }
    if (isLibrary) { libraryActions.append(tools); toolbar.append(libraryTools); }
    else toolbar.append(tools);
    nav.append(previous, next);
    list.append(listTitle);
    if (isLibrary) list.append(batch);
    list.append(rows, nav);
    columns.append(list, detail);
    detail.setAttribute('aria-label', isLibrary ? ui("资料详情") : ui("文章正文"));
    detail.append(node('p', isLibrary ? ui("选择一条资料查看内容。") : ui("选择一篇订阅文章开始阅读。"), 'area-empty'));
    ctx.root.append(toolbar, columns);

    async function collectionOptions() {
      const data = await call('collections');
      const previousFolder = scope.value;
      scope.replaceChildren(new Option(ui("全部资料"), 'all'), new Option(ui("未分类"), 'unfiled'),
        ...data.folders.map(folder => new Option(folder.name, folder.id)));
      if ([...scope.options].some(option => option.value === previousFolder)) scope.value = previousFolder;
      const previous = collection.value;
      collection.replaceChildren(new Option(ui("全部资料"), ''), ...data.collections.map(c => new Option(c.name, c.id)));
      if (data.collections.some(c => c.id === previous)) collection.value = previous;
      return data;
    }
    function updateBatch() {
      selectDocuments.setAttribute('aria-pressed', String(selecting));
      selectDocuments.textContent = selecting ? ui("完成") : ui("选择");
      moveSelected.hidden = !selecting;
      moveSelected.disabled = !selectedDocuments.size;
      for (const check of rows.querySelectorAll('input[type=checkbox]')) {
        check.hidden = !selecting;
        check.checked = selectedDocuments.has(check.value);
      }
    }

    async function moveToTrash(ids) {
      const movingCurrent = ids.includes(current?.id);
      if (!ids.length || (movingCurrent && !await mayReplace())) return;
      if (!window.confirm(ui("将所选资料移到回收站？") + '\n' + ids.map(id =>
        rows.querySelector('[data-document="' + id + '"] strong')?.textContent || current?.title || id
      ).join('、'))) return;
      await call('recycle', {items: ids.map(id => ({id}))});
      selectedDocuments.clear();
      selecting = false;
      if (movingCurrent) {
        current = null;
        noteEditor = null;
        changeDirty(false);
      }
      await loadList(0);
      if (movingCurrent || detail.querySelector('.library-trash')) await showTrash();
    }

    async function showTrash() {
      const {items} = await call('recycle-bin');
      current = null;
      noteEditor = null;
      changeDirty(false);
      syncSelection();
      const panel = node('section', '', 'library-trash area-form');
      const checks = node('div', '', 'area-form');
      checks.setAttribute('role', 'group');
      checks.setAttribute('aria-label', ui("资料回收站列表"));
      const selected = new Map();
      const restore = button(ui("恢复所选"), () => run(() => apply(false)));
      const remove = button(ui("永久删除…"), () => run(() => apply(true)));
      restore.disabled = remove.disabled = true;
      for (const item of items) {
        const check = node('input');
        check.type = 'checkbox';
        check.value = item.id;
        check.onchange = () => {
          if (check.checked) selected.set(item.id, {id:item.id, version:item.version});
          else selected.delete(item.id);
          restore.disabled = remove.disabled = !selected.size;
        };
        const row = node('label', '', 'library-selection-row');
        row.append(check, node('span', item.title + ' · ' + ui(item.kindName) + ' · ' +
          new Date(item.deletedAt).toLocaleString() + ' · ' + Number(item.bytes).toLocaleString() + ' B'));
        checks.append(row);
      }
      panel.append(node('h2', ui("资料回收站") + ' (' + items.length + ')'));
      if (items.length) {
        const actions = node('div', '', 'area-actions');
        actions.append(restore, remove);
        panel.append(checks, actions);
      } else panel.append(node('p', ui("回收站为空"), 'area-empty'));
      detail.replaceChildren(panel);
      ctx.showDetail();

      async function apply(permanent) {
        const items = [...selected.values()];
        if (permanent && !window.confirm(ui("永久删除所选资料？") + ' (' + items.length + ')\n' +
          ui("这会清理资料库正文、网页归档、所有版本、标注、反向链接和检索索引。磁盘上的外部原始文件不会被删除，此操作无法撤销。"))) return;
        let count;
        try {
          const result = await call(permanent ? 'recycle-delete' : 'recycle-restore', {items, confirmed: permanent});
          count = result.count;
        } finally {
          await loadList(0);
          await showTrash();
        }
        ctx.notice((permanent ? ui("永久删除") : ui("恢复所选")) + ' · ' + count + ' / ' + items.length);
      }
    }

    async function manageCollections() {
      const data = await collectionOptions();
      current = null;
      noteEditor = null;
      changeDirty(false);
      const name = node('input'); name.maxLength = 80;
      const match = node('select'); match.append(new Option(ui("同时满足全部规则"),'all'), new Option(ui("满足任一规则"),'any'));
      const rules = node('fieldset'); rules.append(node('legend',ui("规则")));
      const kinds = {author:ui("作者"),tag:ui("标签"),domain:ui("来源"),time:ui("添加时间"),ai:ui("远程 AI 权限")};
      const values = {today:ui("今天"),thisWeek:ui("本周"),thisMonth:ui("本月"),earlier:ui("更早"),true:ui("允许"),false:ui("禁止")};
      for (const rule of data.rules) {
        const input = node('input'); input.type = 'checkbox'; input.value = rule.id;
        const colon = rule.id.indexOf(':'), kind = rule.id.slice(0,colon), value = rule.id.slice(colon+1);
        rules.append(field(kinds[kind] + ' · ' + ((kind === 'time' || kind === 'ai') ? values[value] : value) + ' (' + rule.count + ')', input));
      }
      const form = node('div','','area-form');
      form.append(field(ui("集合名称"),name),field(ui("匹配方式"),match),rules,button(ui("保存集合"), () => run(async () => {
        await call('collection-save',{name:name.value,mode:match.value,rules:[...rules.querySelectorAll('input:checked')].map(i=>i.value)});
        await manageCollections(); await loadList(0); ctx.notice(ui("智能集合已保存到 Mac。"));
      })));
      const saved = node('ul');
      for (const c of data.collections) {
        const row = node('li',c.name + ' ');
        row.append(button(ui("移除"), () => run(async () => {
          if (!window.confirm(ui("移除智能集合「") + c.name + ui("」？"))) return;
          await call('collection-remove',{id:c.id}); await manageCollections(); await loadList(0);
        }))); saved.append(row);
      }
      detail.replaceChildren(node('h2',ui("管理智能集合")),saved,form); ctx.showDetail();
    }

    async function importPreview(payload) {
      const preview = await ctx.api('library/import-preview', payload);
      const summary = ui("新增 ") + preview.new + ui("，更新 ") + preview.updated + ui("，重复 ") + preview.duplicates;
      if (!preview.new && !preview.updated) return ctx.notice(summary);
      if (!ctx.isCurrent() || !window.confirm(preview.titles.join('、') + '\n' + summary + ui("。确认导入到 Mac 资料库？"))) return;
      const result = await ctx.api('library/import-confirm', {ticket: preview.ticket});
      if (isLibrary) await loadList(0);
      ctx.notice(ui("已新增 ") + result.inserted + ui(" 条，更新 ") + result.updated + ui(" 条，跳过 ") + result.skipped + ui(" 条。"));
    }

    function changeDirty(value) { dirty = value; ctx.setDirty(value); }
    function mayReplace() {
      if (!dirty || !noteEditor) return true;
      return ctx.confirmEdits({ title:ui("笔记修改尚未保存"), save:noteEditor.persist, discard:noteEditor.discard });
    }
    function replace(work) {
      return run(async () => { if (await mayReplace()) return work(); });
    }
    function call(action, payload = {}) { return ctx.api(area + '/' + action, payload); }
    async function run(work) {
      if (busy || !ctx.isCurrent()) return;
      busy = true;
      ctx.root.inert = true;
      ctx.root.setAttribute('aria-busy', 'true');
      try { return await work(); }
      catch (error) { if (ctx.isCurrent()) ctx.notice(error.message); }
      finally { busy = false; ctx.root.inert = false; ctx.root.removeAttribute('aria-busy'); }
    }
    function syncSelection() {
      for (const item of rows.querySelectorAll('button[data-document]')) {
        if (item.dataset.document === current?.id) item.setAttribute('aria-current', 'page');
        else item.removeAttribute('aria-current');
      }
    }
    function openDocument(id, reload = false) {
      if (!reload && current?.id === id) {
        ctx.showDetail();
        return;
      }
      return replace(async () => {
        const doc = await call('open', { id });
        if (isLibrary && doc.kind === 'note' && doc.editable !== false) showNote(doc);
        else showReading(doc);
        ctx.showDetail();
        rememberView();
      });
    }
    function rememberView() {
      ctx.save('view', {query, offset, scope:scope.value, mode:mode.value,
      author:author.value, tag:tag.value, dateRange:dateRange.value, trash:!!detail.querySelector('.library-trash'),
      collection:collection.value, id:current?.id, newNote:noteEditor?.newNote === true,
      reference:detail.querySelector('.area-reading-text') != null,
      detail:ctx.root.classList.contains('showing-detail'), loaded:detail.querySelector('pre')?.textContent.length || 0});
    }
    ctx.onLeave(rememberView);
    function readingStatus(doc) { return (doc.read ? ui("已读") : ui("未读")) + (doc.starred ? ui(" · 已收藏") : ''); }

    async function loadList(at) {
      if (isLibrary) {
        const selected = [mode.value === 'related', scope.value && scope.value !== 'all', collection.value].filter(Boolean).length;
        filterSummary.textContent = selected ? ui("筛选") + ' (' + selected + ')' : ui("筛选");
      }
      const filter = scope.value || 'all';
      const payload = isLibrary ? {mode: mode.value, collection: collection.value} :
        {author: author.value, tag: tag.value, dateRange: dateRange.value};
      const response = await call('list', {query, offset: at, scope: filter, ...payload});
      offset = at;
      pageSize = response.pageSize;
      if (!isLibrary) {
        feedIDs = new Set(response.feeds.map(feed => feed.id));
        scope.replaceChildren(new Option(ui("所有订阅"), 'all'), new Option(ui("未读"), 'unread'),
          new Option(ui("收藏"), 'starred'));
        function addGroup(label, options) {
          if (!options.length) return;
          const group = node('optgroup');
          group.label = label;
          group.append(...options);
          scope.append(group);
        }
        addGroup(ui("文件夹"), response.folders.map(name => new Option(name, 'folder:' + name)));
        addGroup(ui("智能视图"), response.smartViews.map(view => new Option(view.name, 'smart:' + view.id)));
        addGroup(ui("所有订阅"), response.feeds.map(feed => new Option(feed.title, feed.id)));
        scope.value = filter;
        function facets(control, label, values, selection) {
          // Keep an active filter visible when a narrower search has no matches.
          if (selection && !values.includes(selection)) values = [selection, ...values];
          control.replaceChildren(new Option(label, ''), ...values.map(value => new Option(value, value)));
          control.value = selection;
        }
        facets(author, ui("全部作者"), response.authors, payload.author);
        facets(tag, ui("全部标签"), response.tags, payload.tag);
        const count = [scope.value && scope.value !== 'all', author.value, tag.value, dateRange.value !== 'all'].filter(Boolean).length;
        readingFilterToggle.textContent = ui("筛选") + (count ? ' (' + count + ')' : '');
      }
      rows.replaceChildren(...response.items.map(doc => {
        const item = button('', () => openDocument(doc.id), 'area-row');
        item.dataset.document = doc.id;
        item.append(node('strong', doc.title || (isLibrary ? ui("无标题资料") : ui("无标题文章"))),
          node('small', isLibrary ? ui(doc.kindName) : readingStatus(doc)));
        if (!isLibrary) return item;
        const wrapper = node('div', '', 'library-selection-row');
        const check = node('input');
        check.type = 'checkbox';
        check.value = doc.id;
        check.setAttribute('aria-label', doc.title || ui("无标题资料"));
        check.onchange = () => {
          if (check.checked) selectedDocuments.add(doc.id);
          else selectedDocuments.delete(doc.id);
          updateBatch();
        };
        wrapper.append(check, item);
        return wrapper;
      }));
      if (isLibrary) {
        selectedDocuments.clear();
        updateBatch();
      }
      if (!response.items.length) rows.append(node('p', query ? ui("没有匹配的结果。") :
        (isLibrary ? ui("资料库中没有可显示的资料。") : ui("此范围没有订阅文章。")), 'area-empty'));
      nav.hidden = !at && !response.more;
      previous.disabled = !at;
      next.disabled = !response.more;
      syncSelection();
    }

    const noteKey = id => 'note:' + (id || 'new');
    function showNewNote() {
      showNote({ id:null, title:'', body:'', kind:'note' });
    }
    function showNote(doc) {
      current = doc;
      changeDirty(false);
      syncSelection();
      const key = noteKey(doc.id);
      const version = doc.version ?? null;
      const checkpoint = ctx.readCheckpoint(key);
      function differs(copy) { return copy.title !== doc.title || copy.body !== doc.body; }
      let recovery = checkpoint && (checkpoint.version === null || typeof checkpoint.version === 'string') &&
        typeof checkpoint.title === 'string' && typeof checkpoint.body === 'string' ? checkpoint : null;
      if (recovery && !differs(recovery)) {
        ctx.saveCheckpoint(key, null);
        recovery = null;
      }
      const title = node('input');
      title.maxLength = 300;
      title.value = doc.title;
      const body = node('textarea');
      body.rows = 16;
      body.value = doc.body;
      const form = node('form', '', 'area-form');
      const actions = node('div', '', 'area-actions');
      const save = node('button', ui("保存笔记"), 'primary');
      save.type = 'submit';
      save.disabled = true;
      const conflictActions = node('div', '', 'area-actions');
      conflictActions.hidden = true;
      conflictActions.append(button(ui("重新读取 Mac 版本"), () => run(async () => {
        if (!checkpointCurrent()) throw Error(ui("浏览器无法暂存笔记。请先保存或复制内容再关闭页面。"));
        const latest = await call('open', { id:doc.id });
        if (latest.kind !== 'note' || latest.editable === false) {
          throw Error(ui("Mac 版本已更新。请核对浏览器副本，或另存为新笔记。"));
        }
        showNote(latest);
      })),
        button(ui("另存为新笔记"), () => run(() => persist(true))));
      const draftStatus = node('p', '', 'muted');
      draftStatus.setAttribute('role', 'status');
      draftStatus.hidden = true;
      const recoveryPanel = node('section', '', 'review-panel');
      recoveryPanel.hidden = true;
      const review = node('details');
      const recoveryTitle = node('input');
      const recoveryBody = node('textarea');
      recoveryTitle.readOnly = recoveryBody.readOnly = true;
      recoveryBody.rows = 8;
      const recoveryActions = node('div', '', 'area-actions');
      if (recovery) {
        recoveryPanel.hidden = false;
        title.readOnly = body.readOnly = true;
        const matchesVersion = recovery.version === version;
        recoveryTitle.value = recovery.title;
        recoveryBody.value = recovery.body;
        const summary = node('summary', ui("浏览器笔记副本"));
        review.append(summary, field(ui("标题"), recoveryTitle), field(ui("Markdown 正文"), recoveryBody));
        const explanation = matchesVersion ? ui("此标签页有未保存的笔记副本。") :
          ui("Mac 版本已更新。请核对浏览器副本，或另存为新笔记。");
        recoveryPanel.append(node('p', explanation), review, recoveryActions);
        if (matchesVersion) recoveryActions.append(button(ui("恢复浏览器副本"), () => {
          title.value = recovery.title;
          body.value = recovery.body;
          resolveRecovery();
          changed();
          body.focus();
        }));
        recoveryActions.append(button(ui("另存为新笔记"), () => run(() => persist(true, recovery))),
          button(ui("放弃浏览器副本"), () => { resolveRecovery(); ctx.saveCheckpoint(key, null); title.focus(); }));
      }
      let previewVisible = true;
      const previewPanel = node('section', '', 'note-preview-panel review-panel');
      previewPanel.setAttribute('aria-label', ui("Markdown 预览"));
      const previewHeading = node('h3', ui("Markdown 预览"));
      const previewBody = node('div', '', 'prose note-preview');
      previewPanel.append(previewHeading, previewBody);
      function updatePreview() {
        if (!previewVisible) return;
        if (!body.value.trim()) {
          previewBody.replaceChildren(node('p', ui("输入 Markdown 内容后将在这里实时预览。"), 'area-empty'));
          return;
        }
        renderMarkdownSafe(body.value, previewBody);
      }
      let previewFrame = 0;
      function schedulePreview() {
        if (!previewVisible || previewFrame) return;
        previewFrame = window.requestAnimationFrame(() => {
          previewFrame = 0;
          if (previewBody.isConnected) updatePreview();
        });
      }
      const previewToggle = button(ui("隐藏预览"), () => {
        previewVisible = !previewVisible;
        previewPanel.hidden = !previewVisible;
        previewToggle.textContent = previewVisible ? ui("隐藏预览") : ui("Markdown 预览");
        previewToggle.setAttribute('aria-pressed', String(previewVisible));
        if (previewVisible) updatePreview();
      });
      previewToggle.setAttribute('aria-pressed', 'true');
      form.append(field(ui("标题"), title), field(ui("Markdown 正文"), body), draftStatus, actions, conflictActions, recoveryPanel);
      actions.append(save, previewToggle);
      if (doc.id) actions.append(button(ui("移到回收站"), () => run(() => moveToTrash([doc.id]))));
      if (doc.id) actions.append(button(ui("阅读与标注"), () => replace(async () => showReading(await call('reference', {id: doc.id})))));
      form.addEventListener('input', changed);
      form.addEventListener('submit', event => { event.preventDefault(); if (dirty) run(() => persist(false)); });
      const layout = node('div', '', 'note-editor-layout');
      layout.append(form, previewPanel);
      updatePreview();
      detail.replaceChildren(node('h2', doc.id ? ui("编辑笔记") : ui("新建笔记")), layout);
      noteEditor = {newNote:!doc.id, persist:() => persist(false, undefined, false), discard};
      if (!doc.id) { ctx.showDetail(); if (!recovery) title.focus(); }
      rememberView();

      function resolveRecovery() {
        recovery = null;
        recoveryPanel.hidden = true;
        title.readOnly = body.readOnly = false;
      }
      function checkpointCurrent() {
        const copy = { version, title:title.value, body:body.value };
        const changed = differs(copy);
        const durable = ctx.saveCheckpoint(key, changed ? copy : null);
        draftStatus.hidden = !changed;
        const message = durable ? ui("笔记修改已在此标签页暂存。") :
          ui("浏览器无法暂存笔记。请先保存或复制内容再关闭页面。");
        if (draftStatus.textContent !== message) draftStatus.textContent = message;
        return durable;
      }
      function changed() {
        if (recovery) return;
        changeDirty(differs({title:title.value, body:body.value}));
        save.disabled = !dirty;
        checkpointCurrent();
        schedulePreview();
      }
      function discard() {
        title.value = doc.title;
        body.value = doc.body;
        conflictActions.hidden = true;
        changed();
      }

      async function persist(asCopy, copy = {title:title.value, body:body.value}, refreshList = true) {
        const payload = { title:copy.title, body:copy.body };
        if (doc.id && !asCopy) Object.assign(payload, { id:doc.id, version });
        let saved;
        try { saved = await call(payload.id ? 'save' : 'create', payload); }
        catch (error) {
          if (!asCopy && error.status === 409 && doc.id && ctx.isCurrent()) conflictActions.hidden = false;
          throw error;
        }
        ctx.saveCheckpoint(key, null);
        showNote(saved);
        ctx.notice(ui("笔记已保存到 Mac。"));
        if (refreshList) await loadList(offset);
      }
    }

    function showReading(doc) {
      current = doc;
      noteEditor = null;
      changeDirty(false);
      syncSelection();
      const text = node('pre', doc.body || ui("暂无已保存的正文。"), 'area-reading-text');
      const actions = node('div', '', 'area-actions');
      const extras = node('div', '', 'reading-extra-actions');
      let nextOffset = doc.next;
      const more = button(ui("继续读取正文"), () => run(async () => {
        const part = await call(isLibrary && doc.kind === 'note' ? 'reference' : 'open', { id: doc.id, offset: nextOffset });
        if (part.version !== doc.version) throw new Error(ui("该资料已更新，请重新打开。"));
        text.append(document.createTextNode(part.body));
        paint();
        nextOffset = part.next;
        more.hidden = !Number.isInteger(nextOffset);
      }));
      more.hidden = !Number.isInteger(nextOffset);
      actions.append(more);
      if (isLibrary) {
        const extra = node('details');
        extra.append(node('summary', ui("更多工具")), button(ui("移到回收站"), () => run(() => moveToTrash([doc.id]))));
        actions.append(extra);
        const history = node('section');
        async function checkSource(upload = {}) {
          const params = {id:doc.id,version:doc.version};
          const update = await call('source-check',{...params,...upload});
          history.textContent = update.previous + '\n→\n' + update.current;
          if (update.changed) history.append(button(ui('保存为新版本'),()=>run(async()=>{
            await call('source-apply',{...params,ticket:update.ticket,confirmed:true});
            showReading(await call('reference',{id:doc.id}));
          })));
        }
        if (doc.kind === 'webpage') actions.append(button(ui('检查来源更新'),()=>run(()=>checkSource())));
        if (['pdf','text','markdown'].includes(doc.kind)) {
          const picker = node('input'); picker.type = 'file';
          picker.accept = {pdf:'.pdf',text:'.txt',markdown:'.md'}[doc.kind];
          picker.onchange = () => run(async () => {
            const file = picker.files[0]; picker.value = ''; if (!file) return;
            if (file.size > 6 * 1024 * 1024) throw Error(ui('文件超过 6 MiB。'));
            const data = await new Promise((resolve,reject) => {
              const reader = new FileReader();
              reader.onload = () => resolve(reader.result.split(',')[1]);
              reader.onerror = () => reject(Error(ui('无法读取文件。')));
              reader.readAsDataURL(file);
            });
            await checkSource({name:file.name,data});
          });
          actions.append(field(ui('检查来源更新'),picker));
        }
        actions.append(button(ui('来源版本'), () => run(async () => {
          const result = await call('history',{id:doc.id});
          history.replaceChildren();
          for (const revision of result.items) {
            const row = node('div');
            const params = {id:doc.id,version:result.version,revision:revision.id};
            const difference = node('pre','','area-reading-text');
            row.append(node('time',new Date(revision.date).toLocaleString()),button(ui('比较'),()=>run(async()=>{
              const diff = await call('compare',params);
              difference.textContent = '+' + diff.added + ' / −' + diff.removed + '\n' + diff.previous + '\n→\n' + diff.current;
            })));
            if (revision.id !== result.version) row.append(button(ui('恢复'),()=>run(async()=>{
              if (!window.confirm(ui('恢复这个资料版本？'))) return;
              await call('restore',{...params,confirmed:true});
              showReading(await call('reference',{id:doc.id}));
            })));
            row.append(difference); history.append(row);
          }
        })),history);
      }
      if (isLibrary && doc.kind === 'note') {
        actions.append(button(ui("编辑笔记"), () => openDocument(doc.id, true)));
      }
      if (!isLibrary) {
        const read = button('', () => run(() => mark({ read: !doc.read })));
        const star = button('', () => run(() => mark({ starred: !doc.starred })));
        function labels() {
          read.textContent = doc.read ? ui("标为未读") : ui("标为已读");
          star.textContent = doc.starred ? ui("取消收藏") : ui("收藏");
          star.setAttribute('aria-pressed', String(doc.starred));
        }
        async function mark(changes) {
          Object.assign(doc, await call('state', { id: doc.id, ...changes }));
          labels();
          await loadList(offset);
        }
        labels();
        const collect = button(ui("存入资料库"), () => run(() => importPreview({
          rssArticleID: doc.id, version: doc.version
        })), 'requires-library');
        actions.append(star);
        extras.append(read, collect);
        if (doc.original) {
          const original = node('a',ui("打开原文")); original.href = doc.original;
          original.target = '_blank'; original.rel = 'noopener noreferrer';
          actions.append(original);
          const extract = button(ui("提取全文"), () => run(async () => {
            await call('extract',{id:doc.id,version:doc.version});
            showReading(await call('open',{id:doc.id}));
          }));
          (doc.sourceKind === 'summary' ? actions : extras).append(extract);
        }
        extras.id = 'reading-extra-actions';
        actions.append(disclosureButton(ui("阅读菜单"), 'reading-action-toggle', extras), extras);
      }
      const marks = node('section');
      const key = 'annotation.' + doc.id;
      const draft = ctx.read(key);
      let selection = draft?.version === doc.version ? draft.selection : null;
      function stashAnnotation() {
        ctx.save(key, selection || note.value ? {version:doc.version, selection, note:note.value, color:color.value} : null);
      }
      let prose = null;
      let formattedMode = false;
      function capture() {
        const container = !isLibrary && formattedMode && prose ? prose : text;
        const active = window.getSelection();
        if (!active?.rangeCount || active.isCollapsed) { nearby.classList.remove('at-selection'); return; }
        const range = active.getRangeAt(0);
        if (!container.contains(range.startContainer) || !container.contains(range.endContainer)) {
          nearby.classList.remove('at-selection');
          return;
        }
        const prefix = range.cloneRange();
        prefix.selectNodeContents(container);
        prefix.setEnd(range.startContainer, range.startOffset);
        const quoteText = range.toString();
        let start = prefix.toString().length;
        if (container !== text) {
          const rawText = text.textContent || '';
          const matchAt = rawText.indexOf(quoteText, Math.max(0, start - 64));
          start = matchAt >= 0 ? matchAt : Math.max(0, rawText.indexOf(quoteText));
        }
        selection = { start, quote: quoteText };
        stashAnnotation();
        if (annotation.open) quote.textContent = selection.quote;
        nearby.hidden = false;
        const bounds = range.getBoundingClientRect();
        if (bounds.height && bounds.bottom > 0 && bounds.top < innerHeight) {
          nearby.classList.add('at-selection');
          nearby.style.left = Math.max(8, Math.min(innerWidth - 140, bounds.left)) + 'px';
          nearby.style.top = Math.min(innerHeight - 52, Math.max(4, bounds.bottom + 4)) + 'px';
        }
      }
      text.tabIndex=0;
      text.onpointerup = text.onkeyup = capture;
      text.oncontextmenu = capture;
      const annotation = node('details');
      const summary = node('summary', isLibrary ? ui("标注选段") : ui("高亮与批注"));
      summary.onpointerdown = capture;
      const quote = node('blockquote'), note = node('textarea'); note.rows = 2;
      activeSelection = {element:text, capture};
      annotation.ontoggle = () => { if (annotation.open) { capture(); quote.textContent = selection?.quote || ui("在上方正文中选取文字。"); } };
      const color = node('select');
      for (const [id,label] of Object.entries({amber:ui("琥珀黄"),emerald:ui("翡翠绿"),sapphire:ui("晴空蓝"),coral:ui("珊瑚粉"),violet:ui("紫色")})) color.append(new Option(label,id));
      const nearby = button(ui("批注选段"), () => { nearby.classList.remove('at-selection'); annotation.open = true; note.focus(); });
      // Keep the selection and the button's hit target stable until click opens the form.
      nearby.addEventListener('pointerdown', event => {
        if (event.isPrimary && event.button === 0) event.preventDefault();
      });
      text.addEventListener('blur', event => {
        if (event.relatedTarget !== nearby) nearby.classList.remove('at-selection');
      });
      nearby.hidden = !selection;
      note.value = draft?.note || '';
      if (draft?.color) color.value = draft.color;
      if (draft) {
        annotation.open = true;
        quote.textContent = selection?.quote || ui("原文已变化，请重新选择。");
      }
      note.oninput = color.onchange = stashAnnotation;
      annotation.append(summary,quote,field(ui("批注"),note));
      if (!isLibrary) annotation.append(field(ui("高亮颜色"),color));
      annotation.append(button(ui("保存选段标注"), () => {
        capture();
        if (!selection) return ctx.notice(ui("请先在正文中选取文字。"));
        run(async () => {
          await call('annotation',{id:doc.id,version:doc.version,...selection,note:note.value,color:color.value});
          const route = isLibrary && doc.kind === 'note' ? 'reference' : 'open';
          ctx.save(key, null);
          showReading(await call(route,{id:doc.id}));
          ctx.notice(ui("标注已保存到 Mac。"));
        });
      }));
      const citation = node('details');
      const targets = node('select');
      const citeButton = button(ui("插入并保存摘录"), () => run(async () => {
        capture();
        const target = targets.selectedOptions[0];
        if (!selection || !target?.value) throw Error(ui("请选择正文片段和目标文章。"));
        if (ctx.hasEdits(target.value)) throw Error(ui("目标文章有浏览器草稿，请先保存。"));
        const result = await call('cite',{id:doc.id,version:doc.version,...selection,note:'',
          target:target.value,targetVersion:target.dataset.version});
        showReading(await call(isLibrary && doc.kind === 'note' ? 'reference' : 'open',{id:doc.id}));
        ctx.notice(result.backlink === false ? ui("摘录已保存，反向引用写入失败。") : ui("摘录已保存到目标文章。"));
      }));
      citation.append(node('summary',ui("引用到文章")),field(ui("目标文章"),targets),citeButton);
      citation.ontoggle = () => {
        if (citation.open && !targets.options.length) run(async () => {
          const data = await ctx.api('list');
          for (const draft of data.drafts) {
            const option = new Option(draft.title || ui("无标题文章"),draft.id);
            option.dataset.version = draft.version;
            targets.append(option);
          }
        });
      };
      const backlinks = node('section');
      if (doc.backlinks?.length) {
        backlinks.append(node('h3',ui("引用这份资料的文章")));
        for (const link of doc.backlinks) backlinks.append(button(link.title,()=>ctx.openWriting(link.id)));
      }
      function paint() {
        const source = text.textContent;
        const ranges = [];
        marks.replaceChildren();
        for (const item of doc.annotations || []) {
          const entry = node('p');
          entry.append(node('q',item.quote),document.createTextNode(' ' + item.note));
          if (item.id) {
            const edit = node('details'), input = node('textarea'); input.value = item.note;
            const change = remove => run(async () => {
              if (remove && !window.confirm(ui("删除这条标注？"))) return;
              await call(remove ? 'annotation-remove' : 'annotation-edit',{id:doc.id,version:doc.version,
                mark:item.id,previous:item.note,note:input.value});
              showReading(await call(isLibrary && doc.kind === 'note' ? 'reference' : 'open',{id:doc.id}));
            });
            edit.append(node('summary',ui("编辑标注")),field(ui("批注"),input),button(ui("保存修改"),()=>change(false)),button(ui("删除标注"),()=>change(true)));
            entry.append(edit);
          }
          marks.append(entry);
          const position = /^UTF-16 (\d+)\+/.exec(item.locator || '');
          const start = position && item.version === doc.version ? Number(position[1]) :
            (!isLibrary && !item.version && source.indexOf(item.quote) === source.lastIndexOf(item.quote) ? source.indexOf(item.quote) : -1);
          if (item.quote && start >= 0 && source.slice(start,start+item.quote.length) === item.quote)
            ranges.push({start,end:start+item.quote.length,color:item.color || 'amber'});
        }
        let cursor = 0; const parts = [];
        for (const r of ranges.sort((a,b)=>a.start-b.start)) {
          if (r.start < cursor) continue;
          const mark = node('mark',source.slice(r.start,r.end)); mark.dataset.color = r.color;
          parts.push(document.createTextNode(source.slice(cursor,r.start)),mark); cursor = r.end;
        }
        parts.push(document.createTextNode(source.slice(cursor))); text.replaceChildren(...parts);
      }
      paint();
      const presentation = node('section');
      const metaHeader = node('div', '', 'reader-meta');
      if (!isLibrary) {
        if (doc.feedTitle) metaHeader.append(node('span', doc.feedTitle, 'reader-feed'));
        if (doc.date) {
          const parsed = Date.parse(doc.date);
          const time = node('time', Number.isFinite(parsed)
            ? new Date(parsed).toLocaleString(document.documentElement.lang) : doc.date, 'reader-date');
          time.dateTime = doc.date;
          metaHeader.append(time);
        }
        if (doc.original) {
          try {
            const url = new URL(doc.original);
            if (['http:', 'https:'].includes(url.protocol) && !url.username && !url.password) {
              metaHeader.append(node('span', url.hostname, 'reader-domain'));
            }
          } catch {}
        }
        metaHeader.append(node('span', {cached:ui("缓存全文"),summary:ui("订阅摘要"),feed:ui("订阅正文")}[doc.sourceKind] || ui("订阅正文")));
        const rawMarkup = doc.markup || doc.content || '';
        prose = node('div', '', 'prose reader-prose');
        prose.tabIndex = 0;
        prose.onpointerup = prose.onkeyup = prose.oncontextmenu = capture;
        if (rawMarkup && window.RepoPressWriting?.safePreview) {
          prose.append(window.RepoPressWriting.safePreview(
            rawMarkup,
            img => node('span', img.getAttribute('alt') || ''),
            source => safeExternalLink(source, doc.original || 'https://preview.invalid')
          ));
        } else {
          const paragraphs = String(doc.body || ui("暂无已保存的正文。")).split(/\n{2,}/);
          for (const para of paragraphs) {
            if (para.trim()) prose.append(node('p', para));
          }
        }
        const syncReadingMode = () => {
          prose.hidden = !formattedMode;
          text.hidden = formattedMode;
        };
        syncReadingMode();
        const toggleMode = button(ui("排版阅读"), () => {
          formattedMode = !formattedMode;
          syncReadingMode();
          toggleMode.textContent = formattedMode ? ui("纯文本") : ui("排版阅读");
          toggleMode.setAttribute('aria-pressed', String(formattedMode));
          if (formattedMode) nearby.classList.remove('at-selection');
        });
        toggleMode.setAttribute('aria-pressed', 'false');
        extras.append(toggleMode);
      }
      for (const url of doc.audio || []) {
        const enqueue = button(ui('加入待播队列'),()=>enqueueAudio(doc.title,url,ui));
        presentation.append(enqueue);
      }
      if (doc.audio?.length) {
        const transcript = node('pre','','area-reading-text');
        presentation.append(button(ui('在 Mac 选择音频生成时间戳文稿'),()=>run(async()=>{
          const result = await call('transcript',{id:doc.id,confirmed:true});
          transcript.textContent = result.markdown;
        })),transcript);
      }
      const translation = node('section');
      if (!isLibrary) {
        const language = node('select'); language.setAttribute('aria-label',ui("翻译目标语言"));
        for (const [id,label] of Object.entries({'zh-Hans':ui("简体中文"),'zh-Hant':ui("繁体中文"),en:ui("英语"),ja:ui("日语"),ko:ui("韩语"),fr:ui("法语"),de:ui("德语"),es:ui("西班牙语")})) language.append(new Option(label,id));
        const engine = node('select'); engine.setAttribute('aria-label',ui("翻译引擎"));
        engine.append(new Option(ui("Apple 本机翻译"),'apple'),new Option(ui("Mac 配置的 AI 翻译"),'ai'));
        let offset = 0;
        const translated = node('pre','','area-reading-text');
        const translate = button(ui("翻译正文"), () => run(async () => {
          const ai = engine.value === 'ai';
          if (ai && !window.confirm(ui("将这篇文章发给 Mac 配置的 AI 翻译服务？"))) return;
          const result = await call('translate',{id:doc.id,version:doc.version,target:language.value,engine:engine.value,confirmed:ai,offset});
          if (result.truncated) ctx.notice(ui("本次 AI 翻译只覆盖了文章的一部分。"));
          translated.append(document.createTextNode(result.text)); offset = result.next;
          translate.disabled = !Number.isInteger(offset);
          translate.textContent = translate.disabled ? ui("已翻译") : ui("继续翻译");
        }));
        engine.onchange = language.onchange = () => { translated.replaceChildren(); offset=0; translate.disabled=false; translate.textContent=ui("翻译正文"); };
        translation.append(engine,language,translate,translated);
      }
      detail.replaceChildren(
        node('h2', doc.title || ui("无标题")),
        ...(metaHeader.childElementCount ? [metaHeader] : []),
        actions,
        ...(prose ? [prose] : []),
        text, nearby, annotation, citation, marks, backlinks, presentation, translation
      );
    }
    return run(async () => {
      if (isLibrary) await collectionOptions();
      const view = ctx.documentID ? {id:ctx.documentID, reference:true, detail:true} : ctx.read('view');
      if (view) {
        query = search.value = view.query || '';
        if (isLibrary) {
          if (view.mode) mode.value = view.mode;
          collection.value = view.collection || '';
          scope.value = view.scope || 'all';
          if (!scope.value) scope.value = 'all';
        } else {
          if (view.scope) scope.append(new Option(view.scope, view.scope, true, true));
          if (view.author) author.append(new Option(view.author, view.author, true, true));
          if (view.tag) tag.append(new Option(view.tag, view.tag, true, true));
          dateRange.value = view.dateRange || 'all';
        }
      }
      try {
        await loadList(view?.offset || 0);
      } catch (error) {
        if (isLibrary || !view?.scope || view.scope === 'all' || error.status !== 400) throw error;
        scope.replaceChildren();
        await loadList(0);
      }
      if (isLibrary && view?.trash && view.detail) return showTrash();
      if (isLibrary && view?.newNote && ctx.readCheckpoint(noteKey(null))) return showNewNote();
      if (!view?.id) return;
      const route = isLibrary && view.reference ? 'reference' : 'open';
      const doc = await call(route, {id:view.id});
      if (view.reference || !isLibrary || doc.kind !== 'note' || doc.editable === false) {
        while (Number.isInteger(doc.next) && doc.body.length < view.loaded) {
          const part = await call(route, {id:doc.id,offset:doc.next});
          if (part.version !== doc.version) break;
          doc.body += part.body; doc.next = part.next;
        }
        showReading(doc);
      } else showNote(doc);
      if (view.detail) ctx.showDetail();
    });
  }

  for (const area of ['library', 'reading']) {
    window.RepoPressAreas.register(area, ctx => reader(ctx, area));
  }
})();
