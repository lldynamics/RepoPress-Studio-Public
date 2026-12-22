'use strict';

(() => {
  function setupQueries(ctx,searchWorkspace,mergeSavedQueries) {
    const { $,ui,stored,remember }=ctx;
    const {node,button,read,write}=window.RepoPressFlow;
    const key=name=>ctx.getPinKey()+'.'+name;
    const preference=label=>Number(read(key('commands'),[]).includes(label));
    function favorite(label) {
      const control=button(preference(label)?'★':'☆',()=>{
        const items=read(key('commands'),[]);
        write(key('commands'),items.includes(label)?items.filter(v=>v!==label):[label,...items].slice(0,24));
        searchWorkspace();
        Array.from($('global-results').querySelectorAll('.command-pin')).find(b=>b.dataset.label===label)?.focus();
      },'command-pin');
      control.setAttribute('aria-pressed',String(!!preference(label)));
      control.setAttribute('aria-label',ui('收藏命令')+' · '+label);
      control.dataset.label=label;
      return control;
    }
    function rememberQuery(query) {
      if(!ctx.getPinKey() || !query || ctx.getArticle()?.isPrivate) return;
      const name=key('recent');
      write(name,mergeSavedQueries(read(name,[]),query,8));
    }
    function savedQueries() {
      const key = ctx.getPinKey();
      try { return JSON.parse(stored(key + '.queries')) || []; } catch { return []; }
    }

    function renderSavedQueries() {
      $('saved-queries').replaceChildren(...savedQueries().map(query => {
        const wrap = document.createElement('span');
        wrap.className = 'saved-query-chip';
        const item = document.createElement('button');
        item.type = 'button';
        item.className = 'saved-query-run';
        item.textContent = query;
        item.onclick = () => { $('global-query').value = query; searchWorkspace(); };
        const remove = document.createElement('button');
        remove.type = 'button';
        remove.className = 'saved-query-remove';
        remove.textContent = '×';
        remove.setAttribute('aria-label', ui("移除保存的查询") + ' ' + query);
        remove.onclick = () => {
          const key = ctx.getPinKey();
          if (!key) return;
          const next = savedQueries().filter(q => q !== query);
          remember(key + '.queries', JSON.stringify(next));
          renderSavedQueries();
        };
        wrap.append(item, remove);
        return wrap;
      }));
      const recent=read(key('recent'),[]).filter(q=>!savedQueries().includes(q));
      if (!recent.length) return;
      const row=node('span',ui('最近搜索'),'recent-queries');
      for (const q of recent) row.append(button(q,()=>{$('global-query').value=q;searchWorkspace();}));
      row.append(button(ui('清除记录'),()=>{write(key('recent'),null);renderSavedQueries();}));
      $('saved-queries').append(row);
    }

    $('save-query').onclick = () => {
      const query = $('global-query').value.trim();
      const key = ctx.getPinKey();
      if (!key || !query) return;
      remember(key + '.queries', JSON.stringify(mergeSavedQueries(savedQueries(), query, 16)));
      renderSavedQueries();
    };

    return {renderSavedQueries,rememberQuery,favorite,preference};
  }

  function splitters(getElement) {
    const configs = [
      {
        id: 'librarySplitter',
        storageKey: 'repopress.libraryWidth',
        cssProp: '--library-width',
        unit: 'px',
        min: 200,
        max: 460,
        step: 16,
        bigStep: 40,
        measure: () => document.querySelector('#workspace > .library')?.getBoundingClientRect().width || 280,
        compute: (startWidth, delta) => startWidth + delta
      },
      {
        id: 'editorSplitter',
        storageKey: 'repopress.editorSplit',
        cssProp: '--editor-split',
        unit: '%',
        min: 25,
        max: 75,
        step: 2,
        bigStep: 5,
        measure: () => document.querySelector('.editor-pages > .source-editor')?.getBoundingClientRect()[innerWidth < 900 ? 'height' : 'width'] || 0,
        compute: (startWidth, delta) => {
          const total = document.querySelector('.editor-pages')?.getBoundingClientRect()[innerWidth < 900 ? 'height' : 'width'] || 0;
          if (!total) return 50;
          return ((startWidth + delta) / total) * 100;
        }
      },
      {
        id: 'inspectorSplitter',
        storageKey: 'repopress.inspectorWidth',
        cssProp: '--inspector-width',
        unit: 'px',
        min: 240,
        max: 520,
        step: 16,
        bigStep: 40,
        measure: () => getElement('inspector')?.getBoundingClientRect().width || 320,
        compute: (startWidth, delta) => startWidth - delta
      }
    ];

    return configs;
  }

  function personalize(ctx) {
    window.addEventListener('workbench-disconnect',()=>{
      try {for(const k of Object.keys(localStorage)) if(k.startsWith('repopress.pins.') && k.endsWith('.recent')) localStorage.removeItem(k);} catch {}
    });
  }
  const exported={setupQueries,personalize,splitters};
  if(typeof window!=='undefined') window.RepoPressTools=exported;
  if(typeof module!=='undefined') module.exports=exported;
})();
