'use strict';

(() => {
  const defaults = ['undo','h2','bold','bullet','upload','link'];
  function slashStart(text, offset) {
    const prefix = text.slice(text.lastIndexOf('\n', offset - 1) + 1, offset);
    return /^ {0,3}$/.test(prefix);
  }
  function sourceLine(name, url) {
    const title = String(name || '').replace(/[\r\n]+/g, ' ').replace(/[\\[\]]/g, '\\$&');
    try {
      const href = new URL(url);
      if (['http:', 'https:'].includes(href.protocol) && !href.username && !href.password)
        return '[' + title + '](<' + href.href + '>)';
    } catch {}
    return title;
  }
  function citation(text, name, url) {
    return '\n\n' + text.trim().split(/\r?\n/).map(line => '> ' + line).join('\n') +
      '\n>\n> — ' + sourceLine(name, url) + '\n\n';
  }
  function connect(ctx) {
    const { $, ui, api, notice, modal } = ctx;
    const { node, button, field, read, write } = window.RepoPressFlow;
    const bar = $('format-toolbar'), body = $('body');
    const tools = new Map();
    const compact = window.matchMedia('(max-width:650px)');
    const key = name => 'repopress.editor.' + name;
    const viewKey = () => key('filters.') + ctx.scope();
    const labelFor = b => b.getAttribute('aria-label') || b.title || b.textContent.trim();
    for (const el of bar.querySelectorAll('button:not(#format-more)')) {
      const id = el.dataset.format || el.dataset.fmt || el.dataset.action || el.id;
      tools.set(id, { el, label:labelFor(el), invoke:() => el.click() });
    }
    for (const option of bar.querySelectorAll('select option:not([disabled])')) {
      if (!tools.has(option.value)) tools.set(option.value, {
        label:option.textContent, invoke:() => ctx.format(option.value)
      });
    }
    const more = $('format-more');
    more.setAttribute('aria-haspopup', 'dialog');
    more.setAttribute('aria-controls', 'format-menu');
    more.setAttribute('aria-label', ui('更多格式'));
    function pinned() {
      const stored = read(key('favorites'), defaults);
      return Array.isArray(stored) ? [...new Set(stored)].filter(x => tools.get(x)?.el).slice(0,6) : defaults;
    }
    let previous = '';
    function layout(force = false) {
      const width = bar.clientWidth;
      if (!width) return;
      const small = compact.matches;
      const mode = small ? 'phone' : width < 850 ? 'compact' : 'wide';
      const next = mode + ':' + Math.floor((width - 20) / 47);
      if (next === previous && !force) return;
      previous = next;
      const maximum = Math.max(1, Math.floor((width - (small ? 62 : 128)) / 47));
      const ordered = [...new Set([...pinned(), 'reference-picker','undo','redo','h2','bold','italic','bullet',
        'link','upload','find','insert-block','outline','quote','table','code','quick-ai'])];
      bar.dataset.layout = mode;
      let index = 0;
      for (const id of ordered) {
        const el = tools.get(id)?.el;
        if (!el || el.hidden) continue;
        el.style.order = index;
        el.classList.toggle('tool-pinned', index++ < maximum);
      }
      for (const [id, t] of tools) {
        if (t.el && !ordered.includes(id)) t.el.classList.remove('tool-pinned');
      }
      more.textContent = small ? '•••' : ui('更多格式');
    }
    function customization() {
      const dlg = modal('format-settings',ui('自定义写作工具'));
      const current = pinned();
      const picks = node('div',null,'tool-picks');
      const status = node('p',ui('选择最多六项，按选择顺序固定。'),'muted');
      status.setAttribute('role','status');
      function paint() {
        picks.replaceChildren();
        for (const [id,t] of tools) {
          if (!t.el || t.el.hidden) continue;
          const pos = current.indexOf(id);
          const b = button((pos < 0 ? '' : (pos+1) + ' · ') + t.label, () => {
            if (pos >= 0) current.splice(pos,1);
            else if (current.length < 6) current.push(id);
            else { status.textContent = ui('请先取消一项，再添加新工具。'); return; }
            paint();
            picks.querySelectorAll('button')[place]?.focus();
          });
          const place = picks.children.length;
          b.setAttribute('aria-pressed', String(pos >= 0));
          picks.append(b);
        }
      }
      paint();
      const collapse = node('input');
      collapse.type='checkbox';
      collapse.checked=read(key('collapse'), true);
      dlg.append(status, picks, field(ui('手机输入时收起标题区'),collapse),
        button(ui('恢复默认'), () => { current.splice(0,current.length,...defaults); paint(); }),
        button(ui('保存'), () => {
          if (!write(key('favorites'),current) || !write(key('collapse'),collapse.checked))
            return notice(ui('浏览器无法保存偏好。'),true);
          dlg.close(); layout(true);
        }, 'primary'));
      dlg.showModal();
    }
    function menu(slash) {
      if (!ctx.state().current || ctx.state().busy) return;
      const scope=ctx.scope(), article=ctx.state().current.id;
      const dlg = modal('format-menu',slash ? ui('快捷插入') : ui('更多格式'));
      more.setAttribute('aria-expanded','true');
      dlg.onclose = () => more.setAttribute('aria-expanded','false');
      const grid = node('div',null,'tool-picks');
      const invoke = action => {
        dlg.close();
        if (ctx.scope() === scope && ctx.state().current?.id === article && !ctx.state().busy) action();
      };
      const ids = slash ? ['table','codeblock','callout','upload','bullet','quote','task','h2','link','reference-picker','insert-block'] : [...tools.keys()];
      for (const id of ids) {
        const t = tools.get(id);
        if (!t || t.el?.hidden) continue;
        const b = button(t.label, () => invoke(t.invoke));
        b.disabled = !!t.el?.disabled;
        grid.append(b);
      }
      if (slash) grid.append(button(ui('输入斜杠'),()=>invoke(()=>window.workbenchBridge.insertTextAtCursor('/'))));
      dlg.append(grid,button(ui('自定义写作工具'), () => invoke(customization)));
      dlg.showModal();
      grid.querySelector('button:not(:disabled)')?.focus();
    }
    more.onclick = () => menu(false);
    body.addEventListener('keydown', e => {
      if (e.key !== '/' || e.isComposing || e.defaultPrevented || e.ctrlKey || e.metaKey || e.altKey ||
          e.shiftKey || e.repeat || body.readOnly || ctx.state().busy || body.selectionStart !== body.selectionEnd) return;
      if (slashStart(body.value,body.selectionStart)) { e.preventDefault(); menu(true); }
    });
    body.addEventListener('input', e => {
      if (!e.isComposing && compact.matches && read(key('collapse'),true) && !$('editor').classList.contains('compact-heading'))
        ctx.setCompactHeading(true);
    });
    if (typeof ResizeObserver === 'function') new ResizeObserver(() => layout()).observe(bar);
    new MutationObserver(()=>layout(true)).observe(bar,{subtree:true,attributes:true,attributeFilter:['hidden']});
    window.addEventListener('resize', () => layout());
    layout();
    function filters() {
      const storage = viewKey();
      const dlg = modal('favorite-filters',ui('常用筛选'));
      const list = node('section', null, 'tool-picks');
      let saved = read(storage, []);
      if (!Array.isArray(saved)) saved=[];
      function paint() {
        list.replaceChildren();
        for (const item of saved) {
          const row = node('div',null,'button-row');
          row.append(button(item.name, () => {
            if (storage !== viewKey()) return dlg.close();
            const filter = $('article-filter');
            const supported = Array.from(filter.options).some(o => o.value === item.scope && !o.hidden);
            if (!supported) return notice(ui('当前站点不支持该筛选。'),true);
            $('draft-sort').value = item.sort; $('listGroupBy').value=item.group;
            $('search').value=item.query;
            dlg.close();
            ctx.filter(item.scope);
            ctx.search();
          }),button(ui('移除'), () => { saved=saved.filter(v=>v!==item); write(storage,saved); paint(); }));
          list.append(row);
        }
      }
      const name=node('input');name.maxLength=40;
      dlg.append(list,field(ui('筛选名称'),name),button(ui('保存当前筛选'),()=>{
        if (!name.value.trim() || viewKey() !== storage) return name.focus();
        const entry={ name:name.value.trim(), scope:$('article-filter').value, sort:$('draft-sort').value,
          group:$('listGroupBy').value,query:$('search').value };
        saved=[entry,...saved.filter(x=>x.name!==entry.name)].slice(0,16);
        if (!write(storage,saved)) return notice(ui('浏览器无法保存偏好。'),true);
        name.value='';paint();
      },'primary'));
      paint();dlg.showModal();
    }
    $('saved-views').onclick=filters;

    function sources() {
      if (!ctx.state().current || ctx.state().busy) return;
      const before=ctx.snapshot(),site=ctx.scope(),session=ctx.session();
      const dlg=modal('source-picker',ui('从资料库或阅读中引用'));
      const source=node('select'), search=node('input'), results=node('div',null,'source-results');
      const status=node('p',null,'muted');status.setAttribute('role','status');
      if (!$('library-nav').hidden) source.add(new Option(ui('资料库'),'library'));
      if (!$('reading-nav').hidden) source.add(new Option(ui('阅读'),'reading'));
      const valid=()=>dlg.open && session===ctx.session() && site===ctx.scope() && ctx.editorStillMatches(before);
      let epoch=0;
      async function lookup() {
        if (!source.value) return;
        const area=source.value, id=++epoch;
        status.textContent=ui('正在搜索…');results.replaceChildren();
        try {
          const response=await api(area+'/list',{scope:'all',query:search.value.trim(),offset:0});
          if (!valid() || id!==epoch) return;
          status.textContent=response.items.length ? ui('选择后可以修改摘录，再插入正文。') : ui('没有匹配的资料。');
          const stages=window.RepoPressNotebook.filters(area,response.items);
          const filter=node('select');
          filter.add(new Option(ui('全部素材'),''));
          for (const group of stages) filter.add(new Option(group.title+' · '+group.items.length,group.title));
          filter.onchange=()=>{
            const group=stages.find(g=>g.title===filter.value);
            Array.from(results.querySelectorAll('button')).forEach((b,i)=>{b.hidden=!!group && !group.items.includes(response.items[i]);});
          };
          if (stages.length) results.append(field(ui('处理进度'),filter));
          for (const item of response.items) results.append(button(item.title || item.id,async()=>{
            const request=++epoch;
            try {
              const doc=await api(area+'/open',{id:item.id});
              if (!valid() || request!==epoch) return;
              const fragment=node('textarea');fragment.rows=7;
              fragment.value=window.RepoPressNotebook.excerpt(doc);
              const url=doc.sourceURL || doc.original || doc.url || doc.link || '';
              status.textContent=doc.title || item.title;
              const add=button(ui('带来源插入'),()=>{
                if (!valid() || !fragment.value.trim()) return;
                dlg.close();
                if (window.workbenchBridge.insertTextAtCursor(citation(fragment.value,doc.title || item.title,url))) {
                  window.RepoPressNotebook?.markCited(area,item.id, before.id);
                }
              },'primary');
              results.replaceChildren(field(ui('引用摘录'), fragment),node('p',url,'muted'),add);
              fragment.focus();
            } catch (err) { if (valid()) status.textContent=err.message; }
          }));
        } catch (err) { if (valid() && id===epoch) status.textContent=err.message; }
      }
      source.onchange=lookup;
      search.onkeydown=e=>{if(e.key==='Enter'){e.preventDefault();void lookup();}};
      dlg.append(field(ui('来源'),source),field(ui('搜索素材'),search),button(ui('搜索'),lookup),status,results);
      dlg.showModal();search.focus();void lookup();
    }
    $('reference-picker').onclick=sources;
    const compare=$('compare-deployed');
    compare.hidden=!ctx.full;
    compare.onclick=async()=>{
      const before=ctx.state(), site=ctx.scope(), session=ctx.session();
      if(!before.current || before.busy || before.dirty || before.conflict || before.current.isLocalDraft)
        return notice(ui('请先保存站点文章并处理版本冲突。'));
      const dlg=modal('deployed-diff',ui('对比已验证上线版本'));
      const status=node('p',ui('比对中…'));
      dlg.append(status);dlg.showModal();
      try {
        const report=await api('writing-review',{id:before.current.id,compare:true});
        if(!dlg.open || ctx.scope()!==site || ctx.session()!==session) return;
        if(!report.available) return status.textContent=ui('当前分支最近一次推送尚无可核对的上线正文。');
        if (ctx.state().current?.id!==before.current.id || report.version!==ctx.state().current.version || ctx.state().dirty)
          return status.textContent=ui('文章已更改，请重新比对。');
        status.textContent=ui('上线正文 → 当前保存的正文')+' · +'+report.added+' −'+report.removed;
        const diff=node('pre',null,'diff-patch');
        for (const line of report.lines) {
          const mark={added:'+ ',removed:'− ',skipped:'… ',unchanged:'  '}[line.kind];
          diff.append(node('span',mark+line.text+'\n','review-'+line.kind));
        }
        dlg.append(diff);
        if (report.truncated) dlg.append(node('p',ui('仅显示前 400 行差异。')));
      } catch(error) {status.textContent=error.message;}
    };
    window.addEventListener('workbench-disconnect',()=>{
      for(const id of ['deployed-diff','source-picker','format-menu','format-settings','favorite-filters']) $(id)?.close();
    });
  }
  const exported={ connect, citation, sourceLine, slashStart };
  if(typeof window!=='undefined') window.RepoPressEditor=exported;
  if(typeof module!=='undefined') module.exports=exported;
})();
