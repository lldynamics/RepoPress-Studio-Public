'use strict';

(() => {
  function dayKey(date) {
    const local=new Date(date.getTime()-date.getTimezoneOffset()*60000);
    return local.toISOString().slice(0,10);
  }
  function activity(rows,now=new Date()) {
    const today=dayKey(now);
    const offset=n=>{const d=new Date(now);d.setDate(d.getDate()-n);return dayKey(d);};
    const posts=rows.filter(r=>!r.localDraft && r.siteDraft===false && !r.isPrivate && r.date)
      .map(r=>r.date.slice(0,10)).filter(d=>d<=today);
    const weeks=Array.from({length:4},(_,i)=>posts.filter(d=>d>=offset(7*i+6) && d<=offset(7*i)).length).reverse();
    return {weeks, stale:rows.filter(r=>!r.localDraft && !r.isPrivate && r.updatedAt?.slice(0,10)<offset(90))};
  }
  function connect(ctx) {
    const { $,ui,modal,api,notice }=ctx;
    const {node,button,field,read,write}=window.RepoPressFlow;
    const key=part=>'repopress.studio.'+part+'.'+ctx.scope();
    const plans=()=>read(key('plans'),{});
    function reviews(date) {
      const data=plans();
      return ctx.state().rows.filter(row=>data[row.id]?.date===date);
    }
    function agenda(day,host) {
      const list=reviews(day);
      if (!list.length) return;
      host.append(node('h3',ui('计划复查')+' · '+list.length));
      for (const row of list) {
        const item=plans()[row.id];
        host.append(button([item.series,row.title].filter(Boolean).join(' · '),()=>{
          $('calendar-dialog').close();void ctx.open(row.id);
        }));
      }
    }
    function planning(host,refresh) {
      const {current,rows}=ctx.state(), saved=plans();
      const group=node('details');
      group.append(node('summary',ui('写作计划')));
      const goal=node('input');
      goal.type='number';goal.min=0;goal.max=1000000;
      goal.value=read(key('weekly'),0);
      group.append(field(ui('本周目标（新增行数）'),goal));
      const select=node('select'), series=node('input'), date=node('input');
      date.type='date';series.maxLength=60;
      for (const row of rows.filter(r=>!r.isPrivate)) select.add(new Option(row.title || row.id,row.id));
      if (current && !current.isPrivate) select.value=current.id;
      select.onchange=()=>{
        series.value=saved[select.value]?.series || '';
        date.value=saved[select.value]?.date || '';
      };
      select.onchange();
      if (select.options.length) group.append(field(ui('文章'),select),field(ui('系列'),series),field(ui('复查日期'),date));
      const storage=key('plans');
      group.append(button(ui('保存计划'),()=>{
        if (key('plans')!==storage || !goal.reportValidity()) return;
        const data=plans();
        if (select.value) data[select.value]={series:series.value.trim(),date:date.value};
        if (!write(storage,data) || !write(key('weekly'),Number(goal.value))) return notice(ui('浏览器无法保存偏好。'),true);
        refresh();
      },'primary'));
      host.append(group);
      const scheduled=rows.filter(r=>saved[r.id]?.series || saved[r.id]?.date)
        .sort((a,b)=>(saved[a.id].date || '9999').localeCompare(saved[b.id].date || '9999'));
      if (scheduled.length) {
        const schedule=node('details');schedule.append(node('summary',ui('系列与复查')+' · '+scheduled.length));
        for (const row of scheduled) {
          const info=saved[row.id];
          schedule.append(button([info.date,info.series,row.title].filter(Boolean).join(' · '),()=>{
            host.closest('dialog').close();void ctx.open(row.id);
          }));
        }
        host.append(schedule);
      }
    }
    function weekly(data) {
      const now=new Date(), start=new Date(now);
      start.setDate(start.getDate()-(start.getDay()+6)%7);
      return data.filter(d=>d.day>=dayKey(start) && d.day<=dayKey(now))
        .reduce((total,d)=>total+Number(d.added || 0),0);
    }
    function home() {
      const site=ctx.scope(),session=ctx.session();
      if (!site || !session) return;
      const dlg=modal('studio-home',ui('写作首页'));
      const valid=()=>dlg.open && site===ctx.scope() && session===ctx.session();
      const {current,rows,conflict}=ctx.state();
      const recent=rows.slice().sort((a,b)=>String(b.updatedAt).localeCompare(String(a.updatedAt)));
      const tasks=rows.filter(r=>ctx.readStash(r.id) || (conflict && current?.id===r.id));
      const ready=rows.filter(r=>!r.localDraft && !r.isPrivate && r.articleState==='ready');
      const {weeks,stale}=activity(rows);
      const bar=node('div',null,'button-row');
      const jump=id=>{dlg.close();$(id).click();};
      bar.append(button(ui('离线写作'),()=>{dlg.close();offline();}),
        button(ui('写作日历'),()=>jump('show-calendar')),button(ui('任务中心'),()=>jump('taskCenterBtn')));
      if ($('show-calendar').hidden || $('show-calendar').disabled) bar.children[1].hidden=true;
      if (current) bar.prepend(button(ui('继续写作')+' · '+current.title,()=>{
        dlg.close();$('workspace').classList.add('editing');$('body').focus();
      },'primary'));
      const grid=node('div',null,'studio-grid');
      function group(title,list,review=false) {
        const section=node('section');
        section.append(node('h3',title+' · '+list.length));
        if (!list.length) section.append(node('span',ui('暂无'),'muted'));
        for (const r of list.slice(0,5)) section.append(button(r.title || ui('无标题文章'),()=>{
          dlg.close();void ctx.open(r.id,review);
        }));
        grid.append(section);
      }
      group(ui('最近编辑'),recent);group(ui('待发布'),ready);group(ui('待核对'),tasks,true);
      const plansHost=node('section');
      const paint=()=>{plansHost.replaceChildren();planning(plansHost,paint);};
      paint();
      const stats=node('section');
      stats.append(node('h3',ui('近四周发文（按文章日期）')),
        node('p',weeks.join('  /  ')+' '+ui('篇')));
      group(ui('超过 90 天未更新'),stale);
      const goal=node('p'), reading=node('section');
      reading.append(node('h3',ui('最近阅读')));
      if (!$('reading-nav').hidden) grid.append(reading);
      dlg.append(node('p',$('site-name').textContent,'muted'),bar,grid,plansHost,stats,goal);
      dlg.showModal();
      if (!$('reading-nav').hidden) void api('reading/list',{scope:'all',query:'',offset:0}).then(data=>{
        if(!valid()) return;
        const items=data.items.filter(r=>r.read || r.lastReadAt || r.readProgress>0)
          .sort((a,b)=>String(b.lastReadAt||'').localeCompare(String(a.lastReadAt||''))).slice(0,4);
        if (!items.length) reading.append(button(ui('查看阅读列表'),()=>jump('reading-nav')));
        for (const item of items) reading.append(button(item.title,()=>{
          dlg.close();void ctx.select('reading',{documentID:item.id});
        }));
      }).catch(e=>{if(valid()) reading.append(node('p',e.message));});
      async function weekData() {
        if(ctx.full) return api('writing-stats',{days:90});
        const now=new Date(),start=new Date(now);
        start.setDate(start.getDate()-(start.getDay()+6)%7);
        const months=new Set([dayKey(start).slice(0,7),dayKey(now).slice(0,7)]);
        const calendars=await Promise.all([...months].map(month=>api('calendar',{month})));
        return {heatmap:calendars.flatMap(c=>c.days.map(d=>({day:d.day,
          added:d.changes.reduce((n,i)=>n+Number(i.added||0),0)})))};
      }
      if (!$('show-calendar').hidden) void weekData().then(data=>{
        if(!valid()) return;
        const current=weekly(data.heatmap);
        const update=()=>{goal.textContent=ui('本周新增行数')+' · '+current+' / '+(read(key('weekly'),0)||'—');};
        update();plansHost.addEventListener('click',update);
      }).catch(e=>{if(valid()) goal.textContent=e.message;});
      if ($('images-nav') && !$('images-nav').hidden) stats.append(button(ui('统计图片占用'),async e=>{
        const b=e.currentTarget;b.disabled=true;
        try {
          const media=await api('media/list',{});
          if(valid()) b.textContent=media.images.length+(media.truncated?'+':'')+' · '+
            (media.images.reduce((n,i)=>n+i.bytes,0)/1048576).toFixed(1)+' MiB'+(media.truncated?' · '+ui('仅已扫描部分'):'');
        } catch(err){b.disabled=false;notice(err.message,true);}
      }));
    }

    const shelfKey=()=>key('offline');
    function offline() {
      const storage=shelfKey(),session=ctx.session(),dlg=modal('studio-offline',ui('离线写作'));
      const valid=()=>dlg.open && session===ctx.session() && storage===shelfKey();
      const content=node('section'),status=node('p');
      status.setAttribute('role','status');
      dlg.append(node('p',ui('仅在本浏览器保存所选正文。断网后可在本页编辑，重连后逐篇核对。退出配对会清除缓存。'),'muted'),status,content);
      function save(id,item) {
        if (!valid()) return false;
        const all=read(storage,{});
        if (item) all[id]=item;
        else delete all[id];
        if (!write(storage,all)) {status.textContent=ui('无法保存到本机，请先复制正文。');return false;}
        status.textContent=ui('已保存在本机');return true;
      }
      function edit(item) {
        const body=node('textarea');body.rows=14;body.value=item.text;
        const back=button(ui('返回列表'),paint);
        let saved=true;
        const protect=e=>{
          if (!saved && !window.confirm(ui('此副本未能保存，仍要放弃本次输入？'))) e.preventDefault();
        };
        dlg.oncancel=protect;
        dlg.querySelector('.section-heading button').onclick=e=>{protect(e);if(!e.defaultPrevented) dlg.close();};
        const sync=button(ui('重连核对'),async()=>{
          if (!valid() || !ctx.state().online || !navigator.onLine) {status.textContent=ui('请先恢复网络连接。');return;}
          sync.disabled=true;
          const text=body.value;
          try {
            const latest=await api('open',{id:item.id});
            if (!valid() || text!==body.value) return;
            const comparison=node('section');
            const remote=node('textarea');remote.value=latest.body;remote.readOnly=true;remote.rows=9;
            const conflict=latest.version!==item.version;
            comparison.append(node('p',conflict?ui('服务端版本已改变，请逐段核对后再载入。'):ui('服务端版本未改变。')),
              field(ui('服务端正文'),remote),button(ui('载入编辑器，手动保存'),async()=>{
                if (!valid() || text!==body.value) return;
                const state=ctx.state();
                if(state.dirty || state.conflict || state.busy || ctx.readStash(item.id)){
                  status.textContent=ui('请先处理编辑器或离线副本中的修改。');return;
                }
                await ctx.open(item.id);
                const next=ctx.state();
                if(!valid() || text!==body.value || next.current?.id!==item.id || next.current.version!==latest.version ||
                    next.dirty || next.busy || next.conflict) {status.textContent=ui('文章已更改，请重新比对。');return;}
                ctx.stageCopy(text);dlg.close();
              },'primary'));
            review.replaceChildren(comparison);
          } catch(e){status.textContent=e.message;}
          finally {sync.disabled=false;}
        });
        const review=node('div');
        body.oninput=()=>{
          review.replaceChildren();
          const stored=read(storage,{})[item.id];
          if (!stored || stored.text!==item.text) {
            status.textContent=ui('副本已在其他窗口更改，请先复制当前正文。');
            saved=false;back.disabled=true;sync.disabled=true;return;
          }
          const next={...item,text:body.value};
          saved=save(item.id,next);
          back.disabled=sync.disabled=!saved;
          if(saved) item=next;
        };
        content.replaceChildren(back,field(item.title,body),sync,review);
      }
      function paint() {
        const {current,dirty,private:privateDoc}=ctx.state();
        const all=read(storage,{});
        content.replaceChildren();
        if (current && !privateDoc && !current.isLocalDraft && !dirty && !all[current.id])
          content.append(button(ui('缓存当前文章'),()=>{
            if(!valid() || ctx.state().current!==current || ctx.state().dirty) return;
            if(save(current.id,{id:current.id,title:current.title,version:current.version,text:current.body})) paint();
          },'primary'));
        for(const item of Object.values(all)) {
          const row=node('div',null,'button-row');
          row.append(button(item.title,()=>edit(item)),button(ui('移除'),()=>{
            if(valid() && window.confirm(ui('确认移除此离线副本及本机修改？')) && save(item.id,null)) paint();
          }));
          content.append(row);
        }
      }
      dlg.addEventListener('click',e=>{if(e.target===dlg) e.stopImmediatePropagation();},true);
      paint();dlg.showModal();
    }

    const banner=$('peer-status');
    let sequence=0;
    async function pulse() {
      const {current,writing,online,dirty}=ctx.state();
      const site=ctx.scope(),session=ctx.session(),epoch=++sequence;
      if (!ctx.full || !session || !site || !current || !writing || !online || current.isPrivate ||
          current.isLocalDraft || document.hidden) {banner.hidden=true;return;}
      try {
        const result=await api('writing-review',{id:current.id,version:current.version,dirty});
        if (epoch!==sequence || ctx.state().current!==current || session!==ctx.session() || site!==ctx.scope()) return;
        const peers=result.peers.map(p=>p.name+(p.dirty?' · '+ui('编辑中'):''));
        banner.hidden=!peers.length && !result.changed;
        banner.textContent=[result.changed?ui('服务端版本已改变，请核对后保存。'):'',
          peers.length?ui('同时打开')+' · '+peers.join('、'):''].filter(Boolean).join(' ');
      } catch { if(epoch===sequence) banner.hidden=true; }
    }
    $('studio-home-button').onclick=home;
    $('offline-shelf').onclick=offline;
    window.addEventListener('workbench:draft-opened',()=>{banner.hidden=true;void pulse();});
    if(ctx.full) {
      setInterval(pulse,18000);
      document.addEventListener('visibilitychange',pulse);
    }
    window.addEventListener('workbench-disconnect',()=>{
      sequence++;banner.hidden=true;
      for (const id of ['studio-home','studio-offline']) $(id)?.close();
      try { for (const k of Object.keys(localStorage)) if(k.startsWith('repopress.studio.offline.')) localStorage.removeItem(k); } catch {}
    });
    return {home,offline,reviews,agenda};
  }
  const exported={connect,activity,dayKey};
  if(typeof window!=='undefined') window.RepoPressStudio=exported;
  if(typeof module!=='undefined') module.exports=exported;
})();
