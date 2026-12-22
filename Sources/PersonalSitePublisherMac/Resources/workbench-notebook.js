'use strict';

(() => {
  function duplicates(doc, items) {
    const normalize = s => (s || '').trim().normalize('NFKC').toLocaleLowerCase().replace(/\s+/gu,' ');
    function url(d) {
      try {
        const u=new URL(d.sourceURL || d.original || d.url || d.link);
        if (!['http:','https:'].includes(u.protocol)) return '';
        u.hash='';
        for (const name of [...u.searchParams.keys()]) if (/^utm_/i.test(name)) u.searchParams.delete(name);
        return u.href;
      } catch {return '';}
    }
    const origin=url(doc),title=normalize(doc.title);
    return items.filter(i=>i.id!==doc.id && ((origin && url(i)===origin) || (title && title===normalize(i.title))));
  }
  function excerpt(doc) {
    const marks=(doc.annotations || []).filter(i=>i.quote).map(i=>i.quote+(i.note?'\n'+i.note:''));
    return marks.length ? marks.join('\n\n') : (doc.body || doc.summary || '').slice(0,1200);
  }
  function connect(ctx) {
    const { $,ui,api,modal,notice }=ctx;
    const { node,button,read,write,field }=window.RepoPressFlow;
    const key=area=>'repopress.sources.'+area+'.'+ctx.scope();
    const stages=[ui('稍后整理'),ui('待引用'),ui('已引用')];
    function update(area,id,stage,target) {
      const entries=read(key(area),{});
      entries[id]={stage,target,at:Date.now()};
      if (!write(key(area),entries)) notice(ui('浏览器无法保存偏好。'),true);
    }
    function markCited(area,id,target) {update(area,id,2,target);}
    function organize(area,doc,items) {
      const control=button(ui('整理素材'),async()=>{
        const scope=ctx.scope(),session=ctx.session();
        const dlg=modal('source-organize',ui('整理素材'));
        const valid=()=>dlg.open && scope===ctx.scope() && session===ctx.session();
        const stage=node('select');
        stages.forEach((label,i)=>stage.add(new Option(label,String(i))));
        const item=read(key(area),{})[doc.id];
        stage.value=String(item?.stage ?? 0);
        const cited=ctx.state().rows.find(row=>row.id===item?.target);
        const draft=node('textarea');draft.rows=9;draft.value=excerpt(doc);
        const matches=node('section');
        dlg.append(node('h3',doc.title),field(ui('处理进度'),stage),
          button(ui('保存进度'),()=>{if(valid()){update(area,doc.id,Number(stage.value),item?.target);dlg.close();}}),
          field(ui('摘录与批注'),draft),matches,
          button(ui('复制整理稿'), async()=>{
            try { await navigator.clipboard.writeText(draft.value); if(valid()) dlg.close(); }
            catch { draft.focus();draft.select(); }
          }));
        if (cited) dlg.append(button(ui('引用文章')+' · '+cited.title,()=>{dlg.close();void ctx.open(cited.id);}));
        dlg.showModal();
        let candidates=items;
        try {
          const response=await api(area+'/list',{query:doc.title || '',offset:0,scope:'all'});
          candidates=[...new Map([...items,...response.items].map(i=>[i.id,i])).values()];
        } catch {}
        if (!valid()) return;
        const similar=duplicates(doc,candidates);
        matches.append(node('p',similar.length ? ui('疑似重复，可合并摘录到整理稿，原资料保持不变。') :
          ui('当前列表和标题搜索结果中未发现重复。'),'muted'));
        for (const other of similar) matches.append(button(other.title+' · '+other.id.slice(-6), async e=>{
          const b=e.currentTarget;b.disabled=true;
          try {
            const result=await api(area+'/open',{id:other.id});
            if (valid()) draft.value+='\n\n'+window.RepoPressEditor.citation(excerpt(result),other.title,result.sourceURL || result.original || result.url);
          } catch(error) {b.disabled=false;matches.append(node('p',error.message));}
        }));
      });
      return control;
    }
    function filters(area,items) {
      const entries=read(key(area),{});
      const grouped=stages.map((title,index)=>({title,items:items.filter(i=>entries[i.id]?.stage===index)}));
      return grouped.filter(group=>group.items.length);
    }
    $('reference-picker').hidden=$('library-nav').hidden && $('reading-nav').hidden;
    const observer=new MutationObserver(()=>{
      $('reference-picker').hidden=$('library-nav').hidden && $('reading-nav').hidden;
    });
    for (const id of ['library-nav','reading-nav']) observer.observe($(id),{attributes:true,attributeFilter:['hidden']});
    window.addEventListener('workbench-disconnect',()=>$('source-organize')?.close());
    return {markCited,organize,filters,excerpt};
  }
  const exported={connect,duplicates,excerpt};
  if (typeof window!=='undefined') window.RepoPressNotebook=exported;
  if (typeof module!=='undefined') module.exports=exported;
})();
