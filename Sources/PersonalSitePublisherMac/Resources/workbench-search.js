'use strict';

(() => {
  function matchCommands(commands, rawQuery, articlesOnly) {
    const trimmed = (rawQuery || '').trim();
    const isCommandMode = !articlesOnly && (trimmed === '' || trimmed.startsWith('>'));
    const commandFilter = (isCommandMode ? trimmed.slice(trimmed.startsWith('>') ? 1 : 0) : trimmed).trim().toLowerCase();
    const matched = (articlesOnly ? [] : commands).filter(
      cmd => cmd.available() && (!commandFilter || cmd.label.toLowerCase().includes(commandFilter))
    );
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
    let globalEpoch = 0;
    let globalTimer = null;

    function quickCommandsList() {
      const article = ctx.getArticle();
      const canEdit = Boolean(areas.writing && article && !ctx.hasConflict());
      const fullWorkbench = !ctx.sourceOnly;
      return [
        {
          label: ui("新建站点文章"),
          available: () => areas.writing && !$('new').disabled,
          run: () => $('new').click()
        },
        {
          label: ui("并排预览"),
          available: () => fullWorkbench && canEdit && ctx.isSplitViewport(),
          run: () => ctx.toggleSplitPreview()
        },
        {
          label: ui("正文预览"),
          available: () => fullWorkbench && areas.writing && !$('preview').disabled,
          run: () => $('preview').click()
        },
        {
          label: ui("专注模式"),
          available: () => areas.writing && Boolean(article),
          run: () => $('focus-writing').click()
        },
        {
          label: ui("文章大纲"),
          available: () => fullWorkbench && areas.writing && !$('show-outline').disabled,
          run: () => {
            if ($('outlinePanel')) void ctx.toggleOutlinePanel();
            else $('show-outline').click();
          }
        },
        {
          label: ui("文章信息"),
          available: () => Boolean(article),
          run: () => {
            if (!areas.writing) void areas.select('writing', { refresh: false }).then(() => ctx.openInspectorTab('info'));
            else ctx.openInspectorTab('info');
          }
        },
        {
          label: ui("AI 助手"),
          available: () => fullWorkbench && Boolean(article),
          run: () => {
            if (!areas.writing) void areas.select('writing', { refresh: false }).then(() => ctx.openInspectorTab('ai'));
            else ctx.openInspectorTab('ai');
          }
        },
        {
          label: ui("发布预检"),
          available: () => fullWorkbench && Boolean(article),
          run: () => {
            if (!areas.writing) void areas.select('writing', { refresh: false }).then(() => ctx.openInspectorTab('preflight'));
            else ctx.openInspectorTab('preflight');
          }
        },
        {
          label: ui("AI 润色全文"),
          available: () => fullWorkbench && Boolean(article && typeof window.workbenchAI?.runAction === 'function'),
          run: () => {
            ctx.openInspectorTab('ai');
            void window.workbenchAI.runAction('polish', ui("润色全文"));
          }
        },
        {
          label: ui("AI 生成摘要"),
          available: () => fullWorkbench && Boolean(article && typeof window.workbenchAI?.runAction === 'function'),
          run: () => {
            ctx.openInspectorTab('ai');
            void window.workbenchAI.runAction('summarize', ui("生成摘要"));
          }
        },
        {
          label: ui("导出完整文章"),
          available: () => fullWorkbench && areas.writing && !$('export-md').disabled,
          run: () => $('export-md').click()
        },
        {
          label: ui("显示本地草稿"),
          available: () => fullWorkbench && areas.writing && Boolean($('includeLocalToggle')) && !$('includeLocalToggle').disabled,
          run: () => $('includeLocalToggle').click()
        },
        {
          label: ui("切换工作区：写作"),
          available: () => !areas.writing,
          run: () => { void areas.select('writing'); }
        },
        {
          label: ui("切换工作区：阅读"),
          available: () => areas.available('reading'),
          run: () => { void areas.select('reading'); }
        },
        {
          label: ui("切换工作区：资料库"),
          available: () => areas.available('library'),
          run: () => { void areas.select('library'); }
        },
        {
          label: ui("切换工作区：图片"),
          available: () => areas.available('images'),
          run: () => { void areas.select('images'); }
        },
        {
          label: ui("切换工作区：站点"),
          available: () => areas.available('site'),
          run: () => { void areas.select('site'); }
        },
        {
          label: ui("站点体检"),
          available: () => areas.available('site'),
          run: () => { void areas.select('site', { section: "health" }); }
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
      $('search-sites').hidden = articlesOnly;
      $('global-query').placeholder = articlesOnly ? ui('当前站点全文搜索') : ui('搜索文章、资料和订阅');
      if (articlesOnly && !rawQuery) return;
      const { isCommandMode, matched: matchedCommands } = matchCommands(quickCommandsList(), rawQuery, articlesOnly);
      if (matchedCommands.length) {
        const cmdSection = document.createElement('section');
        if (isCommandMode) {
          const heading = document.createElement('h3');
          heading.textContent = ui("快捷命令");
          cmdSection.append(heading);
        }
        for (const cmd of matchedCommands) {
          const button = document.createElement('button');
          button.type = 'button';
          button.textContent = cmd.label;
          button.onclick = () => { globalDialog.close(); cmd.run(); };
          cmdSection.append(button);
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
                rows = ctx.getArticles().flatMap(item => {
                  const copy = ctx.readStash(item.id);
                  const hit = ctx.hitForCopy(hits.get(item.id), copy, ctx.literalPattern(query));
                  return hit ? [{ id: item.id, title: copy?.title || item.title, snippet: hit.snippet, hit }] : [];
                });
              }
              let first;
              for (const row of rows) {
                const button = document.createElement('button');
                button.textContent = [row.title, row.snippet || row.summary].filter(Boolean).join(' · ');
                button.onclick = async () => {
                  if (ctx.isBusy() || !ctx.getToken()) return;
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
          button.onclick = async () => {
            if (!window.confirm(ui('切换到此站点？') + ' ' + row.site)) return;
            try {
              ctx.stash();
              remember(ctx.scopedActiveKey(row.siteID), row.id);
              await api('site/switch', { name: row.site, siteID: row.siteID });
              location.reload();
            } catch (error) { ctx.notice(error.message); }
          };
          box.append(button);
        }
      } catch (error) { box.textContent = error.message; }
      finally { $('search-sites').disabled = false; }
    };

    function savedQueries() {
      const key = ctx.getPinKey();
      try { return JSON.parse(stored(key + '.queries')) || []; } catch { return []; }
    }

    function renderSavedQueries() {
      $('saved-queries').replaceChildren(...savedQueries().map(query => {
        const item = document.createElement('button');
        item.textContent = query;
        item.onclick = () => { $('global-query').value = query; searchWorkspace(); };
        return item;
      }));
    }

    $('save-query').onclick = () => {
      const query = $('global-query').value.trim();
      const key = ctx.getPinKey();
      if (!key || !query) return;
      remember(key + '.queries', JSON.stringify(mergeSavedQueries(savedQueries(), query, 16)));
      renderSavedQueries();
    };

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
    $('global-search').onclick = () => openSearch(areas.writing ? 'writing' : 'workspace');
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
