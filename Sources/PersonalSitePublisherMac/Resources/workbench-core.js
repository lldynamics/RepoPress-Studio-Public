'use strict';

(() => {
  const identityUI = key => key;

  function createSessionStore(storage) {
    const memory = new Map();
    const failedWrites = new Set();
    const backing = storage === undefined
      ? (typeof sessionStorage !== 'undefined' ? sessionStorage : null)
      : storage;

    function stored(key) {
      if (memory.has(key)) return memory.get(key);
      try { return backing ? backing.getItem(key) : null; } catch { return null; }
    }

    function remember(key, value) {
      memory.set(key, value);
      try {
        if (!backing) return;
        if (value === null) backing.removeItem(key);
        else backing.setItem(key, value);
        failedWrites.delete(key);
      } catch {
        failedWrites.add(key);
      }
    }

    return { stored, remember, failedWrites, memory };
  }

  function stashDiffersFromServer(record, serverDoc) {
    if (!record) return false;
    if ((record.bodyMarkdown ?? record.body) !== serverDoc.body) return true;
    for (const key of ['title', 'summary', 'slug', 'date', 'coverAttachmentID', 'siteDraft']) {
      if (key === 'slug' && serverDoc.slug == null) continue;
      if (record[key] !== undefined && record[key] !== (serverDoc[key] ?? '')) return true;
    }
    if (typeof record.isPrivate === 'boolean' && record.isPrivate !== Boolean(serverDoc.isPrivate)) return true;
    return ['tags', 'categories', 'authors'].some(
      key => record[key] !== undefined && JSON.stringify(record[key]) !== JSON.stringify(serverDoc[key] || [])
    );
  }

  function createStash(options = {}) {
    const dbName = options.dbName || 'repopress-workbench';
    const storeName = options.storeName || 'drafts';
    const fallbackPrefix = options.fallbackPrefix || 'repopress.idbStash.';
    const differs = typeof options.differsFromServer === 'function'
      ? options.differsFromServer
      : stashDiffersFromServer;
    const localStore = options.localStorage !== undefined
      ? options.localStorage
      : (typeof localStorage !== 'undefined' ? localStorage : null);
    const idb = options.indexedDB !== undefined
      ? options.indexedDB
      : (typeof indexedDB !== 'undefined' ? indexedDB : undefined);
    let dbPromise = null;

    function openDB() {
      if (dbPromise) return dbPromise;
      if (!idb) {
        dbPromise = Promise.resolve(null);
        return dbPromise;
      }
      dbPromise = new Promise(resolve => {
        let settled = false;
        const done = value => {
          if (settled) return;
          settled = true;
          clearTimeout(timer);
          resolve(value);
        };
        const timer = setTimeout(() => {
          dbPromise = Promise.resolve(null);
          done(null);
        }, 150);
        try {
          const request = idb.open(dbName, 1);
          request.onupgradeneeded = () => {
            const db = request.result;
            if (!db.objectStoreNames.contains(storeName)) {
              db.createObjectStore(storeName, { keyPath: 'draftId' });
            }
          };
          request.onsuccess = () => done(request.result);
          request.onerror = () => done(null);
          request.onblocked = () => done(null);
        } catch {
          done(null);
        }
      });
      return dbPromise;
    }

    // Keep the original object store readable. Its key was the article UUID in older builds.
    // New keys add a window identifier so one editor never overwrites another editor's work.
    async function put(record) {
      try {
        if (localStore) localStore.setItem(fallbackPrefix + record.draftId, JSON.stringify(record));
      } catch {}
      const db = await openDB();
      if (!db) return;
      try { db.transaction(storeName, 'readwrite').objectStore(storeName).put(record); } catch {}
    }

    async function copies(id) {
      const found = new Map();
      function add(record) {
        if (record && (!found.has(record.draftId) || found.get(record.draftId).savedAt < record.savedAt)) {
          found.set(record.draftId, record);
        }
      }
      try {
        if (localStore) {
          for (const key of Object.keys(localStore)) {
            if (key === fallbackPrefix + id || key.startsWith(fallbackPrefix + id + ':')) {
              try { add(JSON.parse(localStore.getItem(key))); } catch {}
            }
          }
        }
      } catch {}
      const db = await openDB();
      if (db) {
        try {
          const records = await new Promise(resolve => {
            const timer = setTimeout(() => resolve([]), 300);
            const req = db.transaction(storeName).objectStore(storeName).getAll(IDBKeyRange.bound(id, id + ':\uffff'));
            req.onsuccess = () => { clearTimeout(timer); resolve(req.result); };
            req.onerror = () => { clearTimeout(timer); resolve([]); };
          });
          records.forEach(add);
        } catch {}
      }
      return Array.from(found.values()).sort((a, b) => b.savedAt - a.savedAt);
    }

    async function remove(checkpoint, savedCopy) {
      if (!checkpoint) return;
      const { key, savedAt } = checkpoint;
      const matches = record => record?.savedAt === savedAt &&
        (!savedCopy || !differs(record, savedCopy));
      try {
        if (localStore) {
          const storedRecord = JSON.parse(localStore.getItem(fallbackPrefix + key));
          if (matches(storedRecord)) localStore.removeItem(fallbackPrefix + key);
        }
      } catch {}
      const db = await openDB();
      if (!db) return;
      try {
        const store = db.transaction(storeName, 'readwrite').objectStore(storeName);
        const request = store.get(key);
        request.onsuccess = () => { if (matches(request.result)) store.delete(key); };
      } catch {}
    }

    async function get(id) {
      const [record] = await copies(id);
      return record ? { ...record, draftId: id, bodyMarkdown: record.bodyMarkdown ?? record.body } : null;
    }

    return { openDB, get, copies, put, remove };
  }

  const mathMLNS = 'http://www.w3.org/1998/Math/MathML';
  const allowedHTMLTags = new Set('p div span h1 h2 h3 h4 h5 h6 ul ol li blockquote pre code strong b em i del s hr br table thead tbody tr th td details summary sup sub kbd figure figcaption mark aside'.split(' '));
  const allowedMathTags = new Set('math semantics mrow mi mn mo ms mtext mspace mfrac msqrt mroot mstyle merror mpadded mphantom mfenced menclose msub msup msubsup munder mover munderover mmultiscripts mprescripts none mtable mtr mtd mlabeledtr annotation annotation-xml'.split(' '));
  const ignoredTags = new Set('head title script style iframe object embed svg form link meta base template noscript'.split(' '));
  const allowedHTMLAttrs = new Set(['class', 'role', 'aria-label', 'aria-hidden']);
  const allowedMathAttrs = new Set('xmlns display mathvariant mathsize levels scriptlevel displaystyle fence separator stretchy symmetric maxsize minsize largeop movablelimits accent lspace rspace linethickness numalign denomalign bevelled subscriptshift superscriptshift accentunder align rowalign columnalign groupalign columnspan rowspan width height depth lquote rquote encoding notation class role aria-label aria-hidden'.split(' '));

  function fallbackSafePreview(html, image, link) {
    const inert = document.createElement('template').content.ownerDocument;
    const range = inert.createRange();
    range.selectNodeContents(inert.createElement('div'));
    const parsed = range.createContextualFragment(html || '');
    const output = document.createDocumentFragment();
    function copyAttrs(src, dest, allowSet) {
      for (const attr of src.attributes) {
        if (allowSet.has(attr.name)) dest.setAttribute(attr.name, attr.value);
      }
    }
    function copy(node, target, depth, inMath) {
      if (node.nodeType === Node.TEXT_NODE) { target.append(node.textContent); return; }
      if (node.nodeType !== Node.ELEMENT_NODE || depth > 120) return;
      const name = node.localName;
      if (ignoredTags.has(name)) return;
      if (!inMath && name === 'img' && typeof image === 'function') { target.append(image(node)); return; }
      if (!inMath && name === 'a' && typeof link === 'function') { target.append(link(node)); return; }
      let next = target;
      let childInMath = inMath;
      if (name === 'math' || (inMath && allowedMathTags.has(name))) {
        next = document.createElementNS(mathMLNS, name);
        copyAttrs(node, next, allowedMathAttrs);
        target.append(next);
        childInMath = true;
      } else if (allowedHTMLTags.has(name)) {
        next = document.createElement(name);
        copyAttrs(node, next, allowedHTMLAttrs);
        target.append(next);
        childInMath = false;
      }
      for (const child of node.childNodes) copy(child, next, depth + 1, childInMath);
    }
    for (const child of parsed.childNodes) copy(child, output, 0, false);
    return output;
  }

  function parseAuthorsInput(raw) {
    return String(raw || '').split(/[,，\n]/).map(s => s.trim()).filter(Boolean);
  }

  function localMonth(date) {
    return date.getFullYear() + '-' + String(date.getMonth() + 1).padStart(2, '0');
  }

  function literalPattern(text) {
    return new RegExp(text.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'), 'giu');
  }

  function hitForCopy(original, copy, pattern) {
    if (!copy) return original;
    const fields = {
      title: copy.title,
      summary: copy.summary,
      body: copy.body,
      slug: copy.slug,
      tags: copy.tags?.join(' · '),
      categories: copy.categories?.join(' · ')
    };
    for (const [field, value] of Object.entries(fields)) {
      if (typeof value !== 'string') continue;
      pattern.lastIndex = 0;
      const match = pattern.exec(value);
      if (match) {
        const at = match.index;
        return { field, start: at, match: match[0], snippet: value.slice(Math.max(0, at - 25), at + match[0].length + 50) };
      }
    }
    if (!original) return null;
    const value = fields[original.field];
    if (typeof value !== 'string' || value.slice(original.start, original.start + original.match.length) === original.match) {
      return original;
    }
    return null;
  }

  function groupKeyForArticle(item, groupBy, ui = identityUI) {
    if (groupBy === 'folder') {
      if (item.localDraft) return ui("本地草稿");
      if (typeof item.folder === 'string') return item.folder || ui("根目录");
      if (typeof item.relativeDirectory === 'string') return item.relativeDirectory || ui("根目录");
      if (item.route) {
        const parts = item.route.replace(/^\/+|\/+$/g, '').split('/');
        if (parts.length > 1) return parts.slice(0, -1).join('/');
      }
      return ui("根目录");
    }
    if (groupBy === 'date') {
      const raw = item.date || item.updatedAt;
      if (raw) {
        const month = typeof raw === 'string' && /^(\d{4}-(?:0[1-9]|1[0-2]))-\d{2}(?:T|$)/.exec(raw)?.[1];
        if (month) return month;
        return ui("未知日期");
      }
      const routeMatch = typeof item.route === 'string' && item.route.match(/\/(\d{4})\/(\d{2})\//);
      if (routeMatch) return routeMatch[1] + '-' + routeMatch[2];
      return ui("未知日期");
    }
    return '';
  }

  function formattedRange(kind, text, start, end, ui = identityUI, formatLines = null) {
    const selection = text.slice(start, end);
    if (/^h[1-6]$/.test(kind) || ['quote', 'bullet', 'numbered', 'task'].includes(kind)) {
      const lineFormatter = formatLines || (typeof window !== 'undefined' ? window.RepoPressWriting?.formatLines : null);
      return typeof lineFormatter === 'function' ? lineFormatter(kind, text, start, end) : null;
    }
    if (kind === 'link') {
      const label = selection || ui("链接文字");
      const address = 'https://';
      const replacement = '[' + label + '](' + address + ')';
      const selectFrom = start + (selection ? label.length + 3 : 1);
      return { from: start, to: end, replacement, selectFrom, selectTo: selectFrom + (selection ? address.length : label.length) };
    }
    if (kind === 'codeblock') {
      if (selection && start >= 4 && text.slice(start - 4, start) === '```\n' && text.slice(end, end + 4) === '\n```') {
        return { from: start - 4, to: end + 4, replacement: selection, selectFrom: start - 4, selectTo: end - 4 };
      }
      const inner = selection || '';
      const prefix = (start > 0 && text[start - 1] !== '\n' ? '\n' : '') + '```\n';
      const suffix = '\n```' + (end < text.length && text[end] !== '\n' ? '\n' : '');
      const replacement = prefix + inner + suffix;
      return { from: start, to: end, replacement, selectFrom: start + prefix.length, selectTo: start + prefix.length + inner.length };
    }
    if (kind === 'table') {
      const col1 = ui("列 1"), col2 = ui("列 2"), cell = ui("内容");
      const prefix = start > 0 && text[start - 1] !== '\n' ? '\n' : '';
      const table = '| ' + col1 + ' | ' + col2 + ' |\n| --- | --- |\n| ' + cell + ' | ' + cell + ' |';
      const suffix = end < text.length && text[end] !== '\n' ? '\n' : '';
      const replacement = prefix + table + suffix;
      return { from: start, to: end, replacement, selectFrom: start + prefix.length + 2, selectTo: start + prefix.length + 2 + col1.length };
    }
    if (kind === 'callout') {
      const content = selection || ui("提示内容");
      const prefix = (start > 0 && text[start - 1] !== '\n' ? '\n' : '') + '> [!NOTE]\n> ';
      const replacement = prefix + content.replace(/\n/g, '\n> ');
      const tail = end < text.length && text[end] !== '\n' ? '\n' : '';
      return { from: start, to: end, replacement: replacement + tail, selectFrom: start + prefix.length, selectTo: start + replacement.length };
    }
    let mark;
    if (kind === 'bold') mark = '**';
    else if (kind === 'italic') mark = '*';
    else if (kind === 'strike') mark = '~~';
    else if (kind === 'code') {
      const runs = selection.match(/`+/g) || [];
      mark = '`'.repeat(runs.reduce((n, run) => Math.max(n, run.length), 0) + 1);
    } else return null;
    const surrounded = selection && start >= mark.length && text.slice(start - mark.length, start) === mark &&
      text.slice(end, end + mark.length) === mark &&
      (kind !== 'italic' || (text[start - 2] !== '*' && text[end + 1] !== '*'));
    if (surrounded) {
      return {
        from: start - mark.length,
        to: end + mark.length,
        replacement: selection,
        selectFrom: start - mark.length,
        selectTo: end - mark.length
      };
    }
    const padding = kind === 'code' && (selection.startsWith('`') || selection.endsWith('`')) ? ' ' : '';
    const before = mark + padding;
    return {
      from: start,
      to: end,
      replacement: before + selection + padding + mark,
      selectFrom: start + before.length,
      selectTo: end + before.length
    };
  }

  function looksLikeDelimitedTable(text) {
    if (!text || text.length > 512 * 1024) return false;
    const lines = text.replace(/\r\n?/g, '\n').split('\n').filter(line => line.trim().length > 0);
    if (lines.length < 2) return false;
    const tsv = lines.every(line => line.includes('\t'));
    if (tsv) return true;
    const csvCounts = lines.map(line => (line.match(/,/g) || []).length);
    return csvCounts[0] >= 1 && csvCounts.every(c => c === csvCounts[0]);
  }

  function countWritingUnits(text) {
    if (!text) return 0;
    let count = 0;
    const units = /\p{Ideographic}|(?:(?!\p{Ideographic})[\p{L}\p{N}])(?:(?!\p{Ideographic})[\p{L}\p{N}\p{M}])*/gu;
    while (units.exec(text)) count++;
    return count;
  }

  // The closing run must match the opener and have only trailing whitespace.
  function fenceAfterLine(line, active) {
    const marker = /^[ \t]{0,3}(`{3,}|~{3,})(.*?)(?:\r)?$/u.exec(line);
    if (!marker) return active;
    if (!active) return marker[1];
    return marker[1][0] === active[0] && marker[1].length >= active.length &&
      /^[ \t]*$/u.test(marker[2]) ? null : active;
  }

  function extractHeadings(text) {
    if (typeof text !== 'string' || !text) return [];
    const headings = [];
    let start = 0;
    let fence = null;
    for (const line of text.split('\n')) {
      const wasFenced = fence;
      fence = fenceAfterLine(line, fence);
      if (!wasFenced && !fence) {
        const match = /^[ \t]{0,3}(#{1,6})[ \t]+(.+?)(?:[ \t]+#+)?[ \t]*\r?$/u.exec(line);
        if (match) headings.push({
          level: match[1].length, title: match[2].trim(), start,
          length: line.endsWith('\r') ? line.length - 1 : line.length
        });
      }
      start += line.length + 1;
    }
    return headings;
  }

  function tableAtCursor(text, cursor) {
    if (typeof text !== 'string' || !Number.isFinite(cursor) || cursor < 0) return null;
    const pos = Math.min(cursor, text.length);
    const cursorStart = pos === 0 ? 0 : text.lastIndexOf('\n', pos - 1) + 1;
    const nextBreak = text.indexOf('\n', pos);
    if (!text.slice(cursorStart, nextBreak < 0 ? text.length : nextBreak).includes('|')) return null;

    let start = 0, blockStart = 0, fence = null;
    const lines = [];
    let activeLine = -1;
    for (;;) {
      const next = text.indexOf('\n', start);
      const line = text.slice(start, next < 0 ? text.length : next);
      const wasFenced = fence;
      fence = fenceAfterLine(line, fence);
      if (wasFenced || fence || !line.includes('|')) {
        if (start === cursorStart) return null;
        if (start > cursorStart) break;
        lines.length = 0;
      } else {
        if (!lines.length) blockStart = start;
        if (start === cursorStart) activeLine = lines.length;
        lines.push(line);
      }
      if (next < 0) break;
      start = next + 1;
    }
    if (lines.length < 2 || !/^\|?\s*:?-{3,}:?\s*(?:\|\s*:?-{3,}:?\s*)*\|?$/u.test(lines[1].trim())) return null;
    return { lines, blockStart, activeLine, column: pos - cursorStart };
  }

  function computeLineStarts(text) {
    const starts = [0];
    if (!text) return starts;
    for (let at = text.indexOf('\n'); at >= 0; at = text.indexOf('\n', at + 1)) starts.push(at + 1);
    return starts;
  }

  function findLineColumn(lineStarts, cursor) {
    let first = 0;
    let last = lineStarts.length;
    while (first + 1 < last) {
      const middle = (first + last) >>> 1;
      if (lineStarts[middle] <= cursor) first = middle;
      else last = middle;
    }
    return { line: first + 1, column: cursor - lineStarts[first] + 1 };
  }

  function diffLineWindow(a, b) {
    let start = 0;
    let tail = 0;
    while (start < a.length && start < b.length && a[start] === b[start]) start++;
    if (start === a.length && start === b.length) {
      return { identical: true, start, tail };
    }
    while (tail < a.length - start && tail < b.length - start &&
      a[a.length - 1 - tail] === b[b.length - 1 - tail]) tail++;
    return { identical: false, start, tail };
  }

  function escapeHTML(value) {
    return String(value || '')
      .replace(/&/g, '&amp;')
      .replace(/</g, '&lt;')
      .replace(/>/g, '&gt;')
      .replace(/"/g, '&quot;');
  }

  function safeExternalURLString(raw) {
    try {
      const parsed = new URL(String(raw || '').trim());
      if (parsed.protocol === 'http:' || parsed.protocol === 'https:') return parsed.href;
    } catch {}
    return null;
  }

  function inlineMarkdownHTML(text) {
    const tokenKey = 'C' + Math.random().toString(36).slice(2, 10) + '_';
    const codeTokens = [];
    let rendered = escapeHTML(String(text || '').replace(/\0/g, '')).replace(/`([^`]+)`/g, (_, code) => {
      const index = codeTokens.push('<code>' + code + '</code>') - 1;
      return '\u0000' + tokenKey + index + '\u0000';
    });
    rendered = rendered
      .replace(/!\[([^\]]*)\]\(([^)\s]+)\)/g, (full, alt, src) => {
        const cleanSrc = safeExternalURLString(src);
        return cleanSrc ? '<img alt="' + alt + '" src="' + escapeHTML(cleanSrc) + '">' : full;
      })
      .replace(/\[([^\]]+)\]\(([^)\s]+)\)/g, (_, label, href) => {
        const cleanHref = safeExternalURLString(href);
        return cleanHref ? '<a href="' + escapeHTML(cleanHref) + '">' + label + '</a>' : label;
      })
      .replace(/\*\*([^*]+)\*\*/g, '<strong>$1</strong>')
      .replace(/__([^_]+)__/g, '<strong>$1</strong>')
      .replace(/~~([^~]+)~~/g, '<del>$1</del>')
      .replace(/(^|[^*])\*([^*]+)\*(?!\*)/g, '$1<em>$2</em>')
      .replace(/(^|[^_])_([^_]+)_(?!_)/g, '$1<em>$2</em>');
    return rendered.replace(new RegExp('\\u0000' + tokenKey + '(\\d+)\\u0000', 'g'), (_, index) => codeTokens[Number(index)] || '');
  }

  function markdownToHTML(markdown) {
    const lines = String(markdown || '').replace(/\r\n?/g, '\n').split('\n');
    const blocks = [];
    let index = 0;
    while (index < lines.length) {
      const line = lines[index];
      if (!line.trim()) { index++; continue; }
      const fence = /^```([^\n]*)$/.exec(line.trim());
      if (fence) {
        const codeLines = [];
        index++;
        while (index < lines.length && !/^```\s*$/.test(lines[index].trim())) {
          codeLines.push(lines[index]);
          index++;
        }
        if (index < lines.length) index++;
        blocks.push('<pre><code>' + escapeHTML(codeLines.join('\n')) + '</code></pre>');
        continue;
      }
      const heading = /^(#{1,6})\s+(.+?)\s*#*$/.exec(line);
      if (heading) {
        const level = heading[1].length;
        blocks.push('<h' + level + '>' + inlineMarkdownHTML(heading[2]) + '</h' + level + '>');
        index++;
        continue;
      }
      if (/^(?:[-*_]\s*){3,}$/.test(line.trim())) {
        blocks.push('<hr>');
        index++;
        continue;
      }
      if (/^>\s?/.test(line)) {
        const quoteLines = [];
        while (index < lines.length && /^>\s?/.test(lines[index])) {
          quoteLines.push(lines[index].replace(/^>\s?/, ''));
          index++;
        }
        blocks.push('<blockquote><p>' + quoteLines.map(inlineMarkdownHTML).join('<br>') + '</p></blockquote>');
        continue;
      }
      if (/^[-+*]\s+/.test(line)) {
        const items = [];
        while (index < lines.length && /^[-+*]\s+/.test(lines[index])) {
          const itemText = lines[index].replace(/^[-+*]\s+/, '');
          items.push('<li>' + inlineMarkdownHTML(itemText) + '</li>');
          index++;
        }
        blocks.push('<ul>' + items.join('') + '</ul>');
        continue;
      }
      if (/^\d+[.)]\s+/.test(line)) {
        const items = [];
        while (index < lines.length && /^\d+[.)]\s+/.test(lines[index])) {
          const itemText = lines[index].replace(/^\d+[.)]\s+/, '');
          items.push('<li>' + inlineMarkdownHTML(itemText) + '</li>');
          index++;
        }
        blocks.push('<ol>' + items.join('') + '</ol>');
        continue;
      }
      const paraLines = [];
      while (
        index < lines.length &&
        lines[index].trim() &&
        !/^(?:```|#{1,6}\s+|>\s?|[-+*]\s+|\d+[.)]\s+|(?:[-*_]\s*){3,}$)/.test(lines[index])
      ) {
        paraLines.push(lines[index]);
        index++;
      }
      blocks.push('<p>' + paraLines.map(inlineMarkdownHTML).join('<br>') + '</p>');
    }
    return blocks.join('');
  }

  const exportsObj = {
    createSessionStore,
    stashDiffersFromServer,
    createStash,
    fallbackSafePreview,
    parseAuthorsInput,
    localMonth,
    literalPattern,
    hitForCopy,
    groupKeyForArticle,
    formattedRange,
    looksLikeDelimitedTable,
    countWritingUnits,
    computeLineStarts,
    findLineColumn,
    diffLineWindow,
    tableAtCursor,
    extractHeadings,
    markdownToHTML
  };

  if (typeof window !== 'undefined') window.RepoPressCore = exportsObj;
  if (typeof module !== 'undefined' && module.exports) module.exports = exportsObj;
})();
