'use strict';

(() => {
  const identityUI = key => key;

  function renderTaskCenter(badge, listEl, taskFeed, ui = identityUI) {
    if (badge) {
      badge.textContent = String(taskFeed.length);
      badge.classList.toggle('hidden', taskFeed.length === 0);
    }
    if (!listEl) return;
    if (!taskFeed.length) {
      const empty = document.createElement('li');
      empty.className = 'muted';
      empty.textContent = ui("暂无近期任务记录。");
      listEl.replaceChildren(empty);
      return;
    }
    const rows = taskFeed.map(entry => {
      const li = document.createElement('li');
      li.className = 'task-center-item' + (entry.isError ? ' is-error' : '');
      const label = document.createElement('span');
      const timeText = entry.at.toLocaleTimeString(document.documentElement.lang, { hour: '2-digit', minute: '2-digit' });
      label.textContent = timeText + ' · ' + entry.title;
      const status = document.createElement('span');
      status.className = 'task-center-status';
      status.textContent = entry.status;
      li.append(label, status);
      return li;
    });
    listEl.replaceChildren(...rows);
  }

  function renderWritingTabs(nav, items, actions, ui) {
    const focus = nav.contains(document.activeElement) ? document.activeElement : null;
    const focusID = focus?.closest('[data-article]')?.dataset.article;
    const previousOffset = nav.scrollLeft;
    const previousID = nav.querySelector('[aria-current]')?.parentElement.dataset.article;
    nav.hidden = !items.length || (items.length === 1 && items[0].active && !items[0].pinned);
    let dragged;
    const chips = items.map((item, index) => {
      const chip = document.createElement('span');
      chip.className = 'writing-tab';
      chip.dataset.article = item.id;
      chip.draggable = true;
      chip.dataset.dirty = String(item.dirty);
      chip.addEventListener('dragstart', event => {
        dragged = item;
        event.dataTransfer.effectAllowed = 'move';
        event.dataTransfer.setData('application/x-repopress-tab', item.id);
      });
      chip.addEventListener('dragover', event => {
        if (!dragged || dragged === item || dragged.pinned !== item.pinned) return;
        event.preventDefault();
        chip.classList.add('drop-target');
      });
      chip.addEventListener('dragleave', () => chip.classList.remove('drop-target'));
      chip.addEventListener('dragend', () => {
        dragged = null;
        nav.querySelectorAll('.drop-target').forEach(node => node.classList.remove('drop-target'));
      });
      chip.addEventListener('drop', event => {
        if (!dragged || dragged.pinned !== item.pinned) return;
        event.preventDefault();
        actions.move(dragged.id, item.id);
      });
      const select = document.createElement('button');
      select.type = 'button';
      select.className = 'pinned-tab';
      select.title = item.dirty ? item.title + ' · ' + ui('有未保存修改') : item.title;
      select.textContent = item.title;
      if (item.active) select.setAttribute('aria-current', 'page');
      if (item.pinned) select.setAttribute('aria-label', ui('已固定') + ' · ' + item.title);
      select.onclick = () => actions.select(item.id);
      const close = document.createElement('button');
      close.type = 'button';
      close.className = 'tab-close';
      close.title = item.pinned ? ui('取消固定') : ui('关闭标签页');
      close.setAttribute('aria-label', close.title + ' · ' + item.title);
      if (item.pinned) close.textContent = ui('已固定');
      else close.append(document.querySelector('#outlineClose svg').cloneNode(true));
      close.onclick = () => item.pinned ? actions.pin(item.id) : actions.close([item.id]);
      chip.append(select, close);
      chip.addEventListener('contextmenu', event => {
        event.preventDefault();
        actions.menu(event, item);
      });
      chip.addEventListener('keydown', event => {
        if (event.isComposing || event.metaKey || event.ctrlKey) return;
        if (event.altKey) {
          const offset = { ArrowLeft: -1, ArrowRight: 1 }[event.key];
          const target = items[index + offset];
          if (target && target.pinned === item.pinned) {
            event.preventDefault();
            actions.move(item.id, target.id);
          }
          return;
        }
        if (event.key === 'Delete') { event.preventDefault(); actions.close([item.id]); return; }
        const buttons = [...nav.querySelectorAll('.pinned-tab')];
        const index = buttons.indexOf(select);
        const target = { ArrowLeft: index - 1, ArrowRight: index + 1, Home: 0, End: buttons.length - 1 }[event.key];
        if (Number.isInteger(target)) {
          event.preventDefault();
          buttons[(target + buttons.length) % buttons.length].focus();
        }
      });
      return chip;
    });
    nav.replaceChildren(...chips);
    nav.scrollLeft = previousOffset;
    const active = nav.querySelector('[aria-current]')?.parentElement;
    if (focus) {
      const target = chips.find(chip => chip.dataset.article === focusID) || active;
      target?.querySelector(focus.classList.contains('tab-close') ? '.tab-close' : '.pinned-tab').focus({ preventScroll: true });
    }
    if (active && active.dataset.article !== previousID && !nav.hidden) {
      const bounds = nav.getBoundingClientRect(), tab = active.getBoundingClientRect();
      if (tab.left < bounds.left) nav.scrollLeft += tab.left - bounds.left - 8;
      if (tab.right > bounds.right) nav.scrollLeft += tab.right - bounds.right + 8;
    }
  }

  function connectComparison({ $, ui, candidates, choose, swap, close, core, refresh }) {
    const dialog = $('compare-dialog'), query = $('compare-query'), results = $('compare-results');
    const source = $('body'), reference = $('compare-body'), panel = $('comparison');
    const sync = $('compare-sync');
    function renderCandidates() {
      const term = query.value.trim().toLocaleLowerCase();
      const matches = candidates().filter(row =>
        [row.title, row.route, row.folder].some(value => value?.toLocaleLowerCase().includes(term)));
      const buttons = matches.map(row => {
        const button = document.createElement('button');
        button.type = 'button';
        const label = document.createElement('strong');
        label.textContent = row.title || ui('无标题文章');
        const detail = document.createElement('span');
        detail.textContent = row.localDraft ? ui('本地草稿') : row.route || row.folder || '';
        button.append(label, detail);
        button.onclick = () => { dialog.close(); choose(row.id); };
        return button;
      });
      results.replaceChildren(...(buttons.length ? buttons : [ui('没有匹配的文章。')]));
      results.scrollTop = 0;
    }
    $('compare-article').onclick = () => {
      query.value = '';
      renderCandidates();
      dialog.showModal();
      query.focus();
    };
    $('compare-cancel').onclick = () => dialog.close();
    dialog.addEventListener('close', () => results.replaceChildren());
    query.oninput = renderCandidates;
    dialog.addEventListener('keydown', event => {
      if (event.isComposing) return;
      const first = results.firstElementChild;
      if (event.target === query && event.key === 'Enter') {
        event.preventDefault();
        first?.click();
      } else if (event.key === 'ArrowDown' && (event.target === query || results.contains(event.target))) {
        event.preventDefault();
        (event.target === query ? first : event.target.nextElementSibling)?.focus();
      } else if (event.key === 'ArrowUp' && results.contains(event.target)) {
        event.preventDefault();
        (event.target.previousElementSibling || query).focus();
      }
    });
    $('compare-close').onclick = close;
    $('compare-swap').onclick = swap;
    const chapters = $('compare-chapters'), diff = $('compare-diff'), changes = $('compare-changes');
    const pressed = button => button.getAttribute('aria-pressed') === 'true';
    $('compare-refresh').onclick = refresh;
    function renderChanges() {
      const { rows, truncated } = core.comparisonChanges(reference.value, source.value);
      const note = document.createElement('p');
      note.textContent = rows.length ? ui('− 对照文章　+ 当前正文') : ui('两篇正文相同');
      changes.replaceChildren(note, ...rows.map(row => {
        const line = document.createElement('div');
        line.className = row.kind;
        line.textContent = (row.kind === 'added' ? '+ ' : '− ') + row.line + '  ' + row.text;
        return line;
      }));
      if (truncated) changes.append(ui('仅显示前 600 行差异。'));
    }
    let points, geometry, diffTimer;
    function toggleChanges(show) {
      clearTimeout(diffTimer);
      diff.setAttribute('aria-pressed', String(show));
      changes.hidden = !show;
      reference.hidden = sync.disabled = chapters.disabled = show;
      if (show) renderChanges();
      else changes.replaceChildren();
    }
    diff.onclick = () => toggleChanges(!pressed(diff));
    source.addEventListener('input', () => {
      points = null;
      if (!panel.hidden && pressed(diff)) {
        clearTimeout(diffTimer);
        diffTimer = setTimeout(renderChanges, 160);
      }
    });
    // Measure wrapped text once per layout, not once per heading or on every scroll.
    function headingTops(field, offsets) {
      const measure = document.createElement('div');
      measure.className = 'outline-measure';
      measure.setAttribute('aria-hidden', 'true');
      const style = getComputedStyle(field);
      for (const key of ['font', 'lineHeight', 'whiteSpace', 'letterSpacing', 'padding', 'wordBreak',
        'wordSpacing', 'overflowWrap', 'tabSize']) measure.style[key] = style[key];
      measure.style.width = field.clientWidth + 'px';
      measure.style.boxSizing = 'border-box';
      const text = field.value;
      let start = 0;
      const markers = offsets.map(at => {
        const marker = document.createElement('span');
        measure.append(text.slice(start, at), marker);
        start = at;
        return marker;
      });
      measure.append(text.slice(start));
      field.after(measure);
      const tops = markers.map(marker => marker.offsetTop);
      measure.remove();
      return tops;
    }
    function chapterPoints() {
      const fields = [source, reference];
      const shape = fields.flatMap(field => [field.clientWidth, field.scrollHeight, field.clientHeight]).join(':');
      if (points && shape === geometry) return points;
      geometry = shape;
      const pairs = core.chapterAnchors(source.value, reference.value).slice(0, 1000);
      const ends = fields.map(field => field.scrollHeight - field.clientHeight);
      points = [[0, 0]];
      if (pairs.length && ends.every(n => n > 0)) {
        const tops = fields.map((field, i) => headingTops(field, pairs.map(pair => pair[i])));
        for (let i = 0; i < pairs.length; i++) {
          const pair = [tops[0][i], tops[1][i]];
          if (pair.every((n, j) => n > points.at(-1)[j] && n < ends[j])) points.push(pair);
        }
      }
      points.push(ends);
      return points;
    }
    chapters.onclick = () => {
      const enabled = !pressed(chapters);
      chapters.setAttribute('aria-pressed', String(enabled));
      sync.setAttribute('aria-pressed', 'true');
      align(source, reference);
    };
    // A programmatic scroll emits an asynchronous event. Ignore only its exact echo.
    const offsets = new WeakMap();
    function align(from, to) {
      if (panel.hidden || reference.hidden || !pressed(sync)) return;
      const range = from.scrollHeight - from.clientHeight;
      if (range <= 0 || to.scrollHeight <= to.clientHeight) return;
      to.scrollTop = pressed(chapters) ? core.chapterPosition(chapterPoints(), from.scrollTop, from === reference)
        : from.scrollTop / range * (to.scrollHeight - to.clientHeight);
      offsets.set(to, to.scrollTop);
    }
    for (const [from, to] of [[source, reference], [reference, source]]) {
      from.addEventListener('scroll', () => {
        const expected = offsets.get(from);
        offsets.delete(from);
        if (expected !== from.scrollTop) align(from, to);
      });
    }
    sync.onclick = () => {
      sync.setAttribute('aria-pressed', String(!pressed(sync)));
      if (!pressed(sync)) chapters.setAttribute('aria-pressed', 'false');
      align(source, reference);
    };
    return {
      changed() {
        points = null;
        if (pressed(diff)) renderChanges();
      },
      show(doc, top = 0) {
        points = null;
        $('compare-version').textContent = ui('已保存版本 · 只读');
        const title = doc.title || ui('无标题文章');
        $('comparison-title').textContent = $('comparison-title').title = title;
        reference.value = doc.body;
        if (pressed(diff)) renderChanges();
        panel.hidden = false;
        reference.scrollTop = top;
        offsets.set(reference, reference.scrollTop);
        align(source, reference);
      },
      reset() {
        dialog.close();
        query.value = '';
        panel.hidden = true;
        toggleChanges(false);
        points = null;
        reference.value = '';
        $('comparison-title').textContent = $('comparison-title').title = '';
        results.replaceChildren();
      }
    };
  }

  function initSplitters(getElement) {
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

    for (const cfg of configs) {
      let currentValue = null;
      try {
        const saved = parseFloat(localStorage.getItem(cfg.storageKey) || '');
        if (Number.isFinite(saved) && saved >= cfg.min && saved <= cfg.max) {
          currentValue = saved;
          document.documentElement.style.setProperty(cfg.cssProp, saved + cfg.unit);
        }
      } catch {}

      const splitter = getElement(cfg.id);
      if (!splitter) continue;
      splitter.setAttribute('aria-valuemin', String(cfg.min));
      splitter.setAttribute('aria-valuemax', String(cfg.max));

      const applyValue = (next, persist) => {
        const clamped = Math.round(Math.min(cfg.max, Math.max(cfg.min, next)) * 10) / 10;
        currentValue = clamped;
        document.documentElement.style.setProperty(cfg.cssProp, clamped + cfg.unit);
        splitter.setAttribute('aria-valuenow', String(Math.round(clamped)));
        if (persist) {
          try { localStorage.setItem(cfg.storageKey, String(clamped)); } catch {}
        }
      };
      const initialVal = currentValue ?? (cfg.unit === '%' ? 50 : Math.round(cfg.measure()));
      splitter.setAttribute('aria-valuenow', String(Math.round(Math.min(cfg.max, Math.max(cfg.min, initialVal)))));

      splitter.addEventListener('pointerdown', event => {
        if (event.button !== 0) return;
        event.preventDefault();
        const coordinate = cfg.id === 'editorSplitter' && innerWidth < 900 ? 'clientY' : 'clientX';
        const startX = event[coordinate];
        const startWidth = cfg.measure();
        splitter.classList.add('dragging');
        splitter.setPointerCapture?.(event.pointerId);

        const onMove = moveEvent => {
          applyValue(cfg.compute(startWidth, moveEvent[coordinate] - startX), false);
        };
        const onEnd = endEvent => {
          splitter.classList.remove('dragging');
          window.removeEventListener('pointermove', onMove);
          window.removeEventListener('pointerup', onEnd);
          window.removeEventListener('pointercancel', onEnd);
          applyValue(cfg.compute(startWidth, endEvent[coordinate] - startX), true);
        };
        window.addEventListener('pointermove', onMove);
        window.addEventListener('pointerup', onEnd);
        window.addEventListener('pointercancel', onEnd);
      });

      splitter.addEventListener('keydown', event => {
        if (event.key === 'Home') {
          event.preventDefault();
          applyValue(cfg.min, true);
          return;
        }
        if (event.key === 'End') {
          event.preventDefault();
          applyValue(cfg.max, true);
          return;
        }
        const keys = cfg.id === 'editorSplitter' && innerWidth < 900 ? ['ArrowUp', 'ArrowDown'] : ['ArrowLeft', 'ArrowRight'];
        if (!keys.includes(event.key)) return;
        event.preventDefault();
        const dir = event.key === keys[1] ? 1 : -1;
        const sign = cfg.id === 'inspectorSplitter' ? -dir : dir;
        const delta = (event.shiftKey ? cfg.bigStep : cfg.step) * sign;
        const base = currentValue ?? (cfg.unit === '%' ? 50 : cfg.measure());
        applyValue(base + delta, true);
      });
    }
  }

  function renderSEOCards(container, seo, ui = identityUI) {
    if (!container) return;
    container.replaceChildren();
    const cards = Array.isArray(seo?.cards) ? seo.cards : [];
    if (!cards.length) {
      const empty = document.createElement('p');
      empty.className = 'muted';
      empty.textContent = ui("打开或保存文章后可查看 SEO 与社交卡片预览。");
      container.append(empty);
      return;
    }
    for (const card of cards) {
      const item = document.createElement('article');
      item.className = 'seo-card';
      const kind = document.createElement('span');
      kind.className = 'seo-card-kind';
      kind.textContent = card.displayName || card.kind || '';
      const title = document.createElement('strong');
      title.className = 'seo-card-title';
      title.textContent = card.title || ui("无标题文章");
      const url = document.createElement('span');
      url.className = 'seo-card-url';
      url.textContent = card.url || seo?.canonicalURL || '';
      const desc = document.createElement('p');
      desc.className = 'seo-card-desc';
      desc.textContent = card.description || '';
      item.append(kind, title, url, desc);
      if (card.titleBudget || card.descriptionBudget) {
        const budget = document.createElement('div');
        budget.className = 'seo-budget';
        if (card.titleBudget) {
          const tb = document.createElement('span');
          if (card.titleWithinBudget === false) tb.className = 'over';
          tb.textContent = ui("标题 ") + card.titleBudget;
          budget.append(tb);
        }
        if (card.descriptionBudget) {
          const db = document.createElement('span');
          if (card.descriptionWithinBudget === false) db.className = 'over';
          db.textContent = ui("摘要 ") + card.descriptionBudget;
          budget.append(db);
        }
        item.append(budget);
      }
      container.append(item);
    }
  }

  function renderPublishDetails(diffList, commitsList, result) {
    if (diffList) {
      diffList.replaceChildren();
      const diffs = Array.isArray(result.changedFiles) ? result.changedFiles : [];
      diffList.hidden = diffs.length === 0;
      for (const file of diffs) {
        const item = document.createElement('div');
        item.className = 'diff-item';
        const head = document.createElement('strong');
        head.textContent = (file.kindName || file.status || '') + ' · ' + (file.path || '');
        item.append(head);
        if (file.patch) {
          const pre = document.createElement('pre');
          pre.className = 'diff-patch';
          pre.textContent = file.patch + (file.truncated ? '\n…' : '');
          item.append(pre);
        }
        diffList.append(item);
      }
    }
    if (commitsList) {
      commitsList.replaceChildren();
      const commits = Array.isArray(result.outgoingCommits) ? result.outgoingCommits : [];
      commitsList.hidden = commits.length === 0;
      for (const commit of commits) {
        const li = document.createElement('li');
        const sha = typeof commit.commitSHA === 'string' ? commit.commitSHA.slice(0, 7) : '';
        const paths = Array.isArray(commit.files) ? commit.files.map(f => f.path).join(', ') : '';
        li.textContent = sha + (paths ? ' · ' + paths : '');
        commitsList.append(li);
      }
    }
  }

  function renderCopyComparison(left, right, mac, copy, copyFields, ui = identityUI, diffWindow) {
    left.replaceChildren();
    right.replaceChildren();
    const display = value => Array.isArray(value) ? value.join(' · ') :
      typeof value === 'boolean' ? (value ? ui('是') : ui('否')) : value || '—';
    const leftFields = [], rightFields = [];
    for (const [field, label] of copyFields) {
      if (copy[field] === undefined || (field === 'slug' && mac.slug == null)) continue;
      const original = mac[field] ?? (Array.isArray(copy[field]) ? [] : '');
      if (JSON.stringify(original) === JSON.stringify(copy[field])) continue;
      leftFields.push(ui(label) + ' · ' + display(original));
      rightFields.push(ui(label) + ' · ' + display(copy[field]));
    }
    // Keep the first and last changed lines visible even in a long article.
    const a = mac.body.split('\n'), b = copy.body.split('\n');
    const diff = diffWindow(a, b);
    if (diff.identical) {
      for (const panel of [left, right]) panel.append(ui('正文相同'));
    } else {
      const { start, tail } = diff;
      for (const [panel, lines] of [[left, a], [right, b]]) {
        panel.append(ui('正文') + '\n');
        if (start > 1) panel.append('…\n');
        if (start) panel.append(lines[start - 1] + '\n');
        const mark = document.createElement('mark');
        mark.textContent = lines.slice(start, lines.length - tail).join('\n');
        panel.append(mark);
        if (tail) panel.append('\n' + lines[lines.length - tail]);
        if (tail > 1) panel.append('\n…');
      }
    }
    if (leftFields.length) {
      left.append('\n\n' + leftFields.join('\n'));
      right.append('\n\n' + rightFields.join('\n'));
    }
  }

  function insertMarkdownSyntax(textarea, kind) {
    if (!textarea || textarea.readOnly) return;
    const value = textarea.value;
    const start = textarea.selectionStart ?? value.length;
    const end = textarea.selectionEnd ?? value.length;
    const selected = value.slice(start, end);
    let replacement = '';
    let selStart = start;
    let selEnd = start;
    if (kind === 'h2') {
      const prefix = start > 0 && value[start - 1] !== '\n' ? '\n## ' : '## ';
      const text = selected || '标题';
      replacement = prefix + text;
      selStart = start + prefix.length;
      selEnd = selStart + text.length;
    } else if (kind === 'bold') {
      const text = selected || '粗体文字';
      replacement = '**' + text + '**';
      selStart = start + 2;
      selEnd = selStart + text.length;
    } else if (kind === 'italic') {
      const text = selected || '斜体文字';
      replacement = '*' + text + '*';
      selStart = start + 1;
      selEnd = selStart + text.length;
    } else if (kind === 'code') {
      const text = selected || 'code';
      replacement = '`' + text + '`';
      selStart = start + 1;
      selEnd = selStart + text.length;
    } else if (kind === 'quote') {
      const lines = (selected || '引用内容').split('\n').map(l => '> ' + l).join('\n');
      const prefix = start > 0 && value[start - 1] !== '\n' ? '\n' : '';
      replacement = prefix + lines;
      selStart = start + prefix.length + 2;
      selEnd = start + replacement.length;
    } else if (kind === 'list') {
      const lines = (selected || '列表项').split('\n').map(l => '- ' + l).join('\n');
      const prefix = start > 0 && value[start - 1] !== '\n' ? '\n' : '';
      replacement = prefix + lines;
      selStart = start + prefix.length + 2;
      selEnd = start + replacement.length;
    } else if (kind === 'link') {
      const text = selected || '链接文字';
      replacement = '[' + text + '](https://)';
      selStart = start + text.length + 3;
      selEnd = selStart + 8;
    } else {
      return;
    }
    textarea.value = value.slice(0, start) + replacement + value.slice(end);
    textarea.focus();
    textarea.setSelectionRange(selStart, selEnd);
    textarea.dispatchEvent(new Event('input', { bubbles: true }));
  }

  const exportsObj = {
    insertMarkdownSyntax,
    renderWritingTabs,
    connectComparison,
    renderTaskCenter,
    initSplitters,
    renderSEOCards,
    renderPublishDetails,
    renderCopyComparison
  };

  if (typeof window !== 'undefined') window.RepoPressUI = exportsObj;
  if (typeof module !== 'undefined' && module.exports) module.exports = exportsObj;
})();
