'use strict';

window.RepoPressWriting = (() => {
  const ui = key => {
    if (typeof window.ui === 'function') return window.ui(key);
    if (window.workbenchBridge && typeof window.workbenchBridge.ui === 'function') {
      return window.workbenchBridge.ui(key);
    }
    return key;
  };

  const mathMLNS = 'http://www.w3.org/1998/Math/MathML';
  const allowedImageMimes = new Set(['image/jpeg', 'image/png', 'image/webp', 'image/svg+xml']);
  const mathSkipTags = new Set(['PRE', 'CODE', 'KBD', 'SAMP', 'MATH', 'SCRIPT', 'STYLE', 'TEXTAREA']);
  const allowedMathTags = new Set('math semantics mrow mi mn mo ms mtext mspace mfrac msqrt mroot mstyle merror mpadded mphantom mfenced menclose msub msup msubsup munder mover munderover mmultiscripts mprescripts none mtable mtr mtd mlabeledtr annotation annotation-xml'.split(' '));
  const allowedMathAttrs = new Set('xmlns display mathvariant mathsize levels scriptlevel displaystyle fence separator stretchy symmetric maxsize minsize largeop movablelimits accent lspace rspace linethickness numalign denomalign bevelled subscriptshift superscriptshift accentunder align rowalign columnalign groupalign columnspan rowspan width height depth lquote rquote encoding notation title class role aria-label aria-hidden'.split(' '));
  const katexAllowedTags = new Set([...allowedMathTags, 'span']);
  const katexAllowedAttrs = allowedMathAttrs;

  function copySafeAttrs(src, dest, allowSet) {
    for (const attr of src.attributes) {
      const attrName = attr.name.toLowerCase();
      if (attrName === 'style' || attrName.startsWith('on')) continue;
      if (allowSet.has(attrName)) dest.setAttribute(attr.name, attr.value);
    }
  }

  function sanitizeKaTeXFragment(renderedHtml) {
    const tpl = document.createElement('template');
    tpl.innerHTML = renderedHtml;
    const output = document.createDocumentFragment();
    function cloneSafe(node, target, inMath, depth) {
      if (node.nodeType === Node.TEXT_NODE) {
        target.append(node.textContent);
        return;
      }
      if (node.nodeType !== Node.ELEMENT_NODE || depth > 120) return;
      const name = node.localName;
      if (!katexAllowedTags.has(name)) {
        for (const child of node.childNodes) cloneSafe(child, target, inMath, depth + 1);
        return;
      }
      const nextInMath = inMath || name === 'math';
      const el = nextInMath
        ? document.createElementNS(mathMLNS, name)
        : document.createElement(name);
      copySafeAttrs(node, el, katexAllowedAttrs);
      target.append(el);
      for (const child of node.childNodes) cloneSafe(child, el, nextInMath, depth + 1);
    }
    for (const child of tpl.content.childNodes) cloneSafe(child, output, false, 0);
    return output;
  }

  function renderMathNode(expr, displayMode) {
    try {
      const html = katex.renderToString(expr, { displayMode, output: 'mathml', throwOnError: false });
      const frag = sanitizeKaTeXFragment(html);
      if (displayMode && frag.firstElementChild) {
        frag.firstElementChild.classList.add('math-display');
      }
      return frag;
    } catch {
      const span = document.createElement('span');
      span.className = 'katex-error';
      span.textContent = displayMode ? '$$' + expr + '$$' : '$' + expr + '$';
      return span;
    }
  }

  function buildMathReplacementFragment(text) {
    const pattern = /(?<!\\)\$\$([\s\S]+?)(?<!\\)\$\$|(?<!\\)\$(?!\s)([^$\n]+?)(?<!\s)(?<!\\)\$(?!\d)/g;
    let lastIndex = 0;
    let matched = false;
    const frag = document.createDocumentFragment();
    let match;
    while ((match = pattern.exec(text)) !== null) {
      const displayExpr = match[1];
      const inlineExpr = match[2];
      const displayMode = displayExpr !== undefined;
      const expr = (displayMode ? displayExpr : inlineExpr).trim();
      if (!expr) continue;
      matched = true;
      if (match.index > lastIndex) {
        frag.append(document.createTextNode(text.slice(lastIndex, match.index)));
      }
      frag.append(renderMathNode(expr, displayMode));
      lastIndex = pattern.lastIndex;
    }
    if (!matched) return null;
    if (lastIndex < text.length) {
      frag.append(document.createTextNode(text.slice(lastIndex)));
    }
    return frag;
  }

  function hasMathSkipAncestor(node) {
    let cur = node.parentNode;
    while (cur && cur.nodeType === Node.ELEMENT_NODE) {
      const tag = cur.nodeName.toUpperCase();
      if (mathSkipTags.has(tag) || cur.classList?.contains('katex') || cur.classList?.contains('katex-error')) {
        return true;
      }
      cur = cur.parentNode;
    }
    return false;
  }

  let mathLoading;
  function loadMath() {
    if (mathLoading) return mathLoading;
    mathLoading = new Promise(resolve => {
      const script = document.createElement('script');
      script.src = '/katex.min.js';
      script.onload = script.onerror = () => {
        mathLoading = null;
        script.remove();
        resolve(typeof katex !== 'undefined' && typeof katex?.renderToString === 'function');
      };
      document.head.append(script);
    });
    return mathLoading;
  }

  function renderMathInFragment(root) {
    const text = root?.textContent;
    if (!text || text.indexOf('$') === text.lastIndexOf('$')) return;
    // A fragment is drained on insertion. Capture its actual nodes before
    // awaiting the local script so a later preview cannot be overwritten.
    const paragraphs = [...(root.querySelectorAll?.('p') || [])].filter(p => p.textContent.includes('$$'));
    const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
    const candidates = [];
    while (walker.nextNode()) {
      const node = walker.currentNode;
      if (node.textContent?.includes('$') && !hasMathSkipAncestor(node)) candidates.push(node);
    }
    if (!candidates.length) return;
    function render() {
      for (const p of paragraphs) {
        if (!p.parentNode || hasMathSkipAncestor(p)) continue;
        const nodes = [...p.childNodes];
        if (!nodes.every(n => n.nodeType === Node.TEXT_NODE || (n.nodeType === Node.ELEMENT_NODE && n.localName === 'br'))) {
          continue;
        }
        const combined = nodes.map(n => (n.nodeType === Node.TEXT_NODE ? n.textContent : '\n')).join('');
        if (!/(?<!\\)\$\$[\s\S]+?(?<!\\)\$\$/.test(combined)) continue;
        const replaced = buildMathReplacementFragment(combined);
        if (replaced) p.replaceChildren(replaced);
      }
      for (const node of candidates) {
        if (!node.parentNode) continue;
        const frag = buildMathReplacementFragment(node.textContent);
        if (frag) node.parentNode.replaceChild(frag, node);
      }
    }
    if (typeof katex !== 'undefined' && typeof katex?.renderToString === 'function') render();
    else return loadMath().then(loaded => { if (loaded) render(); });
  }

  function safePreview(html, image, link, includeSourceLines = false, allowDiagrams = true) {
    const output = window.RepoPressCore.fallbackSafePreview(html, image, link, {
      replace(node, target) {
        if (allowDiagrams && node.localName === 'code' && node.classList.contains('language-mermaid') &&
            node.textContent.length <= 16000) {
          const frame = document.createElement('iframe');
          frame.setAttribute('sandbox', 'allow-scripts');
          frame.title = 'Mermaid';
          frame.loading = 'lazy';
          frame.className = 'mermaid-diagram';
          frame.src = '/diagram.html#' + encodeURIComponent(node.textContent);
          target.append(frame);
          return true;
        }
        if (node.localName !== 'input' || node.getAttribute('type') !== 'checkbox' ||
            !node.hasAttribute('disabled') || !target.closest?.('li')) return false;
        const checkbox = document.createElement('input');
        checkbox.type = 'checkbox';
        checkbox.disabled = true;
        checkbox.checked = node.hasAttribute('checked');
        target.append(checkbox);
        return true;
      },
      decorate(node, next) {
        const name = node.localName;
        if (includeSourceLines && /^[1-9]\d{0,6}$/.test(node.dataset.sourceLine || '')) {
          next.dataset.sourceLine = node.dataset.sourceLine;
        }
        if (name === 'li' && /^fn-[A-Za-z0-9_-]{1,64}$/.test(node.id)) next.id = node.id;
        if (name === 'details') next.open = node.hasAttribute('open');
        if (name === 'ol' && /^\d{1,9}$/.test(node.getAttribute('start'))) next.start = Number(node.getAttribute('start'));
      }
    });
    renderMathInFragment(output);
    return output;
  }

  function isCursorInsideGFMTable(text, cursorPos) {
    return window.RepoPressCore.tableAtCursor(text, cursorPos) !== null;
  }

  function normalizeFormatKind(kind) {
    if (kind === 'ul') return 'bullet';
    if (kind === 'ol') return 'numbered';
    return kind;
  }

  function formatLines(rawKind, text, start, end) {
    const kind = normalizeFormatKind(rawKind);
    const from = start === 0 ? 0 : text.lastIndexOf('\n', start - 1) + 1;
    const last = end > start && text[end - 1] === '\n' ? end - 1 : end;
    const nextBreak = text.indexOf('\n', last);
    const to = nextBreak < 0 ? text.length : nextBreak;
    const heading = /^h[1-6]$/.test(kind);
    const prefixPattern = heading ? /^#{1,6}[ \t]+/ : kind === 'quote' ? /^>[ \t]?/ :
      /^(?:[-+*][ \t]+(?:\[[ xX]\][ \t]+)?|\d+[.)][ \t]+)/;
    const lines = text.slice(from, to).split('\n').map(line => {
      const indent = line.match(/^[ \t]*/)[0];
      const content = line.slice(indent.length);
      const prefix = content.match(prefixPattern)?.[0] || '';
      let style;
      let taskChecked = false;
      if (prefix) {
        if (heading) style = 'h' + prefix.trim().length;
        else if (kind === 'quote') style = 'quote';
        else if (prefix.includes('[')) {
          style = 'task';
          taskChecked = /\[[xX]\]/.test(prefix);
        } else style = /^\d/.test(prefix) ? 'numbered' : 'bullet';
      }
      return { indent, content, prefix, style, taskChecked };
    });

    if (kind === 'task') {
      const allTasks = lines.every(line => (!line.content && lines.length > 1) || line.style === 'task');
      const allChecked = allTasks && lines.every(line => (!line.content && lines.length > 1) || line.taskChecked);
      let cursor = start;
      const replacement = lines.map(line => {
        if (!line.content && lines.length > 1) return line.indent;
        const mark = allTasks ? (allChecked ? '- [ ] ' : '- [x] ') : '- [ ] ';
        if (start === end) {
          cursor = from + line.indent.length + mark.length +
            Math.max(0, start - from - line.indent.length - line.prefix.length);
        }
        return line.indent + mark + line.content.slice(line.prefix.length);
      }).join('\n');
      return {
        from, to, replacement,
        selectFrom: start === end ? cursor : from,
        selectTo: start === end ? cursor : from + replacement.length
      };
    }

    const remove = lines.every(line => (!line.content && lines.length > 1) || line.style === kind);
    let number = 0;
    let cursor = start;
    const replacement = lines.map(line => {
      if (!line.content && lines.length > 1) return line.indent;
      number++;
      let mark = '';
      if (!remove) {
        if (heading) mark = '#'.repeat(Number(kind[1])) + ' ';
        else if (kind === 'numbered') mark = number + '. ';
        else mark = kind === 'quote' ? '> ' : '- ';
      }
      // Leave the caret at the same character in the content when its prefix changes.
      if (start === end) cursor = from + line.indent.length + mark.length +
        Math.max(0, start - from - line.indent.length - line.prefix.length);
      return line.indent + mark + line.content.slice(line.prefix.length);
    }).join('\n');
    return { from, to, replacement, selectFrom: start === end ? cursor : from,
      selectTo: start === end ? cursor : from + replacement.length };
  }

  function formattedRange(rawKind, text, start, end) {
    return window.RepoPressCore.formattedRange(normalizeFormatKind(rawKind), text, start, end, ui, formatLines);
  }

  function extractHeadings(markdown) {
    return window.RepoPressCore.extractHeadings(markdown);
  }

  function detectCompletionTrigger(text, cursor) {
    if (typeof text !== 'string' || cursor < 0) return null;
    const lineStart = cursor === 0 ? 0 : text.lastIndexOf('\n', cursor - 1) + 1;
    const beforeCursor = text.slice(lineStart, cursor);
    const codeMatch = beforeCursor.match(/^```([^\s`]*)$/);
    if (codeMatch) {
      return { trigger: '```', query: codeMatch[1], start: lineStart, end: cursor };
    }
    const linkIdx = beforeCursor.lastIndexOf('[[');
    if (linkIdx >= 0 && !beforeCursor.slice(linkIdx + 2).includes(']]')) {
      return {
        trigger: '[[',
        query: beforeCursor.slice(linkIdx + 2),
        start: lineStart + linkIdx,
        end: cursor
      };
    }
    const slashMatch = beforeCursor.match(/(?:^|[\s>])(\/([^\s/]*))$/);
    if (slashMatch) {
      const triggerOffset = beforeCursor.lastIndexOf(slashMatch[1]);
      if (window.RepoPressEditor && !window.RepoPressEditor.slashStart(text, lineStart + triggerOffset)) return null;
      return {
        trigger: '/',
        query: slashMatch[2],
        start: lineStart + triggerOffset,
        end: cursor
      };
    }
    const assetIdx = beforeCursor.lastIndexOf('](');
    if (assetIdx >= 0 && !beforeCursor.slice(assetIdx + 2).includes(')')) {
      return {
        trigger: '](',
        query: beforeCursor.slice(assetIdx + 2),
        start: lineStart + assetIdx + 2,
        end: cursor
      };
    }
    const atMatch = beforeCursor.match(/(?:^|\s)(@([^\s@]*))$/);
    if (atMatch) {
      const triggerOffset = beforeCursor.lastIndexOf(atMatch[1]);
      return {
        trigger: '@',
        query: atMatch[2],
        start: lineStart + triggerOffset,
        end: cursor
      };
    }
    return null;
  }

  async function defaultCallAPI(route, payload = {}) {
    const bridge = window.workbenchBridge;
    if (bridge && typeof bridge.api === 'function') return bridge.api(route, payload);
    if (bridge && typeof bridge.call === 'function') {
      try {
        return await bridge.call(route, payload);
      } catch (error) {
        if (error?.status === 415 || error?.status === 404) {
          return bridge.call('/api/' + route, payload);
        }
        throw error;
      }
    }
    let token = null;
    try { token = sessionStorage.getItem('repopress.session'); } catch {}
    if (!token) throw new Error(ui("请重新配对这台设备。"));
    const headers = { 'Content-Type': 'application/json' };
    if (token !== 'remembered-device') headers.Authorization = 'Bearer ' + token;
    try {
      const device = localStorage.getItem('repopress.rememberedBrowser');
      if (device && (token === 'remembered-device')) {
        headers[location.protocol === 'http:' && !['localhost', '127.0.0.1', '[::1]'].includes(location.hostname) ? 'X-RepoPress-LAN-Device' : 'X-RepoPress-Device'] = device;
      }
    } catch {}
    const response = await fetch('/api/' + route.replace(/^\/?api\//, ''), {
      method: 'POST', headers, body: JSON.stringify(payload), cache: 'no-store',
      credentials: 'same-origin', redirect: 'error', referrerPolicy: 'no-referrer'
    });
    const result = await response.json();
    if (!response.ok) {
      const error = new Error(typeof result?.error === 'string' ? ui(result.error) : ui("Mac 无法完成这个操作。"));
      error.status = response.status;
      throw error;
    }
    return result;
  }

  function connect(options = {}) {
    const el = id => document.getElementById(id);
    const body = el('body');
    const dialog = el('outline-dialog');
    const api = options.api || defaultCallAPI;
    const articles = options.articles || (() => window.workbenchBridge?.getArticles?.() || []);
    const getDocument = options.getDocument || (() => {
      const draft = window.workbenchBridge?.getCurrentDraft?.() || window.workbenchBridge?.getDocument?.() || {};
      return {
        id: draft.id || '',
        version: draft.version || '',
        localDraft: Boolean(draft.localDraft),
        body: body ? body.value : ''
      };
    });
    const reveal = options.reveal || (node => { if (node) { node.hidden = false; node.scrollIntoView({ block: 'nearest' }); } });
    const refreshStatus = options.refreshStatus || (() => { window.workbenchBridge?.refreshStatus?.(); });

    const previewContainer = () => el('preview-panel') || (el('preview')?.tagName !== 'BUTTON' ? el('preview') : null);
    const previewContent = () => el('preview-content') || (el('preview')?.tagName !== 'BUTTON' ? el('preview') : null);
    const previewButton = () => el('previewBtn') || (el('preview')?.tagName === 'BUTTON' ? el('preview') : null);

    let live = false;
    let revision = 0;
    let renderedSource = null;
    let timer;
    let pending = false;
    let rendering = false;
    let outlineRequest = 0;

    // Bidirectional scroll sync state
    let scrollSyncLock = null;
    let scrollSyncTimer = 0;

    // Completion popover state
    let completionTimer = 0;
    let completionCandidates = [];
    let completionActiveIndex = 0;
    let completionTriggerState = null;

    function localPath(raw, base) {
      if (!raw || /^[a-z][a-z\d+.-]*:|^\/\/|\\/i.test(raw)) return null;
      try {
        const url = new URL(raw, new URL(base || '/', 'https://preview.invalid'));
        return url.origin === 'https://preview.invalid' ? decodeURIComponent(url.pathname) : null;
      } catch { return null; }
    }

    const previewImageCache = new Map();
    function readCachedPreviewImage(key) {
      if (!previewImageCache.has(key)) return null;
      const val = previewImageCache.get(key);
      previewImageCache.delete(key);
      previewImageCache.set(key, val);
      return val;
    }
    function writeCachedPreviewImage(key, val) {
      if (previewImageCache.has(key)) previewImageCache.delete(key);
      else if (previewImageCache.size >= 32) {
        const firstKey = previewImageCache.keys().next().value;
        if (firstKey !== undefined) previewImageCache.delete(firstKey);
      }
      previewImageCache.set(key, val);
    }

    function mountPreviewImage(container, data, alt, caption) {
      const img = document.createElement('img');
      img.src = 'data:' + data.mimeType + ';base64,' + data.image;
      img.alt = alt;
      if (data.mimeType === 'image/svg+xml') img.className = 'preview-svg';
      container.replaceChildren(img);
      if (caption) {
        const label = document.createElement('small');
        label.textContent = caption;
        container.className = 'preview-figure';
        container.append(label);
      }
    }

    function renderDocument(html, target, base, level = 0, figures = [], doc = null) {
      if (!target) return;
      let catalog;
      const tasks = [];
      const existingMermaids = new Map();
      for (const frame of target.querySelectorAll('iframe.mermaid-diagram[src]')) {
        const src = frame.getAttribute('src');
        if (src && !existingMermaids.has(src)) existingMermaids.set(src, frame);
      }
      function image(node) {
        const path = localPath(node.getAttribute('src'), base);
        const index = figures.findIndex(f => localPath(f.source, base) === path && f.alt === node.getAttribute('alt'));
        const figure = index >= 0 ? figures.splice(index, 1)[0] : null;
        const alt = node.getAttribute('alt') || ui("图片");
        const container = document.createElement('span');
        container.textContent = '〔' + alt + '〕';
        if (!path) return container;
        const attachment = doc?.attachments?.find(item =>
          [item.relativePath, item.repositoryPath].some(ref => ref && localPath(ref, base) === path));
        const caption = node.getAttribute('title') || figure?.caption || attachment?.caption;
        const cacheKey = [doc?.id || base, doc?.version, path].join(':');
        const cached = readCachedPreviewImage(cacheKey);
        if (cached) {
          mountPreviewImage(container, cached, alt, caption);
          return container;
        }
        tasks.push(async () => {
          try {
            let data;
            const attachmentID = attachment?.id || (doc?.id && document.documentElement.dataset.workbenchHost === 'linux' ? node.getAttribute('src') : null);
            if (attachmentID) {
              try {
                data = await api('attachment-preview', {id:doc.id, version:doc.version,
                  localDraft:Boolean(doc.localDraft ?? doc.isLocalDraft), attachmentID});
              } catch (error) {
                if (error.status !== 404) throw error;
              }
            }
            if (!data) {
              const media = await (catalog ||= api('media/list'));
              const rootPrefix = (media.root || '').replace(/\/+$/, '');
              const asset = (media.images || []).find(item => item.previewable && (
                '/' + item.path.replace(/^\/+/, '') === path ||
                (rootPrefix && '/' + item.path.slice(rootPrefix.length + 1).replace(/^\/+/, '') === path)
              ));
              if (!asset) throw Error();
              data = await api('media/preview', {scope:media.scope, path:asset.path});
            }
            if (!container.isConnected) return;
            if (!allowedImageMimes.has(data.mimeType) || typeof data.image !== 'string' ||
                !/^[a-zA-Z0-9+/]+=*$/.test(data.image)) {
              throw Error();
            }
            writeCachedPreviewImage(cacheKey, { mimeType: data.mimeType, image: data.image });
            mountPreviewImage(container, data, alt, caption);
          } catch { container.textContent = '〔' + alt + ui(" · 无法预览 ") + path + '〕'; }
        });
        return container;
      }
      function link(node) {
        const rawHref = (node.getAttribute('href') || '').trim();
        if (/^#fn(?:ref)?-[A-Za-z0-9_-]{1,64}$/.test(rawHref)) {
          const anchor = document.createElement('button');
          anchor.type = 'button';
          anchor.className = 'preview-link footnote-jump';
          if (/^fnref-[A-Za-z0-9_-]{1,64}$/.test(node.id)) anchor.id = node.id;
          anchor.textContent = node.textContent || rawHref;
          anchor.onclick = () => {
            const dest = target.querySelector('[id="' + rawHref.slice(1) + '"]');
            if (dest) dest.scrollIntoView({ block: 'center', behavior: 'smooth' });
          };
          return anchor;
        }
        const path = localPath(rawHref, base);
        if (!path || level > 0) return document.createTextNode(node.textContent);
        const box = document.createElement('span');
        const button = document.createElement('button');
        button.type = 'button'; button.className = 'preview-link'; button.textContent = node.textContent || path;
        button.title = path;
        button.onclick = async () => {
          const view = document.createElement('aside'); box.replaceChildren(button, view);
          view.textContent = path;
          try {
            const normalize = value => value.replace(/\/+$/, '');
            const wikiTitle = node.getAttribute('data-wiki-target')?.trim().toLowerCase();
            const entries = articles();
            const article = entries.find(item => item.route && normalize(item.route) === normalize(path)) ||
              (wikiTitle && entries.find(item => item.title?.trim().toLowerCase() === wikiTitle));
            if (article) {
              const doc = await api('open', { id: article.id });
              const result = await api('preview', { id: doc.id, version: doc.version, body: doc.body });
              renderDocument(result.html, view, article.route, 1, result.figures, doc);
            } else {
              const site = await api('site/overview');
              const page = site.pages.find(item => normalize(item.route) === normalize(path));
              if (!page) throw Error(ui("此路径没有可预览的页面。"));
              const doc = await api('site/open', { id: page.id, preview: true });
              renderDocument(doc.html, view, path, 1, doc.figures);
            }
          } catch (error) { view.textContent = path + ' · ' + error.message; }
        };
        box.append(button); return box;
      }
      const fragment = safePreview(html, image, link, level === 0);
      for (const nextFrame of fragment.querySelectorAll('iframe.mermaid-diagram[src]')) {
        const src = nextFrame.getAttribute('src');
        const reused = src ? existingMermaids.get(src) : null;
        if (reused) {
          existingMermaids.delete(src);
          nextFrame.replaceWith(reused);
        }
      }
      target.replaceChildren(fragment);
      async function loadImages() {
        while (target.isConnected && tasks.length && live) await tasks.shift()();
      }
      void loadImages(); void loadImages();
    }

    function currentDocument() {
      const doc = getDocument();
      const text = doc.body ?? (body ? body.value : '');
      if (new TextEncoder().encode(text).length > 1024 * 1024) {
        throw new Error(ui("正文超过 1 MiB，请缩短后重试。"));
      }
      return { id:doc.id, version:doc.version, localDraft:doc.localDraft, body:text };
    }

    function previewStatus(message) {
      const node = el('preview-status');
      if (!node) return;
      node.textContent = message;
      node.hidden = !message;
    }

    function resetPreview() {
      live = false;
      renderedSource = null;
      revision++;
      clearTimeout(timer);
      pending = false;
      const panel = previewContainer();
      const content = previewContent();
      if (panel) panel.hidden = true;
      if (content) content.replaceChildren();
      previewStatus('');
      const btn = previewButton();
      if (btn) btn.setAttribute('aria-pressed', 'false');
    }

    // At most one render is in flight. Discard obsolete replies, including replies
    // for a document that has been closed and reopened with identical text.
    async function render() {
      if (rendering || !pending || !live) return;
      pending = false;
      rendering = true;
      const request = revision;
      const content = previewContent();
      try {
        const source = currentDocument();
        const result = await api('preview', {...source, sourceLines:true});
        if (request !== revision) return;
        if (typeof result.html !== 'string') throw new Error(ui("Mac 未返回正文预览，请重试。"));
        renderDocument(result.html, content, articles().find(item => item.id === getDocument().id)?.route, 0, result.figures, getDocument());
        renderedSource = source;
        previewStatus('');
      } catch (error) {
        if (request === revision) {
          renderedSource = null;
          if (content) content.replaceChildren();
          previewStatus(error.message);
        }
      } finally {
        rendering = false;
        refreshStatus();
        if (pending) render();
      }
    }

    function changed(composing) {
      const panel = previewContainer();
      if (!live) {
        if (panel && !panel.hidden) resetPreview();
        return;
      }
      revision++;
      pending = false;
      clearTimeout(timer);
      previewStatus(ui("正在更新预览…"));
      if (!composing) timer = setTimeout(() => { pending = true; render(); }, 400);
    }

    function togglePreview() {
      if (live) { resetPreview(); return; }
      resetPreview();
      live = true;
      const btn = previewButton();
      if (btn) btn.setAttribute('aria-pressed', 'true');
      const title = el('preview-title');
      if (title) title.textContent = ui("正文预览");
      previewStatus(ui("正在生成预览…"));
      reveal(previewContainer());
      pending = true;
      render();
    }

    function syncOutlineExpanded(expanded) {
      for (const btn of document.querySelectorAll('[data-action="outline"]')) {
        btn.setAttribute('aria-expanded', String(Boolean(expanded)));
      }
    }

    function closeOutline() {
      outlineRequest++;
      if (dialog?.open) dialog.close();
      const legacyList = el('outline-list');
      if (legacyList) legacyList.replaceChildren();
      const legacyStatus = el('outline-status');
      if (legacyStatus) legacyStatus.textContent = '';
      const panel = el('outlinePanel');
      if (panel) {
        panel.hidden = true;
        panel.classList.add('hidden');
      }
      syncOutlineExpanded(false);
      const panelList = el('outlineList');
      if (panelList) panelList.replaceChildren();
    }

    function measureCaret(at) {
      // A textarea has no DOM range. Mirror the text up to its caret at the same wrapping width.
      const mirror = document.createElement('div');
      const style = getComputedStyle(body);
      mirror.className = 'outline-measure';
      mirror.setAttribute('aria-hidden', 'true');
      for (const key of ['fontFamily', 'fontSize', 'fontStyle', 'fontWeight', 'lineHeight',
        'letterSpacing', 'tabSize', 'wordSpacing', 'whiteSpace',
        'overflowWrap', 'wordBreak', 'padding', 'direction']) mirror.style[key] = style[key];
      mirror.style.boxSizing = 'border-box';
      mirror.style.width = body.clientWidth + 'px';
      mirror.textContent = body.value.slice(0, at);
      const marker = document.createElement('span');
      marker.textContent = '\u200b';
      marker.style.verticalAlign = 'top';
      mirror.append(marker);
      body.after(mirror);
      const x = marker.offsetLeft, y = marker.offsetTop;
      mirror.remove();
      return {x, y, line:parseFloat(style.lineHeight) || 24};
    }

    function caretLineTop(at) { return measureCaret(at).y; }

    function jumpToHeading(start, length) {
      if (!body) return;
      if (live && !body.getClientRects().length) resetPreview();
      body.focus({ preventScroll: true });
      body.setSelectionRange(start, start + length);
      if (body.scrollHeight > body.clientHeight) {
        body.scrollTop = Math.max(0, caretLineTop(start) - body.clientHeight / 3);
      }
      body.scrollIntoView({ block: 'nearest' });
    }

    function scrollPreviewToHeading(item, headingIndex) {
      const content = previewContent();
      const container = previewContainer();
      if (!content || !container || container.hidden) return;
      const headingEls = [...content.querySelectorAll('h1, h2, h3, h4, h5, h6')];
      const normalizedTitle = (item.title || '').replace(/\s+/g, ' ').trim();
      const targetEl = headingEls[headingIndex] ||
        headingEls.find(node => node.textContent.replace(/\s+/g, ' ').trim() === normalizedTitle);
      if (targetEl) {
        scrollSyncLock = 'body';
        const reduceMotion = typeof matchMedia === 'function' && matchMedia('(prefers-reduced-motion: reduce)').matches;
        targetEl.scrollIntoView({ block: 'start', behavior: reduceMotion ? 'auto' : 'smooth' });
        clearTimeout(scrollSyncTimer);
        scrollSyncTimer = setTimeout(() => { scrollSyncLock = null; }, 120);
      }
    }

    async function fetchOutlineHeadings(doc) {
      try {
        const result = await api('outline', doc);
        if (Array.isArray(result?.headings)) return result.headings;
      } catch {
        // Fallback to client-side H1-H6 extraction when server outline is unavailable.
      }
      return extractHeadings(doc.body);
    }

    function renderOutlineRows(headings, doc, listEl, isModal) {
      const rows = headings.map((item, index) => {
        const li = document.createElement('li');
        const button = document.createElement('button');
        button.type = 'button';
        button.className = 'outline-heading depth-' + item.level;
        const depth = document.createElement('small');
        depth.textContent = 'H' + item.level;
        button.append(depth, document.createTextNode(item.title));
        button.addEventListener('click', () => {
          if (body && body.value !== doc.body) {
            if (isModal) showOutline();
            else showOutlinePanel();
            return;
          }
          if (isModal) closeOutline();
          jumpToHeading(item.start, item.length);
          scrollPreviewToHeading(item, index);
        });
        li.append(button);
        if (isModal) {
          const section = document.createElement('details');
          const summary = document.createElement('summary');
          summary.textContent = ui('折叠与编辑章节');
          section.append(summary);
          // Each disclosure lazily creates its own source editor. Changes go through the normal body input path.
          section.ontoggle = () => {
            if (!section.open || section.querySelector('textarea')) return;
            const field = document.createElement('textarea');
            const start = item.start;
            const end = headings[index + 1]?.start ?? doc.body.length;
            field.value = doc.body.slice(start, end);
            field.setAttribute('aria-label', item.title);
            const apply = document.createElement('button');
            apply.type = 'button';
            apply.textContent = ui('应用章节修改');
            apply.onclick = () => {
              if (body.value !== doc.body) {
                const statusEl = el('outline-status');
                if (statusEl) statusEl.textContent = ui('正文已变化，请重新打开大纲。');
                return;
              }
              body.setSelectionRange(start, end);
              body.setRangeText(field.value, start, end, 'end');
              body.dispatchEvent(new Event('input', { bubbles: true }));
              closeOutline();
              body.focus();
            };
            section.append(field, apply);
          };
          li.append(section);
        }
        return li;
      });
      listEl.replaceChildren(...rows);
      return rows;
    }

    async function showOutlinePanel() {
      const panel = el('outlinePanel');
      const listEl = el('outlineList');
      if (!panel || !listEl) {
        if (dialog) return showOutline();
        return;
      }
      outlineRequest++;
      const request = outlineRequest;
      panel.hidden = false;
      panel.classList.remove('hidden');
      syncOutlineExpanded(true);
      const loadingItem = document.createElement('li');
      loadingItem.className = 'outline-empty';
      loadingItem.textContent = ui("正在读取大纲…");
      listEl.replaceChildren(loadingItem);
      try {
        const doc = currentDocument();
        const headings = await fetchOutlineHeadings(doc);
        if (request !== outlineRequest || panel.hidden) return;
        if (!headings.length) {
          const emptyItem = document.createElement('li');
          emptyItem.className = 'outline-empty';
          emptyItem.textContent = ui("正文中还没有标题。");
          listEl.replaceChildren(emptyItem);
          return;
        }
        renderOutlineRows(headings, doc, listEl, false);
      } catch (error) {
        if (request === outlineRequest && !panel.hidden) {
          const errItem = document.createElement('li');
          errItem.className = 'outline-empty';
          errItem.textContent = error.message;
          listEl.replaceChildren(errItem);
        }
      } finally { refreshStatus(); }
    }

    async function showOutline() {
      if (!dialog) return showOutlinePanel();
      closeOutline();
      const request = outlineRequest;
      const statusEl = el('outline-status');
      if (statusEl) statusEl.textContent = ui("正在读取大纲…");
      dialog.showModal();
      try {
        const doc = currentDocument();
        const headings = await fetchOutlineHeadings(doc);
        if (request !== outlineRequest || !dialog.open) return;
        const listEl = el('outline-list');
        const rows = renderOutlineRows(headings, doc, listEl, true);
        if (statusEl) statusEl.textContent = rows.length ? '' : ui("正文中还没有一至三级标题。");
      } catch (error) {
        if (request === outlineRequest && dialog.open && statusEl) statusEl.textContent = error.message;
      } finally { refreshStatus(); }
    }

    // Completion Popover
    function getCompletionPopover() {
      let popover = el('completionPopover');
      if (!popover && body && body.parentElement) {
        popover = document.createElement('div');
        popover.id = 'completionPopover';
        popover.className = 'completion-popover';
        popover.setAttribute('role', 'listbox');
        popover.hidden = true;
        body.parentElement.append(popover);
      }
      return popover;
    }

    function closeCompletionPopover() {
      clearTimeout(completionTimer);
      completionCandidates = [];
      completionActiveIndex = 0;
      completionTriggerState = null;
      if (body) {
        body.setAttribute('aria-expanded', 'false');
        body.removeAttribute('aria-activedescendant');
      }
      const popover = el('completionPopover');
      if (popover) {
        popover.hidden = true;
        popover.classList.add('hidden');
        popover.replaceChildren();
      }
    }

    function updateCompletionHighlight() {
      const popover = el('completionPopover');
      if (!popover) return;
      const items = popover.querySelectorAll('.completion-item');
      items.forEach((btn, idx) => {
        const active = idx === completionActiveIndex;
        btn.classList.toggle('is-active', active);
        btn.setAttribute('aria-selected', String(active));
        if (active) {
          if (btn.offsetTop < popover.scrollTop) popover.scrollTop = btn.offsetTop;
          if (btn.offsetTop + btn.offsetHeight > popover.scrollTop + popover.clientHeight)
            popover.scrollTop = btn.offsetTop + btn.offsetHeight - popover.clientHeight;
          if (body && btn.id) body.setAttribute('aria-activedescendant', btn.id);
        }
      });
    }

    function canComplete() {
      return body && !body.readOnly && !body.disabled && body.selectionStart === body.selectionEnd &&
        (options.canEdit ? options.canEdit() : hasActiveArticle());
    }

    function completionIsCurrent(state) {
      return state && state === completionTriggerState && canComplete() &&
        body.selectionStart === state.end && body.value === state.text && getDocument()?.id === state.id;
    }

    function applyCompletionCandidate(candidate) {
      if (!completionCandidates.includes(candidate) || !completionIsCurrent(completionTriggerState)) return;
      const { start, end, text } = completionTriggerState;
      const from = candidate.range?.location ?? start;
      const length = candidate.range?.length ?? end - start;
      const to = from + length;
      const replacement = String(candidate.replacement ?? '');
      const selectFrom = candidate.selection?.location ?? from + replacement.length;
      const selectTo = selectFrom + (candidate.selection?.length ?? 0);
      closeCompletionPopover();
      if (![from, to, selectFrom, selectTo].every(Number.isInteger) || from < 0 || to < from || to > text.length ||
          selectFrom < 0 || selectTo < selectFrom || selectTo > text.length - length + replacement.length ||
          (typeof candidate.expectedText === 'string' && text.slice(from, to) !== candidate.expectedText)) return;

      if (options.applyCompletion) {
        options.applyCompletion({ from, to, replacement, selectFrom, selectTo });
      } else {
        body.focus({ preventScroll: true });
        body.setRangeText(replacement, from, to, 'end');
        body.setSelectionRange(selectFrom, selectTo);
        body.dispatchEvent(new Event('input', { bubbles: true }));
        window.workbenchBridge?.markDirty?.();
        changed(false);
      }
      if (typeof candidate.invoke === 'function') candidate.invoke();

      if (candidate.documentID) {
        const doc = getDocument();
        if (doc?.id) {
          void api('editor/backlink', {
            id: doc.id,
            localDraft: Boolean(doc.localDraft),
            documentID: candidate.documentID,
            revisionID: candidate.revisionID,
            quotedExcerpt: candidate.quotedExcerpt
          }).catch(() => {});
        }
      }
    }

    function positionCompletionPopover() {
      const popover = el('completionPopover'), host = popover?.offsetParent;
      if (!host || !body.clientWidth || !completionCandidates.length) return;
      const {x, y, line} = measureCaret(body.selectionStart);
      const editor = body.getBoundingClientRect(), parent = host.getBoundingClientRect();
      const vv = window.visualViewport;
      const keyboard = document.body.classList.contains('mobile-keyboard-open') ? 54 : 8;
      const top = Math.max(editor.top, parent.top, vv?.offsetTop ?? 0) + 4;
      const bottom = Math.min(editor.bottom, parent.bottom, (vv ? vv.offsetTop + vv.height : window.innerHeight) - keyboard);
      const left = Math.max(editor.left, vv?.offsetLeft ?? 0) + 4;
      const right = Math.min(editor.right, vv ? vv.offsetLeft + vv.width : window.innerWidth) - 4;
      const caret = editor.top + body.clientTop + y - body.scrollTop;
      const above = caret - 6 - top, below = bottom - caret - line - 4;
      const flip = below < Math.min(240, popover.scrollHeight + 2) && above > below;
      popover.style.maxWidth = Math.max(0, right - left) + 'px';
      popover.style.maxHeight = Math.max(0, Math.min(240, flip ? above : below, bottom - top)) + 'px';
      const targetX = editor.left + body.clientLeft + x - body.scrollLeft;
      const targetY = flip ? caret - 6 - popover.offsetHeight : caret + line + 4;
      const px = value => Math.round(value) + 'px';
      popover.style.left = px(Math.max(left, Math.min(targetX, right - popover.offsetWidth)) - parent.left + host.scrollLeft);
      popover.style.top = px(Math.max(top, Math.min(targetY, bottom - popover.offsetHeight)) - parent.top + host.scrollTop);
    }

    function renderCompletionPopover(candidates) {
      const popover = getCompletionPopover();
      if (!popover || !candidates.length) return closeCompletionPopover();
      completionCandidates = candidates;
      popover.classList.toggle('slash-commands', completionTriggerState.trigger === '/');
      const rows = candidates.map((candidate, index) => {
        const btn = document.createElement('button');
        btn.type = 'button';
        btn.id = 'completion-opt-' + index;
        btn.className = 'completion-item';
        btn.tabIndex = -1;
        btn.setAttribute('role', 'option');
        const titleEl = document.createElement('span');
        titleEl.className = 'completion-title';
        titleEl.textContent = candidate.title || candidate.replacement || '';
        btn.append(titleEl);
        if (candidate.detail) {
          const detailEl = document.createElement('span');
          detailEl.className = 'completion-detail';
          detailEl.textContent = candidate.detail;
          btn.append(detailEl);
        }
        btn.addEventListener('mousedown', event => { event.preventDefault(); });
        btn.addEventListener('pointerdown', event => { if (event.isPrimary) event.preventDefault(); });
        btn.addEventListener('click', () => applyCompletionCandidate(candidate));
        return btn;
      });
      popover.replaceChildren(...rows);
      popover.hidden = false;
      popover.classList.remove('hidden');
      positionCompletionPopover();
      body.setAttribute('aria-expanded', 'true');
      updateCompletionHighlight();
    }

    async function requestCompletions(state, local) {
      if (!completionIsCurrent(state)) return;
      try {
        const result = await api('editor/completions', {
          trigger: state.trigger, query: state.query, bodyMarkdown: state.text, cursor: state.end,
          id: state.id || undefined, localDraft: Boolean(getDocument()?.localDraft)
        });
        if (!completionIsCurrent(state)) return;
        const remote = Array.isArray(result?.candidates) ? result.candidates : [];
        const items = local.length ? window.RepoPressEditor.mergeSlashCandidates(local, remote) : remote;
        if (!local.length || items.length > local.length) renderCompletionPopover(items);
      } catch {
        if (state === completionTriggerState && !local.length) closeCompletionPopover();
      }
    }

    function scheduleCompletions() {
      if (completionTriggerState) closeCompletionPopover();
      if (!canComplete()) return;
      const state = detectCompletionTrigger(body.value, body.selectionStart);
      if (!state) return;
      const local = state.trigger === '/' ? options.slashCandidates?.(state) ?? [] : [];
      const fetchRemote = !workbenchSourceOnly && (options.canFetchCompletions?.() ?? true);
      if (!local.length && !fetchRemote) return;
      completionTriggerState = Object.assign(state, { text: body.value, id: getDocument()?.id });
      if (local.length) renderCompletionPopover(local);
      if (fetchRemote) completionTimer = setTimeout(() => requestCompletions(state, local), 90);
    }

    function applyFormat(kind) {
      if (!body) return false;
      const start = body.selectionStart;
      const end = body.selectionEnd;
      const edit = formattedRange(kind, body.value, start, end);
      if (!edit) return false;
      body.focus({ preventScroll: true });
      body.setRangeText(edit.replacement, edit.from, edit.to, 'end');
      body.setSelectionRange(edit.selectFrom, edit.selectTo);
      body.dispatchEvent(new Event('input', { bubbles: true }));
      window.workbenchBridge?.markDirty?.();
      return true;
    }

    function handlePreviewDoubleClick(event) {
      const content = previewContent();
      const block = event.target?.closest?.('[data-source-line]');
      if (!body || !live || !renderedSource || !block || !content?.contains(block)) return;
      if (renderedSource.id !== getDocument().id || renderedSource.body !== body.value) return;
      const index = Number(block.dataset.sourceLine) - 1;
      const lines = body.value.split('\n');
      if (!Number.isInteger(index) || index < 0 || index >= lines.length) return;
      let offset = 0;
      for (let i = 0; i < index; i++) offset += lines[i].length + 1;
      jumpToHeading(offset, lines[index].length);
    }

    let tableEditBusy = false;

    function hasActiveArticle() {
      const editorEl = el('editor');
      if (editorEl && editorEl.hidden) return false;
      if (window.workbenchBridge && typeof window.workbenchBridge.getCurrentDraftId === 'function') {
        return Boolean(window.workbenchBridge.getCurrentDraftId());
      }
      if (typeof options.getDocument === 'function') {
        try {
          const doc = options.getDocument();
          return Boolean(doc && (doc.id || doc.id === undefined));
        } catch {
          return false;
        }
      }
      return Boolean(!editorEl);
    }

    function bindTableToolbar(toolbar) {
      if (!toolbar || toolbar.dataset.writingBound === '1') return;
      toolbar.dataset.writingBound = '1';
      toolbar.addEventListener('mousedown', event => {
        if (event.target.closest('[data-table-cmd]')) event.preventDefault();
      });
      toolbar.addEventListener('click', event => {
        const button = event.target.closest('[data-table-cmd]');
        if (!button || button.disabled) return;
        const command = button.dataset.tableCmd;
        if (!command) return;
        event.preventDefault();
        void runTableEdit(command);
      });
    }

    function ensureTableToolbar() {
      let toolbar = el('tableToolbar');
      if (!toolbar && body) {
        toolbar = document.createElement('div');
        toolbar.id = 'tableToolbar';
        toolbar.className = 'table-toolbar hidden';
        toolbar.hidden = true;
        toolbar.setAttribute('role', 'toolbar');
        toolbar.setAttribute('aria-label', ui("表格工具栏"));
        const commands = [
          ['insertRowAbove', ui("上方插行")],
          ['insertRowBelow', ui("下方插行")],
          ['deleteRow', ui("删除行")],
          ['insertColumnBefore', ui("左侧插列")],
          ['insertColumnAfter', ui("右侧插列")],
          ['deleteColumn', ui("删除列")],
          ['alignLeft', ui("左对齐")],
          ['alignCenter', ui("居中对齐")],
          ['alignRight', ui("右对齐")],
          ['alignNone', ui("清除对齐")],
          ['moveRowUp', ui("上移行")],
          ['moveRowDown', ui("下移行")],
          ['moveColumnLeft', ui("左移列")],
          ['moveColumnRight', ui("右移列")],
          ['format', ui("对齐表格")]
        ];
        for (const [cmd, label] of commands) {
          const btn = document.createElement('button');
          btn.type = 'button';
          btn.dataset.tableCmd = cmd;
          btn.textContent = label;
          toolbar.append(btn);
        }
        const editorPages = body.closest('.editor-pages');
        if (editorPages && editorPages.parentElement) {
          editorPages.parentElement.insertBefore(toolbar, editorPages);
        } else if (body.parentElement) {
          body.parentElement.insertBefore(toolbar, body);
        }
      }
      if (toolbar) bindTableToolbar(toolbar);
      return toolbar;
    }

    let tableContextTimer;
    let tableContextRequest = 0;
    function updateTableToolbar() {
      if (workbenchSourceOnly) return;
      const toolbar = el('tableToolbar') || ensureTableToolbar();
      if (!toolbar || !body) return;
      bindTableToolbar(toolbar);
      const block = hasActiveArticle() && window.RepoPressCore.tableAtCursor(body.value, body.selectionStart);
      toolbar.classList.toggle('hidden', !block);
      toolbar.hidden = !block;
      const request = ++tableContextRequest;
      clearTimeout(tableContextTimer);
      if (!block) return;
      const location = body.selectionStart - block.blockStart;
      tableContextTimer = setTimeout(async () => {
        try {
          const ctx = await api('editor/table-context', { bodyMarkdown: block.lines.join('\n'), location });
          if (request !== tableContextRequest) return;
          for (const button of toolbar.querySelectorAll('[data-table-cmd]')) {
            const cmd = button.dataset.tableCmd;
            const flag = 'can' + cmd.charAt(0).toUpperCase() + cmd.slice(1);
            button.disabled = ctx.inTable === false || ctx[flag] === false;
          }
        } catch { /* The edit endpoint performs the same cursor validation. */ }
      }, 120);
    }

    function applyTableEditResult(result, snapshotText) {
      if (!body || !result || result.edited === false || typeof result.replacement !== 'string') return false;
      if (typeof snapshotText === 'string' && body.value !== snapshotText) return false;
      if (typeof window.workbenchBridge?.applyTableEdit === 'function') {
        const applied = window.workbenchBridge.applyTableEdit(result);
        updateTableToolbar();
        if (live) changed(false);
        return applied !== false;
      }
      const rangeLoc = typeof result.range?.location === 'number' ? result.range.location : body.selectionStart;
      const rangeLen = typeof result.range?.length === 'number' ? result.range.length : 0;
      if (rangeLoc < 0 || rangeLoc + rangeLen > body.value.length) return false;
      const replacement = result.replacement;
      body.focus({ preventScroll: true });
      if (replacement.length > 0 || rangeLen > 0) {
        body.setRangeText(replacement, rangeLoc, rangeLoc + rangeLen, 'end');
        body.dispatchEvent(new Event('input', { bubbles: true }));
        window.workbenchBridge?.markDirty?.();
      }
      if (typeof result.selection?.location === 'number') {
        const selLoc = Math.max(0, Math.min(body.value.length, result.selection.location));
        const selLen = Math.max(0, Math.min(body.value.length - selLoc, result.selection.length || 0));
        body.setSelectionRange(selLoc, selLoc + selLen);
      }
      updateTableToolbar();
      if (live) changed(false);
      return true;
    }

    async function runTableEdit(command) {
      if (!body || !command || tableEditBusy) return false;
      if (!hasActiveArticle() || !isCursorInsideGFMTable(body.value, body.selectionStart)) {
        updateTableToolbar();
        return false;
      }
      const snapshotText = body.value;
      const location = body.selectionStart;
      const length = Math.max(0, body.selectionEnd - body.selectionStart);
      tableEditBusy = true;
      try {
        const result = await api('editor/table-edit', {
          bodyMarkdown: snapshotText,
          location,
          length,
          command
        });
        return applyTableEditResult(result, snapshotText);
      } catch {
        return false;
      } finally {
        tableEditBusy = false;
      }
    }

    function bindEvents() {
      const showBtn = el('show-outline');
      if (showBtn && showBtn.dataset.writingBound !== '1') {
        showBtn.dataset.writingBound = '1';
        showBtn.addEventListener('click', showOutline);
      }
      const closeBtn = el('close-outline');
      if (closeBtn && closeBtn.dataset.writingBound !== '1') {
        closeBtn.dataset.writingBound = '1';
        closeBtn.addEventListener('click', closeOutline);
      }

      const formatBar = el('formatBar');
      if (formatBar && formatBar.dataset.writingBound !== '1') {
        formatBar.dataset.writingBound = '1';
        formatBar.addEventListener('mousedown', event => {
          if (event.target.closest('[data-fmt]')) event.preventDefault();
        });
        formatBar.addEventListener('click', event => {
          if (event.defaultPrevented) return;
          const button = event.target.closest('[data-fmt]');
          if (!button || button.disabled) return;
          const fmt = button.dataset.fmt;
          if (typeof window.workbenchBridge?.applyFormat === 'function') {
            window.workbenchBridge.applyFormat(fmt);
            return;
          }
          if (applyFormat(fmt)) event.preventDefault();
        });
      }

      if (body && body.dataset.writingBound !== '1') {
        body.dataset.writingBound = '1';
        let bodyComposing = false;
        body.addEventListener('compositionstart', () => {
          bodyComposing = true;
          closeCompletionPopover();
        });
        body.addEventListener('compositionend', () => {
          bodyComposing = false;
          scheduleCompletions();
          updateTableToolbar();
        });
        body.addEventListener('input', event => {
          updateTableToolbar();
          if (bodyComposing || event.isComposing) return;
          scheduleCompletions();
        });
        body.addEventListener('keyup', updateTableToolbar);
        body.addEventListener('click', updateTableToolbar);
        const checkCaret = () => {
          if (completionTriggerState && !completionIsCurrent(completionTriggerState)) closeCompletionPopover();
          updateTableToolbar();
        };
        body.addEventListener('selectionchange', checkCaret);
        body.addEventListener('blur', closeCompletionPopover);
        body.addEventListener('keydown', event => {
          if (event.defaultPrevented || event.isComposing || bodyComposing || event.keyCode === 229) return;
          if (completionTriggerState && !completionIsCurrent(completionTriggerState)) closeCompletionPopover();
          if (completionTriggerState && !event.ctrlKey && !event.metaKey && !event.altKey && !event.shiftKey &&
              (completionCandidates.length || event.key === 'Escape')) {
            if (event.key === 'ArrowDown') {
              event.preventDefault();
              completionActiveIndex = (completionActiveIndex + 1) % completionCandidates.length;
              updateCompletionHighlight();
              return;
            } else if (event.key === 'ArrowUp') {
              event.preventDefault();
              completionActiveIndex = (completionActiveIndex - 1 + completionCandidates.length) % completionCandidates.length;
              updateCompletionHighlight();
              return;
            } else if (event.key === 'Enter' || event.key === 'Tab') {
              event.preventDefault();
              event.stopImmediatePropagation();
              if (!event.repeat) applyCompletionCandidate(completionCandidates[completionActiveIndex]);
              return;
            } else if (event.key === 'Escape') {
              event.preventDefault();
              event.stopImmediatePropagation();
              closeCompletionPopover();
              return;
            }
          }
          if (!workbenchSourceOnly && event.key === 'Tab' &&
              !event.ctrlKey && !event.metaKey && !event.altKey &&
              hasActiveArticle() && isCursorInsideGFMTable(body.value, body.selectionStart)) {
            event.preventDefault();
            event.stopImmediatePropagation();
            void runTableEdit(event.shiftKey ? 'navigateBackward' : 'navigateForward');
            return;
          }
          if (hasActiveArticle()) {
            const val = body.value;
            const s = body.selectionStart;
            const e = body.selectionEnd;
            // Smart Tab indent / Shift+Tab outdent outside GFM tables
            if (event.key === 'Tab' && !event.ctrlKey && !event.metaKey && !event.altKey) {
              event.preventDefault();
              const lineStart = s === 0 ? 0 : val.lastIndexOf('\n', s - 1) + 1;
              const lineEndIdx = val.indexOf('\n', e > s && val[e - 1] === '\n' ? e - 1 : e);
              const lineEnd = lineEndIdx < 0 ? val.length : lineEndIdx;
              if (s === e && !event.shiftKey) {
                body.setRangeText('  ', s, e, 'end');
                body.dispatchEvent(new Event('input', { bubbles: true }));
                return;
              }
              const block = val.slice(lineStart, lineEnd);
              const lines = block.split('\n');
              const updated = event.shiftKey
                ? lines.map(l => l.replace(/^(?: {1,2}|\t)/, ''))
                : lines.map(l => '  ' + l);
              const nextBlock = updated.join('\n');
              body.setRangeText(nextBlock, lineStart, lineEnd, 'select');
              body.dispatchEvent(new Event('input', { bubbles: true }));
              return;
            }
            // Smart Enter: continue Markdown lists, tasks, and blockquotes
            if (event.key === 'Enter' && !event.shiftKey && !event.ctrlKey && !event.metaKey && !event.altKey && s === e) {
              const lineStart = s === 0 ? 0 : val.lastIndexOf('\n', s - 1) + 1;
              const beforeCaret = val.slice(lineStart, s);
              const afterCaret = val.slice(s, val.indexOf('\n', s) < 0 ? val.length : val.indexOf('\n', s));
              const taskMatch = /^([ \t]*)([-+*])[ \t]+\[[ xX]\][ \t]+(.*)$/.exec(beforeCaret);
              const bulletMatch = !taskMatch && /^([ \t]*)([-+*])[ \t]+(.*)$/.exec(beforeCaret);
              const orderedMatch = !taskMatch && !bulletMatch && /^([ \t]*)(\d+)([.)])[ \t]+(.*)$/.exec(beforeCaret);
              const quoteMatch = !taskMatch && !bulletMatch && !orderedMatch && /^([ \t]*>+[ \t]*)(.*)$/.exec(beforeCaret);
              if (taskMatch || bulletMatch || orderedMatch || quoteMatch) {
                const content = taskMatch ? taskMatch[3] : bulletMatch ? bulletMatch[3] : orderedMatch ? orderedMatch[4] : quoteMatch[2];
                if (!content && !afterCaret.trim()) {
                  // Exit empty list/quote item cleanly
                  event.preventDefault();
                  body.setRangeText('', lineStart, s, 'end');
                  body.dispatchEvent(new Event('input', { bubbles: true }));
                  return;
                }
                let nextPrefix = '';
                if (taskMatch) nextPrefix = `${taskMatch[1]}${taskMatch[2]} [ ] `;
                else if (bulletMatch) nextPrefix = `${bulletMatch[1]}${bulletMatch[2]} `;
                else if (orderedMatch) nextPrefix = `${orderedMatch[1]}${Number(orderedMatch[2]) + 1}${orderedMatch[3]} `;
                else if (quoteMatch) nextPrefix = quoteMatch[1];
                event.preventDefault();
                body.setRangeText('\n' + nextPrefix, s, e, 'end');
                body.dispatchEvent(new Event('input', { bubbles: true }));
                return;
              }
            }
            // Alt+ArrowUp / Alt+ArrowDown: move current line(s); Shift+Alt+ArrowDown: duplicate line(s)
            if (event.altKey && !event.ctrlKey && !event.metaKey && (event.key === 'ArrowUp' || event.key === 'ArrowDown')) {
              const lineStart = s === 0 ? 0 : val.lastIndexOf('\n', s - 1) + 1;
              const endAnchor = e > s && val[e - 1] === '\n' ? e - 1 : e;
              const nextNl = val.indexOf('\n', endAnchor);
              const lineEnd = nextNl < 0 ? val.length : nextNl;
              const block = val.slice(lineStart, lineEnd);
              if (event.shiftKey && event.key === 'ArrowDown') {
                event.preventDefault();
                body.setRangeText(block + '\n' + block, lineStart, lineEnd, 'end');
                const offset = block.length + 1;
                body.setSelectionRange(s + offset, e + offset);
                body.dispatchEvent(new Event('input', { bubbles: true }));
                return;
              }
              if (!event.shiftKey && event.key === 'ArrowUp' && lineStart > 0) {
                event.preventDefault();
                const prevStart = lineStart - 1 === 0 ? 0 : val.lastIndexOf('\n', lineStart - 2) + 1;
                const prevLine = val.slice(prevStart, lineStart - 1);
                body.setRangeText(block + '\n' + prevLine, prevStart, lineEnd, 'end');
                const shift = prevLine.length + 1;
                body.setSelectionRange(s - shift, e - shift);
                body.dispatchEvent(new Event('input', { bubbles: true }));
                return;
              }
              if (!event.shiftKey && event.key === 'ArrowDown' && lineEnd < val.length) {
                event.preventDefault();
                const afterStart = lineEnd + 1;
                const afterNl = val.indexOf('\n', afterStart);
                const afterEnd = afterNl < 0 ? val.length : afterNl;
                const nextLine = val.slice(afterStart, afterEnd);
                body.setRangeText(nextLine + '\n' + block, lineStart, afterEnd, 'end');
                const shift = nextLine.length + 1;
                body.setSelectionRange(s + shift, e + shift);
                body.dispatchEvent(new Event('input', { bubbles: true }));
                return;
              }
            }
          }
        });
        let completionFrame = 0;
        function reposition() {
          if (!completionCandidates.length || completionFrame) return;
          completionFrame = window.requestAnimationFrame(() => {
            completionFrame = 0;
            positionCompletionPopover();
          });
        }
        if (typeof ResizeObserver === 'function') new ResizeObserver(reposition).observe(body);
        body.addEventListener('scroll', reposition, { passive: true });
        window.addEventListener('resize', reposition);
        window.visualViewport?.addEventListener('resize', reposition);
        window.visualViewport?.addEventListener('scroll', reposition);
        let bodyScrollFrame = 0;
        body.addEventListener('scroll', () => {
          if (scrollSyncLock === 'preview' || bodyScrollFrame) return;
          bodyScrollFrame = window.requestAnimationFrame(() => {
            bodyScrollFrame = 0;
            if (scrollSyncLock === 'preview') return;
            const panel = previewContainer();
            if (!panel || panel.hidden) return;
            const maxBody = body.scrollHeight - body.clientHeight;
            const maxPreview = panel.scrollHeight - panel.clientHeight;
            if (maxBody <= 0 || maxPreview <= 0) return;
            const ratio = body.scrollTop / maxBody;
            scrollSyncLock = 'body';
            panel.scrollTop = Math.round(ratio * maxPreview);
            clearTimeout(scrollSyncTimer);
            scrollSyncTimer = setTimeout(() => { scrollSyncLock = null; }, 50);
          });
        }, { passive: true });
      }

      const panel = previewContainer();
      if (panel && panel.dataset.writingBound !== '1') {
        panel.dataset.writingBound = '1';
        let panelScrollFrame = 0;
        panel.addEventListener('scroll', () => {
          if (scrollSyncLock === 'body' || !body || panelScrollFrame) return;
          panelScrollFrame = window.requestAnimationFrame(() => {
            panelScrollFrame = 0;
            if (scrollSyncLock === 'body' || !body) return;
            const maxPreview = panel.scrollHeight - panel.clientHeight;
            const maxBody = body.scrollHeight - body.clientHeight;
            if (maxPreview <= 0 || maxBody <= 0) return;
            const ratio = panel.scrollTop / maxPreview;
            scrollSyncLock = 'preview';
            body.scrollTop = Math.round(ratio * maxBody);
            clearTimeout(scrollSyncTimer);
            scrollSyncTimer = setTimeout(() => { scrollSyncLock = null; }, 50);
          });
        }, { passive: true });
      }

      const content = previewContent();
      if (content && content.dataset.writingDblClickBound !== '1') {
        content.dataset.writingDblClickBound = '1';
        content.addEventListener('dblclick', handlePreviewDoubleClick);
      }

      if (!document.documentElement.dataset.writingCompletionOutsideBound) {
        document.documentElement.dataset.writingCompletionOutsideBound = '1';
        document.addEventListener('pointerdown', event => {
          const popover = el('completionPopover');
          if (!completionTriggerState || event.target === body || popover?.contains(event.target)) return;
          closeCompletionPopover();
        });
      }

      if (!document.documentElement.dataset.writingTableSelectionBound) {
        document.documentElement.dataset.writingTableSelectionBound = '1';
        document.addEventListener('selectionchange', () => {
          if (document.activeElement === body) updateTableToolbar();
        });
        window.addEventListener('workbench:draft-opened', closeCompletionPopover);
        window.addEventListener('workbench-disconnect', closeCompletionPopover);
        window.addEventListener('workbench:draft-opened', updateTableToolbar);
        document.addEventListener('workbench:draft-changed', updateTableToolbar);
      }

      ensureTableToolbar();
      updateTableToolbar();
    }

    bindEvents();

    return {
      resetPreview,
      jumpToHeading,
      caretLineTop,
      togglePreview,
      changed,
      closeOutline,
      showOutline,
      showOutlinePanel,
      closeCompletionPopover,
      applyFormat,
      updateTableToolbar,
      runTableEdit,
      get live() { return live; }
    };
  }

  let autoInstance = null;
  function ensureAutoConnected() {
    // The full workbench binds with its own API and document provider after its deferred script loads.
    if (autoInstance || document.querySelector('script[src="/workbench.js"]')) return;
    if (document.getElementById('body') && (document.getElementById('format-toolbar') || document.getElementById('formatBar') || document.getElementById('outlinePanel'))) {
      autoInstance = connect({});
    }
  }
  // The full workbench supplies its own document and API when its deferred script runs.
  if (document.body?.dataset.writingConnect !== 'manual') {
    if (document.readyState === 'loading') {
      document.addEventListener('DOMContentLoaded', () => { setTimeout(ensureAutoConnected, 0); });
    } else {
      setTimeout(ensureAutoConnected, 0);
    }
  }

  function wrappedConnect(options) {
    const instance = connect(options);
    autoInstance = instance;
    return instance;
  }

  return {
    connect: wrappedConnect,
    formatLines,
    formattedRange,
    safePreview,
    renderMathInFragment,
    extractHeadings,
    detectCompletionTrigger,
    isCursorInsideGFMTable
  };
})();
