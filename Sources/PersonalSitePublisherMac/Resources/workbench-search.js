'use strict';

(() => {
  function matchCommands(commands, rawQuery, articlesOnly, commandsOnly = false) {
    const trimmed = (rawQuery || '').trim();
    const isCommandMode = !articlesOnly && (commandsOnly || trimmed === '' || trimmed.startsWith('>'));
    const commandFilter = (isCommandMode ? trimmed.slice(trimmed.startsWith('>') ? 1 : 0) : trimmed).trim().toLowerCase();
    const matched = (articlesOnly ? [] : commands).filter(cmd => {
      if (!cmd.available()) return false;
      if (!commandFilter) return true;
      if (cmd.label.toLowerCase().includes(commandFilter)) return true;
      if (Array.isArray(cmd.keywords) && cmd.keywords.some(k => String(k).toLowerCase().includes(commandFilter))) {
        return true;
      }
      return false;
    });
    return { isCommandMode, commandFilter, matched };
  }

  function mergeSavedQueries(existing, query, limit = 16) {
    const trimmed = (query || '').trim();
    if (!trimmed) return Array.isArray(existing) ? existing.slice(0, limit) : [];
    const prior = Array.isArray(existing) ? existing : [];
    return [trimmed, ...prior.filter(item => item !== trimmed)].slice(0, limit);
  }

  function connect(ctx) {
    const { $, ui, areas, api, stored, remember } = ctx;
    const globalDialog = $('global-dialog');
    const isMac = /mac|iphone|ipad|ipod/i.test(navigator.platform || navigator.userAgent || '');
    const mod = isMac ? '⌘' : 'Ctrl+', shift = isMac ? '⇧' : 'Shift+';
    const keys = action => window.RepoPressEditor.shortcutLabel(action, isMac);
    const shortcut = document.createElement('kbd');
    shortcut.textContent = keys('palette');
    $('global-search').append(shortcut);
    $('global-search').title = ui('打开统一搜索与快捷命令') + ' · ' + shortcut.textContent;
    let globalEpoch = 0;
    let globalTimer = null;

    function openShortcuts() {
      $('shortcuts-dialog')?.remove();
      const dialog = document.createElement('dialog');
      dialog.id = 'shortcuts-dialog';
      dialog.className = 'shortcuts-dialog';
      dialog.setAttribute('aria-labelledby', 'shortcuts-title');
      const header = document.createElement('div');
      header.className = 'section-heading';
      const title = document.createElement('h2');
      title.id = 'shortcuts-title';
      title.textContent = ui("键盘快捷键一览");
      const closeBtn = document.createElement('button');
      closeBtn.type = 'button';
      closeBtn.textContent = ui("关闭");
      closeBtn.onclick = () => dialog.close();
      header.append(title, closeBtn);
      dialog.append(header);
      const paste = ctx.sourceOnly || ctx.getArticle()?.sourceOnly ? {} : window.RepoPressEditor.pasteHints(ui);
      const groups = [
        {
          title: ui("全局与导航"),
          items: [
            [keys('palette'), ui("打开统一搜索与快捷命令")],
            [keys('shortcuts'), ui("打开键盘快捷键一览")],
            ['Esc', ui("关闭弹窗或退出专注模式")]
          ]
        },
        {
          title: ui("写作编辑器"),
          note: ctx.isSplitViewport() ? ui('对照文章') + ' · ' + ui('开启“同步滚动”，滚动任一篇即可联动。') : '',
          items: [
            [mod + 'S', ui("保存当前文章")],
            [mod + 'F', ui("页内查找")],
            [mod + shift + 'F', ui("页内查找与替换")],
            [mod + shift + 'P', ui("并排预览")],
            [mod + 'B', ui("加粗选中文字")],
            [mod + 'I', ui("斜体选中文字")],
            [mod + 'E', ui("行内代码")],
            [mod + shift + 'X', ui("删除线")],
            [keys('link'), ui("插入链接")],
            ...Object.values(paste).map(hint => [mod + 'V', hint]),
            ['/h2 · /table', ui("快捷插入")],
            ['Tab / ' + shift + 'Tab', ui("缩进 / 反缩进")],
            ['Alt+↑ / ↓', ui("上移 / 下移当前行")],
            [shift + 'Alt+↓', ui("复制当前行")],
            [keys('comment'), ui("切换 HTML 注释")],
            [mod + 'Z / ' + mod + shift + 'Z', ui("撤销 / 重做")]
          ]
        },
        {
          title: ui("图片、阅读与站点"),
          items: [
            ['Space', ui("图片列表快速放大预览")],
            ['← / →', ui("灯箱切换上一张 / 下一张")],
            ['+ / − / 0', ui("灯箱缩放 / 适应窗口")],
            [mod + 'S', ui("保存当前站点页面")]
          ]
        }
      ];
      const grid = document.createElement('div');
      grid.className = 'shortcuts-grid';
      for (const group of groups) {
        const card = document.createElement('section');
        card.className = 'library-card shortcuts-card';
        const h3 = document.createElement('h3');
        h3.textContent = group.title;
        card.append(h3);
        const list = document.createElement('dl');
        list.className = 'shortcuts-list';
        for (const [keys, desc] of group.items) {
          const dt = document.createElement('dt');
          const kbd = document.createElement('kbd');
          kbd.textContent = keys;
          dt.append(kbd);
          const dd = document.createElement('dd');
          dd.textContent = desc;
          list.append(dt, dd);
        }
        card.append(list);
        if (group.note) card.append(Object.assign(document.createElement('p'), {className:'muted', textContent:group.note}));
        grid.append(card);
      }
      dialog.append(grid);
      dialog.addEventListener('click', event => { if (event.target === dialog) dialog.close(); });
      dialog.addEventListener('close', () => dialog.remove());
      document.body.append(dialog);
      dialog.showModal();
    }

    function quickCommandsList(ui = ctx.ui) {
      const article = ctx.getArticle();
      const canEdit = Boolean(areas.writing && article && !ctx.hasConflict());
      const fullWorkbench = !ctx.sourceOnly;
      const cap = typeof ctx.cap === 'function' ? ctx.cap : () => true;
      return [
        {
          id: 'workspace:home', label: ui('写作首页'), keywords:['home','dashboard'],
          available:()=>areas.writing,run:()=>$('studio-home-button').click()
        },
        {
          id: 'browser:offline', label: ui('离线写作'), keywords:['offline'],
          available:()=>areas.writing,run:()=>$('offline-shelf').click()
        },
        {
          id: 'automation:createDraft', label: ui("新建站点文章"),
          keywords: ['new', 'create', 'draft', 'post'],
          available: () => areas.writing && !$('new').disabled,
          run: () => $('new').click()
        },
        {
          id: 'workspace:create-local', label: ui('新建仅本地草稿'),
          keywords: ['local', 'draft', 'new'],
          available: () => fullWorkbench && cap('localDrafts') && areas.writing && !$('new').disabled,
          run: () => ctx.createLocalDraft()
        },
        {
          id: 'editor:compare', label: ui('对照文章'),
          keywords: ['compare', 'split', 'reference', '并排', '译文'],
          available: () => canEdit && ctx.isSplitViewport() && !$('compare-article').disabled,
          run: () => $('compare-article').click()
        },
        ...['compact-heading', 'pin-article', 'article-history', 'show-calendar'].map(id => ({
          label: $(id).textContent,
          keywords: [id],
          available: () => areas.writing && !$(id).hidden && !$(id).disabled &&
            (id === 'show-calendar' ? fullWorkbench : Boolean(article)),
          run: () => $(id).click()
        })),
        {
          id: 'editor:find-replace', label: ui("页内查找与替换"),
          shortcut: mod + 'F',
          keywords: ['find', 'replace', 'search', '查找', '替换'],
          available: () => canEdit && typeof ctx.openFindBar === 'function',
          run: () => ctx.openFindBar()
        },
        {
          id: 'editor:insert-block', label: ui("可视化插入 Markdown 块"),
          keywords: ['insert', 'table', 'code', 'callout', 'footnote', 'details', '表格', '代码块', '提示框', '脚注'],
          available: () => canEdit && Boolean($('insert-block-btn')) && !$('insert-block-btn').disabled,
          run: () => $('insert-block-btn').click()
        },
        {
          id: 'editor:title', label: ui("编辑文章标题"),
          keywords: ['title', 'rename', '标题'],
          available: () => canEdit && typeof ctx.openInlineTitle === 'function',
          run: () => ctx.openInlineTitle()
        },
        {
          id: 'editor:split-preview', label: ui("并排预览"),
          shortcut: mod + shift + 'P',
          keywords: ['split', 'preview', '预览'],
          available: () => fullWorkbench && cap('preview') && canEdit && ctx.isSplitViewport(),
          run: () => ctx.toggleSplitPreview()
        },
        {
          id: 'editor:preview', label: ui("正文预览"),
          keywords: ['preview', 'markdown'],
          available: () => fullWorkbench && cap('preview') && areas.writing && !$('preview').disabled,
          run: () => $('preview').click()
        },
        {
          id: 'workspace:focus-mode', label: ui("专注模式"),
          keywords: ['focus', 'zen'],
          available: () => areas.writing && Boolean(article),
          run: () => $('focus-writing').click()
        },
        {
          id: 'editor:outline', label: ui("文章大纲"),
          keywords: ['outline', 'toc', 'headings', '目录'],
          available: () => fullWorkbench && cap('outline') && areas.writing && !$('show-outline').disabled,
          run: () => {
            if ($('outlinePanel')) void ctx.toggleOutlinePanel();
            else $('show-outline').click();
          }
        },
        {
          id: 'editor:metadata', label: ui("文章信息"),
          keywords: ['info', 'metadata', 'inspector'],
          available: () => Boolean(article),
          run: () => {
            if (!areas.writing) void areas.select('writing', { refresh: false }).then(() => ctx.openInspectorTab('info'));
            else ctx.openInspectorTab('info');
          }
        },
        {
          id: 'ai:open-chat', label: ui("AI 助手"),
          keywords: ['ai', 'assistant', 'chat'],
          available: () => ctx.inspectorTabAvailable('ai') && Boolean(article),
          run: () => {
            if (!areas.writing) void areas.select('writing', { refresh: false }).then(() => ctx.openInspectorTab('ai'));
            else ctx.openInspectorTab('ai');
          }
        },
        {
          id: 'editor:preflight', label: ui("发布预检"),
          keywords: ['preflight', 'publish', 'seo'],
          available: () => ctx.inspectorTabAvailable('preflight') && Boolean(article),
          run: () => {
            if (!areas.writing) void areas.select('writing', { refresh: false }).then(() => ctx.openInspectorTab('preflight'));
            else ctx.openInspectorTab('preflight');
          }
        },
        {
          id: 'ai:polish', label: ui("AI 润色全文"),
          keywords: ['ai', 'polish', 'proofread'],
          available: () => fullWorkbench && cap('ai') && Boolean(article && typeof window.workbenchAI?.runAction === 'function'),
          run: () => {
            ctx.openInspectorTab('ai');
            void window.workbenchAI.runAction('polish', ui("润色全文"));
          }
        },
        {
          id: 'ai:summary', label: ui("AI 生成摘要"),
          keywords: ['ai', 'summary', 'summarize'],
          available: () => fullWorkbench && cap('ai') && Boolean(article && typeof window.workbenchAI?.runAction === 'function'),
          run: () => {
            ctx.openInspectorTab('ai');
            void window.workbenchAI.runAction('summarize', ui("生成摘要"));
          }
        },
        {
          id: 'editor:export', label: ui("导出完整文章"),
          keywords: ['export', 'markdown', 'download'],
          available: () => fullWorkbench && areas.writing && !$('export-md').disabled,
          run: () => $('export-md').click()
        },
        {
          id: 'editor:typography', label: ui("中英文排版优化"),
          keywords: ['pangu', 'typography', 'format', 'cjk', '排版'],
          available: () => fullWorkbench && canEdit && typeof ctx.runFormatTypography === 'function',
          run: () => ctx.runFormatTypography()
        },
        {
          id: 'editor:diagnostics', label: ui("Markdown 文档诊断"),
          keywords: ['diagnostics', 'lint', 'check', '诊断', '检查'],
          available: () => fullWorkbench && canEdit && typeof ctx.openDiagnosticsDialog === 'function',
          run: () => ctx.openDiagnosticsDialog()
        },
        {
          id: 'editor:links', label: ui("文章双向链接"),
          keywords: ['backlinks', 'links', 'graph', '双链', '反向链接'],
          available: () => fullWorkbench && Boolean(article && typeof ctx.openBacklinksDialog === 'function'),
          run: () => ctx.openBacklinksDialog()
        },
        {
          id: 'editor:export-html', label: ui("导出独立 HTML"),
          keywords: ['export', 'html', 'print', 'pdf', '导出'],
          available: () => fullWorkbench && Boolean(article && typeof ctx.exportArticleHTML === 'function'),
          run: () => ctx.exportArticleHTML(false)
        },
        {
          id: 'editor:print', label: ui("打印 / 导出 PDF"),
          keywords: ['print', 'pdf', '打印'],
          available: () => fullWorkbench && Boolean(article && typeof ctx.exportArticleHTML === 'function'),
          run: () => ctx.exportArticleHTML(true)
        },
        {
          id: 'editor:snippets', label: ui("管理模板与 / 片段"),
          keywords: ['templates', 'snippets', '模板', '片段'],
          available: () => fullWorkbench && typeof ctx.openTemplatesDialog === 'function',
          run: () => ctx.openTemplatesDialog()
        },
        {
          id: 'workspace:taxonomy', label: ui("批量标签与分类维护"),
          keywords: ['tags', 'categories', 'batch', '标签', '分类', '批量'],
          available: () => fullWorkbench && typeof ctx.openMetadataBatchDialog === 'function',
          run: () => ctx.openMetadataBatchDialog()
        },
        {
          id: 'browser:appearance', label: ui("写作外观与字数目标"),
          keywords: ['theme', 'font', 'goal', 'typewriter', '外观', '目标', '打字机'],
          available: () => typeof ctx.openEditorComfortDialog === 'function',
          run: () => ctx.openEditorComfortDialog()
        },
        {
          id: 'workspace:local', label: ui("显示本地草稿"),
          keywords: ['local', 'drafts'],
          available: () => fullWorkbench && cap('localDrafts') && areas.writing && !$('includeLocalToggle').disabled,
          run: () => $('includeLocalToggle').click()
        },
        {
          id: 'workspace:writing', label: ui("切换工作区：写作"),
          keywords: ['writing', 'editor'],
          available: () => !areas.writing,
          run: () => { void areas.select('writing'); }
        },
        {
          id: 'workspace:rss', label: ui("切换工作区：阅读"),
          keywords: ['reading', 'rss', 'feeds'],
          available: () => areas.available('reading'),
          run: () => { void areas.select('reading'); }
        },
        {
          id: 'workspace:library', label: ui("切换工作区：资料库"),
          keywords: ['library', 'knowledge', 'notes'],
          available: () => areas.available('library'),
          run: () => { void areas.select('library'); }
        },
        {
          id: 'workspace:images', label: ui("切换工作区：图片"),
          keywords: ['images', 'media', 'photos'],
          available: () => areas.available('images'),
          run: () => { void areas.select('images'); }
        },
        {
          id: 'workspace:site', label: ui("切换工作区：站点"),
          keywords: ['site', 'publish', 'deploy'],
          available: () => areas.available('site'),
          run: () => { void areas.select('site'); }
        },
        {
          id: 'workspace:tasks', label: ui('任务中心'),
          keywords: ['tasks', 'activity'],
          available: () => true,
          run: () => $('taskCenterBtn').click()
        },
        ...[
          ['health', ui('站点体检'), ['health', 'audit', 'check']],
          ['history', ui('近期发布'), ['deploy', 'history', '发布记录']],
          ['settings', ui('发布设置'), ['settings', 'publish']],
          ['migration', ui('内容迁移'), ['migration', 'import']]
        ].map(([section, label, keywords]) => ({
          id: 'site:'+section, label, keywords,
          available: () => areas.available('site'),
          run: () => { void areas.select('site', { section }); }
        })),
        {
          id: 'workspace:shortcuts', label: ui("键盘快捷键一览"),
          shortcut: keys('shortcuts'),
          keywords: ['shortcuts', 'keyboard', 'keys', 'help', '快捷键'],
          available: () => true,
          run: () => openShortcuts()
        }
      ];
    }

    function searchWorkspace() {
      const rawQuery = $('global-query').value.trim();
      const epoch = ++globalEpoch;
      clearTimeout(globalTimer);
      const results = $('global-results');
      results.replaceChildren();
      const articlesOnly = $('search-scope').value === 'writing';
      const commandsOnly = $('search-scope').value === 'commands';
      $('search-sites').hidden = articlesOnly || commandsOnly || !rawQuery || rawQuery.startsWith('>') || !areas.available('site');
      $('save-query').hidden = commandsOnly || !rawQuery;
      $('saved-queries').hidden = commandsOnly;
      $('global-query').placeholder = commandsOnly ? ui('输入命令名称') :
        articlesOnly ? ui('当前站点全文搜索') : ui('搜索文章、资料和订阅');
      if (articlesOnly && !rawQuery) return;
      const { isCommandMode, matched: matchedCommands } = matchCommands(quickCommandsList(), rawQuery, articlesOnly, commandsOnly);
      if (matchedCommands.length) {
        const cmdSection = document.createElement('section');
        if (isCommandMode) {
          const heading = document.createElement('h3');
          heading.textContent = ui("快捷命令");
          cmdSection.append(heading);
        }
        matchedCommands.sort((a,b)=>preference(b.id)-preference(a.id));
        for (const cmd of matchedCommands) {
          const button = document.createElement('button');
          button.type = 'button';
          button.className = 'cmd-palette-item';
          const labelSpan = document.createElement('span');
          labelSpan.textContent = cmd.label;
          button.append(labelSpan);
          if (cmd.shortcut) {
            const kbd = document.createElement('kbd');
            kbd.className = 'cmd-shortcut';
            kbd.textContent = cmd.shortcut;
            button.append(kbd);
          }
          button.onclick = () => { globalDialog.close(); cmd.run(); };
          const row=document.createElement('div');
          row.className='command-choice';
          row.append(button,favorite(cmd));
          cmdSection.append(row);
        }
        results.append(cmdSection);
      }
      if (isCommandMode) {
        if (!matchedCommands.length) {
          const empty = document.createElement('p');
          empty.className = 'muted';
          empty.textContent = ui("没有匹配的快捷命令。");
          results.append(empty);
        }
        return;
      }
      const query = rawQuery;
      globalTimer = setTimeout(() => {
        for (const [area, label] of [['writing', '写作'], ['library', '资料库'], ['reading', '阅读']]) {
          if (!areas.available(area) || (articlesOnly && area !== 'writing')) continue;
          const section = document.createElement('section');
          const heading = document.createElement('h3');
          const status = document.createElement('p');
          heading.textContent = ui(label);
          status.textContent = ui('正在搜索…');
          section.append(heading, status);
          results.append(section);
          let offset = 0;
          const more = document.createElement('button');
          more.type = 'button';
          more.textContent = ui('加载更多');
          more.setAttribute('aria-label', ui(label) + ' · ' + more.textContent);
          more.hidden = true;
          section.append(more);
          async function loadPage() {
            if (more.disabled) return;
            const restoreFocus = document.activeElement === more;
            more.disabled = true;
            status.textContent = ui('正在搜索…');
            try {
              const data = area === 'writing'
                ? await api('search', { query, includeLocal: Boolean($('includeLocalToggle')?.checked) })
                : await api(area + '/list', { query, offset, scope: 'all', mode: 'related' });
              if (epoch !== globalEpoch || !ctx.getToken() || !globalDialog.open) return;
              let rows = data.items;
              if (area === 'writing') {
                const hits = new Map(data.hits.map(hit => [hit.id, hit]));
                const matchCopy = ctx.copySearch(query);
                rows = ctx.getArticles().flatMap(item => {
                  const copy = ctx.readStash(item.id);
                  const hit = matchCopy(hits.get(item.id), copy);
                  return hit ? [{ id: item.id, title: copy?.title || item.title, snippet: hit.snippet, hit }] : [];
                });
              }
              let first;
              for (const row of rows) {
                const button = document.createElement('button');
                button.textContent = [row.title, row.snippet || row.summary].filter(Boolean).join(' · ');
                button.onclick = async () => {
                  if (ctx.isBusy() || !ctx.getToken()) return;
                  rememberQuery(query);
                  globalDialog.close();
                  if (area !== 'writing') { await areas.select(area, { documentID: row.id }); return; }
                  await areas.select('writing', { refresh: false });
                  if (areas.writing) {
                    await ctx.perform(async () => {
                      await ctx.openArticle(row.id);
                      if (ctx.getArticle()?.id === row.id) ctx.locateHit(row.hit);
                    });
                  }
                };
                more.before(button);
                first ??= button;
              }
              offset += rows.length;
              status.textContent = offset ? '' : ui('没有匹配的结果。');
              more.textContent = ui('加载更多');
              more.setAttribute('aria-label', ui(label) + ' · ' + more.textContent);
              more.hidden = !data.more || !rows.length;
              if (restoreFocus) first?.focus();
            } catch (error) {
              if (epoch !== globalEpoch) return;
              status.textContent = error.message;
              more.textContent = ui('重试');
              more.setAttribute('aria-label', ui(label) + ' · ' + more.textContent);
              more.hidden = false;
            } finally { more.disabled = false; }
          }
          more.onclick = loadPage;
          void loadPage();
        }
      }, 160);
    }

    $('search-sites').onclick = async () => {
      const query = $('global-query').value.trim();
      const epoch = globalEpoch;
      if (!query || $('search-sites').disabled) return;
      $('search-sites').disabled = true;
      const box = document.createElement('section');
      $('global-results').append(box);
      box.textContent = ui('等待 Mac 确认…');
      try {
        const { items } = await api('search-sites', { query, confirmed: true });
        if (globalEpoch !== epoch || !globalDialog.open) return;
        box.textContent = items.length ? ui('其他站点') : ui('没有匹配的结果。');
        for (const row of items) {
          const button = document.createElement('button');
          button.textContent = [row.site, row.title, row.snippet].join(' · ');
          button.disabled = !ctx.cap('siteSwitch');
          button.onclick = async () => {
            if (!ctx.cap('siteSwitch')) return;
            if (!window.confirm(ui('切换到此站点？') + ' ' + row.site)) return;
            try {
              ctx.stash();
              await api('site/switch', { name: row.site, siteID: row.siteID });
              remember(ctx.scopedActiveKey(row.siteID), row.id);
              location.reload();
            } catch (error) { ctx.notice(error.message); }
          };
          box.append(button);
        }
      } catch (error) { box.textContent = error.message; }
      finally { $('search-sites').disabled = false; }
    };

    ctx.preferences.registerCommands(quickCommandsList);
    const {renderSavedQueries, rememberQuery, favorite, preference} = window.RepoPressTools.setupQueries(ctx,searchWorkspace,mergeSavedQueries);

    function sizeSearchViewport() {
      const viewport = window.visualViewport;
      if (!globalDialog.open || !viewport) return;
      globalDialog.style.setProperty('--search-height', viewport.height + 'px');
      globalDialog.style.setProperty('--search-middle', (viewport.offsetTop + viewport.height / 2) + 'px');
    }

    function openSearch(scope) {
      $('search-scope').value = scope;
      $('search-scope').options[0].disabled = !areas.available('writing');
      renderSavedQueries();
      globalDialog.showModal();
      sizeSearchViewport();
      $('global-query').focus();
      searchWorkspace();
    }

    window.visualViewport?.addEventListener('resize', sizeSearchViewport);
    window.visualViewport?.addEventListener('scroll', sizeSearchViewport);
    $('global-search').onclick = () => openSearch('workspace');
    $('search-scope').onchange = searchWorkspace;
    $('global-query').oninput = searchWorkspace;
    globalDialog.addEventListener('keydown', event => {
      if (event.isComposing || event.altKey || event.ctrlKey || event.metaKey) return;
      const input = event.target === $('global-query');
      if (!input && !$('global-results').contains(event.target)) return;
      const buttons = Array.from($('global-results').querySelectorAll('button:not(:disabled):not([hidden])'));
      if (!buttons.length) return;
      if (event.key === 'Enter') {
        const selected = input ? buttons[0] : event.target.closest('button');
        if (selected && !selected.disabled) { event.preventDefault(); selected.click(); }
        return;
      }
      if (!['ArrowDown', 'ArrowUp'].includes(event.key)) return;
      event.preventDefault();
      const index = buttons.indexOf(event.target);
      if (event.key === 'ArrowUp' && index === 0) $('global-query').focus();
      else buttons[event.key === 'ArrowDown' ? Math.min(index + 1, buttons.length - 1) :
        index < 0 ? buttons.length - 1 : index - 1].focus();
    });
    $('global-close').onclick = () => globalDialog.close();
    globalDialog.onclose = () => { ++globalEpoch; clearTimeout(globalTimer); $('global-results').replaceChildren(); };

    return {
      openSearch,
      openShortcuts,
      isOpen: () => Boolean(globalDialog.open),
      reset() {
        globalDialog.close();
        $('global-query').value = '';
      }
    };
  }

  const exported = {
    matchCommands,
    mergeSavedQueries,
    connect
  };

  if (typeof window !== 'undefined') window.RepoPressSearch = exported;
  if (typeof module !== 'undefined' && module.exports) module.exports = exported;
})();
