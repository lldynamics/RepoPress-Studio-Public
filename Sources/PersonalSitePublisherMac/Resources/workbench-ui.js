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

  const exportsObj = {
    renderTaskCenter,
    initSplitters,
    renderSEOCards,
    renderPublishDetails,
    renderCopyComparison
  };

  if (typeof window !== 'undefined') window.RepoPressUI = exportsObj;
  if (typeof module !== 'undefined' && module.exports) module.exports = exportsObj;
})();
