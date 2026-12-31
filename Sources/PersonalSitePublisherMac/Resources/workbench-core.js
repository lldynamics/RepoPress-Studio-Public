'use strict';

(() => {
  const identityUI = key => key;

  const { createSessionStore, storageFor } = typeof window !== 'undefined'
    ? window.RepoPressPairing : require('./workbench-pairing.js');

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

  function writingHandoffRow(position, rows, deviceID) {
    if (!position || typeof position.id !== 'string' || !position.id ||
        typeof position.version !== 'string' || !position.version ||
        !Number.isSafeInteger(position.caret) || position.caret < 0 ||
        typeof position.deviceName !== 'string' || typeof position.deviceID !== 'string' ||
        (position.deviceID && position.deviceID === deviceID) ||
        typeof position.savedAt !== 'string' || !Number.isFinite(Date.parse(position.savedAt))) return null;
    return rows.find(row => row.id === position.id && !row.isPrivate &&
      (!row.version || row.version === position.version)) || null;
  }

  // Never apply a position to a newer revision or to text restored from a local checkpoint.
  function writingHandoffTarget(position, doc, text) {
    if (!doc || !position || doc.id !== position.id || !doc.version || doc.version !== position.version ||
        doc.isPrivate || typeof doc.body !== 'string' || text !== doc.body.replace(/\r\n?/gu, '\n')) return null;
    const at = position.caret;
    if (!Number.isSafeInteger(at) || at < 0 || at > text.length ||
        (text.charCodeAt(at) >= 0xdc00 && text.charCodeAt(at) <= 0xdfff)) return null;
    const heading = extractHeadings(text).findLast(item => item.start <= at);
    return { caret: at, heading: heading?.title || '' };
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
      : storageFor(globalThis, 'localStorage');
    const idb = options.indexedDB !== undefined
      ? options.indexedDB
      : storageFor(globalThis, 'indexedDB');
    const capture = () => options.fence?.capture() ?? (() => true);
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
      const current = capture();
      if (!current()) return;
      try {
        if (localStore) localStore.setItem(fallbackPrefix + record.draftId, JSON.stringify(record));
      } catch {}
      const db = await openDB();
      if (!db || !current()) return;
      try { db.transaction(storeName, 'readwrite').objectStore(storeName).put(record); } catch {}
    }

    async function copies(id) {
      const current = capture();
      if (!current()) return [];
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
      if (db && current()) {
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
      if (!current()) return [];
      return Array.from(found.values()).sort((a, b) => b.savedAt - a.savedAt);
    }

    async function remove(checkpoint, savedCopy) {
      const current = capture();
      if (!current() || !checkpoint) return;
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
      if (!db || !current()) return;
      try {
        const store = db.transaction(storeName, 'readwrite').objectStore(storeName);
        const request = store.get(key);
        request.onsuccess = () => { if (current() && matches(request.result)) store.delete(key); };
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

  // Both previews rebuild only permitted nodes from the inert template document.
  function fallbackSafePreview(html, image, link, writing) {
    const inert = document.createElement('template').content.ownerDocument;
    const range = inert.createRange();
    range.selectNodeContents(inert.createElement('div'));
    const parsed = range.createContextualFragment(html || '');
    const output = document.createDocumentFragment();
    function copyAttrs(src, dest, allowSet) {
      for (const attr of src.attributes) {
        const name = writing ? attr.name.toLowerCase() : attr.name;
        if (allowSet.has(name) || (writing && allowSet === allowedMathAttrs && name === 'title')) {
          dest.setAttribute(attr.name, attr.value);
        }
      }
    }
    function copy(node, target, depth, inMath) {
      if (node.nodeType === Node.TEXT_NODE) { target.append(node.textContent); return; }
      if (node.nodeType !== Node.ELEMENT_NODE || depth > 120) return;
      const name = node.localName;
      if (ignoredTags.has(name) || (!inMath && writing?.replace(node, target))) return;
      if (!inMath && name === 'img' && typeof image === 'function') { target.append(image(node)); return; }
      if (!inMath && name === 'a' && typeof link === 'function') { target.append(link(node)); return; }
      let next = target;
      let childInMath = inMath;
      if (name === 'math' || (inMath && allowedMathTags.has(name))) {
        next = document.createElementNS(mathMLNS, name);
        copyAttrs(node, next, allowedMathAttrs);
        target.append(next);
        childInMath = true;
      } else if (allowedHTMLTags.has(name) || (writing && name === 'section')) {
        next = document.createElement(name);
        copyAttrs(node, next, allowedHTMLAttrs);
        writing?.decorate(node, next);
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
    if (kind === 'indent' || kind === 'outdent') {
      const lineStart = text.lastIndexOf('\n', Math.max(0, start - 1)) + 1;
      const lineEndIdx = text.indexOf('\n', end);
      const lineEnd = lineEndIdx === -1 ? text.length : lineEndIdx;
      const block = text.slice(lineStart, lineEnd);
      const lines = block.split('\n');
      let firstDelta = 0;
      let totalDelta = 0;
      const updated = lines.map((line, idx) => {
        if (kind === 'indent') {
          if (idx === 0) firstDelta = 2;
          totalDelta += 2;
          return '  ' + line;
        }
        const match = line.match(/^(\t| {1,2})/);
        if (!match) return line;
        const removed = match[1].length;
        if (idx === 0) firstDelta = -removed;
        totalDelta -= removed;
        return line.slice(removed);
      });
      const replacement = updated.join('\n');
      if (replacement === block) return null;
      return {
        from: lineStart,
        to: lineEnd,
        replacement,
        selectFrom: Math.max(lineStart, start + firstDelta),
        selectTo: Math.max(lineStart, end + totalDelta)
      };
    }
    if (kind === 'moveUp' || kind === 'moveDown') {
      const lineStart = text.lastIndexOf('\n', Math.max(0, start - 1)) + 1;
      const lineEndIdx = text.indexOf('\n', end);
      const lineEnd = lineEndIdx === -1 ? text.length : lineEndIdx;
      const block = text.slice(lineStart, lineEnd);
      if (kind === 'moveUp') {
        if (lineStart === 0) return null;
        const prevStart = text.lastIndexOf('\n', Math.max(0, lineStart - 2)) + 1;
        const prevLine = text.slice(prevStart, lineStart - 1);
        const shift = -(lineStart - prevStart);
        return {
          from: prevStart,
          to: lineEnd,
          replacement: block + '\n' + prevLine,
          selectFrom: start + shift,
          selectTo: end + shift
        };
      }
      if (lineEnd >= text.length) return null;
      const nextEndIdx = text.indexOf('\n', lineEnd + 1);
      const nextEnd = nextEndIdx === -1 ? text.length : nextEndIdx;
      const nextLine = text.slice(lineEnd + 1, nextEnd);
      const shift = nextLine.length + 1;
      return {
        from: lineStart,
        to: nextEnd,
        replacement: nextLine + '\n' + block,
        selectFrom: start + shift,
        selectTo: end + shift
      };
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

  function writingTabs(rows, pins, opened, currentID) {
    const known = new Set(rows.map(row => row.id));
    if (currentID) known.add(currentID);
    return Array.from(new Set([...pins, ...opened, currentID])).filter(id => known.has(id));
  }

  function moveWritingTab(ids, id, target) {
    const from = ids.indexOf(id), to = ids.indexOf(target);
    if (from < 0 || to < 0 || from === to) return ids;
    const moved = ids.slice();
    moved.splice(from, 1);
    moved.splice(to, 0, id);
    return moved;
  }

  // Repeated headings are matched in reading order. Only monotone anchors
  // can be used both ways without jumping backwards during a scroll.
  function chapterAnchors(left, right) {
    const key = h => h.level + ':' + h.title.trim().toLowerCase();
    const positions = new Map();
    for (const h of extractHeadings(right).reverse()) {
      const label = key(h);
      if (!positions.has(label)) positions.set(label, []);
      positions.get(label).push(h.start);
    }
    const pairs = [];
    for (const heading of extractHeadings(left)) {
      const candidates = positions.get(key(heading));
      if (!candidates) continue;
      while (candidates.length && candidates.at(-1) <= (pairs.at(-1)?.[1] ?? -1)) candidates.pop();
      if (candidates.length) pairs.push([heading.start, candidates.pop()]);
    }
    return pairs;
  }

  function chapterPosition(points, offset, reverse = false) {
    const from = reverse ? 1 : 0, to = 1 - from;
    for (let i = 1; i < points.length; i++) {
      const start = points[i - 1], end = points[i];
      if (offset > end[from]) continue;
      const progress = Math.max(0, offset - start[from]) / (end[from] - start[from]);
      return start[to] + progress * (end[to] - start[to]);
    }
    return points.at(-1)[to];
  }

  // Bounded look-ahead keeps unrelated long articles off a quadratic diff path.
  function comparisonChanges(saved, editing, limit = 600) {
    const a = saved.split('\n'), b = editing.split('\n');
    const { start, tail } = diffLineWindow(a, b);
    const endA = a.length - tail, endB = b.length - tail;
    const rows = [];
    let i = start, j = start;
    while ((i < endA || j < endB) && rows.length < limit) {
      if (i < endA && j < endB && a[i] === b[j]) { i++; j++; continue; }
      let del = i < endA ? 1 : 0, add = j < endB ? 1 : 0;
      for (let k = 1; k <= 24 && del && add; k++) {
        if (i+k < endA && a[i+k] === b[j]) { del = k; add = 0; break; }
        if (j+k < endB && b[j+k] === a[i]) { add = k; del = 0; break; }
        if (i+k < endA && j+k < endB && a[i+k] === b[j+k]) break;
      }
      while (del-- && rows.length < limit) rows.push({ kind: 'removed', line: i+1, text: a[i++] });
      while (add-- && rows.length < limit) rows.push({ kind: 'added', line: j+1, text: b[j++] });
    }
    return { rows, truncated: i < endA || j < endB };
  }

  function matchesWritingFilter(scope, item, local, pinned) {
    const draft = local?.siteDraft ?? item.siteDraft;
    switch (scope) {
      case 'siteDraft': return !item.localDraft && draft === true;
      case 'article': return !item.localDraft && draft === false;
      case 'ready': case 'published': case 'pushed':
        return !item.localDraft && draft === false && item.articleState === scope;
      case 'pendingChanges': case 'attention': case 'checkFailed':
        return !item.localDraft && item.reviewMatch === scope;
      case 'localOnly': return Boolean(item.localDraft);
      case 'private': return Boolean(local?.isPrivate ?? item.isPrivate);
      case 'unsaved': return Boolean(local);
      case 'pinned': return pinned;
      default: return true;
    }
  }

  function compareWritingRows(a, b, sort) {
    const direction = sort.endsWith('Asc') ? 1 : -1;
    if (sort.startsWith('title')) {
      const title = entry => (entry.local?.title ?? entry.item.title ?? '').toLocaleLowerCase();
      return direction * title(a).localeCompare(title(b));
    }
    const timestamp = ({ item, local }) => {
      const date = sort.startsWith('date') && (local?.date || item.date);
      return Date.parse(date || item.updatedAt || '') || 0;
    };
    return direction * (timestamp(a) - timestamp(b));
  }

  // Keep ancestor lookup bounded even when the cursor moves in a long document.
  function headingIndex(text) {
    const parents = [];
    return extractHeadings(text).map(heading => {
      while (parents.length && parents.at(-1).level >= heading.level) parents.pop();
      const entry = { ...heading, parent: parents.at(-1) };
      parents.push(entry);
      return entry;
    });
  }

  function headingPath(index, cursor) {
    let lo = 0, hi = index.length;
    while (lo < hi) {
      const mid = (lo + hi) >>> 1;
      if (index[mid].start <= cursor) lo = mid + 1;
      else hi = mid;
    }
    const path = [];
    for (let item = index[lo - 1]; item; item = item.parent) path.unshift(item);
    return path;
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

  // History offsets and textarea selections are both UTF-16. A newline is
  // always a word boundary, including when adjacent combining marks change.
  function writingMetrics(text, previous, edit) {
    if (!previous || !edit || previous.text.length + edit.added.length - edit.removed.length !== text.length) {
      return { text, count: countWritingUnits(text), lineStarts: computeLineStarts(text) };
    }
    const starts = previous.lineStarts;
    const first = findLineColumn(starts, edit.start).line - 1;
    const resume = findLineColumn(starts, edit.start + edit.removed.length).line;
    const from = starts[first];
    const to = resume < starts.length ? starts[resume] - 1 : previous.text.length;
    const shift = text.length - previous.text.length;
    const changed = text.slice(from, to + shift);
    const count = (from === 0 && to === previous.text.length ? 0 :
      previous.count - countWritingUnits(previous.text.slice(from, to))) + countWritingUnits(changed);
    const lineStarts = starts.slice(0, first + 1);
    for (let at = changed.indexOf('\n'); at >= 0; at = changed.indexOf('\n', at + 1)) {
      lineStarts.push(from + at + 1);
    }
    for (let i = resume; i < starts.length; i++) lineStarts.push(starts[i] + shift);
    return { text, count, lineStarts };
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

  function safeExternalURLString(raw, base) {
    try {
      const text = String(raw || '').trim();
      if (!text) return null;
      const parsed = new URL(text, base || undefined);
      if (!parsed.username && !parsed.password && (parsed.protocol === 'http:' || parsed.protocol === 'https:')) {
        return parsed.href;
      }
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

  function extractPairingCode(raw) {
    const trimmed = String(raw || '').trim();
    if (!trimmed) return '';
    // Handle pasted full URL or terminal line containing #code=... or ?code=...
    const urlMatch = trimmed.match(/https?:\/\/[^\s]+/i);
    const candidate = urlMatch ? urlMatch[0] : trimmed;
    const paramMatch = candidate.match(/[#?&]code=([0-9a-zA-Z_-]{8,256})/);
    if (paramMatch) return paramMatch[1].trim();
    return trimmed;
  }

  function buildMarkdownTable({ cols = 3, rows = 2, align = 'left', headers = [] } = {}) {
    const safeCols = Math.max(2, Math.min(6, Math.floor(Number(cols) || 3)));
    const safeRows = Math.max(1, Math.min(8, Math.floor(Number(rows) || 2)));
    const cleanCell = text => String(text || '').replace(/[\r\n]+/g, ' ').replace(/\|/g, '\\|').trim();
    const sep = align === 'center' ? ':---:' : (align === 'right' ? '---:' : '---');
    const headCells = [];
    for (let c = 0; c < safeCols; c += 1) {
      const custom = Array.isArray(headers) ? cleanCell(headers[c]) : '';
      headCells.push(custom || ('列 ' + (c + 1)));
    }
    const lines = [
      '| ' + headCells.join(' | ') + ' |',
      '| ' + Array(safeCols).fill(sep).join(' | ') + ' |'
    ];
    for (let r = 0; r < safeRows; r += 1) {
      lines.push('| ' + Array(safeCols).fill('内容').join(' | ') + ' |');
    }
    return lines.join('\n');
  }

  function buildCodeBlock({ language = '', code = '' } = {}) {
    const lang = String(language || '').trim().replace(/[^a-zA-Z0-9_+#.-]+/g, '').slice(0, 32);
    const content = String(code || '').replace(/\r\n?/g, '\n');
    let maxTicks = 2;
    for (const m of content.matchAll(/`{3,}/g)) {
      if (m[0].length > maxTicks) maxTicks = m[0].length;
    }
    const fence = '`'.repeat(maxTicks + 1);
    return fence + lang + '\n' + content + '\n' + fence;
  }

  function buildCalloutBlock({ kind = 'NOTE', title = '', body = '' } = {}) {
    const allowed = new Set(['NOTE', 'TIP', 'IMPORTANT', 'WARNING', 'CAUTION', 'LETTER']);
    const safeKind = allowed.has(String(kind || '').toUpperCase()) ? String(kind).toUpperCase() : 'NOTE';
    const cleanTitle = String(title || '').replace(/[\r\n]+/g, ' ').trim();
    const header = '> [!' + safeKind + ']' + (cleanTitle ? ' ' + cleanTitle : '');
    const rawLines = String(body || '').replace(/\r\n?/g, '\n').split('\n');
    const bodyLines = rawLines.map(line => (line.trim() ? '> ' + line : '>'));
    return [header, ...bodyLines].join('\n');
  }

  function buildDetailsBlock({ summary = '', body = '' } = {}) {
    const safeSummary = String(summary || '点击展开').replace(/[\r\n]+/g, ' ').replace(/[<>]/g, '').trim() || '点击展开';
    const content = String(body || '').replace(/\r\n?/g, '\n').trim();
    return '<details>\n<summary>' + safeSummary + '</summary>\n\n' + content + '\n</details>';
  }

  function nextFootnoteIndex(bodyText) {
    const lines = String(bodyText || '').replace(/\r\n?/g, '\n').split('\n');
    let fence = null;
    let maxNum = 0;
    for (const line of lines) {
      const marker = /^[ \t]{0,3}(`{3,}|~{3,})(.*)$/.exec(line);
      if (fence) {
        if (marker && marker[1][0] === fence[0] && marker[1].length >= fence.length && !marker[2].trim()) fence = null;
        continue;
      }
      if (marker) { fence = marker[1]; continue; }
      for (const m of line.matchAll(/\[\^(\d+)\]/g)) {
        const n = Number.parseInt(m[1], 10);
        if (Number.isFinite(n) && n > maxNum) maxNum = n;
      }
    }
    return maxNum + 1;
  }

  function buildFootnoteInsertion({ bodyText = '', noteText = '' } = {}) {
    const number = nextFootnoteIndex(bodyText);
    const cleanNote = String(noteText || '').replace(/[\r\n]+/g, ' ').trim();
    return {
      number,
      reference: '[^' + number + ']',
      definition: '[^' + number + ']: ' + (cleanNote || '补充说明')
    };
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

  function recordBodyEdit(history, current, inputType, selection, after, now) {
    if (!history) return;
    const previous = history.text;
    if (current === previous) return;
    let start = 0;
    const prefixLimit = Math.min(previous.length, current.length, selection?.[0] ?? Infinity);
    while (start < prefixLimit && previous.charCodeAt(start) === current.charCodeAt(start)) start++;
    let oldEnd = previous.length;
    let newEnd = current.length;
    while (oldEnd > start && newEnd > start && previous.charCodeAt(oldEnd - 1) === current.charCodeAt(newEnd - 1)) {
      oldEnd--;
      newEnd--;
    }
    const step = {
      start, removed: previous.slice(start, oldEnd), added: current.slice(start, newEnd),
      before: selection || [start, oldEnd, 'none'], after
    };
    const last = history.undo[history.undo.length - 1];
    const typing = inputType === 'insertText' && !step.removed && !step.added.includes('\n');
    if (typing && history.typedAt && now - history.typedAt < 800 && last &&
        last.start + last.added.length === start && !last.removed) {
      last.added += step.added;
      last.after = step.after;
    } else {
      history.undo.push(step);
    }
    history.typedAt = typing ? now : 0;
    history.redo.length = 0;
    history.text = current;
    let units = history.undo.reduce((sum, item) => sum + item.added.length + item.removed.length, 0);
    while (history.undo.length > 100 || (units > 2 * 1024 * 1024 && history.undo.length > 1)) {
      const dropped = history.undo.shift();
      units -= dropped.added.length + dropped.removed.length;
    }
    return step;
  }

  const exportsObj = {
    createSessionStore, createStash, stashDiffersFromServer, writingHandoffRow, writingHandoffTarget,
    formatShortDate, localMonth, parseAuthorsInput, normalizeTags, groupKeyForArticle,
    recordBodyEdit, countWritingUnits, writingMetrics, computeLineStarts, findLineColumn,
    writingTabs, moveWritingTab, matchesWritingFilter, compareWritingRows,
    headingIndex, headingPath, extractHeadings, fenceAfterLine, chapterAnchors, chapterPosition,
    comparisonChanges, diffLineWindow, literalPattern, hitForCopy, extractPairingCode,
    fallbackSafePreview, escapeHTML, safeExternalURLString, markdownToHTML,
    formattedRange, looksLikeDelimitedTable, tableAtCursor, buildMarkdownTable,
    buildCodeBlock, buildCalloutBlock, buildDetailsBlock, nextFootnoteIndex, buildFootnoteInsertion
  };

  if (typeof window !== 'undefined') window.RepoPressCore = exportsObj;
  if (typeof module !== 'undefined' && module.exports) module.exports = exportsObj;
})();
