'use strict';

(() => {
  const defaults = ['undo','h2','bold','bullet','upload','link'];
  const core = typeof window === 'undefined' ? require('./workbench-core.js') : window.RepoPressCore;
  const shortcuts = {
    palette: { key:'k', shift:true },
    shortcuts: { key:'/', alt:true },
    link: { key:'k', editing:true },
    comment: { key:'/', editing:true }
  };
  function shortcutAction(event, editing) {
    if (event.isComposing || event.keyCode === 229 || event.defaultPrevented || Boolean(event.metaKey) === Boolean(event.ctrlKey) ||
        event.getModifierState?.('AltGraph')) return null;
    // Option+/ can produce ÷ on Apple keyboards.
    const key = event.altKey && event.code === 'Slash' ? '/' : event.key.toLowerCase();
    return Object.keys(shortcuts).find(action => {
      const spec = shortcuts[action];
      return key === spec.key && (!spec.editing || editing) &&
        Boolean(event.shiftKey) === Boolean(spec.shift) && Boolean(event.altKey) === Boolean(spec.alt);
    }) ?? null;
  }
  function shortcutLabel(action, mac) {
    const {key, shift, alt} = shortcuts[action];
    const modifiers = mac ? (alt ? '⌥' : '') + (shift ? '⇧' : '') + '⌘'
      : 'Ctrl+' + (alt ? 'Alt+' : '') + (shift ? 'Shift+' : '');
    return modifiers + key.toUpperCase();
  }
  function commentRange(text, start, end) {
    const from = start === end && start ? text.lastIndexOf('\n', start - 1) + 1 : start;
    const next = start === end ? text.indexOf('\n', end) : end;
    const to = next < 0 ? text.length : next;
    const chunk = text.slice(from, to);
    const wrapped = /^(\s*)<!-- ?([\s\S]*?) ?-->(\s*)$/.exec(chunk);
    const replacement = wrapped ? wrapped[1] + wrapped[2] + wrapped[3] : '<!-- ' + chunk + ' -->';
    return { from, to, replacement, selectFrom:from, selectTo:from + replacement.length };
  }

  function slashStart(text, offset) {
    const start = offset ? text.lastIndexOf('\n', offset - 1) + 1 : 0;
    const prefix = text.slice(start, offset);
    if (/^(?: {4}| {0,3}\t)/.test(prefix)) return false;
    // Match the native editor's structural prefixes, never an ordinary path in prose.
    let rest = prefix.trimStart();
    while (rest) {
      const marker = /^(?:>|[-+*][ \t]+(?:\[[ xX]\][ \t]+)?|[0-9]+[.)][ \t]+)/.exec(rest);
      if (!marker) return false;
      rest = rest.slice(marker[0].length).trimStart();
    }
    let fence = null;
    if (start) {
      for (const line of text.slice(0, start).split('\n')) {
        fence = core.fenceAfterLine(line, fence);
      }
    }
    return !fence;
  }

  // Use the toolbar formatter for the snippet and the caret/selection inside it.
  // Local results are ready before a fast Return, even on a disconnected device.
  function slashCandidates({query, start, end}, format, ui, actionFor = () => null) {
    const commands = [
      ['h2', ui('二级标题')], ['h1', ui('一级标题 · H1')], ['h3', ui('三级标题')],
      ['table', ui('表格')], ['code', ui('代码块'), 'codeblock'], ['callout', ui('提示块')],
      ['quote', ui('引用')], ['list', ui('无序列表'), 'bullet'], ['ol', ui('有序列表'), 'numbered'],
      ['task', ui('任务列表')], ['link', ui('插入链接')],
      ['upload', ui('插入图片'), null, 'upload'], ['source', ui('素材'), null, 'reference-picker'],
      ['block', ui('插入块'), null, 'insert-block']
    ];
    const term = query.toLowerCase();
    const result = [];
    for (const [name, detail, kind = name, tool] of commands) {
      if (!name.includes(term) && !detail.toLowerCase().includes(term)) continue;
      const invoke = tool && actionFor(tool);
      if (tool && !invoke) continue;
      const edit = kind && format(kind, '', 0, 0);
      if (!edit && !invoke) continue;
      const candidate = {
        title:'/' + name, detail, expectedText:'/' + query, range:{location:start, length:end - start},
        replacement:edit?.replacement ?? '', invoke,
        selection:{location:start + (edit?.selectFrom ?? 0), length:edit ? edit.selectTo - edit.selectFrom : 0}
      };
      if (name === term) result.unshift(candidate);
      else result.push(candidate);
    }
    return result;
  }

  function mergeSlashCandidates(local, remote) {
    const names = new Set(local.map(item => item.title));
    return local.concat(remote.filter(item => {
      const name = item.id?.startsWith('slash-') ? '/' + item.id.slice(6) : item.title;
      return !names.has(name);
    }));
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
  function connectFormatControls(formatBar) {
    const formatControls = formatBar.querySelectorAll('button[data-format], button[data-fmt], select');
    let formatState;
    return (disabled, editHistory) => {
      const canUndo = Boolean(editHistory?.undo.length);
      const canRedo = Boolean(editHistory?.redo.length);
      if (formatState?.disabled === disabled && formatState.canUndo === canUndo && formatState.canRedo === canRedo) return;
      formatState = {disabled, canUndo, canRedo};
      for (const control of formatControls) {
        const kind = control.dataset.format || control.dataset.fmt;
        control.disabled = disabled || (kind === 'undo' && !canUndo) || (kind === 'redo' && !canRedo);
      }
    };
  }

  // The textarea owns input, selection, undo and scrolling. Its read-only
  // mirror is shown only when their wrapping and scroll extents agree.
  function connectSourceHighlight(field, mirror) {
    const host = field.parentElement;
    const metrics = ['fontFamily', 'fontSize', 'fontStyle', 'fontWeight', 'fontStretch',
      'fontVariant', 'fontKerning', 'fontFeatureSettings', 'fontVariationSettings',
      'lineHeight', 'letterSpacing', 'wordSpacing', 'tabSize', 'textIndent', 'textAlign',
      'whiteSpace', 'overflowWrap', 'wordBreak', 'lineBreak', 'hyphens', 'direction',
      'paddingTop', 'paddingRight', 'paddingBottom', 'paddingLeft'];
    let source = '', diagnostics = null, rows = [], frame = 0;
    let composing = false, needsPaint = false;

    function describeLines(lines) {
      let opened = '';
      return lines.map((line, index) => {
        const fence = /^ {0,3}(\x60{3,}|~{3,})(.*)$/.exec(line);
        const code = Boolean(opened || fence);
        if (fence) {
          if (!opened) opened = fence[1];
          else if (fence[1].startsWith(opened) && !fence[2].trim()) opened = '';
        }
        const heading = !code && /^ {0,3}(#{1,6})\s/.exec(line);
        const marker = !code && !heading && /^\s*(?:[-*+]|\d+[.)]|>)\s+/.exec(line);
        const kind = diagnostics?.has(index + 1) ? 'md-diagnostic'
          : code ? 'md-code' : heading ? 'md-heading' : marker ? 'md-marker' : '';
        // A final empty line needs a line box, but a nonempty last line
        // must not gain a newline (or an extra scrollable line).
        const text = index + 1 < lines.length ? line + '\n' : line || '\u200b';
        return {text, kind, level:heading ? heading[1].length : 0, marker:marker ? marker[0].length : 0};
      });
    }

    function makeLine(row) {
      if (!row.kind) return document.createTextNode(row.text);
      const span = document.createElement('span');
      span.className = row.kind;
      if (row.level) span.dataset.level = row.level;
      if (row.kind !== 'md-marker') {
        span.textContent = row.text;
        return span;
      }
      const line = document.createElement('span');
      span.textContent = row.text.slice(0, row.marker);
      line.append(span, row.text.slice(row.marker));
      return line;
    }

    function patchLines(lines) {
      const next = describeLines(lines);
      if (!next.some(row => row.kind)) return clearLines();
      if (mirror.childNodes.length !== rows.length) {
        mirror.replaceChildren();
        rows = [];
      }
      const same = (a, b) => a.text === b.text && a.kind === b.kind;
      let first = 0, oldEnd = rows.length, end = next.length;
      while (first < oldEnd && first < end && same(rows[first], next[first])) first++;
      while (oldEnd > first && end > first && same(rows[oldEnd - 1], next[end - 1])) {
        oldEnd--;
        end--;
      }
      // Recompute fence state throughout, but keep unchanged DOM lines in
      // place even when an edit shifted the entire suffix up or down.
      const anchor = mirror.childNodes[oldEnd] || null;
      const fragment = document.createDocumentFragment();
      for (let i = first; i < end; ++i) fragment.append(makeLine(next[i]));
      for (let i = oldEnd; i > first; --i) mirror.childNodes[i - 1].remove();
      if (first < end) mirror.insertBefore(fragment, anchor);
      rows = next;
    }

    function syncScroll() {
      if (composing || !rows.length) return;
      if (mirror.scrollTop !== field.scrollTop) mirror.scrollTop = field.scrollTop;
      if (mirror.scrollLeft !== field.scrollLeft) mirror.scrollLeft = field.scrollLeft;
    }

    function nativeText() {
      host.classList.remove('has-source-colors');
    }

    function clearLines() {
      nativeText();
      if (rows.length) mirror.replaceChildren();
      rows = [];
    }

    function align() {
      frame = 0;
      if (composing || !source || source !== field.value) return nativeText();
      if (!field.clientWidth || !field.clientHeight) return nativeText();
      if (!needsPaint && !rows.length) return;
      const lines = needsPaint ? source.split('\n', 3001) : null;
      needsPaint = false;
      if (lines && lines.length > 3000) return clearLines();
      const style = getComputedStyle(field);
      const rect = field.getBoundingClientRect(), parent = host.getBoundingClientRect();
      // Preserve subpixel flex and zoom geometry. Only deduct the space
      // occupied by real scrollbars, including a possible left-hand gutter.
      const geometry = {
        left: rect.left - parent.left - host.clientLeft + field.clientLeft,
        top: rect.top - parent.top - host.clientTop + field.clientTop,
        width: rect.width - (field.offsetWidth - field.clientWidth),
        height: rect.height - (field.offsetHeight - field.clientHeight)
      };
      const values = metrics.map(key => style[key]);
      for (const [key, value] of Object.entries(geometry)) {
        if (mirror.style[key] !== value + 'px') mirror.style[key] = value + 'px';
      }
      metrics.forEach((key, i) => {
        if (values[i] && mirror.style[key] !== values[i]) mirror.style[key] = values[i];
      });
      if (lines) patchLines(lines);
      if (!rows.length) return;
      syncScroll();
      const aligned = Math.abs(mirror.scrollHeight - field.scrollHeight) <= 1 &&
        Math.abs(mirror.scrollWidth - field.scrollWidth) <= 1 &&
        Math.abs(mirror.scrollTop - field.scrollTop) <= 1 &&
        Math.abs(mirror.scrollLeft - field.scrollLeft) <= 1;
      host.classList.toggle('has-source-colors', aligned);
    }

    function layout() {
      if (!frame && !composing && source) frame = requestAnimationFrame(align);
    }
    function update(text, issues) {
      if (!text || text.length > 120000) {
        source = '';
        diagnostics = null;
        needsPaint = false;
        clearLines();
        return;
      }
      source = text;
      diagnostics = issues;
      needsPaint = true;
      layout();
    }
    field.addEventListener('scroll', syncScroll, {passive:true});
    field.addEventListener('compositionstart', () => { composing = true; nativeText(); });
    field.addEventListener('compositionend', () => { composing = false; layout(); });
    if (typeof ResizeObserver === 'function') {
      // A centered, fixed-measure field can move without changing its size.
      const observer = new ResizeObserver(layout);
      observer.observe(host);
      observer.observe(field);
    }
    window.addEventListener('resize', layout);
    window.visualViewport?.addEventListener('resize', layout);
    document.fonts?.addEventListener?.('loadingdone', layout);
    window.addEventListener('workbench-disconnect', () => {
      if (frame) cancelAnimationFrame(frame);
      frame = 0;
      composing = false;
      update('', null);
    });
    return {update, layout};
  }

  function pasteHints(ui) {
    return {
      table: ui('联网时粘贴至少两行两列的 CSV/TSV 数据，自动生成表格。'),
      link: ui('选中单行文字后粘贴网址，自动生成链接。')
    };
  }

  function activePasteHint(body, hints, online) {
    if (body.readOnly || body.disabled) return '';
    if (!body.textLength) return online ? hints.table : '';
    const start = body.selectionStart, end = body.selectionEnd;
    if (start === end) return '';
    const selected = body.value.slice(start, end);
    if (selected.includes('\n')) return '';
    const label = selected.trim();
    return label && !/^https?:\/\//i.test(label) ? hints.link : '';
  }

  function connect(ctx) {
    const { $, ui, api, notice, modal } = ctx;
    const { node, button, field, read, write } = window.RepoPressFlow;
    const bar = $('format-toolbar'), body = $('body');
    const tools = new Map();
    const compact = window.matchMedia('(max-width:650px)');
    const key = name => 'repopress.editor.' + name;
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
    const hints = pasteHints(ui), pasteStatus = $('smart-paste-hint');
    let previousSourceOnly;
    function updatePasteHint(available, online, sourceOnly) {
      if (previousSourceOnly !== sourceOnly) {
        previousSourceOnly = sourceOnly;
        for (const [id, hint] of Object.entries(hints)) {
          const tool = tools.get(id);
          if (!tool?.el) continue;
          tool.el.title = sourceOnly ? tool.label : tool.label + '\n' + hint;
          if (sourceOnly) tool.el.removeAttribute('aria-description');
          else tool.el.setAttribute('aria-description', hint);
        }
      }
      const text = available && !sourceOnly ? activePasteHint(body, hints, online) : '';
      if (pasteStatus.textContent !== text) pasteStatus.textContent = text;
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
      const maximum = Math.max(1, Math.floor((width - (small ? 62 : 128)) / 47));
      const next = mode + ':' + maximum;
      if (next === previous && !force) return;
      previous = next;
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
    function menu() {
      const { current, busy } = ctx.state();
      if (!current || busy) return;
      const scope = ctx.scope(), article = current.id;
      const dlg = modal('format-menu',ui('更多格式'));
      more.setAttribute('aria-expanded','true');
      dlg.onclose = () => more.setAttribute('aria-expanded','false');
      const grid = node('div',null,'tool-picks');
      const invoke = action => {
        dlg.close();
        if (ctx.scope() === scope && ctx.state().current?.id === article && !ctx.state().busy) action();
      };
      for (const t of tools.values()) {
        if (t.el?.hidden) continue;
        const b = button(t.label, () => invoke(t.invoke));
        b.disabled = !!t.el?.disabled;
        grid.append(b);
      }
      if (!ctx.sourceOnly && !current.sourceOnly) {
        dlg.append(node('p', Object.values(hints).join(' '), 'muted'));
      }
      dlg.append(grid,button(ui('自定义写作工具'), () => invoke(customization)));
      dlg.showModal();
      grid.querySelector('button:not(:disabled)')?.focus();
    }
    more.onclick = menu;
    body.addEventListener('input', e => {
      if (!e.isComposing && compact.matches && read(key('collapse'),true) && !$('editor').classList.contains('compact-heading'))
        ctx.setCompactHeading(true);
    });
    if (typeof ResizeObserver === 'function') new ResizeObserver(() => layout()).observe(bar);
    new MutationObserver(()=>layout(true)).observe(bar,{subtree:true,attributes:true,attributeFilter:['hidden']});
    window.addEventListener('resize', () => layout());
    layout();
    function filters() {
      const prefs=ctx.preferences, dlg=modal('favorite-filters',ui('常用筛选'));
      const list=node('section',null,'tool-picks'), name=node('input'), status=node('p',null,'muted');
      status.setAttribute('role','status');
      name.maxLength=40;
      let saved=prefs.get('filters'), target=prefs.ticket();
      async function update(filters) {
        const ok=await prefs.save(target,{filters});
        if (!prefs.current(target) || !dlg.open) return;
        if (!ok) { status.textContent=ui('保存失败，请重新打开以查看最新内容。');return; }
        saved=prefs.get('filters');target=prefs.ticket();name.value='';status.textContent='';paint();
      }
      function paint() {
        list.replaceChildren();
        for (const item of saved) {
          const row=node('div',null,'button-row');
          row.append(button(item.name,()=>{
            if (!prefs.current(target)) return dlg.close();
            const filter=$('article-filter');
            const supported=Array.from(filter.options).some(o=>o.value===item.scope && !o.hidden);
            if (!supported) {status.textContent=ui('当前站点不支持该筛选。');return;}
            $('draft-sort').value=item.sort; $('listGroupBy').value=item.group;
            $('search').value=item.query;
            dlg.close();
            ctx.filter(item.scope);
            ctx.search();
          }),button(ui('移除'),()=>update(saved.filter(v=>v.name!==item.name))));
          list.append(row);
        }
      }
      if (prefs.enabled) dlg.append(node('p',ui('筛选名称和搜索词会同步至当前站点。'),'muted'));
      dlg.append(list,field(ui('筛选名称'),name),status,button(ui('保存当前筛选'),()=>{
        if (!name.value.trim()) return name.focus();
        const entry={name:name.value.trim(),scope:$('article-filter').value,sort:$('draft-sort').value,
          group:$('listGroupBy').value,query:$('search').value};
        const next=[entry,...saved.filter(x=>x.name!==entry.name)];
        if (next.length>16) {status.textContent=ui('最多保存 16 项，请先移除一项。');return;}
        void update(next);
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
    return {
      updatePasteHint,
      slashCandidates: trigger => slashCandidates(trigger, window.RepoPressWriting.formattedRange, ui, id => {
        const tool = tools.get(id);
        if (!tool?.el || tool.el.hidden || tool.el.disabled) return null;
        if (id === 'reference-picker' && $('library-nav').hidden && $('reading-nav').hidden) return null;
        return tool.invoke;
      })
    };
  }
  const exported={ connect, citation, sourceLine, slashStart, slashCandidates, mergeSlashCandidates,
    shortcutAction, shortcutLabel, commentRange, connectFormatControls, connectSourceHighlight, pasteHints };
  if(typeof window!=='undefined') window.RepoPressEditor=exported;
  if(typeof module!=='undefined') module.exports=exported;
})();
