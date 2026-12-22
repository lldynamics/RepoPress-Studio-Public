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

  function selectionChange(original,proposed) {
    const {bodyMarkdown:body,selectionStart:start,selectionEnd:end,selectedText}=original;
    if (!selectedText || !Number.isInteger(start) || !Number.isInteger(end) ||
        typeof body!=='string' || body.slice(start,end)!==selectedText) return null;
    const head=body.slice(0,start),tail=body.slice(end);
    if (!proposed.startsWith(head) || !proposed.endsWith(tail) || proposed.length<head.length+tail.length) return {outside:true};
    return {before:selectedText,after:proposed.slice(start,proposed.length-tail.length)};
  }
  function selectionDiff(view,original,proposed,ui) {
    const change=selectionChange(original,proposed);
    if (!change) return;
    const {node}=window.RepoPressFlow;
    const summary=node('section',null,'selection-review');
    if (change.outside) summary.append(node('strong',ui('建议还涉及选区外内容，请核对完整差异。')));
    else summary.append(node('strong',ui('原选区')),node('pre',change.before,'review-removed'),
      node('strong',ui('建议选区')),node('pre',change.after,'review-added'));
    view.prepend(summary);
  }
  function personalize(ctx) {
    const { $,ui,modal,notice }=ctx;
    const {read,write,node,button,field}=window.RepoPressFlow;
    $('ai-example').onclick=()=>{
      const dlg=modal('ai-examples',ui('写作预设与范例'));
      const storage='repopress.examples.'+ctx.scope();
      const list=node('div',null,'tool-picks');
      const name=node('input'), instruction=node('textarea'),example=node('textarea');
      name.maxLength=40;instruction.rows=3;example.rows=5;example.maxLength=2800;
      function paint() {
        list.replaceChildren();
        for(const item of read(storage,[])) {
          list.append(button(item.name,()=>{
            name.value=item.name;instruction.value=item.instruction;example.value=item.example;
          }),button(ui('移除'),()=>{
            write(storage,read(storage,[]).filter(i=>i.name!==item.name));paint();
          }));
        }
      }
      dlg.append(node('p',ui('预设保存在本浏览器。填入对话后可继续编辑，点击发送才会提交。'),'muted'),list,
        field(ui('预设名称'),name),field(ui('写作要求'),instruction),field(ui('参考范例'),example),
        button(ui('保存预设'),()=>{
          const title=name.value.trim();
          if(!title || !instruction.value.trim()) return (title ? instruction : name).focus();
          if (!write(storage,[{name:title,instruction:instruction.value,example:example.value},
            ...read(storage,[]).filter(i=>i.name!==title)].slice(0,16))) return notice(ui('浏览器无法保存偏好。'),true);
          paint();
        }),button(ui('填入对话'),()=>{
          if(storage!=='repopress.examples.'+ctx.scope()) return dlg.close();
          const input=$('aiChatInput');
          input.value=[input.value,instruction.value,example.value.trim()?ui('参考范例')+'\n'+example.value:'']
            .filter(Boolean).join('\n\n');
          input.dispatchEvent(new Event('input',{bubbles:true}));
          dlg.close();input.focus();
        },'primary'));
      paint();dlg.showModal();
    };
    window.addEventListener('workbench-disconnect',()=>{
      $('ai-examples')?.close();
      try {for(const k of Object.keys(localStorage)) if(k.startsWith('repopress.pins.') && k.endsWith('.recent')) localStorage.removeItem(k);} catch {}
    });
  }
  const exported={setupQueries,personalize,selectionDiff,selectionChange,splitters};
  if(typeof window!=='undefined') window.RepoPressTools=exported;
  if(typeof module!=='undefined') module.exports=exported;
})();
