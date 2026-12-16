import core from '../PersonalSitePublisherMac/Resources/workbench-core.js';

export const extractOutline = core.extractHeadings;

const SLASH_SNIPPETS = [
  { key: 'h1', title: '/h1', detail: '一级标题 · H1', replacement: '# ', selectOffset: 2 },
  { key: 'h2', title: '/h2', detail: '二级标题 · H2', replacement: '## ', selectOffset: 3 },
  { key: 'h3', title: '/h3', detail: '三级标题 · H3', replacement: '### ', selectOffset: 4 },
  { key: 'quote', title: '/quote', detail: '引用块', replacement: '> ', selectOffset: 2 },
  { key: 'task', title: '/task', detail: '任务列表', replacement: '- [ ] ', selectOffset: 6 },
  { key: 'list', title: '/list', detail: '无序列表', replacement: '- ', selectOffset: 2 },
  { key: 'ol', title: '/ol', detail: '有序列表', replacement: '1. ', selectOffset: 3 },
  { key: 'code', title: '/code', detail: '代码块', replacement: '```\n\n```', selectOffset: 4 },
  { key: 'table', title: '/table', detail: 'Markdown 表格', replacement: '| 列 1 | 列 2 |\n| --- | --- |\n| 内容 | 内容 |', selectOffset: 2, selectLength: 3 },
  { key: 'callout', title: '/callout', detail: '提示块', replacement: '> [!NOTE]\n> ', selectOffset: 12 },
  { key: 'hr', title: '/hr', detail: '分割线', replacement: '---\n', selectOffset: 4 }
];

const CODE_LANGUAGES = [
  'swift', 'javascript', 'typescript', 'python', 'bash', 'sh', 'json', 'yaml',
  'toml', 'html', 'css', 'sql', 'rust', 'go', 'c', 'cpp', 'java', 'kotlin',
  'markdown', 'mermaid', 'diff', 'dockerfile', 'nginx'
];

function splitPipes(line) {
  let trimmed = line.trim();
  if (trimmed.startsWith('|')) trimmed = trimmed.slice(1);
  if (trimmed.endsWith('|') && !trimmed.endsWith('\\|')) trimmed = trimmed.slice(0, -1);
  const cells = [];
  let current = '';
  for (let i = 0; i < trimmed.length; i++) {
    if (trimmed[i] === '\\' && trimmed[i + 1] === '|') {
      current += '\\|';
      i++;
    } else if (trimmed[i] === '|') {
      cells.push(current.trim());
      current = '';
    } else {
      current += trimmed[i];
    }
  }
  cells.push(current.trim());
  return cells;
}

function locateTable(text, cursorPos) {
  const block = core.tableAtCursor(text, cursorPos);
  if (!block) return null;
  const { lines, activeLine, column, blockStart } = block;
  const lineText = lines[activeLine];
  let colIndex = 0;
  for (let i = 0; i < column; i++) {
    if (lineText[i] === '|' && lineText[i - 1] !== '\\') colIndex++;
  }
  if (colIndex > 0 && /^\s*\|/u.test(lineText)) colIndex--;

  const headerCells = splitPipes(lines[0]);
  const delimCells = splitPipes(lines[1]);
  const bodyRows = lines.slice(2).map(splitPipes);
  const colCount = bodyRows.reduce((n, row) => Math.max(n, row.length), Math.max(headerCells.length, delimCells.length));
  // A rectangular table this large already exceeds the editable document budget.
  if ((bodyRows.length + 2) * colCount * 3 > 1024 * 1024) return null;
  const padRow = row => Array.from({ length: colCount }, (_, idx) => row[idx] ?? '');
  const alignments = Array.from({ length: colCount }, (_, idx) => {
    const token = (delimCells[idx] || '---').trim();
    const left = token.startsWith(':');
    const right = token.endsWith(':');
    if (left && right) return 'center';
    if (right) return 'right';
    if (left) return 'left';
    return 'none';
  });

  const rows = [padRow(headerCells), ...bodyRows.map(padRow)];
  const newline = lines[0].endsWith('\r') ? '\r\n' : '\n';
  // Leave the final CRLF in the document, outside the replaced table.
  const rawLength = lines.reduce((sum, line) => sum + line.length + 1, -1);
  return {
    rows, alignments, newline,
    activeLine, activeRowIndex: Math.max(0, activeLine - 1),
    activeColIndex: Math.min(colCount - 1, colIndex),
    rangeStart: blockStart,
    rangeLength: rawLength - (lines.at(-1).endsWith('\r') ? 1 : 0)
  };
}

function formatTable(rows, alignments, newline = '\n', targetRow = 0, targetCol = 0) {
  const colCount = alignments.length;
  const widths = Array.from({ length: colCount }, (_, c) => {
    const align = alignments[c];
    let w = align === 'center' ? 5 : align === 'left' || align === 'right' ? 4 : 3;
    for (const row of rows) w = Math.max(w, (row[c] ?? '').length);
    return w;
  });
  const lineLength = widths.reduce((sum, width) => sum + width + 3, 1);
  if ((lineLength + newline.length) * (rows.length + 1) - newline.length > 1024 * 1024) return null;
  const formatRow = row => '| ' + Array.from({ length: colCount }, (_, c) => (row[c] ?? '').padEnd(widths[c], ' ')).join(' | ') + ' |';
  const delimRow = '| ' + Array.from({ length: colCount }, (_, c) => {
    const w = widths[c];
    const align = alignments[c] || 'none';
    if (align === 'center') return ':' + '-'.repeat(w - 2) + ':';
    if (align === 'right') return '-'.repeat(w - 1) + ':';
    if (align === 'left') return ':' + '-'.repeat(w - 1);
    return '-'.repeat(w);
  }).join(' | ') + ' |';

  const outputLines = [formatRow(rows[0]), delimRow, ...rows.slice(1).map(formatRow)];
  const lineIndex = targetRow === 0 ? 0 : targetRow + 1;
  const columnOffset = widths.slice(0, targetCol).reduce((sum, width) => sum + width + 3, 2);
  return {
    text: outputLines.join(newline),
    selection: {
      location: lineIndex * (lineLength + newline.length) + columnOffset,
      length: (rows[targetRow][targetCol] ?? '').length
    }
  };
}

export function editGFMTable({ bodyMarkdown, location, command }) {
  if (typeof bodyMarkdown !== 'string' || typeof location !== 'number') {
    return { edited: false };
  }
  const table = locateTable(bodyMarkdown, location);
  if (!table) return { edited: false };

  const { rows, alignments } = table;
  let targetRow = table.activeRowIndex;
  let targetCol = table.activeColIndex;
  const colCount = alignments.length;

  switch (command) {
    case 'insertRowAbove': {
      const insertAt = Math.max(1, targetRow);
      rows.splice(insertAt, 0, Array(colCount).fill(''));
      targetRow = insertAt;
      break;
    }
    case 'insertRowBelow': {
      const insertAt = targetRow + 1;
      rows.splice(insertAt, 0, Array(colCount).fill(''));
      targetRow = insertAt;
      break;
    }
    case 'deleteRow': {
      if (targetRow < 1) return { edited: false };
      const delIdx = targetRow;
      rows.splice(delIdx, 1);
      targetRow = Math.min(delIdx, rows.length - 1);
      break;
    }
    case 'insertColumnBefore': {
      for (const r of rows) r.splice(targetCol, 0, '');
      alignments.splice(targetCol, 0, 'none');
      break;
    }
    case 'insertColumnAfter': {
      const at = targetCol + 1;
      for (const r of rows) r.splice(at, 0, '');
      alignments.splice(at, 0, 'none');
      targetCol = at;
      break;
    }
    case 'deleteColumn': {
      if (alignments.length <= 1) return { edited: false };
      for (const r of rows) r.splice(targetCol, 1);
      alignments.splice(targetCol, 1);
      targetCol = Math.min(targetCol, alignments.length - 1);
      break;
    }
    case 'alignLeft':
      alignments[targetCol] = 'left';
      break;
    case 'alignCenter':
      alignments[targetCol] = 'center';
      break;
    case 'alignRight':
      alignments[targetCol] = 'right';
      break;
    case 'alignNone':
      alignments[targetCol] = 'none';
      break;
    case 'moveRowUp': {
      if (targetRow <= 1) return { edited: false };
      const [moved] = rows.splice(targetRow, 1);
      rows.splice(targetRow - 1, 0, moved);
      targetRow -= 1;
      break;
    }
    case 'moveRowDown': {
      if (targetRow < 1 || targetRow >= rows.length - 1) return { edited: false };
      const [moved] = rows.splice(targetRow, 1);
      rows.splice(targetRow + 1, 0, moved);
      targetRow += 1;
      break;
    }
    case 'moveColumnLeft': {
      if (targetCol <= 0) return { edited: false };
      for (const r of rows) {
        const [cell] = r.splice(targetCol, 1);
        r.splice(targetCol - 1, 0, cell);
      }
      const [al] = alignments.splice(targetCol, 1);
      alignments.splice(targetCol - 1, 0, al);
      targetCol -= 1;
      break;
    }
    case 'moveColumnRight': {
      if (targetCol >= colCount - 1) return { edited: false };
      for (const r of rows) {
        const [cell] = r.splice(targetCol, 1);
        r.splice(targetCol + 1, 0, cell);
      }
      const [al] = alignments.splice(targetCol, 1);
      alignments.splice(targetCol + 1, 0, al);
      targetCol += 1;
      break;
    }
    case 'format':
      break;
    case 'navigateForward': {
      if (targetCol + 1 < colCount) {
        targetCol++;
      } else if (targetRow + 1 < rows.length) {
        targetRow++;
        targetCol = 0;
      } else {
        rows.push(Array(colCount).fill(''));
        targetRow = rows.length - 1;
        targetCol = 0;
      }
      break;
    }
    case 'navigateBackward': {
      if (targetCol > 0) {
        targetCol--;
      } else if (targetRow > 0) {
        targetRow--;
        targetCol = colCount - 1;
      }
      break;
    }
    default:
      return { edited: false };
  }

  const formatted = formatTable(rows, alignments, table.newline, targetRow, targetCol);
  if (!formatted) return { edited: false };
  const span = formatted.selection;
  return {
    edited: true,
    replacement: formatted.text,
    range: { location: table.rangeStart, length: table.rangeLength },
    selection: { location: table.rangeStart + span.location, length: span.length },
    context: {
      inTable: true,
      rowIndex: targetRow ? targetRow + 1 : 0,
      isSeparatorRow: false, columnAlignment: alignments[targetCol],
      columnIndex: targetCol,
      rowCount: rows.length,
      columnCount: alignments.length,
      canDeleteRow: targetRow > 0,
      canDeleteColumn: alignments.length > 1,
      canMoveRowUp: targetRow > 1,
      canMoveRowDown: targetRow >= 1 && targetRow < rows.length - 1,
      canMoveColumnLeft: targetCol > 0,
      canMoveColumnRight: targetCol < alignments.length - 1
    }
  };
}

export function tableContextAtCursor({ bodyMarkdown, location }) {
  if (typeof bodyMarkdown !== 'string' || typeof location !== 'number') {
    return { inTable: false };
  }
  const table = locateTable(bodyMarkdown, location);
  if (!table) return { inTable: false };
  return {
    inTable: true,
    rowIndex: table.activeLine,
    isSeparatorRow: table.activeLine === 1,
    columnAlignment: table.alignments[table.activeColIndex],
    columnIndex: table.activeColIndex,
    rowCount: table.rows.length,
    columnCount: table.alignments.length,
    canDeleteRow: table.activeRowIndex > 0,
    canDeleteColumn: table.alignments.length > 1,
    canMoveRowUp: table.activeRowIndex > 1,
    canMoveRowDown: table.activeRowIndex >= 1 && table.activeRowIndex < table.rows.length - 1,
    canMoveColumnLeft: table.activeColIndex > 0,
    canMoveColumnRight: table.activeColIndex < table.alignments.length - 1
  };
}

function parseCSVLine(line, delimiter) {
  const cells = [];
  let current = '';
  let inQuotes = false;
  for (let i = 0; i < line.length; i++) {
    const ch = line[i];
    if (inQuotes) {
      if (ch === '"' && line[i + 1] === '"') {
        current += '"';
        i++;
      } else if (ch === '"') {
        inQuotes = false;
      } else {
        current += ch;
      }
    } else if (ch === '"' && current === '') {
      inQuotes = true;
    } else if (ch === delimiter) {
      cells.push(current.trim().replace(/\|/gu, '\\|'));
      current = '';
    } else {
      current += ch;
    }
  }
  if (inQuotes) return null;
  cells.push(current.trim().replace(/\|/gu, '\\|'));
  return cells;
}

export function convertDelimitedTablePaste({ text, location = 0, length = 0 }) {
  if (typeof text !== 'string' || !text.trim()) return { converted: false };
  const rawLines = text.replace(/\r\n?/gu, '\n').trim().split('\n').filter(l => l.trim().length > 0);
  if (rawLines.length < 2 || rawLines.length > 500) return { converted: false };

  const delimiter = rawLines.every(l => l.includes('\t')) ? '\t' : (rawLines.every(l => l.includes(',')) ? ',' : null);
  if (!delimiter) return { converted: false };

  const parsedRows = [];
  for (const line of rawLines) {
    const cells = delimiter === '\t'
      ? line.split('\t').map(c => c.trim().replace(/\|/gu, '\\|'))
      : parseCSVLine(line, ',');
    if (!cells || cells.length < 2) return { converted: false };
    parsedRows.push(cells);
  }
  const expectedCols = parsedRows[0].length;
  if (!parsedRows.every(r => r.length === expectedCols)) return { converted: false };

  const formatted = formatTable(parsedRows, Array(expectedCols).fill('none'));
  if (!formatted) return { converted: false };
  return {
    converted: true,
    replacement: formatted.text,
    range: { location, length },
    selection: { location: location + formatted.text.length, length: 0 }
  };
}

export function* matchingArticles(articles, lowercaseQuery) {
  for (const article of articles) {
    if (!lowercaseQuery || (article.title || '').toLowerCase().includes(lowercaseQuery) ||
        (article.route || '').toLowerCase().includes(lowercaseQuery)) yield article;
  }
}

export function buildCompletions({ trigger, query = '', bodyMarkdown = '', cursor = 0, articles = [],
  searchArticles = q => matchingArticles(articles, q), libraryItems = [], customSnippets = [], assets = [] }) {
  const q = String(query || '').toLowerCase();
  const safeCursor = Math.max(0, Math.min(bodyMarkdown.length, Number(cursor) || 0));
  const lineStart = safeCursor === 0 ? 0 : bodyMarkdown.lastIndexOf('\n', safeCursor - 1) + 1;
  const before = bodyMarkdown.slice(lineStart, safeCursor);

  if (trigger === '/') {
    const token = '/' + query;
    const idx = before.lastIndexOf(token);
    if (idx < 0) return { candidates: [] };
    const start = lineStart + idx;
    const len = safeCursor - start;
    const mergedSnippets = [
      ...SLASH_SNIPPETS,
      ...customSnippets.map(s => ({
        key: String(s.key || s.title || '').replace(/^\/+/u, '').toLowerCase(),
        title: '/' + String(s.key || s.title || '').replace(/^\/+/u, ''),
        detail: s.detail || s.title || '自定义片段',
        replacement: String(s.body || ''),
        selectOffset: String(s.body || '').length
      }))
    ];
    const candidates = mergedSnippets
      .filter(s => !q || s.key.includes(q) || s.detail.toLowerCase().includes(q))
      .slice(0, 16)
      .map(s => ({
        title: s.title,
        detail: s.detail,
        replacement: s.replacement,
        expectedText: token,
        range: { location: start, length: len },
        selection: { location: start + s.selectOffset, length: s.selectLength || 0 }
      }));
    return { candidates };
  }

  if (trigger === '](') {
    const idx = before.lastIndexOf('](');
    if (idx < 0) return { candidates: [] };
    const start = lineStart + idx + 2;
    const len = safeCursor - start;
    const expectedText = bodyMarkdown.slice(start, safeCursor);
    const candidates = (Array.isArray(assets) ? assets : [])
      .filter(a => !q || String(a.url || a.path || '').toLowerCase().includes(q) || String(a.name || '').toLowerCase().includes(q))
      .slice(0, 12)
      .map(a => {
        const replacement = a.url || a.path;
        return {
          title: a.name || replacement,
          detail: replacement,
          replacement,
          expectedText,
          range: { location: start, length: len },
          selection: { location: start + replacement.length, length: 0 }
        };
      });
    return { candidates };
  }

  if (trigger === '```') {
    const token = '```' + query;
    const start = lineStart;
    const len = safeCursor - start;
    const candidates = CODE_LANGUAGES
      .filter(lang => !q || lang.startsWith(q) || lang.includes(q))
      .slice(0, 12)
      .map(lang => {
        const replacement = `\`\`\`${lang}\n\n\`\`\``;
        return {
          title: lang,
          detail: 'Code block',
          replacement,
          expectedText: token,
          range: { location: start, length: len },
          selection: { location: start + 3 + lang.length + 1, length: 0 }
        };
      });
    return { candidates };
  }

  if (trigger === '[[') {
    const idx = before.lastIndexOf('[[');
    if (idx < 0) return { candidates: [] };
    const start = lineStart + idx;
    const len = safeCursor - start;
    const expectedText = bodyMarkdown.slice(start, safeCursor);
    const candidates = [];

    if (query.startsWith('#')) {
      const anchorQ = query.slice(1).toLowerCase();
      for (const heading of extractOutline(bodyMarkdown)) {
        if (!anchorQ || heading.title.toLowerCase().includes(anchorQ)) {
          const slug = heading.title.toLowerCase().replace(/[^\p{L}\p{N}]+/gu, '-').replace(/^-|-$/gu, '');
          const replacement = `[${heading.title}](#${slug})`;
          candidates.push({
            title: `#${heading.title}`,
            detail: `H${heading.level}`,
            replacement,
            expectedText,
            range: { location: start, length: len },
            selection: { location: start + replacement.length, length: 0 }
          });
        }
      }
    } else {
      const limit = 12;
      const format = items => {
        for (const item of items) {
          const title = item.title || '';
          const route = item.route || '';
          const replacement = route ? `[${title}](${route})` : `[[${title}]]`;
          candidates.push({
            title,
            detail: route || item.folder || '',
            replacement,
            expectedText,
            range: { location: start, length: len },
            selection: { location: start + replacement.length, length: 0 }
          });
          if (candidates.length >= limit) break;
        }
        return { candidates };
      };
      const items = searchArticles(q, limit);
      return items instanceof Promise ? items.then(format) : format(items);
    }
    return { candidates };
  }

  if (trigger === '@') {
    const token = '@' + query;
    const idx = before.lastIndexOf(token);
    if (idx < 0) return { candidates: [] };
    const start = lineStart + idx;
    const len = safeCursor - start;
    const candidates = libraryItems
      .filter(item => !q || (item.title || '').toLowerCase().includes(q))
      .slice(0, 12)
      .map(item => {
        const replacement = item.sourceURL ? `[${item.title}](${item.sourceURL})` : `> ${item.title}`;
        return {
          title: item.title,
          detail: item.sourceName || 'Library',
          replacement,
          expectedText: token,
          documentID: item.id,
          revisionID: item.revisionID,
          quotedExcerpt: item.excerpt || '',
          range: { location: start, length: len },
          selection: { location: start + replacement.length, length: 0 }
        };
      });
    return { candidates };
  }

  return { candidates: [] };
}

export function computeLineDiff(oldText, newText, { includeLines = true } = {}) {
  const a = String(oldText ?? '').split('\n');
  const b = String(newText ?? '').split('\n');
  let prefix = 0;
  while (prefix < a.length && prefix < b.length && a[prefix] === b[prefix]) prefix++;
  let aEnd = a.length;
  let bEnd = b.length;
  while (aEnd > prefix && bEnd > prefix && a[aEnd - 1] === b[bEnd - 1]) {
    aEnd--;
    bEnd--;
  }

  const m = aEnd - prefix, n = bEnd - prefix;
  const stride = n + 1;
  let lcs;
  if (m && n && m * n <= 250_000) {
    lcs = new Uint32Array((m + 1) * stride);
    for (let i = m - 1; i >= 0; i--) {
      for (let j = n - 1; j >= 0; j--) {
        const cell = i * stride + j;
        lcs[cell] = a[prefix + i] === b[prefix + j]
          ? 1 + lcs[cell + stride + 1] : Math.max(lcs[cell + stride], lcs[cell + 1]);
      }
    }
  }
  const matched = lcs?.[0] ?? 0;
  const counts = { added: n - matched, removed: m - matched };
  if (!includeLines) return counts;

  const lines = [];
  if (prefix > 2) lines.push({ kind: 'skipped', text: String(prefix - 2) });
  for (let k = Math.max(0, prefix - 2); k < prefix; k++) lines.push({ kind: 'unchanged', text: a[k] });
  let i = 0, j = 0;
  while (lcs && i < m && j < n) {
    const cell = i * stride + j;
    if (a[prefix + i] === b[prefix + j]) {
      lines.push({ kind: 'unchanged', text: a[prefix + i++] });
      j++;
    } else if (lcs[cell + stride] >= lcs[cell + 1]) {
      lines.push({ kind: 'removed', text: a[prefix + i++] });
    } else {
      lines.push({ kind: 'added', text: b[prefix + j++] });
    }
  }
  while (i < m) lines.push({ kind: 'removed', text: a[prefix + i++] });
  while (j < n) lines.push({ kind: 'added', text: b[prefix + j++] });
  const suffix = a.length - aEnd;
  for (let k = aEnd; k < Math.min(a.length, aEnd + 2); k++) lines.push({ kind: 'unchanged', text: a[k] });
  if (suffix > 2) lines.push({ kind: 'skipped', text: String(suffix - 2) });
  return { ...counts, lines };
}

export function formatChineseTypography(markdown) {
  const source = String(markdown ?? '').replace(/\r\n?/gu, '\n');
  const lines = source.split('\n');
  const out = [];
  let fence = null;
  let inMathBlock = false;
  const formatSegment = text => {
    const protectedSpans = [];
    const stash = m => {
      const id = `\u0000P${protectedSpans.length}\u0000`;
      protectedSpans.push(m);
      return id;
    };
    let s = text
      .replace(/`+[^`]*`+/gu, stash)
      .replace(/\$\$[\s\S]*?\$\$/gu, stash)
      .replace(/\$[^\n$]+\$/gu, stash)
      .replace(/!?\[[^\]]*\]\([^)]+\)/gu, stash)
      .replace(/\[\[[^\]]+\]\]/gu, stash)
      .replace(/https?:\/\/\S+/gu, stash);
    // Add space between Han characters and ASCII letters/numbers/percentages
    s = s.replace(/([\p{Script=Han}])([A-Za-z0-9])/gu, '$1 $2');
    s = s.replace(/([A-Za-z0-9%])([\p{Script=Han}])/gu, '$1 $2');
    // Normalize excessive spaces next to full-width CJK punctuation
    s = s.replace(/([，。！？；：、])\s+([\p{Script=Han}A-Za-z0-9])/gu, '$1$2');
    s = s.replace(/\u0000P(\d+)\u0000/gu, (_, idx) => protectedSpans[Number(idx)] ?? '');
    return s;
  };
  for (const line of lines) {
    const fm = /^[ \t]{0,3}(`{3,}|~{3,})/u.exec(line);
    if (fm) {
      if (!fence) fence = { ch: fm[1][0], len: fm[1].length };
      else if (fm[1][0] === fence.ch && fm[1].length >= fence.len && /^[ \t]{0,3}(?:`{3,}|~{3,})[ \t]*$/u.test(line)) fence = null;
      out.push(line);
      continue;
    }
    if (!fence && /^\s*\$\$/u.test(line)) {
      if (!/^\s*\$\$.+\$\$\s*$/u.test(line)) inMathBlock = !inMathBlock;
      out.push(line);
      continue;
    }
    out.push(fence || inMathBlock ? line : formatSegment(line));
  }
  const formatted = out.join('\n');
  return { formatted, changed: formatted !== source };
}

export function analyzeMarkdownDiagnostics(markdown, { knownRoutes = new Set() } = {}) {
  const source = String(markdown ?? '').replace(/\r\n?/gu, '\n');
  const lines = source.split('\n');
  const issues = [];
  let fence = null;
  let fenceStartLine = 0;
  let lastHeadingLevel = 0;
  const seenHeadings = new Set();
  const footnoteDefs = new Set();
  const footnoteRefs = [];
  let offset = 0;

  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    const lineNo = i + 1;
    const fm = /^[ \t]{0,3}(`{3,}|~{3,})/u.exec(line);
    if (fm) {
      if (!fence) { fence = { ch: fm[1][0], len: fm[1].length }; fenceStartLine = lineNo; }
      else if (fm[1][0] === fence.ch && fm[1].length >= fence.len && /^[ \t]{0,3}(?:`{3,}|~{3,})[ \t]*$/u.test(line)) fence = null;
      offset += line.length + 1;
      continue;
    }
    if (fence) { offset += line.length + 1; continue; }

    const fnDef = /^\[\^([A-Za-z0-9_-]{1,64})\]:/u.exec(line);
    if (fnDef) footnoteDefs.add(fnDef[1]);

    const heading = /^[ \t]{0,3}(#{1,6})[ \t]+(.+?)[ \t]*$/u.exec(line);
    if (heading) {
      const level = heading[1].length;
      const title = heading[2].trim();
      if (lastHeadingLevel > 0 && level > lastHeadingLevel + 1) {
        issues.push({
          kind: 'headingSkip', severity: 'warning', line: lineNo, previousLevel: lastHeadingLevel, level,
          message: `标题层级跳跃：从 H${lastHeadingLevel} 直接跳到 H${level}。`,
          quickFix: {
            label: `调整为 H${lastHeadingLevel + 1}`,
            range: { location: offset, length: line.length },
            replacement: `${'#'.repeat(lastHeadingLevel + 1)} ${title}`
          }
        });
      }
      lastHeadingLevel = level;
      const key = title.toLowerCase();
      if (seenHeadings.has(key)) {
        issues.push({ kind: 'duplicateHeading', severity: 'info', line: lineNo, detail: title, message: `重复标题：「${title}」。` });
      }
      seenHeadings.add(key);
    }

    // Missing image alt
    for (const m of line.matchAll(/!\[\s*\]\(([^\s)]+)\)/gu)) {
      const stem = m[1].split('/').pop()?.replace(/\.[^.]+$/u, '').replace(/[-_]+/gu, ' ') || '图片';
      issues.push({
        kind: 'missingAlt', severity: 'warning', line: lineNo, detail: m[1], suggestedAlt: stem,
        message: `图片缺少替代文字（alt）：${m[1]}`,
        quickFix: {
          label: `补充 alt「${stem}」`,
          range: { location: offset + m.index, length: m[0].length },
          replacement: `![${stem}](${m[1]})`
        }
      });
    }

    // Chinese ordered list marker (e.g. "1、项目")
    const cnList = /^([ \t]*)(\d+)、(\s*)(.+)$/u.exec(line);
    if (cnList) {
      issues.push({
        kind: 'chineseOrderedList', severity: 'info', line: lineNo,
        message: '检测到中文顿号有序列表，标准 Markdown 建议使用英文句点。',
        quickFix: {
          label: '转为标准有序列表',
          range: { location: offset, length: line.length },
          replacement: `${cnList[1]}${cnList[2]}. ${cnList[4]}`
        }
      });
    }

    // Footnote references (excluding definitions)
    if (!fnDef) {
      for (const m of line.matchAll(/\[\^([A-Za-z0-9_-]{1,64})\](?!:)/gu)) {
        footnoteRefs.push({ id: m[1], line: lineNo });
      }
    }

    // Bare URLs outside links/code
    const strippedLine = line.replace(/`[^`]*`/gu, '').replace(/!?\[[^\]]*\]\([^)]+\)/gu, '');
    for (const m of strippedLine.matchAll(/(?:^|\s)(https?:\/\/[^\s<>()]+)(?=\s|$)/gu)) {
      issues.push({
        kind: 'bareURL', severity: 'info', line: lineNo, detail: m[1],
        message: `检测到裸露链接：${m[1]}`
      });
    }

    // Broken wikilinks when knownRoutes provided
    if (knownRoutes && knownRoutes.size) {
      for (const m of line.matchAll(/\[\[([^\]|#\n]+?)(?:\|[^\]\n]+)?\]\]/gu)) {
        const slug = '/' + m[1].trim().toLowerCase().replace(/[^\p{L}\p{N}/_-]+/gu, '-').replace(/^-+|-+$/gu, '');
        if (!knownRoutes.has(slug) && !knownRoutes.has(m[1].trim().toLowerCase())) {
          issues.push({ kind: 'brokenWikilink', severity: 'warning', line: lineNo, detail: m[1].trim(), message: `未找到双链目标：[[${m[1].trim()}]]` });
        }
      }
    }

    offset += line.length + 1;
  }

  if (fence) {
    issues.push({
      kind: 'unclosedFence', severity: 'error', line: fenceStartLine,
      message: `第 ${fenceStartLine} 行开始的代码围栏未闭合。`,
      quickFix: {
        label: '在文末补全围栏闭合',
        range: { location: source.length, length: 0 },
        replacement: `\n${fence.ch.repeat(fence.len)}\n`
      }
    });
  }
  for (const ref of footnoteRefs) {
    if (!footnoteDefs.has(ref.id)) {
      issues.push({
        kind: 'undefinedFootnote', severity: 'warning', line: ref.line, detail: ref.id,
        message: `脚注引用 [^${ref.id}] 缺少对应定义。`,
        quickFix: {
          label: `在文末添加 [^${ref.id}] 定义`,
          range: { location: source.length, length: 0 },
          replacement: `\n\n[^${ref.id}]: `
        }
      });
    }
  }
  return { issues, count: issues.length };
}

// Shared by publication, attachment editing and the media usage index.
const imageDefinition = /^ {0,3}\[([^\]]+)\]:\s*(?:<([^>]+)>|(\S+))/du;
const imagePattern = /!\[([^\]]*)\](?:\(\s*(?:<([^>]+)>|((?:[^\s()]|\([^()]*\))+))(?:\s+["']([^"']*)["'])?\s*\)|\[([^\]]*)\])?/dgu;

function markdownLinesOutsideCode(body, { imageDefinitions = false } = {}) {
  let fence;
  return String(body || '').split('\n').map(source => {
    if (fence) {
      const closing = /^ {0,3}(`{3,}|~{3,})\s*$/u.exec(source);
      if (closing?.[1].startsWith(fence)) fence = null;
      return { source, text: '' };
    }
    fence = /^ {0,3}(`{3,}|~{3,})/u.exec(source)?.[1];
    if (fence) return { source, text: '' };
    // Preserve UTF-16 offsets for edits, including when an example precedes a real image.
    const text = source.replace(/(`+)[^`]*?\1/gu, span => ' '.repeat(span.length));
    return { source, text, definition: imageDefinitions ? imageDefinition.exec(text) : undefined };
  });
}

// Keep the first UTF-16 selection per rule, without echoing private body text.
// Matches EditorialPreflight in the Mac workbench.
export function editorialPreflight(body, draftID) {
  const marker = /(?:^ {0,3}(?:(?:[-*+]|\d{1,6}[.)]|#{1,6})[ \t]+)?|(?<=[\[【(（{])|(?<![\p{L}\p{N}_/])(?=(?:TODO|FIXME|TBD|待补充|待确认|待补图|待核实)[ \t]*[:：]))(TODO|FIXME|TBD|待补充|待确认|待补图|待核实)(?=[ \t]*(?:$|[:：\]】)）}]))/dgiu;
  const nonProse = /^ {0,3}(?:[>#|*+!{<\[\-~]|\d{1,6}[.)][ \t])/u;
  const markers = { count: 0 };
  const repeats = { count: 0 };
  const conflicts = { count: 0 };
  let opening;
  function record(group, line, location, length) {
    if (group.count++ === 0) Object.assign(group, { line, range: { location, length } });
  }
  function inspectConflict(source, line, start) {
    // A row of '=' can be a Setext heading. Require a matching opening
    // and closing run as well. An optional diff3 base section is ordinary text.
    const run = /^(?:<{7,}|={7,}|>{7,})(?=\s|$)/u.exec(source)?.[0];
    if (!run) return;
    if (run[0] === '<') {
      opening = { line, start, width: run.length, separated: false };
    } else if (opening?.width === run.length) {
      if (run[0] === '=') {
        if (!source.slice(run.length).trim()) opening.separated = true;
      } else {
        if (opening.separated) record(conflicts, opening.line, opening.start, opening.width);
        opening = undefined;
      }
    }
  }
  let previous, paragraph, inComment = false, offset = 0, line = 0;
  function finishParagraph() {
    if (!paragraph) return;
    const { prose, line, start, end } = paragraph;
    const value = prose ? body.slice(start, end).trim() : '';
    if (value.length >= 16 && value === previous) record(repeats, line, start, end - start);
    previous = value;
    paragraph = null;
  }
  for (const row of markdownLinesOutsideCode(body)) {
    line++;
    const start = offset;
    offset += row.source.length + 1;
    const source = row.source.replace(/\r$/u, '');
    const text = row.text.replace(/\r$/u, '');
    if (!source.trim()) {
      finishParagraph();
      continue;
    }
    paragraph ??= { start, line, prose: true };
    paragraph.end = start + source.length;
    const indented = /^(?: {4}|\t)/u.test(source);
    if (source !== text || indented || nonProse.test(source)) paragraph.prose = false;
    if (!text) continue;
    if (inComment || text.includes('<!--')) {
      inComment = !text.includes('-->');
      paragraph.prose = false;
      continue;
    }
    if (indented) continue;
    inspectConflict(source, line, start);
    for (const match of text.matchAll(marker)) {
      record(markers, line, start + match.indices[1][0], match[1].length);
    }
  }
  finishParagraph();
  const issues = [];
  const common = { severity: 'warning', source: 'article', field: 'body', draftID };
  if (conflicts.count) issues.push({
    ...common, title: '正文残留 Git 冲突标记', range: conflicts.range,
    message: '发现 ' + conflicts.count + ' 处未清理的冲突段，首处在第 ' + conflicts.line + ' 行。请核对两侧内容，保留所需版本并删除冲突标记。'
  });
  if (markers.count) issues.push({
    ...common, title: '正文有待处理标记', range: markers.range,
    message: '发现 ' + markers.count + ' 处编辑标记，首处在第 ' + markers.line + ' 行。请核对是否仍需补充内容。'
  });
  if (repeats.count) issues.push({
    ...common, title: '相邻段落重复', range: repeats.range,
    message: '发现 ' + repeats.count + ' 处重复，第 ' + repeats.line + ' 行起的段落与上一段相同。请核对是否重复粘贴。'
  });
  return issues;
}

export function rewriteMarkdownImagePaths(body, rewrite) {
  return markdownLinesOutsideCode(body, { imageDefinitions: true }).map(({ source, text, definition }) => {
    const matches = definition ? [definition] : [...text.matchAll(imagePattern)];
    for (const match of matches.reverse()) {
      const range = match.indices[2] ?? match.indices[3];
      if (!range) continue;
      const [start, end] = range;
      source = source.slice(0, start) + rewrite(source.slice(start, end)) + source.slice(end);
    }
    return source;
  }).join('\n');
}

export function extractMarkdownImages(body) {
  const definitions = new Map();
  const key = label => label.trim().replace(/\s+/gu, ' ').toLowerCase();
  const lines = markdownLinesOutsideCode(body, { imageDefinitions: true });
  for (const { definition } of lines) {
    if (!definition) continue;
    const label = key(definition[1]);
    if (!definitions.has(label)) definitions.set(label, definition[2] || definition[3]);
  }
  const refs = [];
  let lineStart = 0;
  for (const [idx, { source, text }] of lines.entries()) {
    const start = lineStart;
    lineStart += source.length + 1;
    for (const match of text.matchAll(imagePattern)) {
      const [, alt, angle, inline, caption, label] = match;
      const rawPath = angle || inline || definitions.get(key(label || alt));
      if (!rawPath) continue;
      refs.push({
        line: idx + 1, location: start + match.index, standalone: source.trim() === match[0], alt, rawPath,
        caption: caption || '', fullMatch: match[0]
      });
    }
  }
  return refs;
}
