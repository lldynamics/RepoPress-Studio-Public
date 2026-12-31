'use strict';

(() => {
  function dayKey(date) {
    const local=new Date(date.getTime()-date.getTimezoneOffset()*60000);
    return local.toISOString().slice(0,10);
  }
  function activity(rows,now=new Date()) {
    const today=dayKey(now);
    const offset=n=>{const d=new Date(now);d.setDate(d.getDate()-n);return dayKey(d);};
    const cutoff=offset(90);
    const starts=[offset(27),offset(20),offset(13),offset(6)];
    const weeks=[0,0,0,0], stale=[];
    for (const row of rows) {
      if (row.localDraft || row.isPrivate) continue;
      if (row.updatedAt?.slice(0,10)<cutoff) stale.push(row);
      if (row.siteDraft!==false || !row.date) continue;
      const date=row.date.slice(0,10);
      if (date>today) continue;
      const week=starts.findLastIndex(start=>date>=start);
      if (week>=0) weeks[week]++;
    }
    return {weeks,stale};
  }
  function homeGroups(rows,reviewFor,now=new Date()) {
    const visible=[],tasks=[];
    for (const row of rows) {
      if (row.isPrivate) continue;
      const review=reviewFor(row);
      if (review?.isPrivate) continue;
      visible.push(row);
      if (review) tasks.push(row);
    }
    const ready=visible.filter(row=>!row.localDraft && row.articleState==='ready');
    const counts=activity(visible,now);
    const recent=visible.sort((a,b)=>String(b.updatedAt || '').localeCompare(String(a.updatedAt || '')));
    return {recent,ready,tasks,...counts};
  }
  function connect(ctx) {
    const { $,ui,modal,api,notice }=ctx;
    const {node,button,field,read,write}=window.RepoPressFlow;
    const key=part=>'repopress.studio.'+part+'.'+ctx.scope();
    const prefs=ctx.preferences, plans=()=>prefs.get('plans');
    function reviews(date) {
      const data=plans();
      return ctx.state().rows.filter(row=>!row.isPrivate && data[row.id]?.date===date);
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
    function planning(host,rows,refresh) {
      const saved=plans();
      const group=node('details');
      group.append(node('summary',ui('写作计划')));
      host.append(group);
      const merge=prefs.importControl(rows);
      if (merge) host.append(merge);
      group.ontoggle=()=>{
        if (!group.isConnected) return;
        if (!group.open) return ctx.refreshControls();
        if (!group.querySelector('input')) buildPlanForm(group,rows,refresh);
      };
      const scheduled=rows.filter(r=>saved[r.id]?.series || saved[r.id]?.date)
        .sort((a,b)=>(saved[a.id].date || '9999').localeCompare(saved[b.id].date || '9999'));
      if (!scheduled.length) return;
      const schedule=node('details');
      schedule.append(node('summary',ui('系列与复查')+' · '+scheduled.length));
      host.append(schedule);
      schedule.ontoggle=()=>{
        if (!schedule.open || !schedule.isConnected) return;
        schedule.ontoggle=null;
        for (const row of scheduled) {
          const info=saved[row.id];
          schedule.append(button([info.date,info.series,row.title].filter(Boolean).join(' · '),()=>{
            openFromHome(row.id);
          }));
        }
      };
    }
    function buildPlanForm(group,rows,refresh) {
      const {current}=ctx.state(), saved=plans();
      const goal=node('input');
      goal.type='number';goal.min=0;goal.max=1000000;
      goal.value=prefs.get('weekly');
      group.append(field(prefs.get('unit')==='words'?ui('本周目标（新增字词）'):ui('本周目标（新增行数）'),goal));
      if (prefs.enabled) group.append(node('p',ui('目标、系列和复查日期会同步至工作区。'),'muted'));
      if (prefs.get('unit')==='words' && !prefs.get('weekly') && read(key('weekly'),0)) {
        group.append(node('p',ui('Mac 按字词统计，请重新设置原来的行数目标。'),'muted'));
      }
      const select=node('select'), series=node('input'), date=node('input');
      date.type='date';series.maxLength=60;
      for (const row of rows) select.add(new Option(row.title || row.id,row.id));
      if (current && rows.some(row=>row.id===current.id)) select.value=current.id;
      select.onchange=()=>{
        series.value=saved[select.value]?.series || '';
        date.value=saved[select.value]?.date || '';
      };
      select.onchange();
      if (select.options.length) group.append(field(ui('文章'),select),field(ui('系列'),series),field(ui('复查日期'),date));
      const target=prefs.ticket(), status=node('p',null,'muted');
      status.setAttribute('role','status');
      const reload=button(ui('重新载入'),async()=>{
        await prefs.refresh(true);
        if (group.isConnected && prefs.current(target)) refresh();
      });
      reload.hidden=true;
      const save=button(ui('保存计划'),async()=>{
        if (!prefs.current(target) || !goal.reportValidity() || !date.reportValidity()) return;
        const changes={weekly:Number(goal.value)};
        if (select.value) {
          const previous=saved[select.value] || {series:'',date:''};
          const value={series:series.value===previous.series?previous.series:series.value.trim(),date:date.value};
          if (previous.series!==value.series || previous.date!==value.date) {
            changes.plans=[{id:select.value,previous,value}];
          }
        }
        save.disabled=true;
        const ok=await prefs.save(target,changes);
        if (!group.isConnected || !prefs.current(target)) return;
        save.disabled=false;
        if (!ok) {
          status.textContent=ui('保存失败，请重新打开以查看最新内容。');reload.hidden=false;
          return;
        }
        refresh();
        ctx.refreshControls();
      },'primary');
      group.append(save,status,reload);
    }
    function weekly(data) {
      const now=new Date(), start=new Date(now);
      start.setDate(start.getDate()-(start.getDay()+6)%7);
      return data.filter(d=>d.day>=dayKey(start) && d.day<=dayKey(now))
        .reduce((total,d)=>total+Number(d.added || 0),0);
    }
    // Keep the editor mounted during an explicit visit, including its selection and undo stack.
    const empty=$('empty-editor'), content=$('studio-content');
    let paused=null, rendered=null;
    function home() {
      const {current,writing,busy}=ctx.state();
      if (!ctx.session() || !writing || busy) return;
      paused=current && {id:current.id,site:ctx.scope(),session:ctx.session()};
      $('workspace').classList.add('editing');
      $('workspace').classList.remove('focused-writing');
      $('focus-writing').setAttribute('aria-pressed','false');
      ctx.refreshControls();
      empty.scrollTop=0;
      $('studio-title').focus({preventScroll:true});
    }
    function resume(id) {
      if (!paused || paused.id!==id || ctx.state().current?.id!==id ||
          paused.site!==ctx.scope() || paused.session!==ctx.session()) return false;
      paused=null;
      $('workspace').classList.add('editing');
      ctx.refreshControls();
      $('body').focus({preventScroll:true});
      return true;
    }
    function openFromHome(id,review=false) {
      if (!resume(id)) void ctx.open(id,review);
    }
    function resetHome() {
      paused=rendered=null;
      content.replaceChildren();
      empty.hidden=true;
    }
    function syncHome(blocked,current) {
      const session=ctx.session();
      if (paused && (current?.id!==paused.id || paused.site!==ctx.scope() || paused.session!==session)) paused=null;
      const visible=Boolean(session && (!current || paused));
      $('studio-home-button').disabled=blocked;
      $('studio-home-button').setAttribute('aria-pressed',String(visible));
      $('editor').hidden=!current || visible;
      empty.hidden=!visible;
      if (!visible) {
        if (rendered) resetHome();
        return;
      }
      const site=ctx.scope();
      if (rendered && (rendered.site!==site || rendered.session!==session)) resetHome();
      if (blocked) return;
      const {rows,conflict}=ctx.state();
      if (rendered && rendered.current===current && rendered.conflict===conflict) {
        if (rendered.rows===rows && rendered.stamp===prefs.stamp) return;
        // Preserve a half-filled plan through refreshes with the same article choices.
        if (content.querySelector('details[open] input') && rendered.rows.length===rows.length &&
            rows.every((row,i)=>{
              const old=rendered.rows[i];
              return row.id===old.id && row.title===old.title && row.isPrivate===old.isPrivate;
            })) return;
      }
      if (!rendered) $('workspace').classList.add('editing');
      empty.hidden=false;
      rendered={site,session,rows,current,conflict,stamp:prefs.stamp};
      paintHome(rendered);
    }
    function paintHome(view) {
      const {current,rows,conflict,site}=view;
      const pending=current && ctx.state().dirty ? ctx.snapshot() : null;
      const {recent,ready,tasks,weeks,stale}=homeGroups(rows,
        row=>(row.id===pending?.id && pending) || ctx.readStash(row.id) || (conflict && current?.id===row.id));
      const valid=()=>rendered===view && site===ctx.scope() && view.session===ctx.session();
      const bar=node('div',null,'button-row');
      const calendar=!ctx.sourceOnly && !$('show-calendar').hidden;
      if (current) {
        const title=current.isPrivate || pending?.isPrivate ? '' : pending?.title || current.title;
        const back=button([ui('继续写作'),title].filter(Boolean).join(' · '),()=>resume(current.id));
        back.id='studio-resume';
        bar.append(back);
      }
      if (site) bar.append(button(ui('离线写作'),offline));
      if (calendar) bar.append(button(ui('写作日历'),()=>$('show-calendar').click()));
      bar.append(button(ui('任务中心'),()=>$('taskCenterBtn').click()));
      const grid=node('div',null,'studio-grid');
      function group(name,title,list,review=false) {
        const section=node('section');
        section.dataset.group=name;
        const heading=node('h2',title);
        heading.append(node('span',String(list.length),'muted'));
        section.append(heading);
        if (!list.length) section.append(node('p',ui('暂无'),'muted'));
        for (const row of list.slice(0,5)) {
          const link=button(row.title || ui('无标题文章'),()=>openFromHome(row.id,review));
          link.dataset.id=row.id;
          section.append(link);
        }
        grid.append(section);
      }
      group('recent',ui('最近编辑'),recent);
      group('ready',ui('待发布'),ready);
      group('review',ui('待核对'),tasks,true);
      group('stale',ui('超过 90 天未更新'),stale);
      content.replaceChildren(bar,grid);
      const plansHost=node('section');
      const paint=()=>{plansHost.replaceChildren();planning(plansHost,recent,paint);};
      if (site) { content.append(plansHost);paint(); }
      const extra=node('details');
      extra.append(node('summary',ui('阅读与统计')));
      content.append(extra);
      // Opening the writing area must not fetch the reading library or calendar.
      extra.ontoggle=()=>{
        if (!extra.open || !valid()) return;
        extra.ontoggle=null;
        loadExtras(extra,plansHost,weeks,calendar,valid);
      };
    }
    function loadExtras(host,plansHost,weeks,calendar,valid) {
      const stats=node('section');
      stats.append(node('h3',ui('近四周发文（按文章日期）')),
        node('p',weeks.join('  /  ')+' '+ui('篇')));
      const goal=node('p'), reading=node('section');
      reading.append(node('h3',ui('最近阅读')));
      host.append(stats,goal);
      if (!$('reading-nav').hidden) host.append(reading);
      if (!$('reading-nav').hidden) void api('reading/list',{scope:'all',query:'',offset:0}).then(data=>{
        if(!valid()) return;
        const items=data.items.filter(r=>r.read || r.lastReadAt || r.readProgress>0)
          .sort((a,b)=>String(b.lastReadAt||'').localeCompare(String(a.lastReadAt||''))).slice(0,4);
        if (!items.length) reading.append(button(ui('查看阅读列表'),()=>$('reading-nav').click()));
        for (const item of items) reading.append(button(item.title,()=>{
          void ctx.select('reading',{documentID:item.id});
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
      if (prefs.get('unit')==='words') {
        goal.textContent=ui('本周新增字词')+' · '+prefs.get('added')+' / '+(prefs.get('weekly')||'—');
      } else if (calendar) void weekData().then(data=>{
        if(!valid()) return;
        const current=weekly(data.heatmap);
        const update=()=>{goal.textContent=ui('本周新增行数')+' · '+current+' / '+(prefs.get('weekly')||'—');};
        update();plansHost.addEventListener('click',update);
      }).catch(e=>{if(valid()) goal.textContent=e.message;});
      if ($('images-nav') && !$('images-nav').hidden) stats.append(button(ui('统计图片占用'),async e=>{
        const b=e.currentTarget;b.disabled=true;
        try {
          const media=await api('media/list',{});
          if(valid()) b.textContent=media.images.length+(media.truncated?'+':'')+' · '+
            (media.images.reduce((n,i)=>n+i.bytes,0)/1048576).toFixed(1)+' MiB'+(media.truncated?' · '+ui('仅已扫描部分'):'');
        } catch(err){if (valid()) {b.disabled=false;notice(err.message,true);}}
      }));
    }

    const shelfKey=()=>key('offline');
    const recent=window.RepoPressFlow.recentArticles(ctx,key);
    const copies=window.RepoPressOffline;
    let cacheWarning=null;
    const cacheFailure=()=>ui('自动缓存未能更新，请检查浏览器存储空间。');
    const cacheMessage=()=>cacheWarning?.storage===shelfKey()?cacheWarning.text:'';
    function syncOffline(reason,limit) {
      if (copies.reconcile(ctx,reason,write)===false) notice(ui('无法保存到本机，请先复制正文。'),true);
      if (!recent.trusted()) return false;
      const result=recent.sync(reason,limit);
      if (result==='unchanged') return true;
      const text=result==='limited'?ui('存储空间不足，仅缓存了最近打开的部分文章。'):result?'':cacheFailure();
      if (text && cacheMessage()!==text) notice(text,true);
      cacheWarning=text?{storage:shelfKey(),text}:null;
      return !!result;
    }
    function offline() {
      if (!ctx.session() || !ctx.scope() || window.RepoPressPairingFence?.active()===false) return;
      const storage=shelfKey(),session=ctx.session(),dlg=modal('studio-offline',ui('离线写作'));
      const paired=window.RepoPressPairingFence?.capture() ?? (()=>true);
      const valid=()=>dlg.open && paired() && session && session===ctx.session() && storage===shelfKey();
      const content=node('section'),status=node('p');
      status.setAttribute('role','status');
      status.textContent=cacheMessage();
      dlg.append(node('p',ui('仅在本浏览器保存所选正文。断网后可在本页编辑，重连后逐篇核对。退出配对会清除缓存。'),'muted'),status,content);

      function controls(limit) {
        if (!recent.trusted()) {
          if (!ctx.sourceOnly) content.append(node('p',ui('记住此设备后，可选择自动缓存最近打开的非私密文章。'),'muted'));
          return;
        }
        const options=node('div',null,'offline-options');
        const enabled=node('input'),count=node('select');
        enabled.type='checkbox';enabled.checked=limit>0;enabled.id='offline-auto-enabled';
        count.id='offline-auto-limit';
        for (const n of recent.limits) count.append(new Option(String(n),String(n)));
        count.value=String(limit||5);count.disabled=!enabled.checked;
        const toggle=node('label');
        toggle.append(enabled,ui('自动缓存最近打开的非私密文章'));
        const change=()=>{
          if (!valid()) return;
          const value=enabled.checked?Number(count.value):0;
          const ok=syncOffline(limit?'resize':'enable',value);
          status.textContent=cacheMessage() || (ok?ui('已保存在本机'):cacheFailure());
          paint();
        };
        enabled.onchange=count.onchange=change;
        options.append(toggle,field(ui('保留篇数'),count),
          node('p',ui('关闭或缩减缓存只移除自动副本。手动保留或离线编辑的副本不计入篇数。'),'muted'));
        content.append(options);
      }

      function matches(actual,expected) {
        return actual?.id===expected.id && actual.version===expected.version &&
          actual.text===expected.text && actual.dirty===expected.dirty &&
          actual.title===expected.title && Boolean(actual.automatic)===Boolean(expected.automatic);
      }
      function lookup(all,id) {
        if (!all) return null;
        if (Object.hasOwn(all,id)) return all[id];
        const copy=recent.current().items.find(entry=>entry.id===id);
        return copy && {...copy,automatic:true};
      }
      function save(id,item,expected) {
        const all=valid() && recent.manual();
        if (!all) {status.textContent=ui('无法读取本机副本，请先复制当前正文。');return false;}
        const actual=lookup(all,id);
        if (expected ? !matches(actual,expected) : actual) {
          status.textContent=ui('副本已在其他窗口更改，请先复制当前正文。');return false;
        }
        // Editing pins a clean download. Persist the user's text before
        // removing the automatic copy, even when the browser is offline.
        if (item) all[id]=item;
        else delete all[id];
        if ((item || !expected?.automatic) && !write(storage,all)) {
          status.textContent=ui('无法保存到本机，请先复制正文。');return false;
        }
        if (expected?.automatic) {
          const removed=recent.remove(expected);
          if (!removed && !item) {status.textContent=cacheFailure();return false;}
        }
        status.textContent=ui('已保存在本机');return true;
      }
      function edit(item) {
        if (!valid() || !matches(lookup(recent.manual(),item.id),item)) {
          status.textContent=ui('副本已在其他窗口更改，请重新打开列表。');return;
        }
        let original=item;
        const body=node('textarea');body.rows=14;body.value=item.text;
        const back=button(ui('返回列表'),paint);
        let saved=true;
        const protect=e=>{
          if (!saved && !window.confirm(ui('此副本未能保存，仍要放弃本次输入？'))) e.preventDefault();
        };
        dlg.oncancel=protect;
        dlg.querySelector('.section-heading button').onclick=e=>{protect(e);if(!e.defaultPrevented) dlg.close();};
        const active=()=>valid() && content.contains(body);
        const sync=button(ui('重连核对'),async()=>{
          if (!active() || !ctx.state().online || !navigator.onLine) {status.textContent=ui('请先恢复网络连接。');return;}
          sync.disabled=true;
          const text=body.value;
          try {
            const latest=await api('open',{id:item.id});
            if (!active() || text!==body.value) return;
            if (item.automatic && (latest.isPrivate!==false || latest.isLocalDraft!==false)) {
              recent.remove(item);
              status.textContent=ui('文章已不可缓存，请重新打开列表。');paint();return;
            }
            if (!matches(lookup(recent.manual(),item.id),item)) {
              status.textContent=ui('副本已在其他窗口更改，请先复制当前正文。');return;
            }
            const conflict=latest.version!==item.version;
            const verified=copies.reviewed(item,latest);
            if (verified!==item) {
              if (!save(item.id,verified,item)) return;
              original=item=verified;
            }
            const comparison=node('section');
            const remote=node('textarea');remote.value=latest.body;remote.readOnly=true;remote.rows=9;
            comparison.append(node('p',conflict?ui('服务端版本已改变，请逐段核对后再载入。'):ui('服务端版本未改变。')),
              field(ui('服务端正文'),remote),button(ui('载入编辑器，手动保存'),async()=>{
                if (!active() || text!==body.value) return;
                if (!matches(lookup(recent.manual(),item.id),item)) {
                  status.textContent=ui('副本已在其他窗口更改，请先复制当前正文。');return;
                }
                const state=ctx.state();
                if(state.dirty || state.conflict || state.busy || ctx.readStash(item.id)){
                  status.textContent=ui('请先处理编辑器或离线副本中的修改。');return;
                }
                await ctx.open(item.id);
                const next=ctx.state();
                if (!active() || text!==body.value) return;
                if(!item.automatic && !matches(lookup(recent.manual(),item.id),item)) {
                  status.textContent=ui('副本已在其他窗口更改，请先复制当前正文。');return;
                }
                if(next.current?.id!==item.id || next.current.version!==latest.version ||
                    next.dirty || next.busy || next.conflict) {status.textContent=ui('文章已更改，请重新比对。');return;}
                ctx.stageCopy(text);dlg.close();
              },'primary'));
            review.replaceChildren(comparison);
          } catch(e){
            if(!active() || text!==body.value) return;
            if(item.automatic && e.status===404) {recent.remove(item);paint();}
            status.textContent=e.message;
          } finally {sync.disabled=!saved;}
        });
        const review=node('div');
        body.oninput=()=>{
          review.replaceChildren();
          const next=copies.edited(original,body.value);
          saved=save(item.id,next,item);
          back.disabled=sync.disabled=!saved;
          if(saved) item=next;
        };
        content.replaceChildren(back,field(item.title,body),sync,review);
      }
      function paint() {
        const {current,dirty,private:privateDoc}=ctx.state();
        const all=recent.manual(),auto=recent.current();
        content.replaceChildren();
        controls(auto.limit);
        copies.addRecovery(ctx,content,null,()=>{if(valid()) paint();});
        if (!all) {status.textContent=ui('无法读取本机副本，请先复制当前正文。');return;}
        if (current && !privateDoc && !current.isLocalDraft && !dirty && !lookup(all,current.id))
          content.append(button(ui('缓存当前文章'),()=>{
            if(!valid() || ctx.state().current!==current || ctx.state().dirty) return;
            if(save(current.id,{id:current.id,title:current.title,version:current.version,text:current.body,dirty:false})) paint();
          },'primary'));
        const automatic=auto.items.filter(item=>!Object.hasOwn(all,item.id)).map(item=>({...item,automatic:true}));
        const items=[...Object.values(all),...automatic];
        for(const item of items) {
          const row=node('div',null,'button-row');
          row.append(button(item.title || ui('无标题文章'),()=>edit(item)));
          if(item.dirty) row.append(node('span',ui('有离线修改'),'muted'));
          else if(!item.automatic && item.dirty===undefined) row.append(node('span',ui('旧版副本，需核对'),'muted'));
          if(item.automatic) {
            row.append(node('span',ui('自动缓存'),'muted'),button(ui('手动保留'),()=>{
              const {id,title,version,text}=item;
              if(save(id,{id,title,version,text,dirty:false},item)) paint();
            }));
          }
          row.append(button(ui('移除'),()=>{
            if(valid() && window.confirm(ui('确认移除此离线副本及本机修改？')) && save(item.id,null,item)) paint();
          }));
          content.append(row);
        }
        if(!items.length) content.append(node('p',ui('暂无离线副本。'),'muted'));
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
    window.addEventListener('workbench:draft-opened',e=>{
      if(e.detail?.article && e.detail.article===ctx.state().current)
        syncOffline(e.detail.restored?'check':'open');
      banner.hidden=true;void pulse();
    });
    if(ctx.full) {
      setInterval(pulse,18000);
      document.addEventListener('visibilitychange',pulse);
    }
    window.addEventListener('workbench-disconnect',e=>{
      sequence++;banner.hidden=true;
      resetHome();
      if (!e.detail?.explicit) recent.forgetDevice(e.detail?.remembered);
      cacheWarning=null;
      $('studio-offline')?.close();
    });
    return {home,syncHome,resume,offline,syncOffline,reviews,agenda};
  }
  const exported={connect,activity,dayKey,homeGroups};
  if(typeof window!=='undefined') window.RepoPressStudio=exported;
  if(typeof module!=='undefined') module.exports=exported;
})();
