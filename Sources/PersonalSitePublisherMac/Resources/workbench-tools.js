'use strict';

(() => {
  // Reuse the existing remember action so confirmation, capability checks
  // and storage remain identical in the toolbar and in this pairing hint.
  function pairingGuide({ $, ui, sessionPrefix }) {
    const banner = $('mobile-remember-banner');
    const standalone = navigator.standalone === true || matchMedia('(display-mode: standalone)').matches;
    const mobile = matchMedia('(max-width:899px), (pointer:coarse)');
    const loopback = ['localhost', '127.0.0.1', '[::1]'].includes(location.hostname);
    const key = sessionPrefix + 'rememberBannerDismissed';
    let fresh = false, dismissed = false;
    try { dismissed = sessionStorage.getItem(key) === '1'; } catch {}
    $('pair-standalone-hint').hidden = !standalone;
    $('mobile-remember-now').addEventListener('click', () => {
      const remember = $('remember-device');
      if (!remember.hidden && !remember.disabled) remember.click();
    });
    $('mobile-remember-dismiss').addEventListener('click', () => {
      banner.hidden = true;
      dismissed = true;
      try { sessionStorage.setItem(key, '1'); } catch {}
    });
    window.addEventListener('workbench-disconnect', () => {
      fresh = false;
      banner.hidden = true;
    });
    return {
      paired() {
        fresh = !loopback;
        dismissed = false;
        try { sessionStorage.removeItem(key); } catch {}
      },
      render({ connected, canRemember, remembered, blocked, writing }) {
        if (remembered) fresh = false;
        const editing = writing && $('workspace').classList.contains('editing');
        const reminder = canRemember && mobile.matches && !editing;
        const visible = connected && !dismissed && !remembered && (fresh || reminder);
        banner.hidden = !visible;
        if (!visible) return;
        $('pairing-result-title').hidden = !fresh;
        $('mobile-remember-now').hidden = !canRemember;
        $('mobile-remember-now').disabled = blocked;
        $('pairing-home-hint').hidden = standalone || !mobile.matches;
        // Don't re-announce an unchanged status on every editor keystroke.
        const detail = canRemember
          ? ui('仅在自己的设备上选择“记住此设备”，下次可直接打开。')
          : ui('此连接仅限本次会话，断开后请重新配对。');
        const text = $('pairing-result-detail');
        if (text.textContent !== detail) text.textContent = detail;
        const dismiss = $('mobile-remember-dismiss');
        const label = canRemember ? ui('稍后') : ui('知道了');
        if (dismiss.textContent !== label) dismiss.textContent = label;
      }
    };
  }

  // The browser is a client of one active workspace, never a bridge between
  // paired workspaces. Only an explicit merge sends pre-sync local data.
  function writingPreferences(ctx) {
    const { read, write, button, node } = window.RepoPressFlow;
    const { $, ui, notice } = ctx;
    const route = 'editor/writing-preferences';
    let shared = null, epoch = 0, pending = false, reading = false, stamp = 0;
    let commandList = () => [];
    const current = ticket => ticket && ticket.scope === ctx.scope() && ticket.session === ctx.session();
    const ticket = () => ({ scope: ctx.scope(), session: ctx.session(), revision: shared?.revision });
    const keys = () => ({
      plans:'repopress.studio.plans.'+ctx.scope(), weekly:'repopress.studio.weekly.'+ctx.scope(),
      filters:'repopress.editor.filters.'+ctx.scope(), presets:'repopress.examples.'+ctx.scope(),
      commands:'repopress.pins.'+ctx.state().site+'.commands'
    });
    const local = name => {
      if (name === 'unit') return 'lines';
      if (name === 'added') return 0;
      const value = read(keys()[name], null);
      if (name === 'weekly') return Number.isInteger(value) && value >= 0 && value <= 1000000 ? value : 0;
      if (name === 'plans') return value && typeof value === 'object' && !Array.isArray(value) ? value : {};
      if (!Array.isArray(value)) return [];
      if (name === 'commands') {
        // Older versions stored localized titles. Resolve both languages even
        // if the device has changed its UI language since that first save.
        const commands = commandList(key => key);
        const ids = value.filter(item => typeof item === 'string').map(old =>
          commands.find(c => c.label === old || c.id === old || window.RepoPressEnglish?.[c.label] === old)?.id);
        return [...new Set(ids.filter(Boolean))];
      }
      const named = value.filter(item => item && typeof item.name === 'string' && item.name.trim());
      if (name === 'presets') return named.filter(item =>
        typeof item.instruction === 'string' && typeof item.example === 'string')
        .map(({ name, instruction, example }) => ({ name, instruction, example }));
      return named.filter(item => ['query','scope','group','sort'].every(k => typeof item[k] === 'string'))
        .map(({ name, query, scope, sort, group }) => ({ name, query, scope, sort, group }));
    };
    const get = name => shared ? shared[name] : local(name);
    const request = () => ({
      siteID:ctx.state().site, recoveryScope:ctx.recoveryScope(),
      includeLocal:Boolean($('includeLocalToggle')?.checked)
    });
    function clear() {
      ++epoch; ++stamp; shared = null; pending = false; reading = false;
      for (const id of ['favorite-filters','ai-examples']) $(id)?.close();
    }
    function samePlans(a,b) {
      const keys = Object.keys(a);
      return keys.length === Object.keys(b).length && keys.every(id =>
        a[id].series === b[id]?.series && a[id].date === b[id]?.date);
    }
    function install(data) {
      const { edited, ...value } = data;
      const active = ctx.state().current;
      if (edited && active?.id === edited.id && active.version === edited.before) {
        active.version = edited.after;
        if (ctx.state().dirty) ctx.stash();
      }
      if (!shared || shared.revision !== value.revision || shared.added !== value.added ||
          !samePlans(shared.plans,value.plans)) ++stamp;
      shared = value;
    }
    function fromList(value, generation) {
      if (generation !== epoch || pending) return;
      ++epoch;
      reading = false;
      if (value?.revision) install(value);
      else if (shared) clear();
    }
    async function refresh(force = false) {
      if (!shared || pending || reading || !ctx.session() || !ctx.state().online ||
          (!force && (document.hidden || !ctx.state().writing))) return;
      const target = ticket(), generation = epoch, prior = stamp;
      reading = true;
      try {
        const result = await ctx.api(route, { ...request(), ...(!force && {knownRevision: target.revision}) });
        if (generation !== epoch || !current(target) || result.unchanged || !result.revision) return;
        if (result.planUpdate) {
          if (result.revision !== shared?.revision) return;
          install({ ...shared, plans:result.plans, added:result.added });
        } else install(result);
        if (prior !== stamp) ctx.refreshControls();
      } catch (error) {
        if (force && current(target)) notice(error.message, true);
      } finally { if (generation === epoch) reading = false; }
    }
    const stale = () => notice(ui('写作偏好已在其他设备更改，请重新打开后再保存。'),true);
    async function save(target, changes) {
      if (!current(target) || !target.scope || !target.session) return false;
      if (pending) { notice(ui('正在保存写作偏好，请稍候。'),true); return false; }
      if (!shared && target.revision === undefined) {
        for (let [name, value] of Object.entries(changes)) {
          if (name === 'plans') {
            const plans = local('plans');
            for (const edit of value) plans[edit.id] = edit.value;
            value = plans;
          }
          if (!write(keys()[name],value)) { notice(ui('浏览器无法保存偏好。'),true); return false; }
        }
        ++stamp;
        return true;
      }
      if (!shared || target.revision !== shared.revision) { stale(); return false; }
      pending = true; reading = false;
      const generation = ++epoch;
      try {
        const result = await ctx.api(route, { ...request(), revision:target.revision, changes,
          editingID:ctx.state().current?.id });
        if (generation !== epoch || !current(target)) return false;
        if (!result?.revision) throw new Error(ui('未能保存写作偏好。'));
        install(result);
        return true;
      } catch (error) {
        if (generation !== epoch || !current(target)) return false;
        if (error.status === 409) {
          pending = false;
          await refresh(true);
          if (current(target)) stale();
        } else notice(error.message || ui('未能保存写作偏好。'),true);
        return false;
      } finally {
        if (generation === epoch) { pending = false; ++epoch; }
      }
    }
    function importControl(rows) {
      if (!shared) return null;
      // Record successful imports on this device. Keep the old data, but do
      // not offer it again after a user deletes the shared copy elsewhere.
      const marker = 'repopress.studio.merged.'+ctx.scope(), prior = read(marker,{});
      const previous = key => new Set(Array.isArray(prior?.[key]) ? prior[key] : []);
      const group = node('details'), target = ticket(), choices = [];
      const offer = (key, title, labels, value, ids) => {
        if (!ids.length) return;
        const box = node('input');
        box.type='checkbox'; box.checked=true;
        choices.push({key, box, value, ids});
        group.append(field(title+' · '+ids.length,box),node('p',labels.join(' · '),'muted'));
      };
      group.append(node('summary',ui('合并本机写作偏好')),
        node('p',ui('仅合并本站缺少的计划、筛选、命令收藏和 AI 范例。连接此工作区的设备都能查看，原有项目不会被覆盖。'),'muted'));
      for (const key of ['filters','presets']) {
        const used = previous(key), merged = [...get(key)], names = [];
        for (const item of merged) used.add(item.name.normalize());
        for (const item of local(key)) {
          if (merged.length >= 16 || item.name.trim() !== item.name || item.name.length > 40 ||
              /[\u0000-\u001f\u007f-\u009f]/u.test(item.name) || used.has(item.name.normalize())) continue;
          if (key === 'presets' && (!item.instruction.trim() || item.instruction.length > 4000 ||
              item.example.length > 2800)) continue;
          if (key === 'filters' && (item.query.length > 2048 ||
              ![['article-filter','scope'],['draft-sort','sort'],['listGroupBy','group']].every(([id,field]) =>
                Array.from($(id).options).some(o=>o.value===item[field])))) continue;
          used.add(item.name.normalize());
          merged.push(item); names.push(item.name);
        }
        offer(key,key==='filters'?ui('常用筛选'):ui('写作预设与范例'),names,merged,names.map(n=>n.normalize()));
      }
      const known = previous('commands'), favorites = get('commands');
      const ids = local('commands').filter(id=>!known.has(id) && !favorites.includes(id)).slice(0,24-favorites.length);
      const commands = commandList();
      offer('commands',ui('收藏命令'),ids.map(id=>commands.find(c=>c.id===id)?.label || id),[...favorites,...ids],ids);
      const plans = local('plans'), edits = [], titles = [], imported = previous('plans');
      for (const row of rows) {
        const entry = plans[row.id];
        if (imported.has(row.id) || shared.plans[row.id] || (!entry?.series && !entry?.date)) continue;
        const series = entry.series ?? '', date = entry.date ?? '';
        if (typeof series !== 'string' || series.length > 60 || typeof date !== 'string' ||
            (date && (!/^\d{4}-\d{2}-\d{2}$/.test(date) || !Number.isFinite(Date.parse(date))))) continue;
        edits.push({id:row.id,previous:{series:'',date:''},value:{series:series.trim(),date}});
        titles.push(row.title || ui('无标题文章'));
        if (edits.length === 128) break;
      }
      offer('plans',ui('系列与复查'),titles,edits,edits.map(edit=>edit.id));
      if (shared.unit === 'lines' && !shared.weekly && local('weekly') && !previous('weekly').has(local('weekly'))) {
        offer('weekly',ui('本周目标（新增行数）'),[String(local('weekly'))],local('weekly'),[local('weekly')]);
      }
      if (!choices.length) return null;
      group.append(button(ui('合并到当前站点'),async()=>{
        if (!group.isConnected || !current(target)) return;
        const selected = choices.filter(item=>item.box.checked);
        if (!selected.length) return;
        const changes = Object.fromEntries(selected.map(({key,value})=>[key,value]));
        if (!await save(target,changes) || !current(target)) return;
        const merged = {...prior};
        for (const {key,ids} of selected) merged[key]=[...previous(key),...ids];
        write(marker,merged);
        group.remove();
        ctx.refreshControls();
      }));
      return group;
    }
    window.addEventListener('workbench-disconnect',clear);
    window.addEventListener('focus',()=>void refresh());
    document.addEventListener('visibilitychange',()=>{if (!document.hidden) void refresh();});
    window.setInterval(()=>void refresh(),30000);
    return { get, ticket, save, fromList, clear, refresh, importControl, current,
      registerCommands(fn){commandList=fn;},
      get enabled(){return !!shared;}, get epoch(){return epoch;}, get stamp(){return stamp;} };
  }

  function setupQueries(ctx,searchWorkspace,mergeSavedQueries) {
    const { $,ui,stored,remember }=ctx;
    const {node,button,read,write}=window.RepoPressFlow;
    const key=name=>ctx.getPinKey()+'.'+name;
    const preference=id=>{
      const index=ctx.preferences.get('commands').indexOf(id);
      return index<0?0:24-index;
    };
    function favorite({id,label}) {
      const target=ctx.preferences.ticket();
      const control=button(preference(id)?'★':'☆',async()=>{
        const items=ctx.preferences.get('commands');
        if (!items.includes(id) && items.length >= 24) {
          ctx.notice(ui('最多收藏 24 条命令，请先取消一条收藏。'),true);
          return;
        }
        const commands=items.includes(id)?items.filter(v=>v!==id):[id,...items];
        await ctx.preferences.save(target,{ commands });
        if (!ctx.preferences.current(target) || !control.isConnected) return;
        searchWorkspace();
        Array.from($('global-results').querySelectorAll('.command-pin')).find(b=>b.dataset.label===label)?.focus();
      },'command-pin');
      control.setAttribute('aria-pressed',String(!!preference(id)));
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

  // Reserve the rail and one or two 6px handles before dividing the window.
  // A saved preference is only constrained for display, never on window resize.
  function splitterLimits(id, width, inspectorOpen, extent = 0) {
    if (id === 'editorSplitter') {
      if (width < 900 || !extent) return [25, 75];
      const minimum = Math.min(50, Math.ceil(18000 / extent));
      const maximum = Math.max(50, Math.floor(100 - 21000 / extent));
      return [Math.max(25, minimum), Math.min(75, maximum)];
    }
    const library = id === 'librarySplitter';
    const [min, max] = library ? [200, 460] : [240, 520];
    if (width < 960) return [min, max];
    // Share spare width equally, giving the Inspector 20px more at the breakpoint.
    const limit = inspectorOpen && width >= 1244
      ? Math.floor((width - 62 - 12 - 550) / 2) + (library ? -10 : 10)
      : width - 62 - 6 - 480;
    return [min, Math.max(min, Math.min(max, limit))];
  }

  function initSplitters(getElement) {
    const workspace = getElement('workspace');
    const pages = workspace.querySelector('.editor-pages');
    const profile = () => innerWidth < 651 ? 'phone' : innerWidth < 1101 ? 'tablet' : 'desktop';
    const configs = [
      ['librarySplitter', 'libraryWidth', '--library-width', workspace.querySelector('.library')],
      ['inspectorSplitter', 'inspectorWidth', '--inspector-width', getElement('inspector')],
      ['editorSplitter', 'editorSplit', '--editor-split', pages.querySelector('.source-editor')]
    ];
    for (const [id, name, prop, pane] of configs) {
      const handle = getElement(id);
      const editor = id === 'editorSplitter', sign = id === 'inspectorSplitter' ? -1 : 1;
      const key = 'repopress.' + name, unit = editor ? '%' : 'px';
      const axis = () => editor && innerWidth < 900 ? 'clientY' : 'clientX';
      const css = document.documentElement.style;
      let size, preference, min, max, extent, cancel;
      const layoutKey = () => [workspace.hidden, document.body.dataset.area, workspace.classList.contains('inspector-open'),
        workspace.classList.contains('focused-writing')].join('/');
      let lastLayout;
      function measure() {
        const rect = pane.getBoundingClientRect();
        const span = axis() === 'clientY' ? rect.height : rect.width;
        return editor ? (extent && span ? span / extent * 100 : 50) : span;
      }
      const clamp = next => Math.max(min, Math.min(max, Math.round(next * 10) / 10));
      function show(next) {
        const value = clamp(next);
        const text = value + unit;
        if (css.getPropertyValue(prop) !== text) css.setProperty(prop, text);
        handle.setAttribute('aria-valuenow', String(Math.round(value)));
        return value;
      }
      function restore() {
        if (preference != null) show(preference);
        else {
          if (css.getPropertyValue(prop)) css.removeProperty(prop);
          handle.setAttribute('aria-valuenow', String(Math.round(Math.min(max, Math.max(min, measure())))));
        }
      }
      function refresh() {
        if (cancel) cancel();
        lastLayout = layoutKey();
        if (size !== profile()) {
          size = profile();
          preference = null;
          try {
            const saved = parseFloat(localStorage.getItem(key + '.' + size) ?? localStorage.getItem(key) ?? '');
            const [low, high] = splitterLimits(id, 0, false);
            if (saved >= low && saved <= high) preference = saved;
          } catch {}
        }
        extent = editor ? (axis() === 'clientY' ? pages.clientHeight : pages.clientWidth) : 0;
        [min, max] = splitterLimits(id, innerWidth, workspace.classList.contains('inspector-open'), extent);
        handle.setAttribute('aria-valuemin', String(min));
        handle.setAttribute('aria-valuemax', String(max));
        restore();
      }
      function persist(next, base) {
        if (clamp(next) === clamp(base)) return restore();
        const value = show(next);
        preference = value;
        try { localStorage.setItem(key + '.' + size, String(value)); } catch {}
      }
      refresh();
      window.addEventListener('resize', refresh);
      if (editor) new ResizeObserver(refresh).observe(pages);
      else {
        const layout = new MutationObserver(() => {
          if (layoutKey() !== lastLayout) refresh();
        });
        layout.observe(workspace, {attributes:true, attributeFilter:['class','hidden']});
        layout.observe(document.body, {attributes:true, attributeFilter:['data-area']});
      }

      handle.addEventListener('pointerdown', event => {
        if (event.button !== 0 || cancel || event.isPrimary === false) return;
        event.preventDefault();
        refresh();
        const coordinate = axis(), start = event[coordinate], base = measure();
        const scale = editor ? 100 / (extent || 1) : sign;
        const pointer = event.pointerId;
        let frame, next;
        const move = e => {
          if (e.pointerId !== pointer) return;
          next = base + (e[coordinate] - start) * scale;
          if (frame == null) frame = requestAnimationFrame(() => { frame = null; show(next); });
        };
        const end = e => {
          if (e.pointerId !== pointer) return;
          const delta = e[coordinate] - start;
          finish();
          if (e.type === 'pointerup' && delta) persist(base + delta * scale, base);
          else restore();
        };
        // Consume Escape before the document shortcut can close the Inspector.
        const escape = e => {
          if (e.key !== 'Escape') return;
          e.preventDefault();
          e.stopPropagation();
          cancel();
        };
        function finish() {
          if (frame != null) cancelAnimationFrame(frame);
          handle.classList.remove('dragging');
          window.removeEventListener('pointermove', move);
          window.removeEventListener('pointerup', end);
          window.removeEventListener('pointercancel', end);
          handle.removeEventListener('lostpointercapture', end);
          window.removeEventListener('blur', cancel);
          window.removeEventListener('keydown', escape, {capture:true});
          cancel = null;
          if (handle.hasPointerCapture?.(pointer)) handle.releasePointerCapture(pointer);
        }
        cancel = () => { finish(); restore(); };
        handle.classList.add('dragging');
        handle.setPointerCapture?.(pointer);
        window.addEventListener('pointermove', move);
        window.addEventListener('pointerup', end);
        window.addEventListener('pointercancel', end);
        handle.addEventListener('lostpointercapture', end);
        window.addEventListener('blur', cancel);
        window.addEventListener('keydown', escape, {capture:true});
      });

      handle.addEventListener('keydown', event => {
        const keys = axis() === 'clientY' ? ['ArrowUp','ArrowDown'] : ['ArrowLeft','ArrowRight'];
        if (cancel || ![...keys,'Home','End'].includes(event.key)) return;
        event.preventDefault();
        const step = editor ? (event.shiftKey ? 5 : 2) : (event.shiftKey ? 40 : 16);
        const delta = (event.key === keys[1] ? step : -step) * sign;
        const base = measure();
        persist(event.key === 'Home' ? min : event.key === 'End' ? max : base + delta, base);
      });
    }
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
    const { $,ui,modal,preferences:prefs }=ctx;
    const {node,button,field}=window.RepoPressFlow;
    $('ai-example').onclick=()=>{
      const dlg=modal('ai-examples',ui('写作预设与范例'));
      const list=node('div',null,'tool-picks'),status=node('p',null,'muted');
      status.setAttribute('role','status');
      let items=prefs.get('presets'),target=prefs.ticket();
      const name=node('input'), instruction=node('textarea'),example=node('textarea');
      name.maxLength=40;instruction.rows=3;instruction.maxLength=4000;example.rows=5;example.maxLength=2800;
      async function update(presets) {
        if (presets.length>16) {status.textContent=ui('最多保存 16 项，请先移除一项。');return;}
        const ok=await prefs.save(target,{presets});
        if (!prefs.current(target) || !dlg.open) return;
        if (!ok) {status.textContent=ui('保存失败，请重新打开以查看最新内容。');return;}
        items=prefs.get('presets');target=prefs.ticket();status.textContent=ui('已保存');paint();
      }
      function paint() {
        list.replaceChildren();
        for(const item of items) {
          list.append(button(item.name,()=>{
            name.value=item.name;instruction.value=item.instruction;example.value=item.example;
          }),button(ui('移除'),()=>update(items.filter(i=>i.name!==item.name))));
        }
      }
      const hint=prefs.enabled
        ? ui('保存后，本站其他设备可查看写作要求与范例。填入对话后仍需手动发送。')
        : ui('预设保存在本浏览器。填入对话后可继续编辑，点击发送才会提交。');
      dlg.append(node('p',hint,'muted'),list,
        field(ui('预设名称'),name),field(ui('写作要求'),instruction),field(ui('参考范例'),example),status,
        button(ui('保存预设'),()=>{
          const title=name.value.trim();
          if(!title || !instruction.value.trim()) return (title ? instruction : name).focus();
          void update([{name:title,instruction:instruction.value,example:example.value},
            ...items.filter(i=>i.name!==title)]);
        }),button(ui('填入对话'),()=>{
          if(!prefs.current(target)) return dlg.close();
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
  const exported={pairingGuide,writingPreferences,setupQueries,personalize,selectionDiff,selectionChange,splitterLimits,initSplitters};
  if(typeof window!=='undefined') window.RepoPressTools=exported;
  if(typeof module!=='undefined') module.exports=exported;
})();
