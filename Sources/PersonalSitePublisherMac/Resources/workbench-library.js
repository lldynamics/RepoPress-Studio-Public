'use strict';

(() => {
  function node(tag, text, className) {
    const item = document.createElement(tag);
    if (text) item.textContent = text;
    if (className) item.className = className;
    return item;
  }

  function button(text, action, className) {
    const item = node('button', text, className);
    item.type = 'button';
    item.addEventListener('click', action);
    return item;
  }

  function field(label, input) {
    const item = node('label', label);
    item.append(input);
    return item;
  }

  function normalizeTags(raw) {
    if (Array.isArray(raw)) return raw.map(t => String(t || '').trim()).filter(Boolean);
    if (typeof raw === 'string' && raw.trim()) {
      return raw.split(/[,，;；\n]+/).map(t => t.trim()).filter(Boolean);
    }
    return [];
  }

  function formatShortDate(iso) {
    if (!iso) return '';
    const ts = Date.parse(iso);
    if (!Number.isFinite(ts)) return '';
    const d = new Date(ts);
    const now = new Date();
    const sameYear = d.getFullYear() === now.getFullYear();
    const sameDay = sameYear && d.getMonth() === now.getMonth() && d.getDate() === now.getDate();
    const pad = n => String(n).padStart(2, '0');
    if (sameDay) return pad(d.getHours()) + ':' + pad(d.getMinutes());
    if (sameYear) return pad(d.getMonth() + 1) + '/' + pad(d.getDate());
    return d.getFullYear() + '/' + pad(d.getMonth() + 1) + '/' + pad(d.getDate());
  }

  function readFileAsBase64(file, ui) {
    if (file.size > 6 * 1024 * 1024) return Promise.reject(new Error(ui("文件超过 6 MiB。")));
    return new Promise((resolve, reject) => {
      const reader = new FileReader();
      reader.onload = () => resolve(String(reader.result || '').split(',')[1] || '');
      reader.onerror = () => reject(new Error(ui("无法读取文件。")));
      reader.readAsDataURL(file);
    });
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

  function clearFindHighlights(root) {
    if (!root) return;
    const marks = root.querySelectorAll('mark.library-find-hit');
    for (const mark of marks) {
      const parent = mark.parentNode;
      if (!parent) continue;
      parent.replaceChild(document.createTextNode(mark.textContent || ''), mark);
      parent.normalize();
    }
  }

  function applyFindHighlights(root, term) {
    clearFindHighlights(root);
    const needle = String(term || '').trim();
    if (!root || !needle) return [];
    const lowerNeedle = needle.toLowerCase();
    const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
    const textNodes = [];
    while (walker.nextNode()) {
      const current = walker.currentNode;
      if (current.nodeValue && current.nodeValue.toLowerCase().includes(lowerNeedle)) {
        textNodes.push(current);
      }
    }
    const hits = [];
    for (const textNode of textNodes) {
      const raw = textNode.nodeValue || '';
      const lower = raw.toLowerCase();
      const fragment = document.createDocumentFragment();
      let cursor = 0;
      let index = lower.indexOf(lowerNeedle, cursor);
      while (index >= 0) {
        if (index > cursor) fragment.append(document.createTextNode(raw.slice(cursor, index)));
        const mark = node('mark', raw.slice(index, index + needle.length), 'library-find-hit');
        fragment.append(mark);
        hits.push(mark);
        cursor = index + needle.length;
        index = lower.indexOf(lowerNeedle, cursor);
      }
      if (cursor < raw.length) fragment.append(document.createTextNode(raw.slice(cursor)));
      textNode.parentNode?.replaceChild(fragment, textNode);
    }
    return hits;
  }

  let activeContextMenu = null;
  function dismissContextMenu() {
    if (!activeContextMenu) return;
    activeContextMenu.remove();
    activeContextMenu = null;
    for (const btn of document.querySelectorAll('.row-more-btn[aria-expanded="true"]')) {
      btn.setAttribute('aria-expanded', 'false');
    }
  }

  function openContextMenu(x, y, entries) {
    dismissContextMenu();
    const menu = node('div', '', 'workbench-context-menu');
    menu.setAttribute('role', 'menu');
    for (const entry of entries) {
      if (entry.separator) {
        menu.append(node('div', '', 'workbench-context-sep'));
        continue;
      }
      const item = button(entry.label, () => {
        dismissContextMenu();
        entry.action();
      }, 'workbench-context-item' + (entry.danger ? ' is-danger' : '') + (entry.checked ? ' is-checked' : ''));
      item.setAttribute('role', 'menuitem');
      if (entry.disabled) item.disabled = true;
      menu.append(item);
    }
    menu.style.visibility = 'hidden';
    document.body.append(menu);
    const rect = menu.getBoundingClientRect();
    const vv = window.visualViewport;
    const vw = vv ? vv.width : window.innerWidth;
    const vh = vv ? vv.height : window.innerHeight;
    const ox = vv ? vv.offsetLeft : 0;
    const oy = vv ? vv.offsetTop : 0;
    const left = Math.max(ox + 8, Math.min(x, ox + vw - rect.width - 8));
    const top = Math.max(oy + 8, Math.min(y, oy + vh - rect.height - 8));
    menu.style.left = left + 'px';
    menu.style.top = top + 'px';
    menu.style.visibility = 'visible';
    activeContextMenu = menu;
    const first = menu.querySelector('button:not(:disabled)');
    if (first) first.focus();
  }

  function makeRowMenuButton(ariaLabel, getEntries) {
    const btn = button('⋯', event => {
      event.stopPropagation();
      const rect = btn.getBoundingClientRect();
      btn.setAttribute('aria-expanded', 'true');
      openContextMenu(rect.right - 160, rect.bottom + 4, getEntries());
      if (activeContextMenu) {
        const first = activeContextMenu.querySelector('[role="menuitem"]');
        if (event.detail === 0 && first) first.focus({ preventScroll: true });
      }
    }, 'row-more-btn');
    btn.setAttribute('aria-label', ariaLabel);
    btn.setAttribute('aria-haspopup', 'menu');
    btn.setAttribute('aria-expanded', 'false');
    btn.title = ariaLabel;
    return btn;
  }

  document.addEventListener('pointerdown', event => {
    if (activeContextMenu && !activeContextMenu.contains(event.target)) dismissContextMenu();
  });
  document.addEventListener('keydown', event => {
    if (event.key === 'Escape' && activeContextMenu) {
      event.preventDefault();
      dismissContextMenu();
    }
  });
  window.addEventListener('resize', dismissContextMenu);

  let libraryModalSeq = 0;
  function openLibraryModal(titleText, buildBody) {
    const opener = document.activeElement;
    const dialog = node('dialog', '', 'library-dialog');
    const titleID = 'library-dialog-title-' + (++libraryModalSeq);
    dialog.setAttribute('aria-labelledby', titleID);
    const header = node('div', '', 'library-dialog-header');
    const heading = node('h2', titleText);
    heading.id = titleID;
    const closeBtn = button('×', () => dialog.close(), 'icon-button library-dialog-close');
    closeBtn.setAttribute('aria-label', ui("关闭"));
    header.append(heading, closeBtn);
    const body = node('div', '', 'library-dialog-body');
    dialog.append(header, body);
    const close = () => {
      if (dialog.open) dialog.close();
      dialog.remove();
    };
    buildBody(body, close, dialog);
    dialog.addEventListener('close', () => {
      dialog.remove();
      if (opener && typeof opener.focus === 'function' && opener.isConnected) {
        opener.focus({ preventScroll: true });
      }
    });
    dialog.addEventListener('click', event => {
      if (event.target === dialog) close();
    });
    document.body.append(dialog);
    dialog.showModal();
    return dialog;
  }

  const READER_TYPOGRAPHY_KEY = 'repopress.reader.typography';
  const READER_TYPOGRAPHY_DEFAULTS = {
    theme: 'system',
    fontFamily: 'system',
    fontSize: 16,
    lineHeight: 1.8,
    align: 'natural',
    width: 'standard'
  };
  const READER_FONT_STACKS = {
    system: '-apple-system, BlinkMacSystemFont, "Helvetica Neue", "PingFang SC", sans-serif',
    newYork: '"New York", "Songti SC", "STSong", Georgia, ui-serif, serif',
    songti: '"Songti SC", "STSong", "New York", Georgia, ui-serif, serif'
  };
  const READER_WIDTHS = { compact: '62ch', standard: '74ch', wide: '88ch' };

  function loadReaderTypography() {
    try {
      const parsed = JSON.parse(localStorage.getItem(READER_TYPOGRAPHY_KEY) || '{}');
      return {
        theme: ['system', 'warmPaper', 'white', 'dark'].includes(parsed.theme) ? parsed.theme : READER_TYPOGRAPHY_DEFAULTS.theme,
        fontFamily: Object.prototype.hasOwnProperty.call(READER_FONT_STACKS, parsed.fontFamily) ? parsed.fontFamily : READER_TYPOGRAPHY_DEFAULTS.fontFamily,
        fontSize: Number.isFinite(Number(parsed.fontSize)) ? Math.max(14, Math.min(24, Math.round(Number(parsed.fontSize)))) : READER_TYPOGRAPHY_DEFAULTS.fontSize,
        lineHeight: Number.isFinite(Number(parsed.lineHeight)) ? Math.max(1.45, Math.min(2.25, Math.round(Number(parsed.lineHeight) * 20) / 20)) : READER_TYPOGRAPHY_DEFAULTS.lineHeight,
        align: ['natural', 'justified'].includes(parsed.align) ? parsed.align : READER_TYPOGRAPHY_DEFAULTS.align,
        width: Object.prototype.hasOwnProperty.call(READER_WIDTHS, parsed.width) ? parsed.width : READER_TYPOGRAPHY_DEFAULTS.width
      };
    } catch {
      return { ...READER_TYPOGRAPHY_DEFAULTS };
    }
  }

  function saveReaderTypography(prefs) {
    try { localStorage.setItem(READER_TYPOGRAPHY_KEY, JSON.stringify(prefs)); } catch {}
  }

  function applyReaderTypography(readerPane, prefs) {
    if (!readerPane) return;
    const p = prefs || loadReaderTypography();
    readerPane.dataset.readerTheme = p.theme;
    readerPane.dataset.readerAlign = p.align;
    readerPane.style.setProperty('--reader-font-size', p.fontSize + 'px');
    readerPane.style.setProperty('--reader-line-height', String(p.lineHeight));
    readerPane.style.setProperty('--reader-font-family', READER_FONT_STACKS[p.fontFamily] || READER_FONT_STACKS.system);
    readerPane.style.setProperty('--reader-text-align', p.align === 'justified' ? 'justify' : 'start');
    readerPane.style.setProperty('--reader-max-width', READER_WIDTHS[p.width] || READER_WIDTHS.standard);
  }

  let activeReaderPopover = null;
  function dismissReaderPopover() {
    if (!activeReaderPopover) return;
    activeReaderPopover.panel.hidden = true;
    activeReaderPopover.trigger.setAttribute('aria-expanded', 'false');
    activeReaderPopover.trigger.classList.remove('is-active');
    activeReaderPopover = null;
  }
  document.addEventListener('pointerdown', event => {
    if (activeReaderPopover && !activeReaderPopover.wrap.contains(event.target)) {
      window.removeEventListener('online', onBackOnline);
      dismissReaderPopover();
    }
  });
  document.addEventListener('keydown', event => {
    if (event.key === 'Escape' && activeReaderPopover) {
      event.preventDefault();
      const trigger = activeReaderPopover.trigger;
      window.removeEventListener('online', onBackOnline);
      dismissReaderPopover();
      trigger.focus({ preventScroll: true });
    }
  });

  function createReaderPopover(triggerText, triggerClass, panelClass, buildContent) {
    const wrap = node('div', '', 'reader-popover-wrap');
    const panel = node('div', '', 'reader-popover ' + panelClass);
    panel.hidden = true;
    const trigger = button(triggerText, event => {
      event.stopPropagation();
      const opening = panel.hidden;
      window.removeEventListener('online', onBackOnline);
      dismissReaderPopover();
      if (opening) {
        panel.hidden = false;
        trigger.setAttribute('aria-expanded', 'true');
        trigger.classList.add('is-active');
        activeReaderPopover = { wrap, panel, trigger };
      }
    }, triggerClass);
    trigger.setAttribute('aria-expanded', 'false');
    buildContent(panel, () => {
      if (activeReaderPopover?.panel === panel) dismissReaderPopover();
      else {
        panel.hidden = true;
        trigger.setAttribute('aria-expanded', 'false');
        trigger.classList.remove('is-active');
      }
    });
    wrap.append(trigger, panel);
    return { wrap, trigger, panel };
  }

  function buildReaderTypographyControl(readerPane) {
    let prefs = loadReaderTypography();
    applyReaderTypography(readerPane, prefs);

    return createReaderPopover(ui("阅读排版"), 'reader-typo-btn', 'reader-typo-popover', panel => {
      const head = node('div', '', 'reader-popover-head');
      const resetBtn = button(ui("恢复默认"), () => {
        prefs = { ...READER_TYPOGRAPHY_DEFAULTS };
        saveReaderTypography(prefs);
        applyReaderTypography(readerPane, prefs);
        syncControls();
      }, 'text-button');
      head.append(node('strong', ui("阅读排版")), resetBtn);

      const themeSegs = node('div', '', 'reader-seg-group reader-seg-4');
      themeSegs.setAttribute('role', 'group');
      themeSegs.setAttribute('aria-label', ui("阅读主题"));
      const themeBtns = [];
      for (const [val, label] of [
        ['system', ui("跟随系统")],
        ['warmPaper', ui("暖纸")],
        ['white', ui("纯白")],
        ['dark', ui("暗色")]
      ]) {
        const b = button(label, () => {
          prefs.theme = val;
          saveReaderTypography(prefs);
          applyReaderTypography(readerPane, prefs);
          syncControls();
        }, 'reader-seg-btn');
        b.dataset.value = val;
        themeBtns.push(b);
        themeSegs.append(b);
      }

      const fontSelect = node('select');
      fontSelect.setAttribute('aria-label', ui("正文字体"));
      fontSelect.append(
        new Option(ui("系统无衬线"), 'system'),
        new Option(ui("New York 衬线"), 'newYork'),
        new Option(ui("宋体"), 'songti')
      );
      fontSelect.onchange = () => {
        prefs.fontFamily = fontSelect.value;
        saveReaderTypography(prefs);
        applyReaderTypography(readerPane, prefs);
      };

      const sizeRow = node('div', '', 'reader-range-row');
      const sizeVal = node('span', '', 'reader-range-val');
      const sizeHead = node('div', '', 'reader-range-head');
      sizeHead.append(node('span', ui("正文字号")), sizeVal);
      const sizeInput = node('input');
      sizeInput.type = 'range';
      sizeInput.min = '14';
      sizeInput.max = '24';
      sizeInput.step = '1';
      sizeInput.setAttribute('aria-label', ui("正文字号"));
      sizeInput.oninput = () => {
        prefs.fontSize = Number(sizeInput.value);
        saveReaderTypography(prefs);
        applyReaderTypography(readerPane, prefs);
        syncControls();
      };
      sizeRow.append(sizeHead, sizeInput);

      const lhRow = node('div', '', 'reader-range-row');
      const lhVal = node('span', '', 'reader-range-val');
      const lhHead = node('div', '', 'reader-range-head');
      lhHead.append(node('span', ui("行距")), lhVal);
      const lhInput = node('input');
      lhInput.type = 'range';
      lhInput.min = '1.45';
      lhInput.max = '2.25';
      lhInput.step = '0.05';
      lhInput.setAttribute('aria-label', ui("行距"));
      lhInput.oninput = () => {
        prefs.lineHeight = Number(lhInput.value);
        saveReaderTypography(prefs);
        applyReaderTypography(readerPane, prefs);
        syncControls();
      };
      lhRow.append(lhHead, lhInput);

      const alignSegs = node('div', '', 'reader-seg-group reader-seg-2');
      alignSegs.setAttribute('role', 'group');
      alignSegs.setAttribute('aria-label', ui("段落对齐"));
      const alignBtns = [];
      for (const [val, label] of [['natural', ui("自然对齐")], ['justified', ui("两端对齐")]]) {
        const b = button(label, () => {
          prefs.align = val;
          saveReaderTypography(prefs);
          applyReaderTypography(readerPane, prefs);
          syncControls();
        }, 'reader-seg-btn');
        b.dataset.value = val;
        alignBtns.push(b);
        alignSegs.append(b);
      }

      const widthSegs = node('div', '', 'reader-seg-group reader-seg-3');
      widthSegs.setAttribute('role', 'group');
      widthSegs.setAttribute('aria-label', ui("阅读宽度"));
      const widthBtns = [];
      for (const [val, label] of [['compact', ui("紧凑")], ['standard', ui("标准")], ['wide', ui("宽屏")]]) {
        const b = button(label, () => {
          prefs.width = val;
          saveReaderTypography(prefs);
          applyReaderTypography(readerPane, prefs);
          syncControls();
        }, 'reader-seg-btn');
        b.dataset.value = val;
        widthBtns.push(b);
        widthSegs.append(b);
      }

      function syncControls() {
        for (const b of themeBtns) {
          const active = b.dataset.value === prefs.theme;
          b.classList.toggle('is-active', active);
          b.setAttribute('aria-pressed', String(active));
        }
        fontSelect.value = prefs.fontFamily;
        sizeInput.value = String(prefs.fontSize);
        sizeVal.textContent = prefs.fontSize + ' px';
        lhInput.value = String(prefs.lineHeight);
        lhVal.textContent = prefs.lineHeight.toFixed(2);
        for (const b of alignBtns) {
          const active = b.dataset.value === prefs.align;
          b.classList.toggle('is-active', active);
          b.setAttribute('aria-pressed', String(active));
        }
        for (const b of widthBtns) {
          const active = b.dataset.value === prefs.width;
          b.classList.toggle('is-active', active);
          b.setAttribute('aria-pressed', String(active));
        }
      }
      syncControls();

      const section = (title, control) => {
        const block = node('div', '', 'reader-typo-block');
        block.append(node('span', title, 'reader-typo-label'), control);
        return block;
      };
      panel.append(
        head,
        section(ui("阅读主题"), themeSegs),
        section(ui("正文字体"), fontSelect),
        sizeRow,
        lhRow,
        section(ui("段落对齐"), alignSegs),
        section(ui("阅读宽度"), widthSegs)
      );
    }).wrap;
  }

  function buildReaderTOCControl(prose, ensureFormatted) {
    if (!prose) return null;
    const headings = [...prose.querySelectorAll('h1, h2, h3, h4')]
      .map((el, index) => ({
        el,
        level: Number(el.tagName[1]) || 2,
        text: (el.textContent || '').trim(),
        index
      }))
      .filter(item => item.text.length > 0);
    if (!headings.length) return null;

    return createReaderPopover(ui("目录") + ' (' + headings.length + ')', 'reader-toc-btn', 'reader-toc-popover', (panel, close) => {
      const head = node('div', '', 'reader-popover-head');
      head.append(node('strong', ui("文章大纲")));
      const list = node('div', '', 'reader-toc-list');
      for (const item of headings) {
        const btn = button(item.text, () => {
          close();
          ensureFormatted();
          requestAnimationFrame(() => {
            item.el.scrollIntoView({ behavior: 'smooth', block: 'start' });
          });
        }, 'reader-toc-item depth-' + Math.min(4, Math.max(1, item.level)));
        list.append(btn);
      }
      panel.append(head, list);
    }).wrap;
  }

  let audioDock = null;
  let queue = [];
  let playing = null;
  function formatTimeMMSS(sec) {
    const s = Math.max(0, Math.floor(Number(sec) || 0));
    const m = Math.floor(s / 60);
    const r = s % 60;
    return String(m).padStart(2, '0') + ':' + String(r).padStart(2, '0');
  }
  function enqueueAudio(title, url, ui, opts = {}) {
    if (!/^https:\/\//i.test(url)) return;
    if (!audioDock) {
      const dock = node('aside', '', 'podcast-player'), player = node('audio'), label = node('span', '', 'podcast-title');
      if (window.innerWidth <= 650) dock.classList.add('is-collapsed');
      player.controls = true; player.preload = 'none';
      const playPauseBtn = button('▶', () => {
        if (player.paused) player.play().catch(() => {});
        else player.pause();
      }, 'podcast-play-btn');
      playPauseBtn.setAttribute('aria-label', ui('播放或暂停'));
      const syncPlayButton = () => {
        playPauseBtn.textContent = player.paused ? '▶' : '⏸';
        if ('mediaSession' in navigator) {
          try { navigator.mediaSession.playbackState = player.paused ? 'paused' : 'playing'; } catch {}
        }
      };
      const expandBtn = button(dock.classList.contains('is-collapsed') ? ui('展开') : ui('收起'), () => {
        const collapsed = dock.classList.toggle('is-collapsed');
        expandBtn.textContent = collapsed ? ui('展开') : ui('收起');
        expandBtn.setAttribute('aria-expanded', String(!collapsed));
      }, 'podcast-expand-btn');
      expandBtn.setAttribute('aria-expanded', String(!dock.classList.contains('is-collapsed')));

      const speedSelect = node('select');
      speedSelect.setAttribute('aria-label', ui('播放倍速'));
      for (const rate of [0.75, 1, 1.25, 1.5, 2]) speedSelect.append(new Option(rate + 'x', String(rate)));
      speedSelect.value = '1';
      speedSelect.onchange = () => { player.playbackRate = Number(speedSelect.value) || 1; };
      const backBtn = button('−15s', () => { player.currentTime = Math.max(0, (player.currentTime || 0) - 15); });
      const fwdBtn = button('+15s', () => { player.currentTime = Math.min(player.duration || Infinity, (player.currentTime || 0) + 15); });
      const quoteTimeBtn = button(ui('复制时间戳'), () => {
        if (!playing) return;
        const snippet = '> 🎙️ **[' + formatTimeMMSS(player.currentTime) + ']** — ' + playing.title;
        navigator.clipboard?.writeText(snippet).catch(() => {});
      });
      const updateMediaSessionPosition = () => {
        if (!('mediaSession' in navigator) || typeof navigator.mediaSession.setPositionState !== 'function') return;
        if (!Number.isFinite(player.duration) || player.duration <= 0) return;
        try {
          navigator.mediaSession.setPositionState({
            duration: player.duration,
            playbackRate: player.playbackRate || 1,
            position: Math.min(player.duration, Math.max(0, player.currentTime || 0))
          });
        } catch {}
      };
      let savePosTimer = 0;
      const savePosition = () => {
        clearTimeout(savePosTimer);
        savePosTimer = 0;
        if (playing?.onTimeSave && Number.isFinite(player.currentTime) && player.readyState >= 1) {
          playing.onTimeSave(player.currentTime);
        }
      };
      player.ontimeupdate = () => {
        if (!savePosTimer && playing?.onTimeSave) savePosTimer = setTimeout(savePosition, 5000);
        updateMediaSessionPosition();
      };
      player.onplay = syncPlayButton;
      player.onpause = () => { syncPlayButton(); savePosition(); };
      const advance = () => {
        savePosition();
        playing = queue.shift();
        if (!playing) { dismiss(); return; }
        player.src = playing.url;
        player.playbackRate = Number(speedSelect.value) || 1;
        label.textContent = playing.title;
        if ('mediaSession' in navigator) {
          try {
            if (typeof MediaMetadata === 'function') {
              navigator.mediaSession.metadata = new MediaMetadata({
                title: playing.title,
                artist: playing.feedTitle || 'RepoPress Podcast'
              });
            }
            navigator.mediaSession.setActionHandler('play', () => { player.play().catch(() => {}); });
            navigator.mediaSession.setActionHandler('pause', () => { player.pause(); });
            navigator.mediaSession.setActionHandler('seekbackward', d => {
              player.currentTime = Math.max(0, (player.currentTime || 0) - (d?.seekOffset || 15));
            });
            navigator.mediaSession.setActionHandler('seekforward', d => {
              player.currentTime = Math.min(player.duration || Infinity, (player.currentTime || 0) + (d?.seekOffset || 15));
            });
            navigator.mediaSession.setActionHandler('seekto', d => {
              if (typeof d?.seekTime === 'number' && Number.isFinite(d.seekTime)) player.currentTime = d.seekTime;
            });
            navigator.mediaSession.setActionHandler('nexttrack', advance);
          } catch {}
        }
        if (playing.startAt > 0) {
          player.addEventListener('loadedmetadata', () => {
            if (playing?.startAt > 0 && playing.startAt < (player.duration || Infinity)) {
              player.currentTime = playing.startAt;
            }
            updateMediaSessionPosition();
          }, { once: true });
        }
        player.play().catch(() => {});
        syncPlayButton();
      };
      const dismiss = () => {
        savePosition();
        queue = []; playing = null; player.pause(); player.removeAttribute('src'); player.load();
        if ('mediaSession' in navigator) {
          try {
            navigator.mediaSession.metadata = null;
            navigator.mediaSession.playbackState = 'none';
            for (const act of ['play', 'pause', 'seekbackward', 'seekforward', 'seekto', 'nexttrack']) {
              navigator.mediaSession.setActionHandler(act, null);
            }
          } catch {}
        }
        dock.remove(); audioDock = null;
        window.removeEventListener('workbench-disconnect', dismiss);
      };
      player.onended = advance;
      const miniRow = node('div', '', 'podcast-mini-row');
      miniRow.append(playPauseBtn, label, expandBtn, button(ui('关闭'), dismiss));
      const extraRow = node('div', '', 'podcast-extra-row');
      extraRow.append(backBtn, player, fwdBtn, speedSelect, quoteTimeBtn, button(ui('下一首'), advance));
      dock.append(miniRow, extraRow);
      document.body.append(dock); audioDock = { advance, label };
      window.addEventListener('workbench-disconnect', dismiss);
    }
    queue.push({ title, url, feedTitle: opts.feedTitle || '', startAt: Number(opts.startAt) || 0, onTimeSave: opts.onTimeSave || null });
    if (!playing) audioDock.advance();
    else audioDock.label.textContent = playing.title + ' · ' + ui('待播') + ' ' + queue.length;
  }

  function safeExternalURLString(raw, base) {
    return window.RepoPressCore.safeExternalURLString(raw, base);
  }

  function markdownToHTML(markdown) {
    return window.RepoPressCore.markdownToHTML(markdown);
  }

  function safeExternalLink(source, base) {
    try {
      const raw = source.getAttribute('href') || '';
      const url = base ? new URL(raw, base) : new URL(raw);
      if (!['http:', 'https:'].includes(url.protocol) || url.username || url.password) throw Error();
      const link = node('a', source.textContent || url.href);
      link.href = url.href;
      link.target = '_blank';
      link.rel = 'noopener noreferrer';
      return link;
    } catch {
      return node('span', source.textContent);
    }
  }

  function renderMarkdownSafe(markdown, target) {
    const html = typeof window.workbenchBridge?.renderMarkdown === 'function'
      ? window.workbenchBridge.renderMarkdown(markdown)
      : markdownToHTML(markdown);
    if (typeof window.workbenchBridge?.safePreview === 'function') {
      target.replaceChildren(window.workbenchBridge.safePreview(html));
      return;
    }
    if (window.RepoPressWriting?.safePreview) {
      target.replaceChildren(window.RepoPressWriting.safePreview(
        html,
        img => {
          const alt = img.getAttribute('alt') || '';
          return node('span', alt ? '[' + alt + ']' : '');
        },
        source => safeExternalLink(source)
      ));
      return;
    }
    target.replaceChildren(node('pre', markdown, 'area-reading-text'));
  }

  let activeSelection = null;
  document.addEventListener('selectionchange', () => {
    if (activeSelection?.element.isConnected) activeSelection.capture();
    else activeSelection = null;
  });

  function disclosureButton(label, className, target) {
    const toggle = button(label, () => {
      toggle.setAttribute('aria-expanded', String(toggle.getAttribute('aria-expanded') !== 'true'));
    }, className);
    toggle.setAttribute('aria-controls', target.id);
    toggle.setAttribute('aria-expanded', 'false');
    return toggle;
  }

  function reader(ctx, area) {
    const isLibrary = area === 'library';
    const isLinuxHost = document.documentElement.dataset.workbenchHost === 'linux';
    ctx.root.classList.add('library-workspace');
    if (!isLibrary) ctx.root.classList.add('reading-workspace');
    if (window.innerWidth >= 1240) ctx.root.classList.add('inspector-open');
    const toolbar = node('header', '', 'area-toolbar library-topbar');
    const columns = node('div', '', 'area-columns library-body');
    const sidebar = node('aside', '', 'library-sidebar');
    const list = node('section', '', 'area-list library-list-pane');
    const rows = node('div', '', 'library-rows');
    const detail = node('section', '', 'area-detail library-detail-shell');
    const readerMain = node('div', '', 'library-reader-pane');
    const inspector = node('aside', '', 'library-inspector');
    const listTitle = node('h2', isLibrary ? ui("全部资料") : ui("所有订阅"));
    const searchForm = node('form', '', 'area-actions library-search-form');
    const search = node('input');
    const searchButton = node('button', ui("搜索"));
    const scope = node('select');
    const mode = node('select');
    const kindFilter = node('select');
    const sortOrder = node('select');
    const collection = node('select');
    const filters = node('details', '', 'library-filters');
    const filterSummary = node('summary', ui("筛选"));
    let readingFilterToggle;
    const author = node('select'), tag = node('select'), dateRange = node('select');
    const selectedDocuments = new Set();
    const batch = node('div', '', 'area-actions library-batch-bar');
    const batchFolder = node('select');
    const batchMove = button(ui("移动所选"), () => run(() => batchUpdate({ folderID: batchFolder.value || null, updateFolder: true })));
    const batchRole = node('select');
    const batchSetRole = button(ui("设置 AI 角色"), () => run(() => batchUpdate({ corpusRole: batchRole.value })));
    const batchSelectAll = button(ui("全选"), () => {
      const checks = [...rows.querySelectorAll('input[type=checkbox]')];
      const allSelected = checks.length > 0 && checks.every(c => selectedDocuments.has(c.value));
      selectedDocuments.clear();
      if (!allSelected) for (const c of checks) selectedDocuments.add(c.value);
      updateBatch();
    });
    const batchAddTagBtn = button(ui("批量加标签"), () => openTagDialog([...selectedDocuments], 'add'));
    const batchRemoveTagBtn = button(ui("批量移除标签"), () => openTagDialog([...selectedDocuments], 'remove'));
    const selectDocuments = button(ui("选择"), () => {
      selecting = !selecting;
      selectedDocuments.clear();
      updateBatch();
    });
    const moveSelected = button(ui("将所选资料移到回收站"), () => run(() => moveToTrash([...selectedDocuments])));
    let selecting = false;
    let folderCache = [];
    let countsCache = { all: 0, unfiled: 0, core: 0, aiSearchable: 0, personal: 0 };
    let savedCollectionsCache = [];
    let readingFeedsCache = [];
    let readingFoldersCache = [];
    let readingSmartViewsCache = [];
    let readingCountsCache = { all: 0, unread: 0, starred: 0 };
    let currentItemsCache = [];
    const collapsedFolders = new Set();
    const collapsedStorageKey = isLibrary ? 'repopress.library.collapsedFolders' : 'repopress.reading.collapsedFolders';
    try {
      const stored = JSON.parse(sessionStorage.getItem(collapsedStorageKey) || '[]');
      if (Array.isArray(stored)) for (const id of stored) collapsedFolders.add(String(id));
    } catch {}
    function persistCollapsedFolders() {
      try { sessionStorage.setItem(collapsedStorageKey, JSON.stringify([...collapsedFolders])); } catch {}
    }

    const nav = node('div', '', 'area-actions library-pagination');
    const previous = button(ui("上一页"), () => run(() => loadList(Math.max(0, offset - pageSize))));
    const next = button(ui("下一页"), () => run(() => loadList(offset + pageSize)));
    let query = '';
    let offset = 0;
    let pageSize = 0;
    let feedIDs = new Set();
    let current = null;
    let dirty = false;
    let busy = false;
    let noteEditor = null;
    let activeFindCleanup = null;
    let activeFindOpener = null;
    let activeReadingToggle = null;
    let activeReaderScrollCleanup = null;
    let relatedFetchToken = 0;
    let inspectorToggleBtn = null;
    let sidebarToggleBtn = null;
    let kindPillsBar = null;
    let readingPillsBar = null;
    let listSortSelect = null;
    let listCountBadge = null;
    let semanticAvailable = false;
    const offlineReader = window.RepoPressAreas?.offlineReader || null;
    function isOfflineError(error) {
      if (!error) return false;
      if (typeof navigator !== 'undefined' && navigator.onLine === false) return true;
      return !error.status && /fetch|network|offline|连接|failed/i.test(String(error.message || ''));
    }

    function renderOfflineCachedList(items) {
      currentItemsCache = items;
      if (listCountBadge) listCountBadge.textContent = String(items.length);
      const banner = node('div', '', 'library-card');
      banner.setAttribute('role', 'status');
      banner.append(node('strong', ui("离线阅读缓存模式") + '（' + items.length + ui(" 篇）")));
      const backOnlineBtn = button(ui("尝试重新联机"), () => run(() => loadList(0)));
      banner.append(backOnlineBtn);
      const listNodes = [banner];
      if (!items.length) {
        listNodes.push(node('p', ui("当前区域暂无已缓存的离线内容。联机时可在侧栏「离线阅读缓存」中批量缓存。"), 'area-empty'));
      } else {
        for (const doc of items) {
          const item = button('', () => {
            showReading(doc);
            ctx.showDetail();
          }, isLibrary ? 'area-row library-card-row' : 'area-row library-card-row reading-card-row');
          item.dataset.document = doc.id;
          if (!isLibrary && doc.read) item.classList.add('is-read');
          const head = node('div', '', 'library-row-head');
          head.append(node('strong', doc.title || ui("无标题文章")));
          if (!isLibrary && doc.starred) head.append(node('span', '★', 'reading-star-badge'));
          item.append(head);
          const meta = node('div', '', 'library-row-meta');
          if (doc.feedTitle) meta.append(node('span', doc.feedTitle, 'library-kind-chip'));
          else if (doc.folderPath) meta.append(node('span', doc.folderPath, 'library-folder-chip'));
          meta.append(node('span', ui("已缓存"), 'library-kind-chip'));
          item.append(meta);
          if (doc.summary) item.append(node('small', doc.summary, 'library-row-snippet'));
          listNodes.push(item);
        }
      }
      rows.replaceChildren(...listNodes);
      nav.hidden = true;
    }

    function openOfflineCacheDialog() {
      if (!offlineReader) return;
      openLibraryModal(ui("离线阅读缓存"), (body, close) => {
        const wrap = node('div', '', 'area-form');
        const statusEl = node('p', ui("正在读取离线缓存统计…"), 'muted');
        statusEl.setAttribute('role', 'status');
        const refreshStatus = async () => {
          const cnt = await offlineReader.count(area);
          const queued = !isLibrary ? offlineReader.pendingReadingStates().length : 0;
          statusEl.textContent = ui("本区已离线缓存 ") + cnt + ui(" 篇（最多保留 80 篇，退出配对自动清空）。")
            + (queued ? ui(" 待同步阅读状态：") + queued + ui(" 条。") : '');
        };
        void refreshStatus();

        const batchBtn = button(ui("离线缓存当前列表（最多 30 篇）"), () => run(async () => {
          const targets = currentItemsCache.slice(0, 30);
          if (!targets.length) {
            statusEl.textContent = ui("当前列表没有可缓存的内容。");
            return;
          }
          batchBtn.disabled = true;
          let saved = 0;
          try {
            for (let i = 0; i < targets.length; i += 1) {
              statusEl.textContent = ui("正在离线缓存 ") + (i + 1) + '/' + targets.length + '…';
              try {
                const full = await call('open', { id: targets[i].id });
                await offlineReader.put(area, full);
                saved += 1;
              } catch {}
            }
            await refreshStatus();
            ctx.notice(ui("已离线缓存 ") + saved + ui(" 篇内容，断网亦可直接阅读。"));
          } finally {
            batchBtn.disabled = false;
          }
        }), 'primary');

        const viewCachedBtn = button(ui("仅查看已缓存内容"), () => run(async () => {
          const cached = await offlineReader.list(area, { query });
          close();
          ctx.root.classList.remove('sidebar-open');
          renderOfflineCachedList(cached);
        }));

        const clearBtn = button(ui("清空本区离线缓存"), () => run(async () => {
          if (!window.confirm(ui("清空当前区域的全部本地离线阅读缓存？"))) return;
          await offlineReader.clearArea(area);
          await refreshStatus();
          ctx.notice(ui("已清空离线阅读缓存。"));
        }));

        wrap.append(statusEl, batchBtn, viewCachedBtn, clearBtn);
        body.append(wrap);
      });
    }

    const onBackOnline = () => {
      if (!ctx.isCurrent() || isLibrary || !offlineReader) return;
      if (!offlineReader.pendingReadingStates().length) return;
      void offlineReader.flushReadingStates(patch => call('state', patch)).then(res => {
        if (res.flushed > 0 && ctx.isCurrent()) {
          ctx.notice(ui("已恢复联网并同步 ") + res.flushed + ui(" 条离线阅读状态。"));
          void loadList(offset).catch(() => {});
        }
      });
    };
    window.addEventListener('online', onBackOnline);

    const ACCEPTED_IMPORT_EXTENSIONS = isLinuxHost
      ? '.pdf,.txt,.text,.md,.markdown,.mdx,.html,.htm,.mhtml,.mht,.docx,.epub,.rtf,.bib,.bibtex,.ris,.jpg,.jpeg,.png,.webp,.heic,.heif'
      : '.pdf,.txt,.md,.markdown,.html,.htm,.mhtml,.mht,.docx,.epub,.rtf,.png,.jpg,.jpeg,.webp,.heic';

    search.type = 'search';
    search.maxLength = 250;
    search.placeholder = isLibrary ? ui("搜索标题、标签或摘要") : ui("搜索订阅文章");
    search.setAttribute('aria-label', search.placeholder);
    searchButton.type = 'submit';
    searchForm.append(search, searchButton);
    searchForm.addEventListener('submit', event => {
      event.preventDefault();
      query = search.value.trim();
      run(() => loadList(0));
    });

    function activeFolderID() {
      const value = scope.value || '';
      if (!value || value === 'all' || value === 'unfiled' || value.startsWith('role:')) return '';
      return folderCache.some(f => f.id === value) ? value : '';
    }

    function roleLabel(role) {
      if (role === 'core') return ui("核心语料");
      if (role === 'aiSearchable') return ui("AI 可检索");
      return ui("仅自己看");
    }

    function roleShortLabel(role) {
      if (role === 'core') return ui("核心");
      if (role === 'aiSearchable') return ui("AI");
      return ui("私有");
    }

    function roleDescription(role) {
      if (role === 'core') return ui("始终优先作为 AI 写作的核心参考语料，并允许远程 AI 检索。");
      if (role === 'aiSearchable') return ui("允许 AI 在相关问答与写作时按需检索并引用这份资料。");
      return ui("仅保存在本地供你个人阅读，不发送给远程 AI。");
    }

    function signalLabel(signal) {
      if (signal === 'title') return ui("标题命中");
      if (signal === 'semantic') return ui("语义命中");
      return ui("全文命中");
    }

    function libraryKindName(item) {
      return item.kind === 'rss' || item.kindName === '订阅归档' ? ui("订阅归档") : ui(item.kindName || '');
    }

    function folderDisplayLabel(folder) {
      const indent = folder.depth > 0 ? '\u3000'.repeat(folder.depth) + '└ ' : '';
      const count = typeof folder.documentCount === 'number' && folder.documentCount > 0
        ? ' (' + folder.documentCount + ')' : '';
      return indent + folder.name + count;
    }

    function populateFolderSelect(select, { includeUnfiled = true, excludeIDs = new Set(), selected = '' } = {}) {
      const opts = [];
      if (includeUnfiled) opts.push(new Option(ui("未分类"), ''));
      for (const folder of folderCache) {
        if (excludeIDs.has(folder.id)) continue;
        const indent = folder.depth > 0 ? '\u3000'.repeat(folder.depth) + '└ ' : '';
        opts.push(new Option(indent + folder.name, folder.id));
      }
      select.replaceChildren(...opts);
      if ([...select.options].some(o => o.value === selected)) select.value = selected;
    }

    function syncInspectorToggle() {
      const open = ctx.root.classList.contains('inspector-open');
      if (inspectorToggleBtn) inspectorToggleBtn.setAttribute('aria-pressed', String(open));
      for (const btn of ctx.root.querySelectorAll('.library-doc-inspector-toggle')) {
        btn.setAttribute('aria-pressed', String(open));
      }
      syncDrawerScrim();
    }

    const drawerScrim = node('div', '', 'drawer-scrim');
    drawerScrim.hidden = true;
    drawerScrim.addEventListener('click', () => {
      ctx.root.classList.remove('sidebar-open');
      if (window.innerWidth < 1240) ctx.root.classList.remove('inspector-open');
      syncInspectorToggle();
    });
    function syncDrawerScrim() {
      const sidebarOpen = ctx.root.classList.contains('sidebar-open');
      if (sidebarToggleBtn) sidebarToggleBtn.setAttribute('aria-expanded', String(sidebarOpen));
      const hasOverlaySidebar = sidebarOpen && window.innerWidth >= 651 && window.innerWidth <= 959;
      const hasOverlayInspector = ctx.root.classList.contains('inspector-open') && (
        (window.innerWidth <= 650 && ctx.root.classList.contains('showing-detail')) ||
        (window.innerWidth >= 651 && window.innerWidth <= 1239)
      );
      drawerScrim.hidden = !(hasOverlaySidebar || hasOverlayInspector);
    }
    const onDrawerKeyDown = event => {
      if (event.key !== 'Escape' || !ctx.root.isConnected || ctx.root.closest('[hidden]') || activeContextMenu || activeReaderPopover || document.querySelector('dialog[open]')) return;
      if (ctx.root.classList.contains('sidebar-open')) {
        event.preventDefault();
        ctx.root.classList.remove('sidebar-open');
        syncDrawerScrim();
        sidebarToggleBtn?.focus({ preventScroll: true });
      } else if (window.innerWidth < 1240 && ctx.root.classList.contains('inspector-open')) {
        event.preventDefault();
        ctx.root.classList.remove('inspector-open');
        syncInspectorToggle();
        inspectorToggleBtn?.focus({ preventScroll: true });
      }
    };
    document.addEventListener('keydown', onDrawerKeyDown);

    function setInspectorOpen(open) {
      ctx.root.classList.toggle('inspector-open', Boolean(open));
      syncInspectorToggle();
    }

    function updateReadingPills() {
      if (!readingPillsBar) return;
      const activeScope = scope.value || 'all';
      for (const pill of readingPillsBar.querySelectorAll('button[data-scope]')) {
        const matched = pill.dataset.scope === activeScope;
        pill.classList.toggle('is-active', matched);
        pill.setAttribute('aria-pressed', String(matched));
      }
    }

    function updateReadingHeading() {
      const val = scope.value || 'all';
      if (val === 'unread') listTitle.textContent = ui("未读");
      else if (val === 'starred') listTitle.textContent = ui("收藏");
      else if (val.startsWith('folder:')) listTitle.textContent = val.slice(7);
      else if (val.startsWith('smart:')) {
        const view = readingSmartViewsCache.find(v => v.id === val.slice(6));
        listTitle.textContent = view ? view.name : ui("智能视图");
      } else if (val !== 'all') {
        const feed = readingFeedsCache.find(f => f.id === val);
        listTitle.textContent = feed ? feed.title : ui("所有订阅");
      } else {
        listTitle.textContent = ui("所有订阅");
      }
    }

    function openFeedDialog(existingFeed = null) {
      const isEdit = Boolean(existingFeed);
      openLibraryModal(isEdit ? ui("编辑订阅") : ui("添加订阅"), (body, close) => {
        const urlInput = node('input');
        urlInput.type = 'url';
        urlInput.placeholder = 'https://…';
        urlInput.required = true;
        urlInput.value = existingFeed?.url || '';

        const titleInput = node('input');
        titleInput.maxLength = 120;
        titleInput.placeholder = ui("可选，留空则自动读取订阅名称");
        titleInput.value = existingFeed?.title || '';

        const folderInput = node('input');
        folderInput.maxLength = 80;
        folderInput.placeholder = ui("可选，例如：技术博客");
        folderInput.value = existingFeed?.folder || '';
        const listID = 'reading-folder-datalist-' + Math.random().toString(36).slice(2, 8);
        const datalist = node('datalist');
        datalist.id = listID;
        for (const name of readingFoldersCache) {
          const opt = node('option');
          opt.value = name;
          datalist.append(opt);
        }
        folderInput.setAttribute('list', listID);

        const form = node('form', '', 'area-form');
        const actions = node('div', '', 'area-actions library-dialog-actions');
        const submit = node('button', isEdit ? ui("保存订阅设置") : ui("添加订阅"), 'primary');
        submit.type = 'submit';
        actions.append(button(ui("取消"), close), submit);
        form.append(
          field(ui("RSS / Atom 地址"), urlInput),
          field(ui("订阅名称"), titleInput),
          field(ui("所属分组"), folderInput),
          datalist,
          actions
        );
        const interval = node('input');
        const pinCheck = node('input'); pinCheck.type = 'checkbox'; pinCheck.checked = Boolean(existingFeed?.pinned);
        const muteCheck = node('input'); muteCheck.type = 'checkbox'; muteCheck.checked = Boolean(existingFeed?.muted);
        if (isLinuxHost) {
          interval.type = 'number';
          interval.min = '-1'; interval.max = '1440'; interval.step = '1';
          interval.value = String(existingFeed?.refreshMinutes ?? 0);
          form.insertBefore(field(ui('后台刷新分钟数（0 跟随全局，-1 暂停，5–1440 自定义）'), interval), actions);
          if (isEdit) {
            form.insertBefore(field(ui('置顶此订阅'), pinCheck), actions);
            form.insertBefore(field(ui('静音未读计数'), muteCheck), actions);
          }
        }
        form.addEventListener('submit', event => {
          event.preventDefault();
          const url = urlInput.value.trim();
          if (!url) return ctx.notice(ui("请输入订阅地址。"));
          run(async () => {
            if (isEdit) {
              await call('feed-update', {
                feedID: existingFeed.id,
                url,
                title: titleInput.value.trim(),
                ...(isLinuxHost ? { refreshMinutes: Number(interval.value), pinned: pinCheck.checked, muted: muteCheck.checked } : {}),
                folder: folderInput.value.trim()
              });
              close();
              await loadList(offset);
              ctx.notice(ui("已更新订阅设置。"));
            } else {
              const result = await call('feed-add', {
                url,
                title: titleInput.value.trim(),
                ...(isLinuxHost ? { refreshMinutes: Number(interval.value), discover: true } : {}),
                folder: folderInput.value.trim()
              });
              close();
              await loadList(0);
              if (result?.id) {
                scope.value = result.id;
                await loadList(0);
              }
              ctx.notice(ui("订阅已保存。点「刷新订阅」读取最新文章。"));
            }
          });
        });
        body.append(form);
        urlInput.focus();
      });
    }

    function openOPMLDialog() {
      openLibraryModal(ui("OPML 导入导出"), (body, close) => {
        const opmlInput = node('input');
        opmlInput.type = 'file';
        opmlInput.accept = '.opml,.xml';
        opmlInput.onchange = () => run(async () => {
          const file = opmlInput.files[0]; opmlInput.value = '';
          if (!file || !window.confirm(ui('导入这些订阅？'))) return;
          if (file.size > 262144) throw Error(ui('OPML 文件超过 256 KiB。'));
          await call('opml-import', { xml: await file.text(), confirmed: true });
          close();
          await loadList(0);
          ctx.notice(ui("已导入 OPML 订阅列表。"));
        });
        const exportBtn = button(ui('导出 OPML'), () => run(async () => {
          const { xml } = await call('opml-export');
          const link = node('a'); link.href = URL.createObjectURL(new Blob([xml], { type: 'application/xml' }));
          link.download = 'subscriptions.opml'; link.click();
          setTimeout(() => URL.revokeObjectURL(link.href), 10000);
          close();
        }), 'primary');
        const form = node('div', '', 'area-form');
        form.append(
          field(ui('导入 OPML'), opmlInput),
          node('hr', '', 'library-dialog-divider'),
          exportBtn
        );
        body.append(form);
      });
    }

    async function markScopeAllRead(targetScope, filtered = false) {
      const filters = filtered ? { query, author: author.value, tag: tag.value, dateRange: dateRange.value } : {};
      if (filtered) {
        const preview = await call('list', { scope: targetScope, ...filters, offset: 0, includeUnreadCount: true });
        const count = preview.filteredUnreadCount ?? (!preview.more ? preview.items.filter(item => !item.read).length : null);
        const suffix = count === null ? '' : ' (' + count + ')';
        if (!window.confirm(ui("将当前筛选范围内的全部文章标为已读？") + suffix)) return;
      }
      const result = await call('mark-all-read', { scope: targetScope, ...filters });
      await loadList(offset);
      ctx.notice(ui("已全部标为已读。") + (typeof result?.marked === 'number' ? ' (' + result.marked + ')' : ''));
    }

    function renderReadingSidebar() {
      if (!sidebar || isLibrary) return;
      sidebar.replaceChildren();

      const viewsHeader = node('div', '', 'library-sidebar-heading');
      viewsHeader.append(node('span', ui("快捷视图")));
      sidebar.append(viewsHeader);

      const viewsGroup = node('div', '', 'library-nav-group');
      for (const entry of [
        { key: 'all', label: ui("所有订阅"), count: readingCountsCache.all },
        { key: 'unread', label: ui("未读"), count: readingCountsCache.unread },
        { key: 'starred', label: ui("已收藏"), count: readingCountsCache.starred }
      ]) {
        const active = (scope.value || 'all') === entry.key;
        const item = button('', () => run(async () => {
          scope.value = entry.key;
          ctx.root.classList.remove('sidebar-open');
          await loadList(0);
        }), 'library-nav-item' + (active ? ' is-active' : ''));
        if (active) item.setAttribute('aria-current', 'true');
        item.append(node('span', entry.label, 'library-nav-label'));
        if (typeof entry.count === 'number' && entry.count > 0) {
          item.append(node('span', String(entry.count), 'library-nav-count'));
        }
        viewsGroup.append(item);
      }
      sidebar.append(viewsGroup);

      const isLinuxReadingHost = document.documentElement.dataset.workbenchHost === 'linux';
      const openSmartViewDialog = existing => {
        const dialog = node('dialog', '', 'library-dialog');
        dialog.setAttribute('aria-label', existing ? ui("编辑智能视图") : ui("新建智能视图"));
        const form = node('form', '', 'library-dialog-form');
        const heading = node('h3', existing ? ui("编辑智能视图") : ui("新建智能视图"));
        const nameInput = node('input');
        nameInput.type = 'text';
        nameInput.required = true;
        nameInput.maxLength = 80;
        nameInput.placeholder = ui("例如：AI 深度长文");
        nameInput.value = existing?.name || '';
        const nameLabel = node('label', ui("视图名称"));
        nameLabel.append(nameInput);

        const keywordInput = node('input');
        keywordInput.type = 'text';
        keywordInput.maxLength = 100;
        keywordInput.placeholder = ui("标题或摘要包含关键词（可选）");
        keywordInput.value = existing?.filter?.keyword || '';
        const keywordLabel = node('label', ui("关键词筛选"));
        keywordLabel.append(keywordInput);

        const daysInput = node('input');
        daysInput.type = 'number';
        daysInput.min = '0';
        daysInput.max = '365';
        daysInput.value = String(existing?.filter?.days || 0);
        const daysLabel = node('label', ui("最近天数（0 表示不限）"));
        daysLabel.append(daysInput);

        const unreadCheck = node('input');
        unreadCheck.type = 'checkbox';
        unreadCheck.checked = existing ? Boolean(existing.filter?.unreadOnly) : true;
        const unreadLabel = node('label', '', 'inline-check');
        unreadLabel.append(unreadCheck, document.createTextNode(' ' + ui("仅未读")));

        const starredCheck = node('input');
        starredCheck.type = 'checkbox';
        starredCheck.checked = Boolean(existing?.filter?.starredOnly);
        const starredLabel = node('label', '', 'inline-check');
        starredLabel.append(starredCheck, document.createTextNode(' ' + ui("仅收藏")));

        const actions = node('div', '', 'library-dialog-actions');
        const cancelBtn = button(ui("取消"), () => dialog.close());
        const saveBtn = node('button', ui("保存"), 'primary');
        saveBtn.type = 'submit';
        actions.append(cancelBtn, saveBtn);
        form.append(heading, nameLabel, keywordLabel, daysLabel, unreadLabel, starredLabel, actions);
        form.addEventListener('submit', event => {
          event.preventDefault();
          const cleanName = nameInput.value.trim();
          if (!cleanName) return;
          dialog.close();
          run(async () => {
            const saved = await ctx.api('reading/smart-view-save', {
              ...(existing?.id ? { id: existing.id } : {}),
              name: cleanName,
              filter: {
                unreadOnly: unreadCheck.checked,
                starredOnly: starredCheck.checked,
                keyword: keywordInput.value.trim(),
                days: Math.max(0, Math.min(365, parseInt(daysInput.value, 10) || 0))
              }
            });
            scope.value = 'smart:' + saved.id;
            await loadList(0);
            ctx.notice(ui("已保存智能视图：") + saved.name);
          });
        });
        dialog.addEventListener('close', () => dialog.remove());
        dialog.append(form);
        document.body.append(dialog);
        dialog.showModal();
        nameInput.focus();
      };

      if (readingSmartViewsCache.length || isLinuxReadingHost) {
        const smartHeader = node('div', '', 'library-sidebar-heading');
        smartHeader.append(node('span', ui("智能视图")));
        if (isLinuxReadingHost) {
          const addSmartBtn = button('+', () => openSmartViewDialog(null), 'icon-button library-sidebar-add');
          addSmartBtn.title = ui("新建智能视图");
          addSmartBtn.setAttribute('aria-label', ui("新建智能视图"));
          smartHeader.append(addSmartBtn);
        }
        sidebar.append(smartHeader);
        const smartGroup = node('div', '', 'library-nav-group');
        for (const view of readingSmartViewsCache) {
          const val = 'smart:' + view.id;
          const active = scope.value === val;
          if (!view.builtin && isLinuxReadingHost) {
            const row = node('div', '', 'library-folder-row' + (active ? ' is-active' : ''));
            const item = button('', () => run(async () => {
              scope.value = val;
              ctx.root.classList.remove('sidebar-open');
              await loadList(0);
            }), 'library-folder-btn');
            if (active) item.setAttribute('aria-current', 'true');
            item.append(node('span', view.name, 'library-nav-label'));
            const openSmartMenu = (x, y) => openContextMenu(x, y, [
              { label: ui("编辑智能视图"), action: () => openSmartViewDialog(view) },
              { label: ui("删除智能视图"), danger: true, action: () => run(async () => {
                if (!window.confirm(ui("删除智能视图「") + view.name + ui("」？"))) return;
                await ctx.api('reading/smart-view-remove', { id: view.id });
                if (scope.value === val) scope.value = 'all';
                await loadList(0);
                ctx.notice(ui("已删除智能视图。"));
              }) }
            ]);
            row.addEventListener('contextmenu', event => {
              event.preventDefault();
              openSmartMenu(event.clientX, event.clientY);
            });
            const moreBtn = button('⋯', event => {
              event.stopPropagation();
              const rect = moreBtn.getBoundingClientRect();
              openSmartMenu(rect.right, rect.bottom);
            }, 'icon-button row-more-btn');
            moreBtn.title = ui("智能视图操作");
            moreBtn.setAttribute('aria-label', ui("智能视图操作"));
            row.append(item, moreBtn);
            smartGroup.append(row);
          } else {
            const item = button('', () => run(async () => {
              scope.value = val;
              ctx.root.classList.remove('sidebar-open');
              await loadList(0);
            }), 'library-nav-item' + (active ? ' is-active' : ''));
            if (active) item.setAttribute('aria-current', 'true');
            item.append(node('span', view.name, 'library-nav-label'));
            smartGroup.append(item);
          }
        }
        sidebar.append(smartGroup);
      }

      const feedsHeader = node('div', '', 'library-sidebar-heading');
      const addFeedPlus = button('+', () => openFeedDialog(null), 'icon-button library-sidebar-add');
      addFeedPlus.title = ui("添加订阅");
      addFeedPlus.setAttribute('aria-label', ui("添加订阅"));
      feedsHeader.append(node('span', ui("订阅源")), addFeedPlus);
      sidebar.append(feedsHeader);

      const feedsTree = node('div', '', 'library-nav-group library-folder-tree');
      if (!readingFeedsCache.length) {
        feedsTree.append(node('p', ui("还没有订阅源。"), 'library-sidebar-empty'));
      } else {
        const feedsByFolder = new Map();
        const ungrouped = [];
        for (const feed of readingFeedsCache) {
          const folder = String(feed.folder || '').trim();
          if (folder) {
            const arr = feedsByFolder.get(folder) || [];
            arr.push(feed);
            feedsByFolder.set(folder, arr);
          } else {
            ungrouped.push(feed);
          }
        }
        const renderFeedItem = (feed, depth) => {
          const active = scope.value === feed.id;
          const row = node('div', '', 'library-folder-row' + (active ? ' is-active' : ''));
          row.style.paddingInlineStart = (8 + depth * 14) + 'px';
          row.append(node('span', '', 'library-tree-spacer'));
          const btn = button('', () => run(async () => {
            scope.value = feed.id;
            ctx.root.classList.remove('sidebar-open');
            await loadList(0);
          }), 'library-folder-btn');
          if (active) btn.setAttribute('aria-current', 'true');
          btn.append(node('span', feed.title, 'library-nav-label'));
          if (typeof feed.unreadCount === 'number' && feed.unreadCount > 0) {
            btn.append(node('span', String(feed.unreadCount), 'library-nav-count'));
          }
          const feedMenuEntries = () => [
            {
              label: ui("刷新此订阅"),
              action: () => run(async () => {
                const res = await call('feed-refresh', { feedID: feed.id });
                await loadList(offset);
                ctx.notice(res.message);
              })
            },
            { label: ui("全部标为已读"), action: () => run(() => markScopeAllRead(feed.id)) },
            { separator: true },
            { label: ui("编辑订阅…"), action: () => openFeedDialog(feed) },
            {
              label: ui("移除订阅"),
              danger: true,
              action: () => run(async () => {
                if (!window.confirm(ui("移除「") + feed.title + ui("」及其本地文章、收藏和高亮？"))) return;
                await call('feed-remove', { feedID: feed.id, confirmed: true });
                if (scope.value === feed.id) scope.value = 'all';
                if (current?.feedID === feed.id) {
                  current = null;
                  renderEmptyDetail();
                  renderEmptyInspector();
                }
                await loadList(0);
                ctx.notice(ui("订阅已移除。"));
              })
            }
          ];
          row.append(btn, makeRowMenuButton(ui("订阅操作") + '：' + feed.title, feedMenuEntries));
          row.addEventListener('contextmenu', event => {
            event.preventDefault();
            openContextMenu(event.clientX, event.clientY, feedMenuEntries());
          });
          feedsTree.append(row);
        };
        for (const folderName of readingFoldersCache) {
          const children = feedsByFolder.get(folderName) || [];
          const folderScope = 'folder:' + folderName;
          const active = scope.value === folderScope;
          const collapsed = collapsedFolders.has(folderName);
          const unreadSum = children.reduce((sum, f) => sum + (Number(f.unreadCount) || 0), 0);
          const row = node('div', '', 'library-folder-row' + (active ? ' is-active' : ''));
          row.style.paddingInlineStart = '8px';
          if (children.length) {
            const twist = button(collapsed ? '▸' : '▾', event => {
              event.stopPropagation();
              if (collapsedFolders.has(folderName)) collapsedFolders.delete(folderName);
              else collapsedFolders.add(folderName);
              persistCollapsedFolders();
              renderReadingSidebar();
            }, 'library-tree-twist');
            twist.setAttribute('aria-label', collapsed ? ui("展开子文件夹") : ui("折叠子文件夹"));
            twist.setAttribute('aria-expanded', String(!collapsed));
            row.append(twist);
          } else {
            row.append(node('span', '', 'library-tree-spacer'));
          }
          const btn = button('', () => run(async () => {
            scope.value = folderScope;
            ctx.root.classList.remove('sidebar-open');
            await loadList(0);
          }), 'library-folder-btn');
          if (active) btn.setAttribute('aria-current', 'true');
          btn.append(node('span', folderName, 'library-nav-label'));
          if (unreadSum > 0) btn.append(node('span', String(unreadSum), 'library-nav-count'));
          const readingFolderMenuEntries = () => [
            { label: ui("全部标为已读"), action: () => run(() => markScopeAllRead(folderScope)) },
            {
              label: ui("刷新订阅"),
              action: () => run(async () => {
                const res = await call('feed-refresh', {});
                await loadList(offset);
                ctx.notice(res.message);
              })
            }
          ];
          row.append(btn, makeRowMenuButton(ui("分组操作") + '：' + folderName, readingFolderMenuEntries));
          row.addEventListener('contextmenu', event => {
            event.preventDefault();
            openContextMenu(event.clientX, event.clientY, readingFolderMenuEntries());
          });
          feedsTree.append(row);
          if (!collapsed) {
            for (const feed of children) renderFeedItem(feed, 1);
          }
        }
        for (const feed of ungrouped) renderFeedItem(feed, 0);
      }
      sidebar.append(feedsTree);

      const footer = node('div', '', 'library-sidebar-footer');
      if (isLinuxHost) {
        footer.append(
          button(ui("离线阅读缓存"), () => {
            ctx.root.classList.remove('sidebar-open');
            openOfflineCacheDialog();
          }, 'library-nav-item'),
          button(ui("生成订阅简报"), openDigestDialog, 'library-nav-item'),
          button(ui("导出高亮汇总"), openHighlightExportDialog, 'library-nav-item'),
          button(ui("自动化规则"), openRulesDialog, 'library-nav-item'),
          button(ui("外部 RSS 同步"), openExternalSyncDialog, 'library-nav-item'),
          button(ui("清理旧已读文章"), () => run(async () => {
            if (!window.confirm(ui("清理 60 天前已读且未收藏、无高亮的文章？"))) return;
            const res = await call('prune', { retainDays: 60, confirmed: true });
            await loadList(0);
            ctx.notice(ui("已清理旧文章：") + String(res.pruned || 0) + ui(" 篇。"));
          }), 'library-nav-item')
        );
      }
      footer.append(button(ui("OPML 导入导出"), openOPMLDialog, 'library-nav-item library-trash-nav'));
      sidebar.append(footer);
    }

    function openDigestDialog() {
      openLibraryModal(ui("生成订阅简报"), (body, close) => {
        const scopeSel = node('select');
        scopeSel.append(new Option(ui("未读"), 'unread'), new Option(ui("已收藏"), 'starred'), new Option(ui("全部"), 'all'));
        const daysInput = node('input'); daysInput.type = 'number'; daysInput.min = '1'; daysInput.max = '90'; daysInput.value = '7';
        const aiCheck = node('input'); aiCheck.type = 'checkbox';
        const draftCheck = node('input'); draftCheck.type = 'checkbox'; draftCheck.checked = true;
        const out = node('pre', '', 'library-diff-pre'); out.hidden = true;
        const form = node('div', '', 'area-form');
        form.append(
          field(ui("范围"), scopeSel),
          field(ui("最近天数"), daysInput),
          field(ui("使用 AI 综合整理"), aiCheck),
          field(ui("直接生成文章草稿"), draftCheck),
          button(ui("生成简报"), () => run(async () => {
            if (aiCheck.checked && !window.confirm(ui("将所选订阅摘要发给 AI 综合整理？"))) return;
            const res = await call('digest', {
              scope: scopeSel.value, days: Number(daysInput.value) || 7,
              useAI: aiCheck.checked, confirmed: aiCheck.checked, createDraft: draftCheck.checked
            });
            out.hidden = false;
            out.textContent = res.markdown;
            if (res.draftID) {
              ctx.notice(ui("已生成简报草稿：") + (res.draftTitle || ''));
              close();
              ctx.openWriting(res.draftID);
            }
          }), 'primary'),
          out
        );
        body.append(form);
      });
    }

    function openHighlightExportDialog() {
      openLibraryModal(ui("导出高亮汇总"), (body, close) => {
        const colorSel = node('select');
        colorSel.append(
          new Option(ui("全部颜色"), ''),
          new Option(ui("琥珀"), 'amber'), new Option(ui("翡翠"), 'emerald'),
          new Option(ui("宝石蓝"), 'sapphire'), new Option(ui("珊瑚"), 'coral'), new Option(ui("紫罗兰"), 'violet')
        );
        const draftCheck = node('input'); draftCheck.type = 'checkbox';
        const out = node('pre', '', 'library-diff-pre'); out.hidden = true;
        const form = node('div', '', 'area-form');
        form.append(
          field(ui("筛选高亮颜色"), colorSel),
          field(ui("同时创建文章草稿"), draftCheck),
          button(ui("汇总高亮"), () => run(async () => {
            const res = await call('highlights-export', { color: colorSel.value, createDraft: draftCheck.checked });
            out.hidden = false;
            out.textContent = res.markdown;
            navigator.clipboard?.writeText(res.markdown).catch(() => {});
            ctx.notice(ui("已汇总 ") + res.count + ui(" 条高亮并复制到剪贴板。"));
            if (res.draftID) { close(); ctx.openWriting(res.draftID); }
          }), 'primary'),
          out
        );
        body.append(form);
      });
    }

    function openRulesDialog() {
      openLibraryModal(ui("自动化规则"), (body) => {
        const listWrap = node('div', '', 'area-form');
        const nameInput = node('input'); nameInput.placeholder = ui("例如：静音推广文章");
        const fieldSel = node('select');
        fieldSel.append(new Option(ui("标题"), 'title'), new Option(ui("正文"), 'body'), new Option(ui("作者"), 'author'), new Option(ui("标签"), 'tag'), new Option(ui("订阅名"), 'feedTitle'));
        const opSel = node('select');
        opSel.append(new Option(ui("包含"), 'contains'), new Option(ui("不包含"), 'notContains'), new Option(ui("完全匹配"), 'equals'), new Option(ui("正则"), 'regex'));
        const patInput = node('input'); patInput.placeholder = ui("匹配关键字或正则表达式");
        const actSel = node('select');
        actSel.append(new Option(ui("自动标为已读"), 'markRead'), new Option(ui("自动收藏"), 'star'), new Option(ui("自动加标签"), 'addTag'));
        const actVal = node('input'); actVal.placeholder = ui("加标签时填写标签名");
        const reload = async () => {
          const { rules } = await call('rules');
          listWrap.replaceChildren();
          if (!rules.length) {
            listWrap.append(node('p', ui("暂无自动化规则。"), 'muted'));
            return;
          }
          for (const r of rules) {
            const row = node('div', '', 'area-actions');
            const label = (select, value) => Array.from(select.options).find(option => option.value === value)?.text || value;
            row.append(node('span', r.name + ' · ' + label(fieldSel, r.field) + ' ' + label(opSel, r.operator) +
              ' "' + r.pattern + '" → ' + label(actSel, r.action) + (r.actionValue ? ' ' + r.actionValue : '')));
            row.append(button(ui("删除"), () => run(async () => {
              await call('rule-remove', { id: r.id });
              await reload();
            })));
            listWrap.append(row);
          }
        };
        const form = node('div', '', 'area-form');
        form.append(
          listWrap,
          node('hr', '', 'library-dialog-divider'),
          field(ui("规则名称"), nameInput),
          field(ui("匹配字段"), fieldSel),
          field(ui("匹配方式"), opSel),
          field(ui("匹配内容"), patInput),
          field(ui("执行动作"), actSel),
          field(ui("动作参数"), actVal),
          button(ui("保存规则"), () => run(async () => {
            await call('rule-save', {
              name: nameInput.value, field: fieldSel.value, operator: opSel.value,
              pattern: patInput.value, action: actSel.value, actionValue: actVal.value
            });
            nameInput.value = patInput.value = actVal.value = '';
            await reload();
            ctx.notice(ui("已保存自动化规则。"));
          }), 'primary')
        );
        body.append(form);
        void run(reload);
      });
    }

    function openExternalSyncDialog() {
      openLibraryModal(ui("外部 RSS 同步"), (body, close) => {
        const form = node('div', '', 'area-form');
        form.append(
          node('p', ui("外部 RSS 的服务地址和凭据由宿主机 workbench.json 配置。")),
          button(ui("立即同步"), () => run(async () => {
            const res = await call('external-sync', {});
            close();
            await loadList(0);
            ctx.notice(ui("同步完成：新增订阅 ") + res.feedsImported + ' · ' + ui("新增文章 ") + res.entriesAdded + ' · ' + ui("更新状态 ") +
              (res.entriesUpdated + (res.statesPushed || 0)) + (res.more ? ' · ' + ui("再次同步以继续处理剩余条目。") : ''));
          }), 'primary')
        );
        body.append(form);
      });
    }

    function updateKindPills() {
      if (!kindPillsBar) return;
      const activeKind = kindFilter.value || 'all';
      for (const pill of kindPillsBar.querySelectorAll('button[data-kind]')) {
        const matched = pill.dataset.kind === activeKind;
        pill.classList.toggle('is-active', matched);
        pill.setAttribute('aria-pressed', String(matched));
      }
    }

    function updateListHeading() {
      if (!isLibrary) return;
      const val = scope.value || 'all';
      let title = ui("全部资料");
      if (collection.value) {
        const hit = savedCollectionsCache.find(c => c.id === collection.value);
        title = hit ? hit.name : ui("智能集合");
      } else if (val === 'unfiled') title = ui("未分类");
      else if (val === 'role:core') title = ui("核心语料");
      else if (val === 'role:aiSearchable') title = ui("AI 可检索");
      else if (val === 'role:personal') title = ui("仅自己看");
      else if (val !== 'all') {
        const folder = folderCache.find(f => f.id === val);
        if (folder) title = folder.displayPath || folder.name;
      }
      listTitle.textContent = title;
    }

    function renderSidebar() {
      if (!sidebar) return;
      sidebar.replaceChildren();

      const viewsHeader = node('div', '', 'library-sidebar-heading');
      viewsHeader.append(node('span', ui("快捷视图")));
      sidebar.append(viewsHeader);

      const viewsList = node('div', '', 'library-nav-group');
      const viewEntries = [
        { key: 'all', label: ui("全部资料"), count: countsCache.all },
        { key: 'unfiled', label: ui("未分类"), count: countsCache.unfiled, dropFolderID: '' },
        { key: 'role:core', label: ui("核心语料"), count: countsCache.core, role: 'core' },
        { key: 'role:aiSearchable', label: ui("AI 可检索"), count: countsCache.aiSearchable, role: 'aiSearchable' },
        { key: 'role:personal', label: ui("仅自己看"), count: countsCache.personal, role: 'personal' },
        ...(typeof countsCache.archived === 'number'
          ? [{ key: 'archived', label: ui("已归档笔记"), count: countsCache.archived }]
          : [])
      ];
      for (const entry of viewEntries) {
        const active = !collection.value && (scope.value || 'all') === entry.key;
        const item = button('', () => run(async () => {
          collection.value = '';
          scope.value = entry.key;
          ctx.root.classList.remove('sidebar-open');
          await loadList(0);
        }), 'library-nav-item' + (active ? ' is-active' : ''));
        if (active) item.setAttribute('aria-current', 'true');
        if (entry.role) {
          const dot = node('span', '', 'library-role-dot');
          dot.dataset.role = entry.role;
          item.append(dot);
        }
        item.append(node('span', entry.label, 'library-nav-label'));
        if (typeof entry.count === 'number') {
          item.append(node('span', String(entry.count), 'library-nav-count'));
        }
        if (entry.dropFolderID !== undefined) {
          attachFolderDropTarget(item, null);
        }
        viewsList.append(item);
      }
      sidebar.append(viewsList);

      const foldersHeader = node('div', '', 'library-sidebar-heading');
      foldersHeader.append(
        node('span', ui("资料文件夹")),
        button('+', () => openFolderDialog(null, activeFolderID()), 'icon-button library-sidebar-add')
      );
      foldersHeader.lastChild.title = ui("新建文件夹");
      foldersHeader.lastChild.setAttribute('aria-label', ui("新建文件夹"));
      sidebar.append(foldersHeader);

      const folderTree = node('div', '', 'library-nav-group library-folder-tree');
      if (!folderCache.length) {
        folderTree.append(node('p', ui("还没有资料文件夹。"), 'library-sidebar-empty'));
      } else {
        const byID = new Map(folderCache.map(f => [f.id, f]));
        const childrenMap = new Map();
        for (const folder of folderCache) {
          const parentKey = folder.parentID && byID.has(folder.parentID) ? folder.parentID : '';
          const siblings = childrenMap.get(parentKey) || [];
          siblings.push(folder);
          childrenMap.set(parentKey, siblings);
        }
        const renderBranch = (parentKey, depth) => {
          for (const folder of childrenMap.get(parentKey) || []) {
            const kids = childrenMap.get(folder.id) || [];
            const hasKids = kids.length > 0;
            const collapsed = collapsedFolders.has(folder.id);
            const active = !collection.value && scope.value === folder.id;
            const row = node('div', '', 'library-folder-row' + (active ? ' is-active' : ''));
            row.style.paddingInlineStart = (8 + depth * 14) + 'px';

            if (hasKids) {
              const toggle = button(collapsed ? '▸' : '▾', event => {
                event.stopPropagation();
                if (collapsedFolders.has(folder.id)) collapsedFolders.delete(folder.id);
                else collapsedFolders.add(folder.id);
                persistCollapsedFolders();
                renderSidebar();
              }, 'library-tree-twist');
              toggle.setAttribute('aria-label', collapsed ? ui("展开子文件夹") : ui("折叠子文件夹"));
              toggle.setAttribute('aria-expanded', String(!collapsed));
              row.append(toggle);
            } else {
              row.append(node('span', '', 'library-tree-spacer'));
            }

            const folderBtn = button('', () => run(async () => {
              collection.value = '';
              scope.value = folder.id;
              ctx.root.classList.remove('sidebar-open');
              await loadList(0);
            }), 'library-folder-btn');
            if (active) folderBtn.setAttribute('aria-current', 'true');
            const effectiveRole = folder.effectiveDefaultCorpusRole || folder.defaultCorpusRole || '';
            if (effectiveRole) {
              const dot = node('span', '', 'library-role-dot');
              dot.dataset.role = effectiveRole;
              dot.title = ui("默认 AI 语料角色") + '：' + roleLabel(effectiveRole);
              folderBtn.append(dot);
            }
            folderBtn.append(node('span', folder.name, 'library-nav-label'));
            if (typeof folder.documentCount === 'number' && folder.documentCount > 0) {
              folderBtn.append(node('span', String(folder.documentCount), 'library-nav-count'));
            }
            const libFolderMenuEntries = () => [
              { label: ui("在此新建笔记"), action: () => replace(() => showNewNote(folder.id)) },
              { label: ui("在此导入资料"), action: () => openImportDialog(folder.id) },
              { separator: true },
              { label: ui("新建子文件夹…"), action: () => openFolderDialog(null, folder.id) },
              { label: ui("编辑文件夹…"), action: () => openFolderDialog(folder, folder.parentID || '') },
              { separator: true },
              {
                label: ui("删除文件夹"),
                danger: true,
                action: () => run(async () => {
                  if (!window.confirm(ui("删除资料文件夹「") + folder.name + ui("」？其中资料与子文件夹将移至上级。"))) return;
                  await call('folder-delete', { id: folder.id, confirmed: true });
                  if (scope.value === folder.id) scope.value = 'all';
                  await collectionOptions();
                  await loadList(0);
                  ctx.notice(ui("已删除资料文件夹。"));
                })
              }
            ];
            row.append(folderBtn, makeRowMenuButton(ui("文件夹操作") + '：' + folder.name, libFolderMenuEntries));

            attachFolderDropTarget(row, folder.id);
            row.addEventListener('contextmenu', event => {
              event.preventDefault();
              openContextMenu(event.clientX, event.clientY, libFolderMenuEntries());
            });
            folderTree.append(row);
            if (hasKids && !collapsed) renderBranch(folder.id, depth + 1);
          }
        };
        renderBranch('', 0);
      }
      sidebar.append(folderTree);

      const collectionsHeader = node('div', '', 'library-sidebar-heading');
      const manageCollectionsBtn = button(ui("管理智能集合"), () => replace(manageCollections), 'text-button library-sidebar-manage');
      collectionsHeader.append(node('span', ui("智能集合")), manageCollectionsBtn);
      sidebar.append(collectionsHeader);

      const colList = node('div', '', 'library-nav-group');
      if (!savedCollectionsCache.length) {
        colList.append(node('p', ui("暂无智能集合"), 'library-sidebar-empty'));
      } else {
        for (const item of savedCollectionsCache) {
          const active = collection.value === item.id;
          const btn = button('', () => run(async () => {
            collection.value = active ? '' : item.id;
            ctx.root.classList.remove('sidebar-open');
            await loadList(0);
          }), 'library-nav-item' + (active ? ' is-active' : ''));
          if (active) btn.setAttribute('aria-current', 'true');
          btn.append(node('span', item.name, 'library-nav-label'));
          btn.addEventListener('contextmenu', event => {
            event.preventDefault();
            openContextMenu(event.clientX, event.clientY, [
              {
                label: ui("移除智能集合"),
                danger: true,
                action: () => run(async () => {
                  if (!window.confirm(ui("移除智能集合「") + item.name + ui("」？"))) return;
                  await call('collection-remove', { id: item.id });
                  if (collection.value === item.id) collection.value = '';
                  await collectionOptions();
                  await loadList(0);
                })
              }
            ]);
          });
          colList.append(btn);
        }
      }
      sidebar.append(colList);

      const footer = node('div', '', 'library-sidebar-footer');
      if (isLinuxHost) {
        const offlineBtn = button(ui("离线阅读缓存"), () => {
          ctx.root.classList.remove('sidebar-open');
          openOfflineCacheDialog();
        }, 'library-nav-item');
        footer.append(offlineBtn);
        const rpnotesBtn = button(ui("笔记导入导出 (.rpnotes)"), () => {
          ctx.root.classList.remove('sidebar-open');
          openRPNotesTransferDialog();
        }, 'library-nav-item');
        footer.append(rpnotesBtn);
        if (semanticAvailable) {
          const reindexBtn = button(ui("补齐本地语义索引"), () => run(async () => {
            const res = await call('semantic-reindex', { batchSize: 24, maxBatches: 4 });
            ctx.notice(ui("语义索引已更新：新增 ") + String(res.indexed || 0) + ui(" 条，待处理 ") + String(res.remaining || 0) + ui(" 条。"));
          }), 'library-nav-item');
          footer.append(reindexBtn);
        }
      }
      const trashBtn = button(ui("资料回收站"), () => {
        ctx.root.classList.remove('sidebar-open');
        replace(showTrash);
      }, 'library-nav-item library-trash-nav');
      footer.append(trashBtn);
      sidebar.append(footer);
    }

    function openRPNotesTransferDialog() {
      openLibraryModal(ui("笔记导入导出 (.rpnotes)"), (body, close) => {
        const wrap = node('div', '', 'area-form');
        const exportBtn = button(ui("导出全部笔记 (.rpnotes.zip)"), () => run(async () => {
          const res = await call('rpnotes-export', {});
          const bin = atob(res.data);
          const arr = new Uint8Array(bin.length);
          for (let i = 0; i < bin.length; i++) arr[i] = bin.charCodeAt(i);
          const blob = new Blob([arr], { type: res.mimeType || 'application/zip' });
          const url = URL.createObjectURL(blob);
          const a = document.createElement('a');
          a.href = url;
          a.download = res.filename || 'repopress-notes.rpnotes.zip';
          a.click();
          setTimeout(() => URL.revokeObjectURL(url), 1000);
          ctx.notice(ui("已导出笔记归档：") + String(res.count || 0) + ui(" 篇。"));
        }), 'primary');

        const modeSelect = node('select');
        modeSelect.append(
          new Option(ui("冲突时保留副本"), 'copyWithNewID'),
          new Option(ui("冲突时覆盖旧笔记"), 'replaceExisting'),
          new Option(ui("遇到冲突取消导入"), 'rejectConflict')
        );
        const fileInput = node('input');
        fileInput.type = 'file';
        fileInput.accept = '.zip';
        const previewBox = node('div', '', 'area-form');
        fileInput.addEventListener('change', () => {
          const file = fileInput.files[0];
          fileInput.value = '';
          if (!file) return;
          run(async () => {
            const data = await readFileAsBase64(file, ui);
            const plan = await call('rpnotes-import-preview', { data });
            const summary = node('p',
              ui("新增 ") + plan.newCount + ' · ' + ui("相同 ") + plan.identicalCount + ' · ' + ui("冲突 ") + plan.conflictCount);
            const confirmBtn = button(ui("确认导入笔记包"), () => run(async () => {
              const res = await call('rpnotes-import-confirm', { ticket: plan.ticket, mode: modeSelect.value });
              close();
              await collectionOptions();
              await loadList(0);
              ctx.notice(ui("导入完成：新增 ") + res.inserted + ' · ' + ui("覆盖 ") + (res.replaced || 0) +
                ' · ' + ui("副本 ") + res.conflictsKeptAsCopy + ' · ' + ui("跳过 ") + res.skipped);
            }), 'primary');
            previewBox.replaceChildren(summary, confirmBtn);
          });
        });

        wrap.append(
          exportBtn,
          node('hr', '', 'library-dialog-divider'),
          field(ui("冲突处理策略"), modeSelect),
          field(ui("选择 .rpnotes.zip 笔记包（最多 6 MiB）"), fileInput),
          previewBox
        );
        body.append(wrap);
      });
    }

    function attachFolderDropTarget(element, targetFolderID) {
      element.addEventListener('dragover', event => {
        if (!event.dataTransfer?.types?.includes('application/x-repopress-doc')) return;
        event.preventDefault();
        event.dataTransfer.dropEffect = 'move';
        element.classList.add('is-drop-target');
      });
      element.addEventListener('dragleave', () => {
        element.classList.remove('is-drop-target');
      });
      element.addEventListener('drop', event => {
        element.classList.remove('is-drop-target');
        const draggedID = event.dataTransfer?.getData('application/x-repopress-doc');
        if (!draggedID) return;
        event.preventDefault();
        const ids = selecting && selectedDocuments.has(draggedID) && selectedDocuments.size > 1
          ? [...selectedDocuments]
          : [draggedID];
        run(async () => {
          await call('document-update', {
            ...(ids.length === 1 ? { id: ids[0] } : { ids }),
            folderID: targetFolderID,
            updateFolder: true
          });
          await collectionOptions();
          await loadList(offset);
          if (current?.id && ids.includes(current.id)) {
            await refreshCurrentDocument();
          }
          ctx.notice(ui("已更新所属文件夹。"));
        });
      });
    }

    function openFolderDialog(existingFolder, defaultParentID = '') {
      const isEdit = Boolean(existingFolder);
      openLibraryModal(isEdit ? ui("编辑文件夹") : ui("新建文件夹"), (body, close) => {
        const nameInput = node('input');
        nameInput.maxLength = 80;
        nameInput.placeholder = ui("输入文件夹名称");
        nameInput.value = existingFolder?.name || '';

        const parentSelect = node('select');
        populateFolderSelect(parentSelect, {
          includeUnfiled: true,
          excludeIDs: existingFolder ? new Set([existingFolder.id]) : new Set(),
          selected: existingFolder ? (existingFolder.parentID || '') : (defaultParentID || '')
        });
        parentSelect.options[0].textContent = ui("顶层文件夹");

        const roleSelect = node('select');
        roleSelect.append(
          new Option(ui("继承上级/默认"), ''),
          new Option(ui("仅自己看"), 'personal'),
          new Option(ui("AI 可检索"), 'aiSearchable'),
          new Option(ui("核心语料"), 'core')
        );
        roleSelect.value = existingFolder?.defaultCorpusRole || '';

        const applyExisting = node('input');
        applyExisting.type = 'checkbox';

        const form = node('form', '', 'area-form');
        form.append(
          field(ui("文件夹名称"), nameInput),
          field(ui("上级文件夹"), parentSelect),
          field(ui("默认 AI 语料角色"), roleSelect)
        );
        if (isEdit) {
          const checkRow = node('label', '', 'library-selection-row');
          checkRow.append(applyExisting, node('span', ui("同时应用默认角色到文件夹内现有资料")));
          form.append(checkRow);
        }
        const actions = node('div', '', 'area-actions library-dialog-actions');
        const submit = node('button', isEdit ? ui("保存文件夹设置") : ui("创建文件夹"), 'primary');
        submit.type = 'submit';
        actions.append(button(ui("取消"), close), submit);
        form.append(actions);
        form.addEventListener('submit', event => {
          event.preventDefault();
          run(async () => {
            if (isEdit) {
              await call('folder-update', {
                id: existingFolder.id,
                name: nameInput.value,
                parentID: parentSelect.value || null,
                updateParent: true,
                defaultCorpusRole: roleSelect.value || null,
                updateDefaultCorpusRole: true,
                applyRoleToExisting: applyExisting.checked
              });
              close();
              await collectionOptions();
              await loadList(offset);
              ctx.notice(ui("已更新文件夹设置。"));
            } else {
              const created = await call('folder-create', {
                name: nameInput.value,
                parentID: parentSelect.value || null,
                defaultCorpusRole: roleSelect.value || null
              });
              close();
              await collectionOptions();
              if (created?.folder?.id) {
                collection.value = '';
                scope.value = created.folder.id;
              }
              await loadList(0);
              ctx.notice(ui("已创建资料文件夹。"));
            }
          });
        });
        body.append(form);
        nameInput.focus();
      });
    }

    async function batchImportFiles(fileList, folderID = null) {
      const files = Array.from(fileList || []).slice(0, 20);
      if (!files.length) return false;
      if (files.length === 1) {
        const data = await readFileAsBase64(files[0], ui);
        return importPreview({ name: files[0].name, data }, folderID);
      }
      let inserted = 0, updated = 0, skipped = 0, failed = 0;
      for (const file of files) {
        try {
          const data = await readFileAsBase64(file, ui);
          const plan = await call('import-preview', { name: file.name, data });
          const res = await call('import-confirm', { ticket: plan.ticket, ...(folderID ? { folderID } : {}) });
          inserted += res.inserted || 0;
          updated += res.updated || 0;
          skipped += res.skipped || 0;
        } catch {
          failed++;
        }
      }
      await collectionOptions();
      await loadList(0);
      ctx.notice(ui("批量导入完成：新增 ") + inserted + ' · ' + ui("更新 ") + updated + ' · ' + ui("跳过 ") + skipped +
        (failed ? ' · ' + ui("失败 ") + failed : ''));
      return true;
    }

    function openImportDialog(defaultFolderID = '') {
      openLibraryModal(ui("导入资料"), (body, close) => {
        const targetFolder = node('select');
        populateFolderSelect(targetFolder, {
          includeUnfiled: true,
          selected: defaultFolderID || activeFolderID()
        });
        const urlInput = node('input');
        urlInput.type = 'url';
        urlInput.placeholder = 'https://…';

        const fileInput = node('input');
        fileInput.type = 'file';
        fileInput.multiple = true;
        fileInput.accept = ACCEPTED_IMPORT_EXTENSIONS;

        const form = node('div', '', 'area-form');
        form.append(
          field(ui("目标文件夹"), targetFolder),
          field(ui("网页地址"), urlInput),
          button(ui("预览网页"), () => run(async () => {
            const url = urlInput.value.trim();
            if (!url) return ctx.notice(ui("请输入网页地址。"));
            const ok = await importPreview({ url }, targetFolder.value || null);
            if (ok) close();
          }), 'primary'),
          node('hr', '', 'library-dialog-divider'),
          field(ui("上传本地文件（支持 PDF / Markdown / 网页 / Word / EPUB / 图片，最多 6 MiB）"), fileInput)
        );
        fileInput.addEventListener('change', () => {
          const picked = Array.from(fileInput.files || []);
          fileInput.value = '';
          if (!picked.length) return;
          run(async () => {
            const ok = await batchImportFiles(picked, targetFolder.value || null);
            if (ok) close();
          });
        });
        body.append(form);
        urlInput.focus();
      });
    }

    function openMoveDialog(ids, currentFolderID = '') {
      if (!ids.length) return;
      openLibraryModal(ui("移动到文件夹"), (body, close) => {
        const target = node('select');
        populateFolderSelect(target, { includeUnfiled: true, selected: currentFolderID || '' });
        const form = node('form', '', 'area-form');
        const actions = node('div', '', 'area-actions library-dialog-actions');
        const confirmBtn = node('button', ui("确认移动"), 'primary');
        confirmBtn.type = 'submit';
        actions.append(button(ui("取消"), close), confirmBtn);
        form.append(field(ui("目标文件夹"), target), actions);
        form.addEventListener('submit', event => {
          event.preventDefault();
          run(async () => {
            await call('document-update', {
              ...(ids.length === 1 ? { id: ids[0] } : { ids }),
              folderID: target.value || null,
              updateFolder: true
            });
            close();
            await collectionOptions();
            await loadList(offset);
            if (current?.id && ids.includes(current.id)) await refreshCurrentDocument();
            ctx.notice(ui("已更新所属文件夹。"));
          });
        });
        body.append(form);
        target.focus();
      });
    }

    function openTagDialog(ids, operation = 'add') {
      if (!ids.length) return;
      const isRemove = operation === 'remove';
      openLibraryModal(isRemove ? ui("批量移除标签") : ui("添加标签"), (body, close) => {
        const input = node('input');
        input.placeholder = ui("多个标签请用逗号分隔");
        const form = node('form', '', 'area-form');
        const actions = node('div', '', 'area-actions library-dialog-actions');
        const submit = node('button', isRemove ? ui("确认移除") : ui("确认添加"), 'primary');
        submit.type = 'submit';
        actions.append(button(ui("取消"), close), submit);
        form.append(field(ui("标签"), input), actions);
        form.addEventListener('submit', event => {
          event.preventDefault();
          const tags = normalizeTags(input.value);
          if (!tags.length) return ctx.notice(ui("请至少输入一个标签。"));
          run(async () => {
            await call('document-update', {
              ...(ids.length === 1 ? { id: ids[0] } : { ids }),
              ...(isRemove ? { removeTags: tags } : { addTags: tags })
            });
            close();
            selectedDocuments.clear();
            selecting = false;
            updateBatch();
            await collectionOptions();
            await loadList(offset);
            if (current?.id && ids.includes(current.id)) await refreshCurrentDocument();
            ctx.notice(isRemove ? ui("已移除标签。") : ui("已添加标签。"));
          });
        });
        body.append(form);
        input.focus();
      });
    }

    async function convertDocumentToDraft(docID) {
      const result = await call('convert-to-draft', { id: docID });
      if (current?.id === docID) await refreshCurrentDocument();
      ctx.notice(ui("已转为文章草稿：") + (result.title || ui("无标题文章")));
      if (result.id && window.confirm(ui("草稿已创建，是否立即前往写作区打开？"))) {
        await ctx.openWriting(result.id);
      }
    }

    async function refreshCurrentDocument() {
      if (!current?.id) return;
      if (noteEditor) {
        if (dirty) return;
        const latest = await call('open', { id: current.id });
        if (latest.kind === 'note' && latest.editable !== false) showNote(latest);
        else showReading(latest);
      } else {
        const route = current.kind === 'note' ? 'reference' : 'open';
        showReading(await call(route, { id: current.id }));
      }
    }

    if (isLibrary) {
      sidebarToggleBtn = button(ui("文件夹"), () => {
        ctx.root.classList.toggle('sidebar-open');
        syncDrawerScrim();
      }, 'library-sidebar-toggle');
      toolbar.append(sidebarToggleBtn, node('h1', ui("资料库")), searchForm);
    } else {
      sidebarToggleBtn = button(ui("订阅源"), () => {
        ctx.root.classList.toggle('sidebar-open');
        syncDrawerScrim();
      }, 'library-sidebar-toggle');
      toolbar.append(sidebarToggleBtn, node('h1', ui("阅读")), searchForm);
    }

    if (isLibrary) {
      ctx.protectRecovery();
      ctx.beforeLeave(() => run(mayReplace));
      mode.append(new Option(ui("标题、标签或摘要"), 'metadata'), new Option(ui("全文与语义相关度"), 'related'));
      mode.setAttribute('aria-label', ui("搜索方式"));
      mode.addEventListener('change', () => { query = search.value.trim(); run(() => loadList(0)); });

      const options = node('div', '', 'area-form');
      filters.append(filterSummary, options);
      options.append(field(ui("搜索方式"), mode));
      toolbar.append(filters);

      scope.setAttribute('aria-label', ui("资料文件夹"));
      scope.onchange = () => {
        collection.value = '';
        run(() => loadList(0));
      };
      options.append(field(ui("视图与文件夹"), scope));

      kindFilter.setAttribute('aria-label', ui("资料类型"));
      kindFilter.append(
        new Option(ui("全部类型"), 'all'),
        new Option(ui("笔记"), 'note'),
        new Option(ui("网页"), 'webpage'),
        new Option(ui("PDF"), 'pdf'),
        new Option(ui("Markdown"), 'markdown'),
        new Option(ui("文本"), 'text'),
        new Option(ui("图片"), 'image'),
        new Option(ui("书籍"), 'book'),
        new Option(ui("文章"), 'article')
      );
      kindFilter.onchange = () => {
        updateKindPills();
        run(() => loadList(0));
      };
      options.append(field(ui("资料类型"), kindFilter));

      sortOrder.setAttribute('aria-label', ui("排序方式"));
      sortOrder.append(
        new Option(ui("最近更新"), 'updatedDesc'),
        new Option(ui("最近导入"), 'importedDesc'),
        new Option(ui("标题排序"), 'titleAsc')
      );
      sortOrder.onchange = () => {
        if (listSortSelect) listSortSelect.value = sortOrder.value;
        run(() => loadList(0));
      };
      options.append(field(ui("排序方式"), sortOrder));

      collection.setAttribute('aria-label', ui("筛选智能集合"));
      collection.onchange = () => run(() => loadList(0));
      options.append(field(ui("筛选智能集合"), collection));

      batchFolder.setAttribute('aria-label', ui("目标文件夹"));
      batchRole.setAttribute('aria-label', ui("AI 语料角色"));
      batchRole.append(
        new Option(ui("仅自己看"), 'personal'),
        new Option(ui("AI 可检索"), 'aiSearchable'),
        new Option(ui("核心语料"), 'core')
      );
      batch.append(
        batchSelectAll,
        batchFolder, batchMove,
        batchRole, batchSetRole,
        batchAddTagBtn, batchRemoveTagBtn,
        moveSelected
      );

      const newNoteBtn = button(ui("新建笔记"), () => replace(() => showNewNote(activeFolderID())), 'primary');
      const importBtn = button(ui("导入资料"), () => openImportDialog(activeFolderID()));
      const voiceNoteBtn = (isLinuxHost && typeof MediaRecorder !== 'undefined' && navigator.mediaDevices?.getUserMedia)
        ? button(ui("语音速记"), () => openVoiceNoteDialog(activeFolderID()))
        : null;
      inspectorToggleBtn = button(ui("详情栏"), () => {
        setInspectorOpen(!ctx.root.classList.contains('inspector-open'));
      }, 'library-inspector-toggle');
      syncInspectorToggle();
      toolbar.append(newNoteBtn, importBtn, ...(voiceNoteBtn ? [voiceNoteBtn] : []), inspectorToggleBtn);

      function openVoiceNoteDialog(defaultFolderID) {
        openLibraryModal(ui("语音速记"), (bodyBox, closeModal) => {
          const titleIn = node('input');
          titleIn.placeholder = ui("可选标题（留空按时间自动命名）");
          const tagsIn = node('input');
          tagsIn.placeholder = ui("标签，逗号分隔（默认：语音速记）");
          const statusEl = node('p', ui("点击下方按钮开始录音，停止后由 NAS 本地 Whisper 转写并保存为笔记。"), 'muted');
          let recorder = null;
          let stream = null;
          let timer = 0;
          const stopMedia = () => {
            clearInterval(timer);
            timer = 0;
            if (stream) { for (const t of stream.getTracks()) t.stop(); stream = null; }
            recorder = null;
          };
          const recordBtn = button(ui("开始录音"), async () => {
            if (recorder && recorder.state === 'recording') {
              recorder.stop();
              return;
            }
            try {
              stream = await navigator.mediaDevices.getUserMedia({ audio: true });
              const chunks = [];
              const preferred = ['audio/mp4', 'audio/webm;codecs=opus', 'audio/webm', 'audio/ogg'].find(t => MediaRecorder.isTypeSupported?.(t));
              recorder = preferred ? new MediaRecorder(stream, { mimeType: preferred }) : new MediaRecorder(stream);
              const started = Date.now();
              recordBtn.textContent = ui("停止并转写") + ' 00:00';
              statusEl.textContent = ui("正在录音…");
              timer = setInterval(() => {
                const s = Math.floor((Date.now() - started) / 1000);
                recordBtn.textContent = ui("停止并转写") + ' ' + String(Math.floor(s / 60)).padStart(2, '0') + ':' + String(s % 60).padStart(2, '0');
              }, 500);
              recorder.ondataavailable = e => { if (e.data?.size) chunks.push(e.data); };
              recorder.onstop = async () => {
                const blob = new Blob(chunks, { type: recorder.mimeType || 'audio/webm' });
                stopMedia();
                recordBtn.disabled = true;
                recordBtn.textContent = ui("正在转写…");
                statusEl.textContent = ui("正在上传并转写语音…");
                try {
                  const data = await window.RepoPressAreas.fileToBase64(blob);
                  const tags = tagsIn.value.split(/[,，]/).map(v => v.trim()).filter(Boolean);
                  const res = await call('voice-note', {
                    data,
                    confirmed: true,
                    createNote: true,
                    title: titleIn.value.trim(),
                    folderID: defaultFolderID || null,
                    tags: tags.length ? tags : [ui("语音速记")]
                  });
                  closeModal();
                  await collectionOptions();
                  await loadList(0);
                  if (res?.id) await openDocument(res.id);
                  ctx.notice(ui("语音速记已转写并保存为笔记。"));
                } catch (err) {
                  statusEl.textContent = err.message || ui("语音转写失败。");
                  recordBtn.disabled = false;
                  recordBtn.textContent = ui("开始录音");
                }
              };
              recorder.start();
            } catch (err) {
              stopMedia();
              statusEl.textContent = err.message || ui("无法访问麦克风。");
            }
          }, 'primary');
          const row = node('div', '', 'button-row library-dialog-actions');
          row.append(button(ui("取消"), () => { stopMedia(); closeModal(); }), recordBtn);
          bodyBox.append(field(ui("标题"), titleIn), field(ui("标签"), tagsIn), statusEl, row);
        });
      }

      const listHeader = node('div', '', 'library-list-header');
      const listHeadingGroup = node('div', '', 'library-list-heading-group');
      listCountBadge = node('span', '', 'library-list-count');
      listHeadingGroup.append(listTitle, listCountBadge);
      const listHeaderActions = node('div', '', 'library-list-header-actions');
      listSortSelect = node('select', '', 'library-sort-compact');
      listSortSelect.setAttribute('aria-label', ui("列表排序"));
      listSortSelect.append(
        new Option(ui("最近更新"), 'updatedDesc'),
        new Option(ui("最近导入"), 'importedDesc'),
        new Option(ui("标题排序"), 'titleAsc')
      );
      listSortSelect.onchange = () => {
        sortOrder.value = listSortSelect.value;
        run(() => loadList(0));
      };
      listHeaderActions.append(listSortSelect, selectDocuments);
      listHeader.append(listHeadingGroup, listHeaderActions);

      kindPillsBar = node('div', '', 'library-kind-pills');
      for (const [value, label] of [
        ['all', ui("全部")],
        ['note', ui("笔记")],
        ['webpage', ui("网页")],
        ['pdf', ui("PDF")],
        ['image', ui("图片")],
        ['book', ui("书籍")]
      ]) {
        const pill = button(label, () => {
          kindFilter.value = value;
          updateKindPills();
          run(() => loadList(0));
        }, 'library-kind-pill');
        pill.dataset.kind = value;
        kindPillsBar.append(pill);
      }
      updateKindPills();

      const dropOverlay = node('div', ui("松开鼠标导入文件到当前文件夹"), 'library-file-drop-hint');
      dropOverlay.hidden = true;
      let fileDragDepth = 0;
      list.addEventListener('dragenter', event => {
        if (!event.dataTransfer?.types?.includes('Files')) return;
        event.preventDefault();
        fileDragDepth += 1;
        list.classList.add('is-file-drop');
        dropOverlay.hidden = false;
      });
      list.addEventListener('dragover', event => {
        if (!event.dataTransfer?.types?.includes('Files')) return;
        event.preventDefault();
        event.dataTransfer.dropEffect = 'copy';
      });
      list.addEventListener('dragleave', event => {
        if (!event.dataTransfer?.types?.includes('Files')) return;
        fileDragDepth = Math.max(0, fileDragDepth - 1);
        if (fileDragDepth === 0) {
          list.classList.remove('is-file-drop');
          dropOverlay.hidden = true;
        }
      });
      list.addEventListener('drop', event => {
        if (!event.dataTransfer?.files?.length) return;
        event.preventDefault();
        fileDragDepth = 0;
        list.classList.remove('is-file-drop');
        dropOverlay.hidden = true;
        const files = Array.from(event.dataTransfer.files);
        if (!files.length) return;
        run(() => batchImportFiles(files, activeFolderID() || null));
      });

      nav.append(previous, next);
      list.append(listHeader, kindPillsBar, batch, dropOverlay, rows, nav);
      updateBatch();
      detail.append(readerMain, inspector);
      columns.append(sidebar, list, detail, drawerScrim);
      inspector.setAttribute('aria-label', ui("资料检查器"));
      renderEmptyInspector();
    } else {
      scope.setAttribute('aria-label', ui("订阅与阅读筛选"));
      scope.addEventListener('change', () => run(() => loadList(0)));
      const options = node('div', '', 'reading-filter-options');
      options.id = 'reading-filter-options';
      readingFilterToggle = disclosureButton(ui("筛选"), 'reading-filter-toggle', options);
      const readingFilterWrap = node('div', '', 'reading-filter-wrap');
      readingFilterWrap.append(readingFilterToggle, options);
      toolbar.append(readingFilterWrap);
      options.append(scope);
      author.setAttribute('aria-label', ui("作者"));
      tag.setAttribute('aria-label', ui("标签"));
      dateRange.setAttribute('aria-label', ui("日期"));
      dateRange.append(new Option(ui("不限日期"), 'all'), new Option(ui("今天"), 'today'),
        new Option(ui("近 7 天"), 'lastSevenDays'), new Option(ui("近 30 天"), 'lastThirtyDays'));
      for (const control of [author, tag, dateRange]) control.onchange = () => run(() => loadList(0));
      options.append(author, tag, dateRange, button(ui("清除筛选"), () => run(async () => {
        query = search.value = author.value = tag.value = '';
        dateRange.value = 'all';
        await loadList(0);
      })));
      const addFeedBtn = button(ui("添加订阅"), () => openFeedDialog(null));
      const refreshBtn = button(ui("刷新订阅"), () => run(async () => {
        const selected = feedIDs.has(scope.value);
        const result = await call('feed-refresh', selected ? { feedID: scope.value } : {});
        await loadList(0);
        ctx.notice(result.message);
      }), 'primary');
      inspectorToggleBtn = button(ui("详情栏"), () => {
        setInspectorOpen(!ctx.root.classList.contains('inspector-open'));
      }, 'library-inspector-toggle');
      syncInspectorToggle();
      toolbar.append(addFeedBtn, refreshBtn, inspectorToggleBtn);

      const listHeader = node('div', '', 'library-list-header');
      const listHeadingGroup = node('div', '', 'library-list-heading-group');
      listCountBadge = node('span', '', 'library-list-count');
      listHeadingGroup.append(listTitle, listCountBadge);
      const listHeaderActions = node('div', '', 'library-list-header-actions');
      const markAllReadBtn = button(ui("全部已读"), () => run(() => markScopeAllRead(scope.value || 'all', true)));
      listHeaderActions.append(markAllReadBtn);
      listHeader.append(listHeadingGroup, listHeaderActions);

      readingPillsBar = node('div', '', 'library-kind-pills');
      for (const [val, label] of [
        ['all', ui("全部")],
        ['unread', ui("未读")],
        ['starred', ui("已收藏")]
      ]) {
        const pill = button(label, () => {
          scope.value = val;
          updateReadingPills();
          run(() => loadList(0));
        }, 'library-kind-pill');
        pill.dataset.scope = val;
        readingPillsBar.append(pill);
      }
      updateReadingPills();

      nav.append(previous, next);
      list.append(listHeader, readingPillsBar, rows, nav);
      detail.append(readerMain, inspector);
      columns.append(sidebar, list, detail, drawerScrim);
      inspector.setAttribute('aria-label', ui("阅读检查器"));
      renderEmptyInspector();
    }

    const drawerObserver = new MutationObserver(() => syncDrawerScrim());
    drawerObserver.observe(ctx.root, { attributes: true, attributeFilter: ['class'] });
    window.addEventListener('resize', syncDrawerScrim);
    ctx.onLeave?.(() => {
      drawerObserver.disconnect();
      window.removeEventListener('resize', syncDrawerScrim);
    });

    detail.setAttribute('aria-label', isLibrary ? ui("资料详情") : ui("文章正文"));
    renderEmptyDetail();
    ctx.root.append(toolbar, columns);

    function renderEmptyDetail() {
      const empty = node('div', '', 'library-empty-stage');
      if (!isLibrary) {
        empty.append(
          node('h2', ui("选择一篇订阅文章开始阅读。")),
          node('p', ui("支持快捷键 J/K 切换文章、M 标记已读、S 收藏、⌘F 页内查找。"), 'muted')
        );
        const actions = node('div', '', 'area-actions');
        actions.append(
          button(ui("添加订阅"), () => openFeedDialog(null), 'primary'),
          button(ui("OPML 导入导出"), openOPMLDialog)
        );
        empty.append(actions);
        readerMain.replaceChildren(empty);
        return;
      }
      empty.append(
        node('h2', ui("选择一条资料查看内容。")),
        node('p', ui("可在左侧整理文件夹与智能集合，或将文件拖入列表快速导入。"), 'muted')
      );
      const actions = node('div', '', 'area-actions');
      actions.append(
        button(ui("新建笔记"), () => replace(() => showNewNote(activeFolderID())), 'primary'),
        button(ui("导入资料"), () => openImportDialog(activeFolderID()))
      );
      empty.append(actions);
      readerMain.replaceChildren(empty);
    }

    function renderEmptyInspector() {
      if (!inspector) return;
      const box = node('div', '', 'library-inspector-empty');
      box.append(node('p', isLibrary
        ? ui("打开资料后可在此管理 AI 语料角色、标签、批注、反向引用与相关资料。")
        : ui("打开订阅文章后可在此管理高亮批注、引用到文章、翻译与播客文稿。"), 'muted'));
      inspector.replaceChildren(box);
    }

    async function collectionOptions() {
      const data = await call('collections');
      folderCache = Array.isArray(data.folders) ? data.folders : [];
      countsCache = data.counts || { all: 0, unfiled: 0, core: 0, aiSearchable: 0, personal: 0 };
      savedCollectionsCache = Array.isArray(data.collections) ? data.collections : [];
      const withCount = (label, key) => typeof countsCache[key] === 'number' ? label + ' (' + countsCache[key] + ')' : label;
      const previousFolder = scope.value;
      const viewGroup = node('optgroup');
      viewGroup.label = ui("快捷视图");
      viewGroup.append(
        new Option(withCount(ui("全部资料"), 'all'), 'all'),
        new Option(withCount(ui("未分类"), 'unfiled'), 'unfiled'),
        new Option(withCount(ui("核心语料"), 'core'), 'role:core'),
        new Option(withCount(ui("AI 可检索"), 'aiSearchable'), 'role:aiSearchable'),
        new Option(withCount(ui("仅自己看"), 'personal'), 'role:personal')
      );
      const groups = [viewGroup];
      if (folderCache.length) {
        const folderGroup = node('optgroup');
        folderGroup.label = ui("资料文件夹");
        folderGroup.append(...folderCache.map(folder => new Option(folderDisplayLabel(folder), folder.id)));
        groups.push(folderGroup);
      }
      scope.replaceChildren(...groups);
      if ([...scope.options].some(option => option.value === previousFolder)) scope.value = previousFolder;
      populateFolderSelect(batchFolder, { includeUnfiled: true, selected: batchFolder.value });
      const previous = collection.value;
      collection.replaceChildren(new Option(ui("全部资料"), ''), ...savedCollectionsCache.map(c => new Option(c.name, c.id)));
      if (savedCollectionsCache.some(c => c.id === previous)) collection.value = previous;
      renderSidebar();
      updateListHeading();
      return data;
    }

    function updateBatch() {
      selectDocuments.setAttribute('aria-pressed', String(selecting));
      selectDocuments.textContent = selecting ? ui("完成") : ui("选择");
      batch.hidden = !selecting;
      const noneSelected = !selectedDocuments.size;
      for (const control of [batchFolder, batchMove, batchRole, batchSetRole, batchAddTagBtn, batchRemoveTagBtn, moveSelected]) {
        control.hidden = !selecting;
        control.disabled = noneSelected;
      }
      batchSelectAll.hidden = !selecting;
      for (const check of rows.querySelectorAll('input[type=checkbox]')) {
        check.hidden = !selecting;
        check.checked = selectedDocuments.has(check.value);
      }
    }

    async function batchUpdate(changes) {
      const ids = [...selectedDocuments];
      if (!ids.length) return;
      const result = await call('document-update', { ids, ...changes });
      selectedDocuments.clear();
      selecting = false;
      updateBatch();
      await collectionOptions();
      await loadList(offset);
      if (current?.id && ids.includes(current.id)) await refreshCurrentDocument();
      ctx.notice(ui("已更新所选资料。") + ' (' + (result.updated ?? ids.length) + ')');
    }

    async function moveToTrash(ids) {
      const movingCurrent = ids.includes(current?.id);
      if (!ids.length || (movingCurrent && !await mayReplace())) return;
      if (!window.confirm(ui("将所选资料移到回收站？") + '\n' + ids.map(id => {
        const escaped = typeof CSS !== 'undefined' && typeof CSS.escape === 'function' ? CSS.escape(id) : String(id).replace(/"/g, '\\"');
        return rows.querySelector('[data-document="' + escaped + '"] strong')?.textContent || current?.title || id;
      }).join('、'))) return;
      await call('recycle', { items: ids.map(id => ({ id })) });
      selectedDocuments.clear();
      selecting = false;
      if (movingCurrent) {
        current = null;
        noteEditor = null;
        changeDirty(false);
        renderEmptyInspector();
      }
      await collectionOptions();
      await loadList(0);
      if (movingCurrent || detail.querySelector('.library-trash')) await showTrash();
    }

    async function showTrash(trashQuery = '') {
      const { items, totalBytes } = await call('recycle-bin', trashQuery ? { query: trashQuery } : {});
      current = null;
      noteEditor = null;
      changeDirty(false);
      syncSelection();
      renderEmptyInspector();
      const panel = node('section', '', 'library-trash area-form library-subview');
      const searchRow = node('form', '', 'area-actions');
      const searchBox = node('input');
      searchBox.type = 'search';
      searchBox.placeholder = ui("搜索回收站资料…");
      searchBox.value = trashQuery;
      const searchBtn = node('button', ui("搜索"));
      searchBtn.type = 'submit';
      searchRow.append(searchBox, searchBtn);
      searchRow.addEventListener('submit', event => {
        event.preventDefault();
        run(() => showTrash(searchBox.value.trim()));
      });
      const checks = node('div', '', 'area-form');
      checks.setAttribute('role', 'group');
      checks.setAttribute('aria-label', ui("资料回收站列表"));
      const selected = new Map();
      const checkInputs = [];
      const restore = button(ui("恢复所选"), () => run(() => apply(false)));
      const remove = button(ui("永久删除…"), () => run(() => apply(true)));
      const selectAll = button(ui("全选"), () => {
        const allChecked = selected.size === items.length && items.length > 0;
        selected.clear();
        for (let i = 0; i < checkInputs.length; i++) {
          checkInputs[i].checked = !allChecked;
          if (!allChecked) selected.set(items[i].id, { id: items[i].id, version: items[i].version });
        }
        restore.disabled = remove.disabled = !selected.size;
      });
      const emptyBtn = button(ui("清空回收站…"), () => run(async () => {
        if (!window.confirm(ui("永久清空回收站中的全部资料？") + ' (' + items.length + ')')) return;
        const result = await call('recycle-empty', { confirmed: true, items: items.map(({ id, version }) => ({ id, version })) });
        await collectionOptions();
        await loadList(0);
        await showTrash('');
        ctx.notice(ui("已清空回收站：") + String(result.count || 0));
      }));
      restore.disabled = remove.disabled = true;
      for (const item of items) {
        const check = node('input');
        check.type = 'checkbox';
        check.value = item.id;
        checkInputs.push(check);
        check.onchange = () => {
          if (check.checked) selected.set(item.id, { id: item.id, version: item.version });
          else selected.delete(item.id);
          restore.disabled = remove.disabled = !selected.size;
        };
        const row = node('label', '', 'library-selection-row library-trash-row');
        row.append(check, node('span', item.title + ' · ' + libraryKindName(item) + ' · ' +
          new Date(item.deletedAt).toLocaleString() + ' · ' + Number(item.bytes).toLocaleString() + ' B'));
        checks.append(row);
      }
      const sizeText = typeof totalBytes === 'number' ? ' · ' + Math.round(totalBytes / 1024).toLocaleString() + ' KiB' : '';
      panel.append(node('h2', ui("资料回收站") + ' (' + items.length + ')' + sizeText), searchRow);
      if (items.length) {
        const actions = node('div', '', 'area-actions');
        actions.append(selectAll, restore, remove);
        if (isLinuxHost && !trashQuery) actions.append(emptyBtn);
        panel.append(checks, actions);
      } else panel.append(node('p', ui("回收站为空"), 'area-empty'));
      readerMain.replaceChildren(panel);
      ctx.showDetail();

      async function apply(permanent) {
        const chosen = [...selected.values()];
        if (permanent && !window.confirm(ui("永久删除所选资料？") + ' (' + chosen.length + ')\n' +
          ui("这会清理资料库正文、网页归档、所有版本、标注、反向链接和检索索引。磁盘上的外部原始文件不会被删除，此操作无法撤销。"))) return;
        let count;
        try {
          const result = await call(permanent ? 'recycle-delete' : 'recycle-restore', { items: chosen, confirmed: permanent });
          count = result.count;
        } finally {
          await collectionOptions();
          await loadList(0);
          await showTrash(trashQuery);
        }
        ctx.notice((permanent ? ui("永久删除") : ui("恢复所选")) + ' · ' + count + ' / ' + chosen.length);
      }
    }

    async function manageCollections() {
      const data = await collectionOptions();
      current = null;
      noteEditor = null;
      changeDirty(false);
      renderEmptyInspector();
      const name = node('input'); name.maxLength = 80;
      const match = node('select'); match.append(new Option(ui("同时满足全部规则"), 'all'), new Option(ui("满足任一规则"), 'any'));
      const rules = node('fieldset', '', 'library-rules-fieldset'); rules.append(node('legend', ui("规则")));
      const kinds = { author: ui("作者"), tag: ui("标签"), domain: ui("来源"), time: ui("添加时间"), ai: ui("远程 AI 权限") };
      const values = { today: ui("今天"), thisWeek: ui("本周"), thisMonth: ui("本月"), earlier: ui("更早"), true: ui("允许"), false: ui("禁止") };
      for (const rule of data.rules) {
        const input = node('input'); input.type = 'checkbox'; input.value = rule.id;
        const colon = rule.id.indexOf(':'), kind = rule.id.slice(0, colon), value = rule.id.slice(colon + 1);
        const ruleRow = node('label', '', 'library-selection-row');
        ruleRow.append(input, node('span', kinds[kind] + ' · ' + ((kind === 'time' || kind === 'ai') ? values[value] : value) + ' (' + rule.count + ')'));
        rules.append(ruleRow);
      }
      const form = node('div', '', 'area-form');
      form.append(field(ui("集合名称"), name), field(ui("匹配方式"), match), rules, button(ui("保存集合"), () => run(async () => {
        await call('collection-save', { name: name.value, mode: match.value, rules: [...rules.querySelectorAll('input:checked')].map(i => i.value) });
        await manageCollections(); await loadList(0); ctx.notice(ui("智能集合已保存到 Mac。"));
      }), 'primary'));
      const saved = node('ul', '', 'library-saved-collections');
      for (const c of data.collections) {
        const row = node('li');
        row.append(node('span', c.name), button(ui("移除"), () => run(async () => {
          if (!window.confirm(ui("移除智能集合「") + c.name + ui("」？"))) return;
          await call('collection-remove', { id: c.id }); await manageCollections(); await loadList(0);
        })));
        saved.append(row);
      }
      const panel = node('section', '', 'library-subview area-form');
      panel.append(node('h2', ui("管理智能集合")), saved, form);
      readerMain.replaceChildren(panel);
      ctx.showDetail();
    }

    async function importPreview(payload, targetFolderID = null) {
      const preview = await ctx.api('library/import-preview', payload);
      const summary = ui("新增 ") + preview.new + ui("，更新 ") + preview.updated + ui("，重复 ") + preview.duplicates;
      if (!preview.new && !preview.updated) {
        ctx.notice(summary);
        return false;
      }
      if (!ctx.isCurrent() || !window.confirm(preview.titles.join('、') + '\n' + summary + ui("。确认导入到 Mac 资料库？"))) return false;
      const confirmPayload = { ticket: preview.ticket };
      if (targetFolderID) confirmPayload.folderID = targetFolderID;
      const result = await ctx.api('library/import-confirm', confirmPayload);
      if (isLibrary) {
        await collectionOptions();
        await loadList(0);
      }
      ctx.notice(ui("已新增 ") + result.inserted + ui(" 条，更新 ") + result.updated + ui(" 条，跳过 ") + result.skipped + ui(" 条。"));
      return true;
    }

    function changeDirty(value) { dirty = value; ctx.setDirty(value); }
    function mayReplace() {
      if (!dirty || !noteEditor) return true;
      return ctx.confirmEdits({ title: ui("笔记修改尚未保存"), save: noteEditor.persist, discard: noteEditor.discard });
    }
    function replace(work) {
      return run(async () => { if (await mayReplace()) return work(); });
    }
    function call(action, payload = {}) { return ctx.api(area + '/' + action, payload); }
    async function run(work) {
      if (busy || !ctx.isCurrent()) return;
      busy = true;
      ctx.root.inert = true;
      ctx.root.setAttribute('aria-busy', 'true');
      try { return await work(); }
      catch (error) { if (ctx.isCurrent()) ctx.notice(error.message); }
      finally { busy = false; ctx.root.inert = false; ctx.root.removeAttribute('aria-busy'); }
    }
    function syncSelection() {
      for (const item of rows.querySelectorAll('button[data-document]')) {
        if (item.dataset.document === current?.id) item.setAttribute('aria-current', 'page');
        else item.removeAttribute('aria-current');
      }
    }
    function openDocument(id, reload = false) {
      if (!reload && current?.id === id) {
        ctx.showDetail();
        return;
      }
      return replace(async () => {
        let doc;
        try {
          doc = await call('open', { id });
          if (offlineReader) void offlineReader.put(area, doc);
        } catch (error) {
          if (offlineReader && isOfflineError(error)) {
            const cached = await offlineReader.get(area, id);
            if (cached) {
              showReading(cached);
              ctx.showDetail();
              ctx.notice(ui("当前处于离线状态，已打开本地缓存版本。"));
              return;
            }
          }
          throw error;
        }
        if (isLibrary && doc.kind === 'note' && doc.editable !== false) showNote(doc);
        else showReading(doc);
        ctx.showDetail();
        rememberView();
      });
    }
    function rememberView() {
      ctx.save('view', {
        query, offset, scope: scope.value, mode: mode.value,
        kind: kindFilter.value, sort: sortOrder.value,
        author: author.value, tag: tag.value, dateRange: dateRange.value, trash: !!detail.querySelector('.library-trash'),
        collection: collection.value, id: current?.id, newNote: noteEditor?.newNote === true,
        reference: detail.querySelector('.area-reading-text') != null,
        detail: ctx.root.classList.contains('showing-detail'), loaded: detail.querySelector('pre')?.textContent.length || 0
      });
    }
    const onGlobalKey = event => {
      if (!ctx.isCurrent()) return;
      if ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === 'f' && activeFindOpener) {
        event.preventDefault();
        activeFindOpener();
        return;
      }
      if (!isLibrary && !event.metaKey && !event.ctrlKey && !event.altKey) {
        const tag = event.target?.tagName;
        if (tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT' || event.target?.isContentEditable) return;
        if (document.querySelector('dialog[open]')) return;
        const key = event.key.toLowerCase();
        if (key === 'j' || key === 'k') {
          if (!currentItemsCache.length) return;
          event.preventDefault();
          const idx = currentItemsCache.findIndex(item => item.id === current?.id);
          const nextIdx = key === 'j'
            ? (idx < 0 ? 0 : Math.min(currentItemsCache.length - 1, idx + 1))
            : (idx <= 0 ? 0 : idx - 1);
          const target = currentItemsCache[nextIdx];
          if (target) openDocument(target.id);
        } else if (key === 'm' && activeReadingToggle) {
          event.preventDefault();
          activeReadingToggle.toggleRead();
        } else if (key === 's' && activeReadingToggle) {
          event.preventDefault();
          activeReadingToggle.toggleStar();
        }
      }
    };
    const onSSE = isLibrary ? event => {
      const name = event?.detail?.event ?? event?.detail?.type;
      if (name !== 'library-changed' || busy || dirty || !ctx.isCurrent()) return;
      run(async () => {
        await collectionOptions();
        await loadList(offset);
      });
    } : null;
    window.addEventListener('keydown', onGlobalKey);
    if (onSSE) window.addEventListener('workbench:sse', onSSE);
    const cleanupLibraryListeners = () => {
      window.removeEventListener('keydown', onGlobalKey);
      if (onSSE) window.removeEventListener('workbench:sse', onSSE);
      window.removeEventListener('workbench-disconnect', cleanupLibraryListeners);
    };
    window.addEventListener('workbench-disconnect', cleanupLibraryListeners);
    ctx.onLeave(() => {
      cleanupLibraryListeners();
      dismissContextMenu();
      window.removeEventListener('online', onBackOnline);
      dismissReaderPopover();
      activeReaderScrollCleanup?.();
      activeReaderScrollCleanup = null;
      activeFindCleanup?.();
      activeFindCleanup = null;
      activeFindOpener = null;
      activeReadingToggle = null;
      rememberView();
    });

    async function loadList(at) {
      if (isLibrary) {
        const selected = [
          mode.value === 'related',
          scope.value && scope.value !== 'all',
          kindFilter.value && kindFilter.value !== 'all',
          sortOrder.value && sortOrder.value !== 'updatedDesc',
          collection.value
        ].filter(Boolean).length;
        filterSummary.textContent = selected ? ui("筛选") + ' (' + selected + ')' : ui("筛选");
        if (listSortSelect) listSortSelect.value = sortOrder.value || 'updatedDesc';
        updateKindPills();
        updateListHeading();
        renderSidebar();
      }
      const filter = scope.value || 'all';
      const payload = isLibrary
        ? { mode: mode.value, collection: collection.value, kind: kindFilter.value, sort: sortOrder.value }
        : { author: author.value, tag: tag.value, dateRange: dateRange.value };
      if (!isLibrary && offlineReader && navigator.onLine !== false && offlineReader.pendingReadingStates().length) {
        try { await offlineReader.flushReadingStates(patch => call('state', patch)); } catch {}
      }
      let response;
      try {
        response = await call('list', { query, offset: at, scope: filter, ...payload });
      } catch (error) {
        if (offlineReader && isOfflineError(error)) {
          const cached = await offlineReader.list(area, { query });
          if (cached.length) {
            renderOfflineCachedList(cached);
            ctx.notice(ui("当前离线，正在显示已缓存的 ") + cached.length + ui(" 篇内容。"));
            return;
          }
        }
        throw error;
      }
      if (isLibrary && typeof response.semanticAvailable === 'boolean') {
        const changed = semanticAvailable !== response.semanticAvailable;
        semanticAvailable = response.semanticAvailable;
        if (semanticAvailable && !mode.querySelector('option[value="semantic"]')) {
          mode.add(new Option(ui('本地模型语义检索'), 'semantic'));
        }
        if (changed) renderSidebar();
      }
      if (response.indexing) ctx.notice(ui('正在分批索引资料。再次搜索可继续索引。'));
      offset = at;
      pageSize = response.pageSize;
      currentItemsCache = Array.isArray(response.items) ? response.items : [];
      if (listCountBadge) {
        listCountBadge.textContent = response.more ? currentItemsCache.length + '+' : String(currentItemsCache.length);
      }
      if (!isLibrary) {
        readingFeedsCache = Array.isArray(response.feeds) ? response.feeds : [];
        readingFoldersCache = Array.isArray(response.folders) ? response.folders : [];
        readingSmartViewsCache = (Array.isArray(response.smartViews) ? response.smartViews : []).map(view => {
          if (view.builtin && view.id === 'unread-week') return { ...view, name: ui("近 7 天未读") };
          if (view.builtin && view.id === 'with-audio') return { ...view, name: ui("含音频播客") };
          return view;
        });
        readingCountsCache = response.counts || { all: 0, unread: 0, starred: 0 };
        feedIDs = new Set(readingFeedsCache.map(feed => feed.id));
        scope.replaceChildren(new Option(ui("所有订阅"), 'all'), new Option(ui("未读"), 'unread'),
          new Option(ui("收藏"), 'starred'));
        function addGroup(label, options) {
          if (!options.length) return;
          const group = node('optgroup');
          group.label = label;
          group.append(...options);
          scope.append(group);
        }
        addGroup(ui("文件夹"), readingFoldersCache.map(name => new Option(name, 'folder:' + name)));
        addGroup(ui("智能视图"), readingSmartViewsCache.map(view => new Option(view.name, 'smart:' + view.id)));
        addGroup(ui("所有订阅"), readingFeedsCache.map(feed => new Option(feed.title, feed.id)));
        scope.value = filter;
        function facets(control, label, values, selection) {
          if (selection && !values.includes(selection)) values = [selection, ...values];
          control.replaceChildren(new Option(label, ''), ...values.map(value => new Option(value, value)));
          control.value = selection;
        }
        facets(author, ui("全部作者"), response.authors, payload.author);
        facets(tag, ui("全部标签"), response.tags, payload.tag);
        const count = [scope.value && scope.value !== 'all', author.value, tag.value, dateRange.value !== 'all'].filter(Boolean).length;
        readingFilterToggle.textContent = ui("筛选") + (count ? ' (' + count + ')' : '');
        updateReadingPills();
        updateReadingHeading();
        renderReadingSidebar();
      }
      rows.replaceChildren(...currentItemsCache.map(doc => {
        const item = button('', () => openDocument(doc.id), isLibrary ? 'area-row library-card-row' : 'area-row library-card-row reading-card-row');
        item.dataset.document = doc.id;
        if (isLibrary) {
          item.draggable = true;
          item.addEventListener('dragstart', event => {
            event.dataTransfer?.setData('application/x-repopress-doc', doc.id);
            event.dataTransfer?.setData('text/plain', doc.title || doc.id);
            if (event.dataTransfer) event.dataTransfer.effectAllowed = 'move';
            item.classList.add('is-dragging');
          });
          item.addEventListener('dragend', () => item.classList.remove('is-dragging'));
          item.addEventListener('contextmenu', event => {
            event.preventDefault();
            const currentRole = doc.corpusRole || (doc.allowsRemoteAI ? (doc.pinned ? 'core' : 'aiSearchable') : 'personal');
            const setRole = role => run(async () => {
              await call('document-update', { id: doc.id, corpusRole: role });
              await collectionOptions();
              await loadList(offset);
              if (current?.id === doc.id) await refreshCurrentDocument();
              ctx.notice(ui("已更新 AI 语料角色。"));
            });
            const entries = [
              { label: ui("打开"), action: () => openDocument(doc.id) },
              ...(doc.kind === 'note' ? [{ label: ui("阅读与标注"), action: () => replace(async () => { showReading(await call('reference', { id: doc.id })); ctx.showDetail(); }) }] : []),
              { label: ui("转为文章草稿"), action: () => run(() => convertDocumentToDraft(doc.id)) },
              { separator: true },
              { label: ui("设为核心语料"), checked: currentRole === 'core', action: () => setRole('core') },
              { label: ui("设为 AI 可检索"), checked: currentRole === 'aiSearchable', action: () => setRole('aiSearchable') },
              { label: ui("设为仅自己看"), checked: currentRole === 'personal', action: () => setRole('personal') },
              { separator: true },
              { label: ui("移动到文件夹…"), action: () => openMoveDialog([doc.id], doc.folderID || '') },
              { label: ui("添加标签…"), action: () => openTagDialog([doc.id], 'add') },
              { separator: true },
              { label: ui("移到回收站"), danger: true, action: () => run(() => moveToTrash([doc.id])) }
            ];
            openContextMenu(event.clientX, event.clientY, entries);
          });

          const head = node('div', '', 'library-row-head');
          head.append(node('strong', doc.title || ui("无标题资料")));
          if (doc.corpusRole) {
            const rolePill = node('span', roleShortLabel(doc.corpusRole), 'library-role-pill');
            rolePill.dataset.role = doc.corpusRole;
            rolePill.title = roleLabel(doc.corpusRole);
            head.append(rolePill);
          }
          item.append(head);

          const meta = node('div', '', 'library-row-meta');
          meta.append(node('span', libraryKindName(doc), 'library-kind-chip'));
          if (doc.folderPath) meta.append(node('span', doc.folderPath, 'library-folder-chip'));
          const shortTime = formatShortDate(doc.updatedAt);
          if (shortTime) meta.append(node('span', shortTime, 'library-row-time'));
          item.append(meta);

          const docTags = normalizeTags(doc.tags);
          if (docTags.length) {
            const tagsRow = node('div', '', 'library-row-tags');
            for (const tagItem of docTags.slice(0, 3)) {
              tagsRow.append(node('span', '#' + tagItem, 'library-tag-pill'));
            }
            if (docTags.length > 3) tagsRow.append(node('span', '+' + (docTags.length - 3), 'library-tag-pill'));
            item.append(tagsRow);
          }

          if (doc.snippet) {
            const snippetRow = node('small', doc.snippet, 'library-row-snippet');
            const signals = Array.isArray(doc.signals)
              ? doc.signals
              : (typeof doc.signals === 'string' && doc.signals ? doc.signals.split(',') : []);
            if (signals.length) {
              snippetRow.textContent = '[' + signals.map(signalLabel).join('/') + '] ' + doc.snippet;
            }
            item.append(snippetRow);
          } else if (doc.summary) {
            item.append(node('small', doc.summary, 'library-row-snippet'));
          }
        } else {
          if (doc.read) item.classList.add('is-read');
          item.addEventListener('contextmenu', event => {
            event.preventDefault();
            openContextMenu(event.clientX, event.clientY, [
              { label: ui("打开"), action: () => openDocument(doc.id) },
              {
                label: doc.read ? ui("标为未读") : ui("标为已读"),
                action: () => run(async () => {
                  await call('state', { id: doc.id, read: !doc.read });
                  await loadList(offset);
                  if (current?.id === doc.id) showReading(await call('open', { id: doc.id }));
                })
              },
              {
                label: doc.starred ? ui("取消收藏") : ui("收藏"),
                action: () => run(async () => {
                  await call('state', { id: doc.id, starred: !doc.starred });
                  await loadList(offset);
                  if (current?.id === doc.id) showReading(await call('open', { id: doc.id }));
                })
              }
            ]);
          });
          const head = node('div', '', 'library-row-head');
          const titleWrap = node('div', '', 'reading-row-title-wrap');
          if (!doc.read) titleWrap.append(node('span', '', 'reading-unread-dot'));
          titleWrap.append(node('strong', doc.title || ui("无标题文章")));
          head.append(titleWrap);
          if (doc.starred) head.append(node('span', '★', 'reading-star-badge'));
          item.append(head);

          const meta = node('div', '', 'library-row-meta');
          if (doc.feedTitle) meta.append(node('span', doc.feedTitle, 'library-kind-chip'));
          if (doc.author) meta.append(node('span', doc.author));
          const shortTime = formatShortDate(doc.date || doc.publishedAt);
          if (shortTime) meta.append(node('span', shortTime, 'library-row-time'));
          item.append(meta);

          if (doc.summary) {
            item.append(node('small', doc.summary, 'library-row-snippet'));
          }
        }
        if (!isLibrary) {
          const rowWrap = node('div', '', 'reading-row-wrap');
          const readingRowMenuEntries = () => [
            { label: ui("打开"), action: () => openDocument(doc.id) },
            {
              label: doc.read ? ui("标为未读") : ui("标为已读"),
              action: () => run(async () => {
                await call('state', { id: doc.id, read: !doc.read });
                await loadList(offset);
                if (current?.id === doc.id) showReading(await call('open', { id: doc.id }));
              })
            },
            {
              label: doc.starred ? ui("取消收藏") : ui("收藏"),
              action: () => run(async () => {
                await call('state', { id: doc.id, starred: !doc.starred });
                await loadList(offset);
                if (current?.id === doc.id) showReading(await call('open', { id: doc.id }));
              })
            }
          ];
          const moreBtn = makeRowMenuButton(ui("文章操作") + '：' + (doc.title || ui("无标题文章")), readingRowMenuEntries);
          moreBtn.classList.add('reading-row-more');
          rowWrap.append(item, moreBtn);
          // Touch swipe gestures: swipe right -> toggle read, swipe left -> toggle star
          let swipeStartX = 0, swipeStartY = 0, swipeTracking = false;
          rowWrap.addEventListener('touchstart', event => {
            if (event.touches.length !== 1) return;
            swipeStartX = event.touches[0].clientX;
            swipeStartY = event.touches[0].clientY;
            swipeTracking = true;
          }, { passive: true });
          rowWrap.addEventListener('touchend', event => {
            if (!swipeTracking || !event.changedTouches.length) return;
            swipeTracking = false;
            const dx = event.changedTouches[0].clientX - swipeStartX;
            const dy = event.changedTouches[0].clientY - swipeStartY;
            if (Math.abs(dx) < 64 || Math.abs(dx) < Math.abs(dy) * 1.6) return;
            if (dx > 0) {
              run(async () => {
                await call('state', { id: doc.id, read: !doc.read });
                await loadList(offset);
                if (current?.id === doc.id) showReading(await call('open', { id: doc.id }));
                ctx.notice(!doc.read ? ui("已标为已读。") : ui("已标为未读。"));
              });
            } else {
              run(async () => {
                await call('state', { id: doc.id, starred: !doc.starred });
                await loadList(offset);
                if (current?.id === doc.id) showReading(await call('open', { id: doc.id }));
                ctx.notice(!doc.starred ? ui("已收藏文章。") : ui("已取消收藏。"));
              });
            }
          }, { passive: true });
          return rowWrap;
        }
        const wrapper = node('div', '', 'library-selection-row');
        const check = node('input');
        check.type = 'checkbox';
        check.value = doc.id;
        check.setAttribute('aria-label', doc.title || ui("无标题资料"));
        check.onchange = () => {
          if (check.checked) selectedDocuments.add(doc.id);
          else selectedDocuments.delete(doc.id);
          updateBatch();
        };
        wrapper.append(check, item);
        return wrapper;
      }));
      if (isLibrary) {
        selectedDocuments.clear();
        updateBatch();
      }
      if (!currentItemsCache.length) {
        rows.append(node('p', query ? ui("没有匹配的结果。") :
          (isLibrary ? ui("资料库中没有可显示的资料。") : ui("此范围没有订阅文章。")), 'area-empty'));
      }
      nav.hidden = !at && !response.more;
      previous.disabled = !at;
      next.disabled = !response.more;
      syncSelection();
    }

    function renderInspector(doc, extras = {}) {
      if (!inspector) return;
      if (!doc || !doc.id) {
        renderEmptyInspector();
        return;
      }
      inspector.replaceChildren();
      const head = node('div', '', 'library-inspector-header');
      head.append(node('h3', ui("资料详情")));
      const closeInspector = button('×', () => setInspectorOpen(false), 'icon-button');
      closeInspector.setAttribute('aria-label', ui("关闭详情栏"));
      head.append(closeInspector);
      inspector.append(head);

      // 1. 3-Segment AI Corpus Role
      const currentRole = doc.corpusRole || (doc.allowsRemoteAI ? (doc.pinned ? 'core' : 'aiSearchable') : 'personal');
      const roleCard = node('section', '', 'library-card');
      roleCard.append(node('h4', ui("AI 语料角色")));
      const segments = node('div', '', 'library-role-segments');
      segments.setAttribute('role', 'group');
      segments.setAttribute('aria-label', ui("AI 语料角色"));
      for (const [roleKey, label] of [
        ['personal', ui("仅自己看")],
        ['aiSearchable', ui("AI 可检索")],
        ['core', ui("核心语料")]
      ]) {
        const seg = button(label, () => run(async () => {
          if (roleKey === currentRole) return;
          await call('document-update', { id: doc.id, corpusRole: roleKey });
          await collectionOptions();
          await loadList(offset);
          await refreshCurrentDocument();
          ctx.notice(ui("已更新 AI 语料角色。"));
        }), 'library-role-seg' + (roleKey === currentRole ? ' is-active' : ''));
        seg.dataset.role = roleKey;
        seg.setAttribute('aria-pressed', String(roleKey === currentRole));
        segments.append(seg);
      }
      roleCard.append(segments, node('p', roleDescription(currentRole), 'library-role-desc'));
      inspector.append(roleCard);

      // 2. Folder, Interactive Tag Chips & Metadata
      const orgCard = node('section', '', 'library-card');
      orgCard.append(node('h4', ui("分类与标签")));
      const folderSelect = node('select');
      folderSelect.setAttribute('aria-label', ui("所属文件夹"));
      populateFolderSelect(folderSelect, { includeUnfiled: true, selected: doc.folderID || '' });
      folderSelect.onchange = () => run(async () => {
        await call('document-update', {
          id: doc.id, folderID: folderSelect.value || null, updateFolder: true
        });
        await collectionOptions();
        await loadList(offset);
        await refreshCurrentDocument();
        ctx.notice(ui("已更新所属文件夹。"));
      });
      orgCard.append(field(ui("所属文件夹"), folderSelect));

      const tagsWrap = node('div', '', 'library-tag-chips');
      const docTags = normalizeTags(doc.tags);
      for (const tagName of docTags) {
        const chip = button('#' + tagName + ' ×', () => run(async () => {
          await call('document-update', { id: doc.id, removeTags: [tagName] });
          await collectionOptions();
          await loadList(offset);
          await refreshCurrentDocument();
          ctx.notice(ui("已移除标签。"));
        }), 'library-tag-chip');
        chip.title = ui("点击移除标签");
        tagsWrap.append(chip);
      }
      const tagForm = node('form', '', 'library-tag-input-row');
      const tagInput = node('input');
      tagInput.placeholder = ui("添加标签后按回车…");
      tagInput.maxLength = 60;
      tagInput.setAttribute('aria-label', ui("添加标签"));
      const tagAddBtn = node('button', '+', 'library-tag-add-btn');
      tagAddBtn.type = 'submit';
      tagAddBtn.setAttribute('aria-label', ui("确认添加"));
      tagForm.append(tagInput, tagAddBtn);
      tagForm.addEventListener('submit', event => {
        event.preventDefault();
        const nextTags = normalizeTags(tagInput.value);
        if (!nextTags.length) return;
        tagInput.value = '';
        run(async () => {
          await call('document-update', { id: doc.id, addTags: nextTags });
          await collectionOptions();
          await loadList(offset);
          await refreshCurrentDocument();
          ctx.notice(ui("已添加标签。"));
        });
      });
      orgCard.append(tagsWrap, tagForm);
      inspector.append(orgCard);

      // 3. Annotations (kept before any metadata/history <details> so first details textarea is annotation note)
      if (extras.annotationSection || extras.marksSection) {
        const annCard = node('section', '', 'library-card');
        const annCount = Array.isArray(doc.annotations) ? doc.annotations.length : 0;
        annCard.append(node('h4', ui("高亮与批注") + (annCount ? ' (' + annCount + ')' : '')));
        if (extras.annotationSection) annCard.append(extras.annotationSection);
        if (extras.marksSection) annCard.append(extras.marksSection);
        inspector.append(annCard);
      }

      // 4. Writing Loop (Citation & Convert to Draft)
      const writingCard = node('section', '', 'library-card');
      writingCard.append(node('h4', ui("写作联动")));
      if (extras.citationSection) writingCard.append(extras.citationSection);
      writingCard.append(button(ui("转为文章草稿"), () => run(() => convertDocumentToDraft(doc.id)), 'library-full-btn'));
      inspector.append(writingCard);

      // 5. Backlinks
      if (doc.backlinks?.length) {
        const backlinksCard = node('section', '', 'library-card');
        const backlinksHead = node('div', '', 'library-card-heading');
        backlinksHead.append(
          node('h3', ui("引用这份资料的文章")),
          node('span', String(doc.backlinks.length), 'library-nav-count')
        );
        backlinksCard.append(backlinksHead);
        const listWrap = node('div', '', 'library-link-list');
        for (const link of doc.backlinks) {
          listWrap.append(button(link.title || link.id, () => ctx.openWriting(link.id), 'library-related-item'));
        }
        backlinksCard.append(listWrap);
        inspector.append(backlinksCard);
      }

      // 6. Related Documents (async non-blocking)
      const relatedCard = node('section', '', 'library-card');
      relatedCard.append(node('h4', ui("相关资料")));
      const relatedWrap = node('div', '', 'library-link-list');
      relatedWrap.append(node('p', ui("正在查找相关资料…"), 'muted'));
      relatedCard.append(relatedWrap);
      inspector.append(relatedCard);
      const token = ++relatedFetchToken;
      call('related', { id: doc.id, limit: 6 }).then(result => {
        if (token !== relatedFetchToken || !relatedWrap.isConnected || !ctx.isCurrent()) return;
        const items = Array.isArray(result?.items) ? result.items : [];
        if (!items.length) {
          relatedWrap.replaceChildren(node('p', ui("暂无相关资料。"), 'muted'));
          return;
        }
        relatedWrap.replaceChildren(...items.map(rel => {
          const itemBtn = button('', () => openDocument(rel.id), 'library-related-item');
          itemBtn.append(node('strong', rel.title || ui("无标题资料")));
          const sub = [libraryKindName(rel), rel.folderPath].filter(Boolean).join(' · ');
          if (sub) itemBtn.append(node('small', sub));
          return itemBtn;
        }));
      }).catch(() => {
        if (token === relatedFetchToken && relatedWrap.isConnected) {
          relatedWrap.replaceChildren(node('p', ui("暂无相关资料。"), 'muted'));
        }
      });

      // 7. Note Attachments (on Linux/NAS)
      if (isLinuxHost && doc.kind === 'note' && doc.id) {
        const attCard = node('section', '', 'library-card');
        const atts = Array.isArray(doc.attachments) ? doc.attachments : [];
        attCard.append(node('h4', ui("笔记附件") + (atts.length ? ' (' + atts.length + ')' : '')));
        const attList = node('div', '', 'library-link-list');
        if (!atts.length) {
          attList.append(node('p', ui("暂无附件。"), 'muted'));
        } else {
          for (const att of atts) {
            const row = node('div', '', 'area-actions');
            row.append(node('span', att.fileName + ' (' + Math.max(1, Math.round((att.bytes || 0) / 1024)) + ' KiB)'));
            row.append(button(ui("下载"), () => run(async () => {
              const res = await call('attachment-download', { id: doc.id, attachmentID: att.id });
              const bin = atob(res.data);
              const bytes = new Uint8Array(bin.length);
              for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
              const url = URL.createObjectURL(new Blob([bytes], { type: res.mimeType || 'application/octet-stream' }));
              const a = document.createElement('a');
              a.href = url;
              a.download = res.fileName || 'attachment';
              a.click();
              setTimeout(() => URL.revokeObjectURL(url), 1000);
            })));
            row.append(button(ui("删除"), () => run(async () => {
              await call('attachment-remove', { id: doc.id, attachmentID: att.id });
              await refreshCurrentDocument();
              ctx.notice(ui("已移除笔记附件。"));
            })));
            attList.append(row);
          }
        }
        const attUpload = node('input');
        attUpload.type = 'file';
        attUpload.addEventListener('change', () => {
          const file = attUpload.files[0];
          attUpload.value = '';
          if (!file) return;
          run(async () => {
            const data = await readFileAsBase64(file, ui);
            await call('attachment-add', { id: doc.id, name: file.name, mimeType: file.type || 'application/octet-stream', data });
            await refreshCurrentDocument();
            ctx.notice(ui("已添加笔记附件。"));
          });
        });
        attCard.append(attList, field(ui("上传附件（最多 6 MiB）"), attUpload));
        inspector.append(attCard);
      }

      // 8. Title & Summary Metadata + Source Version History
      if (doc.kind !== 'note' || extras.historySection) {
        const sourceCard = node('section', '', 'library-card');
        if (doc.kind !== 'note') {
          const metaDetails = node('details', '', 'library-meta-editor');
          const titleInput = node('input');
          titleInput.maxLength = 300;
          titleInput.value = doc.title || '';
          const summaryInput = node('textarea');
          summaryInput.rows = 2;
          summaryInput.value = doc.summary || '';
          const authorInput = node('input');
          authorInput.maxLength = 300;
          authorInput.value = Array.isArray(doc.authors) ? doc.authors.join(', ') : '';
          const langInput = node('input');
          langInput.maxLength = 32;
          langInput.placeholder = 'zh-Hans / en';
          langInput.value = doc.language || '';
          const urlInput = node('input');
          urlInput.type = 'url';
          urlInput.value = doc.sourceURL || '';
          const metaForm = node('div', '', 'area-form');
          metaForm.append(
            field(ui("标题"), titleInput),
            field(ui("摘要"), summaryInput)
          );
          if (isLinuxHost) {
            metaForm.append(
              field(ui("作者"), authorInput),
              field(ui("语言"), langInput),
              field(ui("来源网址"), urlInput)
            );
          }
          metaForm.append(
            button(ui("保存元数据"), () => run(async () => {
              await call('document-update', {
                id: doc.id,
                title: titleInput.value,
                summary: summaryInput.value,
                ...(isLinuxHost ? { author: authorInput.value, language: langInput.value, sourceURL: urlInput.value } : {})
              });
              await collectionOptions();
              await loadList(offset);
              await refreshCurrentDocument();
              ctx.notice(ui("已更新资料元数据。"));
            }), 'primary')
          );
          metaDetails.append(node('summary', ui("编辑标题与摘要")), metaForm);
          sourceCard.append(metaDetails);
        }
        if (isLinuxHost && doc.hasOriginalHTML) {
          sourceCard.append(button(ui("重新清洗已归档网页"), () => run(async () => {
            const refreshed = await call('reclean', { id: doc.id, version: doc.version });
            showReading(refreshed);
            ctx.notice(ui("已按当前提取器重新清洗正文。"));
          }), 'library-full-btn'));
        }
        if (extras.historySection) {
          const sourceDetails = node('details');
          sourceDetails.append(node('summary', ui("来源与版本历史")), extras.historySection);
          sourceCard.append(sourceDetails);
        }
        inspector.append(sourceCard);
      }
    }

    const noteKey = id => 'note:' + (id || 'new');
    function showNewNote(targetFolderID = '') {
      showNote({ id: null, title: '', body: '', kind: 'note', folderID: targetFolderID || activeFolderID() });
    }
    function showNote(doc) {
      window.removeEventListener('online', onBackOnline);
      dismissReaderPopover();
      activeReaderScrollCleanup?.();
      activeReaderScrollCleanup = null;
      delete readerMain.dataset.readerTheme;
      activeFindCleanup?.();
      activeFindCleanup = null;
      activeFindOpener = null;
      current = doc;
      changeDirty(false);
      syncSelection();
      const key = noteKey(doc.id);
      const version = doc.version ?? null;
      const checkpoint = ctx.readCheckpoint(key);
      function differs(copy) { return copy.title !== doc.title || copy.body !== doc.body; }
      let recovery = checkpoint && (checkpoint.version === null || typeof checkpoint.version === 'string') &&
        typeof checkpoint.title === 'string' && typeof checkpoint.body === 'string' ? checkpoint : null;
      if (recovery && !differs(recovery)) {
        ctx.saveCheckpoint(key, null);
        recovery = null;
      }
      const title = node('input', '', 'library-note-title-input');
      title.maxLength = 300;
      title.placeholder = ui("输入笔记标题…");
      title.value = doc.title;
      const body = node('textarea', '', 'library-note-body-input');
      body.rows = 18;
      body.placeholder = ui("使用 Markdown 记录想法、摘录或大纲…");
      body.value = doc.body;

      const mdToolbar = node('div', '', 'library-md-toolbar');
      for (const [kind, label] of [
        ['h2', 'H2'],
        ['bold', ui("粗体")],
        ['italic', ui("斜体")],
        ['code', ui("代码")],
        ['quote', ui("引用")],
        ['list', ui("列表")],
        ['link', ui("链接")]
      ]) {
        mdToolbar.append(button(label, () => insertMarkdownSyntax(body, kind), 'library-md-btn'));
      }

      const form = node('form', '', 'area-form library-note-form');
      const actions = node('div', '', 'area-actions library-note-actions');
      const save = node('button', ui("保存笔记"), 'primary');
      save.type = 'button';
      save.disabled = true;
      const conflictActions = node('div', '', 'area-actions');
      conflictActions.hidden = true;
      conflictActions.append(button(ui("重新读取 Mac 版本"), () => run(async () => {
        if (!checkpointCurrent()) throw Error(ui("浏览器无法暂存笔记。请先保存或复制内容再关闭页面。"));
        const latest = await call('open', { id: doc.id });
        if (latest.kind !== 'note' || latest.editable === false) {
          throw Error(ui("Mac 版本已更新。请核对浏览器副本，或另存为新笔记。"));
        }
        showNote(latest);
      })),
        button(ui("另存为新笔记"), () => run(() => persist(true))));
      const draftStatus = node('p', '', 'muted');
      draftStatus.setAttribute('role', 'status');
      draftStatus.hidden = true;
      const recoveryPanel = node('section', '', 'review-panel');
      recoveryPanel.hidden = true;
      const review = node('details');
      const recoveryTitle = node('input');
      const recoveryBody = node('textarea');
      recoveryTitle.readOnly = recoveryBody.readOnly = true;
      recoveryBody.rows = 8;
      const recoveryActions = node('div', '', 'area-actions');
      if (recovery) {
        recoveryPanel.hidden = false;
        title.readOnly = body.readOnly = true;
        const matchesVersion = recovery.version === version;
        recoveryTitle.value = recovery.title;
        recoveryBody.value = recovery.body;
        const summary = node('summary', ui("浏览器笔记副本"));
        review.append(summary, field(ui("标题"), recoveryTitle), field(ui("Markdown 正文"), recoveryBody));
        const explanation = matchesVersion ? ui("此标签页有未保存的笔记副本。") :
          ui("Mac 版本已更新。请核对浏览器副本，或另存为新笔记。");
        recoveryPanel.append(node('p', explanation), review, recoveryActions);
        if (matchesVersion) recoveryActions.append(button(ui("恢复浏览器副本"), () => {
          title.value = recovery.title;
          body.value = recovery.body;
          resolveRecovery();
          changed();
          body.focus();
        }));
        recoveryActions.append(button(ui("另存为新笔记"), () => run(() => persist(true, recovery))),
          button(ui("放弃浏览器副本"), () => { resolveRecovery(); ctx.saveCheckpoint(key, null); title.focus(); }));
      }
      let previewVisible = readerMain.clientWidth >= 720;
      const previewPanel = node('section', '', 'note-preview-panel');
      previewPanel.setAttribute('aria-label', ui("Markdown 预览"));
      previewPanel.hidden = !previewVisible;
      const previewHeading = node('h3', ui("Markdown 预览"));
      const previewBody = node('div', '', 'prose note-preview');
      previewPanel.append(previewHeading, previewBody);
      function updatePreview() {
        if (!previewVisible) return;
        if (!body.value.trim()) {
          previewBody.replaceChildren(node('p', ui("输入 Markdown 内容后将在这里实时预览。"), 'area-empty'));
          return;
        }
        renderMarkdownSafe(body.value, previewBody);
      }
      let previewTimer = null;
      function schedulePreview() {
        if (!previewVisible) return;
        clearTimeout(previewTimer);
        previewTimer = setTimeout(() => {
          previewTimer = null;
          if (previewBody.isConnected) updatePreview();
        }, 180);
      }
      const previewToggle = button(previewVisible ? ui("隐藏预览") : ui("Markdown 预览"), () => {
        previewVisible = !previewVisible;
        previewPanel.hidden = !previewVisible;
        previewToggle.textContent = previewVisible ? ui("隐藏预览") : ui("Markdown 预览");
        previewToggle.setAttribute('aria-pressed', String(previewVisible));
        if (previewVisible) updatePreview();
      });
      previewToggle.setAttribute('aria-pressed', String(previewVisible));

      const noteHeader = node('div', '', 'library-doc-header');
      const noteHeaderMeta = node('div', '', 'library-doc-header-meta');
      noteHeaderMeta.append(node('span', doc.id ? ui("编辑笔记") : ui("新建笔记"), 'library-kind-chip'));
      if (doc.folderPath) noteHeaderMeta.append(node('span', doc.folderPath, 'library-folder-chip'));
      if (!doc.id && doc.folderID) {
        const folderObj = folderCache.find(f => f.id === doc.folderID);
        if (folderObj) noteHeaderMeta.append(node('span', folderObj.displayPath || folderObj.name, 'library-folder-chip'));
      }
      noteHeader.append(noteHeaderMeta, actions);

      form.append(
        field(ui("标题"), title),
        mdToolbar,
        field(ui("Markdown 正文"), body),
        draftStatus,
        conflictActions,
        recoveryPanel
      );
      actions.append(save, previewToggle);
      if (doc.id) {
        const noteInspectorBtn = button(ui("详情栏"), () => setInspectorOpen(!ctx.root.classList.contains('inspector-open')), 'library-doc-inspector-toggle');
        noteInspectorBtn.setAttribute('aria-pressed', String(ctx.root.classList.contains('inspector-open')));
        actions.append(noteInspectorBtn);
      }
      if (doc.id) actions.append(button(ui("阅读与标注"), () => replace(async () => { showReading(await call('reference', { id: doc.id })); ctx.showDetail(); })));
      if (doc.id) actions.append(button(ui("转为文章草稿"), () => run(() => convertDocumentToDraft(doc.id))));
      if (doc.id && isLinuxHost) {
        actions.append(button(doc.isArchived ? ui("取消归档") : ui("归档笔记"), () => run(async () => {
          const next = !doc.isArchived;
          await call('archive', { id: doc.id, archived: next });
          await collectionOptions();
          await loadList(0);
          showNote(await call('open', { id: doc.id }));
          ctx.notice(next ? ui("已归档笔记。") : ui("已恢复笔记到主列表。"));
        })));
      }
      if (doc.id) actions.append(button(ui("移到回收站"), () => run(() => moveToTrash([doc.id]))));
      form.addEventListener('input', changed);
      form.addEventListener('submit', event => { event.preventDefault(); if (dirty) run(() => persist(false)); });
      save.addEventListener('click', () => { if (dirty) run(() => persist(false)); });

      const layout = node('div', '', 'note-editor-layout');
      layout.append(form, previewPanel);
      updatePreview();
      readerMain.replaceChildren(noteHeader, layout);
      renderInspector(doc.id ? doc : null);
      noteEditor = { newNote: !doc.id, persist: () => persist(false, undefined, false), discard };
      if (!doc.id) { ctx.showDetail(); if (!recovery) title.focus(); }
      rememberView();

      function resolveRecovery() {
        recovery = null;
        recoveryPanel.hidden = true;
        title.readOnly = body.readOnly = false;
      }
      function checkpointCurrent() {
        const copy = { version, title: title.value, body: body.value };
        const changedNow = differs(copy);
        const durable = ctx.saveCheckpoint(key, changedNow ? copy : null);
        draftStatus.hidden = !changedNow;
        const message = durable ? ui("笔记修改已在此标签页暂存。") :
          ui("浏览器无法暂存笔记。请先保存或复制内容再关闭页面。");
        if (draftStatus.textContent !== message) draftStatus.textContent = message;
        return durable;
      }
      function changed() {
        if (recovery) return;
        changeDirty(differs({ title: title.value, body: body.value }));
        save.disabled = !dirty;
        checkpointCurrent();
        schedulePreview();
      }
      function discard() {
        title.value = doc.title;
        body.value = doc.body;
        conflictActions.hidden = true;
        changed();
      }

      async function persist(asCopy, copy = { title: title.value, body: body.value }, refreshList = true) {
        const payload = { title: copy.title, body: copy.body };
        if (doc.id && !asCopy) Object.assign(payload, { id: doc.id, version });
        else if (!doc.id && doc.folderID) payload.folderID = doc.folderID;
        let saved;
        try { saved = await call(payload.id ? 'save' : 'create', payload); }
        catch (error) {
          if (!asCopy && error.status === 409 && doc.id && ctx.isCurrent()) conflictActions.hidden = false;
          throw error;
        }
        ctx.saveCheckpoint(key, null);
        showNote(saved);
        ctx.notice(ui("笔记已保存到 Mac。"));
        if (refreshList) {
          await collectionOptions();
          await loadList(offset);
        }
      }
    }

    function showReading(doc) {
      window.removeEventListener('online', onBackOnline);
      dismissReaderPopover();
      activeReaderScrollCleanup?.();
      activeReaderScrollCleanup = null;
      activeFindCleanup?.();
      activeFindCleanup = null;
      activeFindOpener = null;
      current = doc;
      noteEditor = null;
      changeDirty(false);
      syncSelection();
      const text = node('pre', doc.body || ui("暂无已保存的正文。"), 'area-reading-text');
      const actions = node('div', '', 'area-actions');
      const extras = node('div', '', 'reading-extra-actions');
      let nextOffset = doc.next;
      const more = button(ui("继续读取正文"), () => run(async () => {
        const part = await call(isLibrary && doc.kind === 'note' ? 'reference' : 'open', { id: doc.id, offset: nextOffset });
        if (part.version !== doc.version) throw new Error(ui("该资料已更新，请重新打开。"));
        text.append(document.createTextNode(part.body));
        paint();
        if (isLibrary && formattedMode && prose) renderMarkdownSafe(text.textContent || '', prose);
        nextOffset = part.next;
        more.hidden = !Number.isInteger(nextOffset);
      }));
      more.hidden = !Number.isInteger(nextOffset);
      actions.append(more);

      let historyPanel = null;
      if (isLibrary) {
        historyPanel = node('div', '', 'area-form library-history-panel');
        const historyOutput = node('div', '', 'library-history-output');
        async function checkSource(upload = {}) {
          const params = { id: doc.id, version: doc.version };
          const update = await call('source-check', { ...params, ...upload });
          historyOutput.replaceChildren(node('pre', update.previous + '\n→\n' + update.current, 'library-diff-pre'));
          if (update.changed) {
            historyOutput.append(button(ui('保存为新版本'), () => run(async () => {
              await call('source-apply', { ...params, ticket: update.ticket, confirmed: true });
              showReading(await call('reference', { id: doc.id }));
            }), 'primary'));
          }
        }
        if (doc.kind === 'webpage' && (!isLinuxHost || doc.sourceURL)) {
          historyPanel.append(button(ui('检查来源更新'), () => run(() => checkSource())));
        }
        const sourceTypes = { pdf: '.pdf', text: '.txt,.text,.rtf', markdown: '.md,.markdown,.mdx' };
        if (isLinuxHost) Object.assign(sourceTypes, {
          article: '.docx,.bib,.bibtex,.ris',
          book: '.epub',
          webpage: '.html,.htm,.mhtml,.mht',
          image: '.png,.jpg,.jpeg,.webp,.heic,.heif'
        });
        if (sourceTypes[doc.kind] && (!isLinuxHost || !doc.sourceURL)) {
          const picker = node('input'); picker.type = 'file';
          picker.accept = sourceTypes[doc.kind];
          picker.onchange = () => run(async () => {
            const file = picker.files[0]; picker.value = ''; if (!file) return;
            const data = await readFileAsBase64(file, ui);
            await checkSource({ name: file.name, data });
          });
          historyPanel.append(field(ui('检查来源更新'), picker));
        }
        historyPanel.append(button(ui('来源版本'), () => run(async () => {
          const result = await call('history', { id: doc.id });
          historyOutput.replaceChildren();
          for (const revision of result.items) {
            const row = node('div', '', 'library-revision-row');
            const params = { id: doc.id, version: result.version, revision: revision.id };
            const difference = node('pre', '', 'library-diff-pre');
            const revActions = node('div', '', 'area-actions');
            revActions.append(button(ui('比较'), () => run(async () => {
              const diff = await call('compare', params);
              difference.textContent = '+' + diff.added + ' / −' + diff.removed + '\n' + diff.previous + '\n→\n' + diff.current;
            })));
            if (revision.id !== result.version) {
              revActions.append(button(ui('恢复'), () => run(async () => {
                if (!window.confirm(ui('恢复这个资料版本？'))) return;
                await call('restore', { ...params, confirmed: true });
                showReading(await call('reference', { id: doc.id }));
              })));
            }
            row.append(node('time', new Date(revision.date).toLocaleString()), revActions, difference);
            historyOutput.append(row);
          }
        })), historyOutput);
      }
      if (isLibrary && doc.kind === 'note') {
        actions.append(button(ui("编辑笔记"), () => openDocument(doc.id, true), 'primary'));
      }
      function renderReadingInspector(doc, extras = {}) {
        if (!inspector) return;
        if (!doc || !doc.id) {
          renderEmptyInspector();
          return;
        }
        inspector.replaceChildren();
        const head = node('div', '', 'library-inspector-header');
        head.append(node('h3', ui("阅读工具")));
        const closeInspector = button('×', () => setInspectorOpen(false), 'icon-button');
        closeInspector.setAttribute('aria-label', ui("关闭详情栏"));
        head.append(closeInspector);
        inspector.append(head);

        // 1. Highlights & Notes (first <details> in .area-detail so .area-detail details textarea/select match!)
        const annCard = node('section', '', 'library-card');
        const annCount = Array.isArray(doc.annotations) ? doc.annotations.length : 0;
        annCard.append(node('h4', ui("高亮与批注") + (annCount ? ' (' + annCount + ')' : '')));
        if (extras.annotationSection) annCard.append(extras.annotationSection);
        if (extras.marksSection) annCard.append(extras.marksSection);
        inspector.append(annCard);

        // 2. Writing Citation
        if (extras.citationSection) {
          const writingCard = node('section', '', 'library-card');
          writingCard.append(node('h4', ui("写作联动")), extras.citationSection);
          inspector.append(writingCard);
        }

        // 3. Translation
        if (extras.translationSection) {
          const transCard = node('section', '', 'library-card');
          transCard.append(node('h4', ui("正文翻译")), extras.translationSection);
          inspector.append(transCard);
        }

        // 4. Audio Podcast & Transcript
        if (extras.audioSection && extras.audioSection.childElementCount) {
          const audioCard = node('section', '', 'library-card');
          audioCard.append(node('h4', ui("播客与音频")), extras.audioSection);
          inspector.append(audioCard);
        }
      }

      if (!isLibrary) {
        const read = button('', () => run(() => mark({ read: !doc.read })));
        const star = button('', () => run(() => mark({ starred: !doc.starred })));
        function labels() {
          read.textContent = doc.read ? ui("标为未读") : ui("标为已读");
          star.textContent = doc.starred ? ui("取消收藏") : ui("收藏");
          star.setAttribute('aria-pressed', String(doc.starred));
        }
        async function mark(changes) {
          try {
            Object.assign(doc, await call('state', { id: doc.id, ...changes }));
            if (offlineReader) void offlineReader.put('reading', doc);
            labels();
            await loadList(offset);
          } catch (error) {
            if (offlineReader && isOfflineError(error)) {
              await offlineReader.queueReadingState(doc.id, changes);
              Object.assign(doc, changes);
              labels();
              ctx.notice(ui("当前离线，已暂存阅读状态，恢复联网后自动同步。"));
              return;
            }
            throw error;
          }
        }
        activeReadingToggle = {
          toggleRead: () => run(() => mark({ read: !doc.read })),
          toggleStar: () => run(() => mark({ starred: !doc.starred }))
        };
        labels();
        const collect = button(ui("存入资料库"), () => run(() => importPreview({
          rssArticleID: doc.id, version: doc.version
        })), 'requires-library');
        actions.append(star);
        extras.append(read, collect);
        const safeOriginalHref = doc.original ? safeExternalURLString(doc.original) : null;
        if (safeOriginalHref) {
          const original = node('a', ui("打开原文")); original.href = safeOriginalHref;
          original.target = '_blank'; original.rel = 'noopener noreferrer';
          actions.append(original);
          const extract = button(ui("提取全文"), () => run(async () => {
            await call('extract', { id: doc.id, version: doc.version });
            showReading(await call('open', { id: doc.id }));
          }));
          (doc.sourceKind === 'summary' ? actions : extras).append(extract);
        }
        extras.id = 'reading-extra-actions';
        actions.append(disclosureButton(ui("阅读菜单"), 'reading-action-toggle', extras), extras);
      } else {
        activeReadingToggle = null;
      }

      const marks = node('section', '', 'library-annotations-list');
      const key = 'annotation.' + doc.id;
      const draft = ctx.read(key);
      let selection = draft?.version === doc.version ? draft.selection : null;
      function stashAnnotation() {
        ctx.save(key, selection || note.value || markTags.value
          ? { version: doc.version, selection, note: note.value, color: color.value, tags: markTags.value } : null);
      }
      let prose = null;
      let formattedMode = isLibrary && doc.kind !== 'image';

      const annotation = node('details');
      const summary = node('summary', isLibrary ? ui("标注选段") : ui("高亮与批注"));
      const quote = node('blockquote', '', 'library-quote-preview');
      const note = node('textarea'); note.rows = 2;
      const color = node('select');
      const markTags = node('input');
      const taggedHighlights = isLinuxHost && !isLibrary;
      for (const [id, label] of Object.entries({ amber: ui("琥珀黄"), emerald: ui("翡翠绿"), sapphire: ui("晴空蓝"), coral: ui("珊瑚粉"), violet: ui("紫色") })) {
        color.append(new Option(label, id));
      }

      const citation = node('details');
      const targets = node('select');
      const citeQuotePreview = node('p', '', 'library-cite-preview muted');
      async function loadCitationTargets() {
        const previousTarget = targets.value;
        const data = await ctx.api('list');
        targets.replaceChildren();
        for (const item of data.drafts) {
          const option = new Option(item.title || ui("无标题文章"), item.id);
          option.dataset.version = item.version;
          targets.append(option);
        }
        if ([...targets.options].some(o => o.value === previousTarget)) targets.value = previousTarget;
      }

      const nearby = node('div', '', 'library-selection-bar');
      if (isLibrary) {
        const quickHighlight = button(ui("高亮"), () => {
          capture();
          nearby.classList.remove('at-selection');
          if (!selection) return ctx.notice(ui("请先在正文中选取文字。"));
          run(async () => {
            await call('annotation', { id: doc.id, version: doc.version, ...selection, note: '' });
            ctx.save(key, null);
            showReading(await call(doc.kind === 'note' ? 'reference' : 'open', { id: doc.id }));
            ctx.notice(ui("已高亮选段。"));
          });
        });
        nearby.append(quickHighlight);
      } else {
        const swatches = node('div', '', 'reading-color-swatches');
        for (const [swatchID, swatchLabel] of [
          ['amber', ui("琥珀黄")],
          ['emerald', ui("翡翠绿")],
          ['sapphire', ui("晴空蓝")],
          ['coral', ui("珊瑚粉")],
          ['violet', ui("紫色")]
        ]) {
          const dotBtn = button('', () => {
            capture();
            nearby.classList.remove('at-selection');
            if (!selection) return ctx.notice(ui("请先在正文中选取文字。"));
            run(async () => {
              await call('annotation', { id: doc.id, version: doc.version, ...selection, note: '', color: swatchID });
              ctx.save(key, null);
              showReading(await call('open', { id: doc.id }));
              ctx.notice(ui("已高亮选段。"));
            });
          }, 'reading-color-swatch');
          dotBtn.dataset.color = swatchID;
          dotBtn.title = swatchLabel;
          dotBtn.setAttribute('aria-label', swatchLabel);
          swatches.append(dotBtn);
        }
        nearby.append(swatches);
      }
      const quickAnnotate = button(ui("批注选段"), () => {
        nearby.classList.remove('at-selection');
        setInspectorOpen(true);
        annotation.open = true;
        quote.textContent = selection?.quote || ui("在上方正文中选取文字。");
        note.focus();
      });
      const quickCite = button(ui("引用到文章"), () => {
        nearby.classList.remove('at-selection');
        setInspectorOpen(true);
        citation.open = true;
        citeQuotePreview.textContent = selection?.quote ? '“' + selection.quote.slice(0, 120) + '”' : '';
        run(loadCitationTargets);
      });
      const quickCopy = button(ui("复制引用"), () => {
        capture();
        nearby.classList.remove('at-selection');
        if (!selection?.quote) return;
        const citeText = '> ' + selection.quote.replace(/\n/g, '\n> ') + '\n>\n> — ' + (doc.title || ui("无标题"));
        navigator.clipboard?.writeText(citeText).then(
          () => ctx.notice(ui("已复制引用格式。")),
          () => ctx.notice(ui("无法写入剪贴板。"))
        );
      });
      nearby.append(quickAnnotate, quickCite, quickCopy);
      nearby.addEventListener('pointerdown', event => {
        if (event.isPrimary && event.button === 0) event.preventDefault();
      });
      nearby.hidden = !selection;

      function capture() {
        const active = window.getSelection();
        if (!active?.rangeCount || active.isCollapsed) { nearby.classList.remove('at-selection'); return; }
        const range = active.getRangeAt(0);
        const inProse = Boolean(prose && prose.contains(range.startContainer) && prose.contains(range.endContainer));
        const inText = text.contains(range.startContainer) && text.contains(range.endContainer);
        if (!inProse && !inText) {
          nearby.classList.remove('at-selection');
          return;
        }
        const container = inProse ? prose : text;
        const prefix = range.cloneRange();
        prefix.selectNodeContents(container);
        prefix.setEnd(range.startContainer, range.startOffset);
        const quoteText = range.toString();
        if (!quoteText.trim()) { nearby.classList.remove('at-selection'); return; }
        let start = prefix.toString().length;
        if (container !== text) {
          const rawText = text.textContent || '';
          const matchAt = rawText.indexOf(quoteText, Math.max(0, start - 64));
          start = matchAt >= 0 ? matchAt : Math.max(0, rawText.indexOf(quoteText));
        }
        selection = { start, quote: quoteText };
        stashAnnotation();
        if (annotation.open) quote.textContent = selection.quote;
        if (citation.open) citeQuotePreview.textContent = '“' + selection.quote.slice(0, 120) + '”';
        nearby.hidden = false;
        const bounds = range.getBoundingClientRect();
        const isCoarseTouch = typeof matchMedia === 'function' && matchMedia('(pointer: coarse)').matches;
        if (isCoarseTouch) {
          nearby.classList.add('at-selection', 'is-touch-docked');
          nearby.style.left = '';
          nearby.style.top = '';
        } else if (bounds.height && bounds.bottom > 0 && bounds.top < innerHeight) {
          nearby.classList.remove('is-touch-docked');
          nearby.classList.add('at-selection');
          const barWidth = isLibrary ? 280 : 340;
          nearby.style.left = Math.max(8, Math.min(innerWidth - barWidth, bounds.left)) + 'px';
          nearby.style.top = Math.min(innerHeight - 52, Math.max(4, bounds.bottom + 6)) + 'px';
        }
      }
      text.tabIndex = 0;
      text.onpointerup = text.onkeyup = text.oncontextmenu = capture;
      text.addEventListener('blur', event => {
        if (!nearby.contains(event.relatedTarget)) nearby.classList.remove('at-selection');
      });
      summary.onpointerdown = capture;
      activeSelection = { element: text, capture };
      annotation.ontoggle = () => { if (annotation.open) { capture(); quote.textContent = selection?.quote || ui("在上方正文中选取文字。"); } };

      note.value = draft?.note || '';
      markTags.value = draft?.tags || '';
      if (draft?.color) color.value = draft.color;
      if (draft) {
        annotation.open = true;
        quote.textContent = selection?.quote || ui("原文已变化，请重新选择。");
        setInspectorOpen(true);
      }
      note.oninput = markTags.oninput = color.onchange = stashAnnotation;
      annotation.append(summary, quote, field(ui("批注"), note));
      if (!isLibrary) annotation.append(field(ui("高亮颜色"), color));
      if (taggedHighlights) annotation.append(field(ui("标签"), markTags));
      annotation.append(button(ui("保存选段标注"), () => {
        capture();
        if (!selection) return ctx.notice(ui("请先在正文中选取文字。"));
        run(async () => {
          await call('annotation', { id: doc.id, version: doc.version, ...selection, note: note.value, color: color.value,
            ...(taggedHighlights ? { tags: normalizeTags(markTags.value) } : {}) });
          const route = isLibrary && doc.kind === 'note' ? 'reference' : 'open';
          ctx.save(key, null);
          showReading(await call(route, { id: doc.id }));
          ctx.notice(ui("标注已保存到 Mac。"));
        });
      }, 'primary'));

      const citeButton = button(ui("插入并保存摘录"), () => run(async () => {
        capture();
        const target = targets.selectedOptions[0];
        if (!selection || !target?.value) throw Error(ui("请选择正文片段和目标文章。"));
        if (ctx.hasEdits(target.value)) throw Error(ui("目标文章有浏览器草稿，请先保存。"));
        const result = await call('cite', {
          id: doc.id, version: doc.version, ...selection, note: '',
          target: target.value, targetVersion: target.dataset.version
        });
        showReading(await call(isLibrary && doc.kind === 'note' ? 'reference' : 'open', { id: doc.id }));
        ctx.notice(result.backlink === false ? ui("摘录已保存，反向引用写入失败。") : ui("摘录已保存到目标文章。"));
      }), 'primary');
      citation.append(node('summary', ui("引用到文章")), citeQuotePreview, field(ui("目标文章"), targets), citeButton);
      citation.ontoggle = () => {
        if (citation.open) {
          if (selection?.quote) citeQuotePreview.textContent = '“' + selection.quote.slice(0, 120) + '”';
          run(loadCitationTargets);
        }
      };

      function paint() {
        const source = text.textContent;
        const ranges = [];
        marks.replaceChildren();
        const listData = doc.annotations || [];
        if (!listData.length) {
          marks.append(node('p', ui("选中正文任意文字即可快速高亮或添加批注。"), 'muted'));
        }
        for (const item of listData) {
          const entry = node('article', '', 'library-annotation-card');
          if (item.color) entry.dataset.color = item.color;
          entry.append(node('blockquote', item.quote, 'library-annotation-quote'));
          if (item.note) entry.append(node('p', item.note, 'library-annotation-note'));
          if (taggedHighlights && item.tags?.length) entry.append(node('small', item.tags.join(' · ')));
          if (item.id) {
            const edit = node('details'), input = node('textarea'); input.value = item.note;
            input.rows = 2;
            const editColor = color.cloneNode(true);
            editColor.value = item.color || 'amber';
            const editTags = node('input');
            editTags.value = (item.tags || []).join(', ');
            const change = remove => run(async () => {
              if (remove && !window.confirm(ui("删除这条标注？"))) return;
              await call(remove ? 'annotation-remove' : 'annotation-edit', {
                id: doc.id, version: doc.version,
                mark: item.id, previous: item.note, note: input.value,
                ...(taggedHighlights && !remove ? { color: editColor.value, tags: normalizeTags(editTags.value) } : {})
              });
              showReading(await call(isLibrary && doc.kind === 'note' ? 'reference' : 'open', { id: doc.id }));
            });
            const editBtns = node('div', '', 'area-actions');
            editBtns.append(button(ui("保存修改"), () => change(false), 'primary'), button(ui("删除标注"), () => change(true)));
            edit.append(node('summary', ui("编辑标注")), field(ui("批注"), input));
            if (taggedHighlights) edit.append(field(ui("高亮颜色"), editColor), field(ui("标签"), editTags));
            edit.append(editBtns);
            entry.append(edit);
          }
          marks.append(entry);
          const position = /^UTF-16 (\d+)\+/.exec(item.locator || '');
          const start = position && item.version === doc.version ? Number(position[1]) :
            (!isLibrary && !item.version && source.indexOf(item.quote) === source.lastIndexOf(item.quote) ? source.indexOf(item.quote) : -1);
          if (item.quote && start >= 0 && source.slice(start, start + item.quote.length) === item.quote) {
            ranges.push({ start, end: start + item.quote.length, color: item.color || 'amber' });
          }
        }
        let cursor = 0; const parts = [];
        for (const r of ranges.sort((a, b) => a.start - b.start)) {
          if (r.start < cursor) continue;
          const mark = node('mark', source.slice(r.start, r.end)); mark.dataset.color = r.color;
          parts.push(document.createTextNode(source.slice(cursor, r.start)), mark); cursor = r.end;
        }
        parts.push(document.createTextNode(source.slice(cursor))); text.replaceChildren(...parts);
      }
      paint();

      const presentation = node('section');
      const metaHeader = node('div', '', 'reader-meta');
      let findBar = null;
      let imageStage = null;

      if (isLibrary) {
        if (doc.kindName) metaHeader.append(node('span', libraryKindName(doc), 'library-kind-chip'));
        if (doc.folderPath) metaHeader.append(node('span', doc.folderPath, 'library-folder-chip'));
        if (doc.corpusRole) {
          const roleChip = node('span', roleLabel(doc.corpusRole), 'library-role-pill');
          roleChip.dataset.role = doc.corpusRole;
          metaHeader.append(roleChip);
        }
        const safeSourceHref = doc.sourceURL ? safeExternalURLString(doc.sourceURL) : null;
        if (safeSourceHref) {
          const link = node('a', ui("打开原文"));
          link.href = safeSourceHref;
          link.target = '_blank';
          link.rel = 'noopener noreferrer';
          metaHeader.append(link);
        }

        if (doc.kind === 'image' && doc.imageDataURL) {
          imageStage = node('section', '', 'library-image-stage');
          let zoom = 100;
          const zoomLabel = node('span', '100%', 'library-zoom-value');
          const img = node('img', '', 'library-image-preview');
          img.src = doc.imageDataURL;
          img.alt = doc.title || ui("图片");
          const applyZoom = nextZoom => {
            zoom = nextZoom;
            if (zoom === 0) {
              img.style.width = '';
              img.style.maxWidth = '100%';
              zoomLabel.textContent = ui("适应");
            } else {
              img.style.maxWidth = 'none';
              img.style.width = zoom + '%';
              zoomLabel.textContent = zoom + '%';
            }
          };
          const zoomControls = node('div', '', 'library-image-controls');
          zoomControls.append(
            button('−', () => applyZoom(Math.max(25, (zoom || 100) - 25))),
            zoomLabel,
            button('+', () => applyZoom(Math.min(300, (zoom || 100) + 25))),
            button(ui("适应"), () => applyZoom(0))
          );
          const canvas = node('div', '', 'library-image-canvas');
          canvas.append(img);
          imageStage.append(zoomControls, canvas);
        }

        prose = node('div', '', 'prose reader-prose library-prose');
        prose.tabIndex = 0;
        prose.onpointerup = prose.onkeyup = prose.oncontextmenu = capture;
        prose.addEventListener('blur', event => {
          if (!nearby.contains(event.relatedTarget)) nearby.classList.remove('at-selection');
        });
        renderMarkdownSafe(doc.body || ui("暂无已保存的正文。"), prose);
      } else {
        if (doc.feedTitle) metaHeader.append(node('span', doc.feedTitle, 'reader-feed library-kind-chip'));
        if (doc.date) {
          const parsed = Date.parse(doc.date);
          const time = node('time', Number.isFinite(parsed)
            ? new Date(parsed).toLocaleString(document.documentElement.lang) : doc.date, 'reader-date');
          time.dateTime = doc.date;
          metaHeader.append(time);
        }
        if (doc.original) {
          try {
            const url = new URL(doc.original);
            if (['http:', 'https:'].includes(url.protocol) && !url.username && !url.password) {
              metaHeader.append(node('span', url.hostname, 'reader-domain'));
            }
          } catch {}
        }
        metaHeader.append(node('span', { cached: ui("缓存全文"), summary: ui("订阅摘要"), feed: ui("订阅正文") }[doc.sourceKind] || ui("订阅正文"), 'library-folder-chip'));
        const rawMarkup = doc.markup || doc.content || '';
        prose = node('div', '', 'prose reader-prose library-prose');
        prose.tabIndex = 0;
        prose.onpointerup = prose.onkeyup = prose.oncontextmenu = capture;
        prose.addEventListener('blur', event => {
          if (!nearby.contains(event.relatedTarget)) nearby.classList.remove('at-selection');
        });
        const showRSSImages = isLinuxHost && (() => {
          try { return localStorage.getItem('repopress.reading.showImages') !== '0'; } catch { return true; }
        })();
        if (rawMarkup && window.RepoPressWriting?.safePreview) {
          const imageHydrators = [];
          prose.append(window.RepoPressWriting.safePreview(
            rawMarkup,
            img => {
              const alt = img.getAttribute('alt') || '';
              const rawSrc = img.getAttribute('src') || '';
              const safeSrc = safeExternalURLString(rawSrc, doc.original);
              if (!showRSSImages || !safeSrc) return node('span', alt);
              const holder = node('span', alt ? '〔' + alt + '〕' : ui('加载图片中…'), 'rss-image-holder');
              imageHydrators.push(async () => {
                try {
                  const res = await call('image', { url: safeSrc });
                  if (!holder.isConnected || !res?.image || !res?.mimeType) return;
                  const imgEl = node('img', '', 'rss-proxied-image');
                  imgEl.src = 'data:' + res.mimeType + ';base64,' + res.image;
                  imgEl.alt = alt;
                  imgEl.loading = 'lazy';
                  holder.replaceChildren(imgEl);
                } catch {
                  if (holder.isConnected) holder.textContent = alt ? '〔' + alt + '〕' : '';
                }
              });
              return holder;
            },
            source => safeExternalLink(source, doc.original || 'https://preview.invalid'),
            false,
            false
          ));
          for (const task of imageHydrators.slice(0, 24)) void task();
        } else {
          const paragraphs = String(doc.body || ui("暂无已保存的正文。")).split(/\n{2,}/);
          for (const para of paragraphs) {
            if (para.trim()) prose.append(node('p', para));
          }
        }
      }

      const syncReadingMode = () => {
        prose.hidden = !formattedMode;
        text.hidden = formattedMode;
      };
      syncReadingMode();

      // Shared In-Page Find Bar (⌘F) for both Library & Reading
      findBar = node('div', '', 'library-find-bar');
      findBar.hidden = true;
      const findInput = node('input');
      findInput.type = 'search';
      findInput.placeholder = ui("在正文内查找…");
      findInput.setAttribute('aria-label', ui("页内查找"));
      const findCount = node('span', '', 'library-find-count muted');
      let findHits = [];
      let findIndex = -1;
      const focusFindHit = nextIndex => {
        if (!findHits.length) return;
        for (const h of findHits) h.classList.remove('is-current');
        findIndex = (nextIndex + findHits.length) % findHits.length;
        const active = findHits[findIndex];
        active.classList.add('is-current');
        active.scrollIntoView({ block: 'center', behavior: 'smooth' });
        findCount.textContent = (findIndex + 1) + ' / ' + findHits.length;
      };
      const runFind = () => {
        clearFindHighlights(prose);
        clearFindHighlights(text);
        const container = formattedMode ? prose : text;
        const term = findInput.value.trim();
        findHits = term ? applyFindHighlights(container, term) : [];
        findIndex = -1;
        if (!term) {
          findCount.textContent = '';
        } else if (!findHits.length) {
          findCount.textContent = ui("无匹配");
        } else {
          focusFindHit(0);
        }
      };
      const closeFind = () => {
        clearFindHighlights(prose);
        clearFindHighlights(text);
        findHits = [];
        findIndex = -1;
        findCount.textContent = '';
        findBar.hidden = true;
      };
      findInput.addEventListener('input', runFind);
      findInput.addEventListener('keydown', event => {
        if (event.key === 'Enter') {
          event.preventDefault();
          focusFindHit(event.shiftKey ? findIndex - 1 : findIndex + 1);
        } else if (event.key === 'Escape') {
          event.preventDefault();
          closeFind();
        }
      });
      findBar.append(
        findInput,
        findCount,
        button(ui("上一处"), () => focusFindHit(findIndex - 1)),
        button(ui("下一处"), () => focusFindHit(findIndex + 1)),
        button(ui("关闭"), closeFind)
      );
      activeFindCleanup = closeFind;
      activeFindOpener = () => {
        findBar.hidden = false;
        findInput.focus();
        findInput.select();
        if (findInput.value.trim()) runFind();
      };

      const ensureFormattedMode = () => {
        if (formattedMode) return;
        closeFind();
        formattedMode = true;
        if (isLibrary) renderMarkdownSafe(text.textContent || doc.body || '', prose);
        syncReadingMode();
        toggleMode.textContent = ui("纯文本");
        toggleMode.setAttribute('aria-pressed', 'true');
        nearby.classList.remove('at-selection');
      };
      const toggleMode = button(formattedMode ? ui("纯文本") : ui("排版阅读"), () => {
        closeFind();
        formattedMode = !formattedMode;
        if (isLibrary && formattedMode) renderMarkdownSafe(text.textContent || doc.body || '', prose);
        syncReadingMode();
        toggleMode.textContent = formattedMode ? ui("纯文本") : ui("排版阅读");
        toggleMode.setAttribute('aria-pressed', String(formattedMode));
        if (formattedMode) nearby.classList.remove('at-selection');
      });
      toggleMode.setAttribute('aria-pressed', String(formattedMode));
      const findTriggerBtn = button(ui("页内查找"), () => activeFindOpener?.());
      const typographyControl = buildReaderTypographyControl(readerMain);
      const tocControl = buildReaderTOCControl(prose, ensureFormattedMode);
      const docInspectorBtn = button(ui("详情栏"), () => setInspectorOpen(!ctx.root.classList.contains('inspector-open')), 'library-doc-inspector-toggle');
      docInspectorBtn.setAttribute('aria-pressed', String(ctx.root.classList.contains('inspector-open')));
      if (isLibrary) {
        actions.append(
          docInspectorBtn,
          toggleMode,
          ...(tocControl ? [tocControl] : []),
          typographyControl,
          findTriggerBtn,
          button(ui("移到回收站"), () => run(() => moveToTrash([doc.id])))
        );
      } else {
        actions.append(docInspectorBtn);
        const ttsSupported = typeof window.speechSynthesis !== 'undefined';
        const ttsBtn = ttsSupported ? button(ui("语音朗读"), () => {
          if (window.speechSynthesis.speaking) {
            window.speechSynthesis.cancel();
            ttsBtn.textContent = ui("语音朗读");
            return;
          }
          const utter = new SpeechSynthesisUtterance((doc.title ? doc.title + '。' : '') + (doc.body || '').slice(0, 12_000));
          utter.onend = utter.onerror = () => { ttsBtn.textContent = ui("语音朗读"); };
          ttsBtn.textContent = ui("停止朗读");
          window.speechSynthesis.speak(utter);
        }) : null;
        const imgToggleBtn = isLinuxHost ? button(
          (localStorage.getItem('repopress.reading.showImages') !== '0') ? ui("隐藏图片") : ui("显示图片"),
          () => {
            const currentlyOn = localStorage.getItem('repopress.reading.showImages') !== '0';
            try { localStorage.setItem('repopress.reading.showImages', currentlyOn ? '0' : '1'); } catch {}
            showReading(doc);
          }
        ) : null;
        const revertFullBtn = isLinuxHost && doc.canRevertFullText ? button(ui("切回摘要"), () => run(async () => {
          await call('revert-fulltext', { id: doc.id });
          showReading(await call('open', { id: doc.id }));
          ctx.notice(ui("已切回订阅摘要。"));
        })) : null;
        extras.append(
          toggleMode,
          ...(tocControl ? [tocControl] : []),
          typographyControl,
          findTriggerBtn,
          ...(imgToggleBtn ? [imgToggleBtn] : []),
          ...(ttsBtn ? [ttsBtn] : []),
          ...(revertFullBtn ? [revertFullBtn] : [])
        );
      }

      for (const url of doc.audio || []) {
        const audioURL = safeExternalURLString(url);
        if (!audioURL?.startsWith('https://')) continue;
        const direct = node('a', ui("打开播客音频链接"));
        direct.href = audioURL;
        direct.target = '_blank';
        direct.rel = 'noopener noreferrer';
        const enqueue = button(ui('加入待播队列'), () => enqueueAudio(doc.title, url, ui, {
          feedTitle: doc.feedTitle || '',
          startAt: doc.audioPosition || 0,
          onTimeSave: isLinuxHost ? sec => { void call('progress', { id: doc.id, audioPosition: sec }).catch(() => {}); } : null
        }));
        presentation.append(enqueue, direct);
      }
      if (doc.audio?.length && !isLinuxHost) {
        const transcript = node('pre', '', 'library-diff-pre');
        presentation.append(button(ui('在 Mac 选择音频生成时间戳文稿'), () => run(async () => {
          const result = await call('transcript', { id: doc.id, confirmed: true });
          transcript.textContent = result.markdown;
        })), transcript);
      }

      if (!isLibrary && doc.audio?.length && doc.transcriptionAvailable) {
        const picker = node('input'); picker.type = 'file'; picker.accept = '.wav,.mp3,.m4a,.ogg,.flac';
        const output = node('pre', '', 'library-diff-pre');
        const directBtn = button(ui('直接转写播客音频'), () => run(async () => {
          if (!window.confirm(ui('由 NAS 下载并本地转写当前播客音频？'))) return;
          output.textContent = (await call('transcript', { id: doc.id, audioURL: doc.audio[0], confirmed: true })).markdown;
        }));
        picker.onchange = () => run(async () => {
          const file = picker.files[0]; picker.value = ''; if (!file) return;
          const data = await readFileAsBase64(file, ui);
          output.textContent = (await call('transcript', { id: doc.id, data, confirmed: true })).markdown;
        });
        presentation.append(directBtn, field(ui('上传本地音频转写（WAV/MP3/M4A，最多 6 MiB）'), picker), output);
      }
      if (!isLibrary && isLinuxHost && doc.aiTranslationAvailable) {
        const summaryBox = node('div', '', 'area-form');
        const renderSummary = s => {
          summaryBox.replaceChildren();
          if (!s) return;
          if (s.thesis) summaryBox.append(node('p', s.thesis));
          if (Array.isArray(s.bullets) && s.bullets.length) {
            const ul = node('ul');
            for (const b of s.bullets) ul.append(node('li', b));
            summaryBox.append(ul);
          }
          if (Array.isArray(s.tags) && s.tags.length) summaryBox.append(node('p', s.tags.join(' · '), 'muted'));
        };
        renderSummary(doc.aiSummary);
        presentation.append(button(ui('AI 文章摘要'), () => run(async () => {
          if (!window.confirm(ui('将这篇文章发送给 AI 生成结构化摘要？'))) return;
          const res = await call('summary', { id: doc.id, confirmed: true });
          doc.aiSummary = res;
          renderSummary(res);
        })), summaryBox);
      }
      const translation = node('section', '', 'area-form');
      if (!isLibrary && (!isLinuxHost || doc.aiTranslationAvailable || doc.localTranslationAvailable)) {
        const language = node('select'); language.setAttribute('aria-label', ui("翻译目标语言"));
        for (const [id, label] of Object.entries({ 'zh-Hans': ui("简体中文"), 'zh-Hant': ui("繁体中文"), en: ui("英语"), ja: ui("日语"), ko: ui("韩语"), fr: ui("法语"), de: ui("德语"), es: ui("西班牙语") })) language.append(new Option(label, id));
        const engine = node('select'); engine.setAttribute('aria-label', ui("翻译引擎"));
        if (!isLinuxHost) engine.add(new Option(ui("Apple 本机翻译"), 'apple'));
        if (doc.localTranslationAvailable) engine.add(new Option(ui('NAS 本地翻译'),'local'));
        if (!isLinuxHost || doc.aiTranslationAvailable) engine.add(new Option(ui("Mac 配置的 AI 翻译"), 'ai'));
        let trOffset = 0;
        const translated = node('pre', '', 'library-diff-pre');
        translated.hidden = true;
        const translate = button(ui("翻译正文"), () => run(async () => {
          const ai = engine.value === 'ai';
          if (ai && !window.confirm(ui("将这篇文章发给 Mac 配置的 AI 翻译服务？"))) return;
          const result = await call('translate', { id: doc.id, version: doc.version, target: language.value, engine: engine.value, confirmed: ai, offset: trOffset });
          if (result.truncated) ctx.notice(ui("本次 AI 翻译只覆盖了文章的一部分。"));
          translated.hidden = false;
          translated.append(document.createTextNode(result.text)); trOffset = result.next;
          translate.disabled = !Number.isInteger(trOffset);
          translate.textContent = translate.disabled ? ui("已翻译") : ui("继续翻译");
        }), 'primary');
        engine.onchange = language.onchange = () => { translated.replaceChildren(); translated.hidden = true; trOffset = 0; translate.disabled = false; translate.textContent = ui("翻译正文"); };
        translation.append(engine, language, translate, translated);
      }

      const docHeader = node('header', '', 'library-doc-header');
      const titleRow = node('div', '', 'library-doc-title-row');
      titleRow.append(node('h2', doc.title || ui("无标题")));
      if (metaHeader.childElementCount) titleRow.append(metaHeader);
      docHeader.append(titleRow, actions);
      const stickyTop = node('div', '', 'library-reader-sticky-top');
      stickyTop.append(docHeader);
      if (findBar) stickyTop.append(findBar);
      const progressTrack = node('div', '', 'reader-progress-track');
      const progressFill = node('div', '', 'reader-progress-fill');
      progressTrack.append(progressFill);
      stickyTop.append(progressTrack);
      const canvas = node('div', '', 'library-reading-canvas');
      if (isLibrary) {
        if (imageStage) {
          canvas.append(imageStage);
          if (doc.body && doc.body.trim()) {
            const ocrDetails = node('details', '', 'library-ocr-block');
            ocrDetails.open = true;
            ocrDetails.append(node('summary', ui("识别文本")), prose, text);
            canvas.append(ocrDetails);
          } else {
            canvas.append(prose, text);
          }
        } else {
          canvas.append(prose, text);
        }
        if (presentation.childElementCount) canvas.append(presentation);
        readerMain.replaceChildren(stickyTop, canvas, nearby);
        renderInspector(doc, {
          citationSection: citation,
          annotationSection: annotation,
          marksSection: marks,
          historySection: historyPanel
        });
      } else {
        canvas.append(prose, text);
        const curIdx = currentItemsCache.findIndex(item => item.id === doc.id);
        const prevItem = curIdx > 0 ? currentItemsCache[curIdx - 1] : null;
        const nextItem = curIdx >= 0 && curIdx + 1 < currentItemsCache.length ? currentItemsCache[curIdx + 1] : null;
        const readerFooter = node('nav', '', 'reading-article-footer area-actions');
        readerFooter.setAttribute('aria-label', ui("文章切换"));
        const prevArticleBtn = button('‹ ' + ui("上一篇"), () => { if (prevItem) void openDocument(prevItem.id); });
        prevArticleBtn.disabled = !prevItem;
        const nextArticleBtn = button(ui("下一篇") + ' ›', () => { if (nextItem) void openDocument(nextItem.id); });
        nextArticleBtn.disabled = !nextItem;
        const footerReadBtn = button(doc.read ? ui("标为未读") : ui("标为已读"), () => run(async () => {
          await call('state', { id: doc.id, read: !doc.read });
          await loadList(offset);
          showReading(await call('open', { id: doc.id }));
        }));
        const footerStarBtn = button(doc.starred ? ui("取消收藏") : ui("收藏"), () => run(async () => {
          await call('state', { id: doc.id, starred: !doc.starred });
          await loadList(offset);
          showReading(await call('open', { id: doc.id }));
        }));
        readerFooter.append(prevArticleBtn, footerReadBtn, footerStarBtn, nextArticleBtn);
        canvas.append(readerFooter);
        readerMain.replaceChildren(stickyTop, canvas, nearby);
        renderReadingInspector(doc, {
          annotationSection: annotation,
          marksSection: marks,
          citationSection: citation,
          translationSection: translation.childElementCount ? translation : null,
          audioSection: presentation
        });
      }

      // Reading progress bar & scroll position memory (supports both pane scroll >=960px and window scroll <=959px)
      const progressStorageKey = 'repopress.reader.progress.' + area + '.' + doc.id;
      let progressSaveTimer = 0;
      const getScrollMetrics = () => {
        const paneMax = readerMain.scrollHeight - readerMain.clientHeight;
        if (paneMax > 16) {
          return { mode: 'pane', pos: readerMain.scrollTop, max: paneMax };
        }
        const docEl = document.scrollingElement || document.documentElement;
        const winMax = docEl.scrollHeight - window.innerHeight;
        if (winMax > 16) {
          return { mode: 'window', pos: window.scrollY || docEl.scrollTop || 0, max: winMax };
        }
        return { mode: 'none', pos: 0, max: 0 };
      };
      const updateReadingProgress = () => {
        const metrics = getScrollMetrics();
        if (metrics.max <= 16) {
          progressFill.style.width = '0%';
          return;
        }
        const ratio = Math.max(0, Math.min(1, metrics.pos / metrics.max));
        progressFill.style.width = Math.round(ratio * 100) + '%';
        clearTimeout(progressSaveTimer);
        progressSaveTimer = setTimeout(() => {
          try { sessionStorage.setItem(progressStorageKey, ratio.toFixed(4)); } catch {}
          if (!isLibrary && isLinuxHost) {
            void call('progress', { id: doc.id, readProgress: ratio, autoMarkRead: ratio >= 0.995 }).catch(() => {});
          }
        }, 400);
      };
      readerMain.addEventListener('scroll', updateReadingProgress, { passive: true });
      window.addEventListener('scroll', updateReadingProgress, { passive: true });
      activeReaderScrollCleanup = () => {
        clearTimeout(progressSaveTimer);
        if (typeof window.speechSynthesis !== 'undefined' && window.speechSynthesis.speaking) {
          window.speechSynthesis.cancel();
        }
        readerMain.removeEventListener('scroll', updateReadingProgress);
        window.removeEventListener('scroll', updateReadingProgress);
      };
      requestAnimationFrame(() => {
        if (!readerMain.isConnected || current?.id !== doc.id) return;
        let savedRatio = !isLibrary && Number.isFinite(doc.readProgress) ? Number(doc.readProgress) : 0;
        try {
          const localRatio = Number(sessionStorage.getItem(progressStorageKey) || '0');
          if (localRatio > savedRatio) savedRatio = localRatio;
        } catch {}
        const metrics = getScrollMetrics();
        if (Number.isFinite(savedRatio) && savedRatio > 0.02 && savedRatio <= 1 && metrics.max > 16) {
          const targetY = Math.round(savedRatio * metrics.max);
          if (metrics.mode === 'pane') readerMain.scrollTop = targetY;
          else if (metrics.mode === 'window') window.scrollTo(0, targetY);
        } else {
          readerMain.scrollTop = 0;
          if (metrics.mode === 'window') window.scrollTo(0, 0);
        }
        updateReadingProgress();
      });
    }

    return run(async () => {
      if (isLibrary) await collectionOptions();
      const view = ctx.documentID ? { id: ctx.documentID, reference: true, detail: true } : ctx.read('view');
      if (view) {
        query = search.value = view.query || '';
        if (isLibrary) {
          if (view.mode) mode.value = view.mode;
          if (view.kind) kindFilter.value = view.kind;
          if (view.sort) sortOrder.value = view.sort;
          collection.value = view.collection || '';
          scope.value = view.scope || 'all';
          if (!scope.value) scope.value = 'all';
        } else {
          if (view.scope) scope.append(new Option(view.scope, view.scope, true, true));
          if (view.author) author.append(new Option(view.author, view.author, true, true));
          if (view.tag) tag.append(new Option(view.tag, view.tag, true, true));
          dateRange.value = view.dateRange || 'all';
        }
      }
      try {
        await loadList(view?.offset || 0);
      } catch (error) {
        if (isLibrary || !view?.scope || view.scope === 'all' || error.status !== 400) throw error;
        scope.replaceChildren();
        await loadList(0);
      }
      if (isLibrary && view?.trash && view.detail) return showTrash();
      if (isLibrary && view?.newNote && ctx.readCheckpoint(noteKey(null))) return showNewNote();
      if (!view?.id) return;
      const route = isLibrary && view.reference ? 'reference' : 'open';
      const doc = await call(route, { id: view.id });
      if (view.reference || !isLibrary || doc.kind !== 'note' || doc.editable === false) {
        while (Number.isInteger(doc.next) && doc.body.length < view.loaded) {
          const part = await call(route, { id: doc.id, offset: doc.next });
          if (part.version !== doc.version) break;
          doc.body += part.body; doc.next = part.next;
        }
        showReading(doc);
      } else showNote(doc);
      if (view.detail) ctx.showDetail();
    });
  }

  for (const area of ['library', 'reading']) {
    window.RepoPressAreas.register(area, ctx => reader(ctx, area));
  }
})();
