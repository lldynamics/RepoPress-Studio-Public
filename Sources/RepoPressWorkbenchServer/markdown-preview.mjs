import { randomBytes } from 'node:crypto';

const MAX_BLOCKQUOTE_DEPTH = 16;

function escapeHTML(value) {
  return String(value ?? '')
    .replace(/&/gu, '&amp;')
    .replace(/</gu, '&lt;')
    .replace(/>/gu, '&gt;')
    .replace(/"/gu, '&quot;');
}

function escapeAttr(value) {
  return escapeHTML(value).replace(/'/gu, '&#39;');
}

function sanitizeURL(raw, { allowMailto = false } = {}) {
  const value = String(raw ?? '').trim();
  if (!value || /[\u0000-\u001f\u007f]/u.test(value)) return null;
  if (value.startsWith('//') || value.startsWith('/\\') || value.startsWith('\\')) return null;
  if (value.startsWith('#') || value.startsWith('/') || value.startsWith('./') || value.startsWith('../')) {
    if (value.startsWith('/') && /^\/[^?#]*\\/u.test(value)) return null;
    return value;
  }
  const schemeMatch = /^([a-zA-Z][a-zA-Z0-9+.-]*):/u.exec(value);
  if (!schemeMatch) {
    // Relative path without scheme (e.g., images/foo.png or sibling.md).
    return value;
  }
  const scheme = schemeMatch[1].toLowerCase();
  if (scheme === 'http' || scheme === 'https') return value;
  if (allowMailto && scheme === 'mailto') return value;
  return null;
}

function createInlineContext() {
  const nonce = randomBytes(8).toString('hex');
  return {
    tokenPrefix: `\u0000T${nonce}_`,
    tokenSuffix: '\u0000',
    tokenRe: new RegExp(`\\u0000T${nonce}_(\\d+)\\u0000`, 'gu')
  };
}

function tokenizeInlineCode(input, stash) {
  const firstTick = input.indexOf('`');
  if (firstTick === -1) return input;
  const len = input.length;
  const runsByLength = new Map();
  for (let k = firstTick; k < len;) {
    if (input.charCodeAt(k) === 96) {
      let runEnd = k + 1;
      while (runEnd < len && input.charCodeAt(runEnd) === 96) runEnd++;
      const count = runEnd - k;
      let list = runsByLength.get(count);
      if (!list) {
        list = [];
        runsByLength.set(count, list);
      }
      list.push(k);
      k = runEnd;
    } else {
      k++;
    }
  }
  const nextCursor = new Map();
  const chunks = [];
  let plainStart = 0;
  let i = firstTick;
  while (i < len) {
    if (input.charCodeAt(i) === 96) {
      let tickEnd = i + 1;
      while (tickEnd < len && input.charCodeAt(tickEnd) === 96) tickEnd++;
      const tickCount = tickEnd - i;
      const positions = runsByLength.get(tickCount);
      let cursor = nextCursor.get(tickCount) ?? 0;
      while (cursor < positions.length && positions[cursor] <= i) cursor++;
      nextCursor.set(tickCount, cursor);
      if (cursor < positions.length) {
        const closeIdx = positions[cursor];
        nextCursor.set(tickCount, cursor + 1);
        if (i > plainStart) chunks.push(input.slice(plainStart, i));
        let inner = input.slice(tickEnd, closeIdx);
        if (inner.length >= 2 && inner.startsWith(' ') && inner.endsWith(' ') && /\S/u.test(inner)) {
          inner = inner.slice(1, -1);
        }
        chunks.push(stash(`<code>${escapeHTML(inner)}</code>`));
        i = closeIdx + tickCount;
        plainStart = i;
        continue;
      }
      i = tickEnd;
      continue;
    }
    i++;
  }
  if (!chunks.length) return input;
  if (plainStart < len) chunks.push(input.slice(plainStart));
  return chunks.join('');
}

function tokenizeInlineMath(input, stash) {
  const firstDollar = input.indexOf('$');
  if (firstDollar === -1) return input;
  const len = input.length;
  const doubleCloses = [];
  const singleCloses = [];
  for (let j = Math.max(1, firstDollar + 1); j < len; j++) {
    if (input.charCodeAt(j) !== 36) continue;
    if (j >= 2 && j < len - 1 && input.charCodeAt(j + 1) === 36 && input.charCodeAt(j - 1) !== 92) {
      doubleCloses.push(j);
    }
    if (input.charCodeAt(j - 1) !== 92 && !/\s/u.test(input[j - 1]) && !/\d/u.test(input[j + 1] || '')) {
      singleCloses.push(j);
    }
  }
  let doubleCursor = 0;
  let singleCursor = 0;
  let lineEnd = -1;
  const chunks = [];
  let plainStart = 0;
  let i = firstDollar;
  while (i < len) {
    if (input.charCodeAt(i) === 36 && (i === 0 || input.charCodeAt(i - 1) !== 92)) {
      if (input.charCodeAt(i + 1) === 36) {
        while (doubleCursor < doubleCloses.length && doubleCloses[doubleCursor] < i + 2) doubleCursor++;
        if (doubleCursor < doubleCloses.length && doubleCloses[doubleCursor] > i + 2) {
          const closeIdx = doubleCloses[doubleCursor];
          doubleCursor++;
          if (i > plainStart) chunks.push(input.slice(plainStart, i));
          chunks.push(stash(escapeHTML(input.slice(i, closeIdx + 2))));
          i = closeIdx + 2;
          plainStart = i;
          continue;
        }
      } else if (i + 1 < len && !/\s/u.test(input[i + 1])) {
        if (i >= lineEnd) {
          lineEnd = input.indexOf('\n', i);
          if (lineEnd === -1) lineEnd = len;
        }
        while (singleCursor < singleCloses.length && singleCloses[singleCursor] < i + 1) singleCursor++;
        if (singleCursor < singleCloses.length && singleCloses[singleCursor] < lineEnd && singleCloses[singleCursor] > i + 1) {
          const closeIdx = singleCloses[singleCursor];
          singleCursor++;
          if (i > plainStart) chunks.push(input.slice(plainStart, i));
          chunks.push(stash(escapeHTML(input.slice(i, closeIdx + 1))));
          i = closeIdx + 1;
          plainStart = i;
          continue;
        }
      }
    }
    i++;
  }
  if (!chunks.length) return input;
  if (plainStart < len) chunks.push(input.slice(plainStart));
  return chunks.join('');
}

function renderInline(raw, inlineContext) {
  const { tokenPrefix, tokenSuffix, tokenRe, footnotes } = inlineContext;
  const tokens = [];
  const stash = html => {
    const idx = tokens.push(html) - 1;
    return `${tokenPrefix}${idx}${tokenSuffix}`;
  };

  // Strip null bytes so user input can never forge internal token placeholders.
  let text = String(raw ?? '').replace(/\0/gu, '');

  // Preserve inline code spans and math spans linearly (avoiding backtracking).
  text = tokenizeInlineCode(text, stash);
  text = tokenizeInlineMath(text, stash);

  // Disjoint labels stop at either bracket. An incomplete destination cannot rescan the next ](.
  // Extract images and links before escaping to avoid double-escaping URLs/titles.
  text = text.replace(/!\[([^[\]]*)\]\(((?:(?!\]\()[^\s)])+)(?:\s+"([^"\n]*)")?\)/gu, (full, alt, src, title) => {
    const safeSrc = sanitizeURL(src, { allowMailto: false });
    if (!safeSrc) return escapeHTML(full);
    const titleAttr = title ? ` title="${escapeAttr(title)}"` : '';
    return stash(`<img src="${escapeAttr(inlineContext.imageURL?.(safeSrc) ?? safeSrc)}" alt="${escapeAttr(alt)}"${titleAttr}>`);
  });

  // Wikilinks: [[Target]] or [[Target|Display Label]]
  text = text.replace(/\[\[([^[\]|\n]+)(?:\|([^[\]\n]+))?\]\]/gu, (_full, target, label) => {
    const cleanTarget = target.trim();
    const display = (label ?? target).trim();
    if (!cleanTarget) return '';
    const href = cleanTarget.startsWith('#')
      ? '#' + cleanTarget.slice(1).toLowerCase().replace(/[^\p{L}\p{N}]+/gu, '-').replace(/^-|-$/gu, '')
      : '/' + cleanTarget.toLowerCase().replace(/[^\p{L}\p{N}/_-]+/gu, '-').replace(/^[-/]+|(?<!-)-+$/gu, '');
    return stash(`<a class="wikilink" data-wiki-target="${escapeAttr(cleanTarget)}" href="${escapeAttr(href)}">${escapeHTML(display)}</a>`);
  });

  // Footnote inline references: [^id]
  if (footnotes && footnotes.defs.size) {
    text = text.replace(/\[\^([A-Za-z0-9_-]{1,64})\]/gu, (full, id) => {
      if (!footnotes.defs.has(id)) return full;
      let num = footnotes.order.get(id);
      const anchorID = num ? '' : ` id="fnref-${escapeAttr(id)}"`;
      if (!num) {
        num = footnotes.order.size + 1;
        footnotes.order.set(id, num);
      }
      return stash(`<sup class="footnote-ref"><a href="#fn-${escapeAttr(id)}"${anchorID}>[${num}]</a></sup>`);
    });
  }

  text = text.replace(/\[([^[\]]+)\]\(((?:(?!\]\()[^\s)])+)(?:\s+"([^"\n]*)")?\)/gu, (full, label, href, title) => {
    const safeHref = sanitizeURL(href, { allowMailto: true });
    if (!safeHref) return escapeHTML(label);
    const titleAttr = title ? ` title="${escapeAttr(title)}"` : '';
    return stash(`<a href="${escapeAttr(safeHref)}"${titleAttr}>${escapeHTML(label)}</a>`);
  });

  text = escapeHTML(text);

  text = text
    .replace(/\*\*([^*]+)\*\*/gu, '<strong>$1</strong>')
    .replace(/__([^_]+)__/gu, '<strong>$1</strong>')
    .replace(/~~([^~]+)~~/gu, '<del>$1</del>')
    .replace(/(^|[^*])\*([^*]+)\*(?!\*)/gu, '$1<em>$2</em>')
    .replace(/(^|[^_\w])_([^_]+)_(?![_\w])/gu, '$1<em>$2</em>')
    .replace(/ {2}\n/gu, '<br>\n')
    .replace(/\n/gu, '<br>');

  if (!tokens.length) return text;
  tokenRe.lastIndex = 0;
  return text.replace(tokenRe, (_, idx) => tokens[Number(idx)] ?? '');
}

function lineAttr(lineNo, sourceLines) {
  return sourceLines ? ` data-source-line="${lineNo}"` : '';
}

function splitTableCells(line) {
  let trimmed = line.trim();
  if (trimmed.startsWith('|')) trimmed = trimmed.slice(1);
  if (trimmed.endsWith('|') && !trimmed.endsWith('\\|')) trimmed = trimmed.slice(0, -1);
  const cells = [];
  let current = '';
  for (let i = 0; i < trimmed.length; i++) {
    if (trimmed[i] === '\\' && trimmed[i + 1] === '|') {
      current += '|';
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

const TABLE_SEP_RE = /^\|?\s*:?-{3,}:?\s*(?:\|\s*:?-{3,}:?\s*)*\|?$/u;

function parseBlocks(lines, { sourceLines, lineOffset, figures, inlineContext, depth = 0 }) {
  const out = [];
  let i = 0;

  while (i < lines.length) {
    const line = lines[i];
    const trimmed = line.trim();
    const startLine = lineOffset + i + 1;

    if (!trimmed) {
      i++;
      continue;
    }

    // Display math block $$ ... $$
    if (trimmed.startsWith('$$')) {
      if (trimmed.length > 4 && trimmed.endsWith('$$')) {
        out.push(`<p${lineAttr(startLine, sourceLines)}>${escapeHTML(trimmed)}</p>`);
        i++;
        continue;
      }
      const mathLines = [line];
      i++;
      while (i < lines.length) {
        mathLines.push(lines[i]);
        const end = lines[i].trim().endsWith('$$');
        i++;
        if (end) break;
      }
      out.push(`<p${lineAttr(startLine, sourceLines)}>${mathLines.map(escapeHTML).join('<br>')}</p>`);
      continue;
    }

    // Fenced code block (``` or ~~~)
    const fenceMatch = /^[ \t]{0,3}(`{3,}|~{3,})([^\n]*)$/u.exec(line);
    if (fenceMatch) {
      const markerChar = fenceMatch[1][0];
      const markerLen = fenceMatch[1].length;
      const lang = fenceMatch[2].trim().split(/\s+/u)[0]?.replace(/[^a-zA-Z0-9_+-]/gu, '') || '';
      const codeLines = [];
      i++;
      while (i < lines.length) {
        const closeMatch = /^[ \t]{0,3}(`{3,}|~{3,})[ \t]*$/u.exec(lines[i]);
        if (closeMatch && closeMatch[1][0] === markerChar && closeMatch[1].length >= markerLen) {
          i++;
          break;
        }
        codeLines.push(lines[i]);
        i++;
      }
      const cls = lang ? ` class="language-${escapeAttr(lang)}"` : '';
      out.push(`<pre${lineAttr(startLine, sourceLines)}><code${cls}>${escapeHTML(codeLines.join('\n'))}</code></pre>`);
      continue;
    }

    // Horizontal rule
    if (/^[ \t]{0,3}(?:(?:\*[ \t]*){3,}|(?:-[ \t]*){3,}|(?:_[ \t]*){3,})$/u.test(line)) {
      out.push(`<hr${lineAttr(startLine, sourceLines)}>`);
      i++;
      continue;
    }

    // ATX Heading
    const headingMatch = /^[ \t]{0,3}(#{1,6})[ \t]+(.+?)(?:[ \t]+#+)?[ \t]*$/u.exec(line);
    if (headingMatch) {
      const level = headingMatch[1].length;
      out.push(`<h${level}${lineAttr(startLine, sourceLines)}>${renderInline(headingMatch[2].trim(), inlineContext)}</h${level}>`);
      i++;
      continue;
    }

    // GFM Table
    if (line.includes('|') && i + 1 < lines.length && TABLE_SEP_RE.test(lines[i + 1].trim())) {
      const headers = splitTableCells(line);
      const alignments = splitTableCells(lines[i + 1]).map(cell => {
        const left = cell.startsWith(':');
        const right = cell.endsWith(':');
        if (left && right) return 'center';
        if (right) return 'right';
        if (left) return 'left';
        return '';
      });
      i += 2;
      const rows = [];
      while (i < lines.length && lines[i].trim() && lines[i].includes('|') && !/^[ \t]{0,3}(`{3,}|~{3,})/u.test(lines[i])) {
        rows.push(splitTableCells(lines[i]));
        i++;
      }
      const ths = headers.map((h, col) => {
        const cls = alignments[col] ? ` class="align-${alignments[col]}"` : '';
        return `<th${cls}>${renderInline(h, inlineContext)}</th>`;
      }).join('');
      const trs = rows.map(row => {
        const tds = headers.map((_, col) => {
          const cls = alignments[col] ? ` class="align-${alignments[col]}"` : '';
          return `<td${cls}>${renderInline(row[col] ?? '', inlineContext)}</td>`;
        }).join('');
        return `<tr>${tds}</tr>`;
      }).join('');
      out.push(`<table${lineAttr(startLine, sourceLines)}><thead><tr>${ths}</tr></thead><tbody>${trs}</tbody></table>`);
      continue;
    }

    // Blockquote / GitHub Callout (> [!NOTE])
    if (/^[ \t]{0,3}>/u.test(line)) {
      const quoteStart = i;
      const quoteLines = [];
      while (i < lines.length && /^[ \t]{0,3}>/u.test(lines[i])) {
        quoteLines.push(lines[i].replace(/^[ \t]{0,3}>[ \t]?/u, ''));
        i++;
      }
      const calloutMatch = /^\[!(NOTE|TIP|IMPORTANT|WARNING|CAUTION|LETTER)\]\s*(.*)$/iu.exec(quoteLines[0] || '');
      if (calloutMatch) {
        const kind = calloutMatch[1].toLowerCase();
        const rest = calloutMatch[2] ? [calloutMatch[2], ...quoteLines.slice(1)] : quoteLines.slice(1);
        const inner = depth >= MAX_BLOCKQUOTE_DEPTH
          ? `<p>${renderInline(rest.join('\n'), inlineContext)}</p>`
          : parseBlocks(rest, { sourceLines: false, lineOffset: lineOffset + quoteStart + 1, figures, inlineContext, depth: depth + 1 });
        out.push(`<aside class="callout callout-${kind}"${lineAttr(startLine, sourceLines)}><p><strong>${calloutMatch[1].toUpperCase()}</strong></p>${inner}</aside>`);
      } else {
        const inner = depth >= MAX_BLOCKQUOTE_DEPTH
          ? `<p>${renderInline(quoteLines.join('\n'), inlineContext)}</p>`
          : parseBlocks(quoteLines, { sourceLines: false, lineOffset: lineOffset + quoteStart, figures, inlineContext, depth: depth + 1 });
        out.push(`<blockquote${lineAttr(startLine, sourceLines)}>${inner}</blockquote>`);
      }
      continue;
    }

    // Unordered / Task / Ordered list
    const listMatch = /^[ \t]*([-+*]|\d+[.)])[ \t]+(.*)$/u.exec(line);
    if (listMatch) {
      const ordered = /^\d/u.test(listMatch[1]);
      const startNum = ordered ? Number.parseInt(listMatch[1], 10) : 1;
      const tag = ordered ? 'ol' : 'ul';
      const startAttr = ordered && startNum !== 1 ? ` start="${startNum}"` : '';
      const items = [];
      while (i < lines.length) {
        const m = ordered
          ? /^[ \t]*\d+[.)][ \t]+(.*)$/u.exec(lines[i])
          : /^[ \t]*[-+*][ \t]+(.*)$/u.exec(lines[i]);
        if (!m) break;
        const itemLine = lineOffset + i + 1;
        let content = m[1];
        i++;
        while (i < lines.length && /^[ \t]{2,}\S/u.test(lines[i]) && !/^[ \t]*(?:[-+*]|\d+[.)])[ \t]+/u.test(lines[i])) {
          content += '\n' + lines[i].trim();
          i++;
        }
        const taskMatch = !ordered ? /^\[([ xX])\][ \t]+([\s\S]*)$/u.exec(content) : null;
        if (taskMatch) {
          const checked = taskMatch[1].toLowerCase() === 'x' ? ' checked' : '';
          items.push(`<li${lineAttr(itemLine, sourceLines)}><input type="checkbox" disabled${checked}> ${renderInline(taskMatch[2], inlineContext)}</li>`);
        } else {
          items.push(`<li${lineAttr(itemLine, sourceLines)}>${renderInline(content, inlineContext)}</li>`);
        }
      }
      out.push(`<${tag}${startAttr}${lineAttr(startLine, sourceLines)}>${items.join('')}</${tag}>`);
      continue;
    }

    // Safe <details> / <summary> block
    if (/^<details(?:\s+open)?\s*>$/iu.test(trimmed)) {
      const isOpen = /\bopen\b/iu.test(trimmed);
      let summaryText = '详情';
      const innerLines = [];
      i++;
      while (i < lines.length && !/^<\/details\s*>$/iu.test(lines[i].trim())) {
        const sumMatch = /^<summary>([\s\S]*?)<\/summary>$/iu.exec(lines[i].trim());
        if (sumMatch) summaryText = sumMatch[1].trim();
        else innerLines.push(lines[i]);
        i++;
      }
      if (i < lines.length && /^<\/details\s*>$/iu.test(lines[i].trim())) i++;
      const innerHTML = depth >= MAX_BLOCKQUOTE_DEPTH
        ? `<p>${renderInline(innerLines.join('\n'), inlineContext)}</p>`
        : parseBlocks(innerLines, { sourceLines: false, lineOffset: lineOffset + i, figures, inlineContext, depth: depth + 1 });
      out.push(`<details${isOpen ? ' open' : ''}${lineAttr(startLine, sourceLines)}><summary>${renderInline(summaryText, inlineContext)}</summary>${innerHTML}</details>`);
      continue;
    }

    // Standalone figure image: ![alt](src "caption")
    const figMatch = /^!\[([^\]]*)\]\(([^\s)]+)(?:\s+"([^"]*)")?\)\s*$/u.exec(trimmed);
    if (figMatch) {
      const alt = figMatch[1];
      const safeSource = sanitizeURL(figMatch[2], { allowMailto: false });
      const caption = figMatch[3] || '';
      if (safeSource) {
        figures.push({ source: safeSource, alt, caption });
        const titleAttr = caption ? ` title="${escapeAttr(caption)}"` : '';
        const figCap = caption ? `<figcaption>${escapeHTML(caption)}</figcaption>` : '';
        out.push(`<figure${lineAttr(startLine, sourceLines)}><img src="${escapeAttr(inlineContext.imageURL?.(safeSource) ?? safeSource)}" alt="${escapeAttr(alt)}"${titleAttr}>${figCap}</figure>`);
      } else {
        out.push(`<p${lineAttr(startLine, sourceLines)}>${escapeHTML(trimmed)}</p>`);
      }
      i++;
      continue;
    }

    // Paragraph (also checks setext heading underline)
    const paraLines = [line];
    i++;
    while (i < lines.length) {
      const next = lines[i];
      const nextTrim = next.trim();
      if (!nextTrim) break;
      if (paraLines.length === 1 && /^[ \t]{0,3}(=+|-+)[ \t]*$/u.test(next)) {
        const level = nextTrim.startsWith('=') ? 1 : 2;
        out.push(`<h${level}${lineAttr(startLine, sourceLines)}>${renderInline(paraLines[0].trim(), inlineContext)}</h${level}>`);
        i++;
        paraLines.length = 0;
        break;
      }
      if (/^[ \t]{0,3}(?:#{1,6}[ \t]|`|~|>|[-+*][ \t]|\d+[.)][ \t]|\$\$)/u.test(next)) break;
      if (next.includes('|') && i + 1 < lines.length && TABLE_SEP_RE.test(lines[i + 1].trim())) break;
      paraLines.push(next);
      i++;
    }
    if (paraLines.length) {
      out.push(`<p${lineAttr(startLine, sourceLines)}>${renderInline(paraLines.join('\n'), inlineContext)}</p>`);
    }
  }

  return out.join('\n');
}

export function renderMarkdownPreview(markdown, { sourceLines = true, imageURL } = {}) {
  const normalized = String(markdown ?? '').replace(/\0/gu, '').replace(/\r\n?/gu, '\n');
  const rawLines = normalized.split('\n');
  // Collect top-level footnote definitions outside fenced code blocks: [^id]: text
  const defs = new Map();
  const bodyLines = [];
  let fence = null;
  for (let i = 0; i < rawLines.length; i++) {
    const line = rawLines[i];
    const fm = /^[ \t]{0,3}(`{3,}|~{3,})/u.exec(line);
    if (fm) {
      if (!fence) fence = { ch: fm[1][0], len: fm[1].length };
      else if (fm[1][0] === fence.ch && fm[1].length >= fence.len && /^[ \t]{0,3}(?:`{3,}|~{3,})[ \t]*$/u.test(line)) fence = null;
      bodyLines.push(line);
      continue;
    }
    if (!fence) {
      const fnMatch = /^\[\^([A-Za-z0-9_-]{1,64})\]:[ \t]*(.*)$/u.exec(line);
      if (fnMatch) {
        const fnText = [fnMatch[2]];
        while (i + 1 < rawLines.length && /^(?: {2,}|\t)\S/u.test(rawLines[i + 1])) {
          fnText.push(rawLines[++i].trim());
        }
        defs.set(fnMatch[1], fnText.join('\n').trim());
        // Preserve line numbering for sourceLines alignment
        for (let k = 0; k < fnText.length; k++) bodyLines.push('');
        continue;
      }
    }
    bodyLines.push(line);
  }
  const figures = [];
  const inlineContext = { ...createInlineContext(), imageURL, footnotes: { defs, order: new Map() } };
  let html = parseBlocks(bodyLines, { sourceLines, lineOffset: 0, figures, inlineContext });
  if (inlineContext.footnotes.order.size) {
    const items = [];
    for (const [id] of inlineContext.footnotes.order) {
      const defBody = renderInline(defs.get(id) || '', { ...createInlineContext(), footnotes: null });
      items.push(`<li id="fn-${escapeAttr(id)}">${defBody} <a href="#fnref-${escapeAttr(id)}" class="footnote-backref">↩</a></li>`);
    }
    html += `\n<section class="footnotes"><hr><ol>${items.join('')}</ol></section>`;
  }
  return { html, figures };
}

export function renderStandaloneHTML({ title = 'Article', summary = '', body = '', lang = 'zh-Hans', imageURL } = {}) {
  const rendered = renderMarkdownPreview(body, { sourceLines: false, imageURL });
  const safeTitle = escapeHTML(title);
  const safeSummary = summary ? `<meta name="description" content="${escapeAttr(summary)}">` : '';
  return `<!doctype html>
<html lang="${escapeAttr(lang)}">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data: https:;">
<title>${safeTitle}</title>
${safeSummary}
<style>
  :root{color-scheme:light dark}
  body{max-width:74ch;margin:2rem auto;padding:0 1.25rem;font:16px/1.75 -apple-system,BlinkMacSystemFont,"PingFang SC","Helvetica Neue",sans-serif}
  h1,h2,h3,h4{line-height:1.35;margin-top:1.6em}
  pre{overflow:auto;padding:.85rem 1rem;border-radius:8px;background:rgba(128,128,128,.12)}
  code{font-family:ui-monospace,SFMono-Regular,Menlo,monospace;font-size:.92em}
  blockquote,aside.callout{margin:1rem 0;padding:.6rem 1rem;border-left:3px solid #6b7280;background:rgba(128,128,128,.07)}
  table{border-collapse:collapse;width:100%;margin:1rem 0}
  th,td{border:1px solid rgba(128,128,128,.35);padding:.45rem .65rem;text-align:left}
  img{max-width:100%;height:auto;border-radius:6px}
  figure{margin:1.2rem 0}figcaption{font-size:.88em;opacity:.75;margin-top:.35rem}
  @media print{body{max-width:none;margin:0;padding:0}}
</style>
</head>
<body>
<article>
<h1>${safeTitle}</h1>
${rendered.html}
</article>
</body>
</html>
`;
}

export function renderRichTextHTML({ title = '', body = '', preset = 'wechat', imageURL } = {}) {
  const target = preset === 'zhihu' ? 'zhihu' : 'wechat';
  const primary = target === 'wechat' ? '#29634d' : '#0066ff';
  const quoteBg = target === 'wechat' ? '#f5f8f6' : '#f6f8fa';
  const rendered = renderMarkdownPreview(body, { sourceLines: false, imageURL });
  let html = rendered.html || '';

  // Isolate <pre>...</pre> blocks before inline styling other tags
  const codeBlocks = [];
  html = html.replace(/<pre\b[^>]*>([\s\S]*?)<\/pre>/giu, (_m, inner) => {
    const idx = codeBlocks.length;
    const styledInner = inner.replace(/<code\b[^>]*>/giu, '<code style="font-family:Menlo,Monaco,Consolas,monospace;font-size:13px;color:#abb2bf;background:transparent;padding:0;">');
    codeBlocks.push(`<pre style="background:#282c34;color:#abb2bf;padding:14px 16px;border-radius:8px;overflow-x:auto;font-size:13px;line-height:1.6;margin:16px 0;">${styledInner}</pre>`);
    return `\u0000CODEBLOCK_${idx}\u0000`;
  });

  // For WeChat Official Accounts, external links are stripped on paste: convert to numbered reference footnotes
  const externalLinks = [];
  if (target === 'wechat') {
    html = html.replace(/<a\b[^>]*href="(https?:\/\/[^"]+)"[^>]*>([\s\S]*?)<\/a>/giu, (_m, href, label) => {
      let num = externalLinks.indexOf(href) + 1;
      if (num === 0) {
        externalLinks.push(href);
        num = externalLinks.length;
      }
      return `<span style="color:${primary};border-bottom:1px dashed ${primary};">${label}</span><sup style="color:${primary};font-size:11px;margin-left:2px;">[${num}]</sup>`;
    });
  } else {
    html = html.replace(/<a\b([^>]*href="https?:\/\/[^"]+"[^>]*)>/giu, `<a$1 style="color:${primary};text-decoration:none;border-bottom:1px solid ${primary};">`);
  }

  const tagRules = [
    [/<h1(?:\s+[^>]*)?>/giu, `<h1 style="font-size:21px;font-weight:700;color:#111;margin:26px 0 14px;padding-bottom:8px;border-bottom:2px solid ${primary};line-height:1.4;">`],
    [/<h2(?:\s+[^>]*)?>/giu, `<h2 style="font-size:18px;font-weight:600;color:#111;margin:24px 0 12px;padding-left:10px;border-left:4px solid ${primary};line-height:1.45;">`],
    [/<h3(?:\s+[^>]*)?>/giu, '<h3 style="font-size:16px;font-weight:600;color:#222;margin:20px 0 10px;line-height:1.45;">'],
    [/<h4(?:\s+[^>]*)?>/giu, '<h4 style="font-size:15px;font-weight:600;color:#333;margin:16px 0 8px;">'],
    [/<p(?:\s+[^>]*)?>/giu, '<p style="margin:12px 0;font-size:15px;line-height:1.8;color:#2b2b2b;">'],
    [/<blockquote(?:\s+[^>]*)?>/giu, `<blockquote style="margin:16px 0;padding:10px 14px;border-left:3px solid ${primary};background:${quoteBg};color:#555;border-radius:4px;">`],
    [/<aside\b[^>]*>/giu, `<section style="margin:16px 0;padding:12px 14px;border-left:3px solid ${primary};background:${quoteBg};border-radius:6px;">`],
    [/<\/aside>/giu, '</section>'],
    [/<ul(?:\s+[^>]*)?>/giu, '<ul style="margin:12px 0;padding-left:22px;line-height:1.8;">'],
    [/<ol(?:\s+[^>]*)?>/giu, '<ol style="margin:12px 0;padding-left:22px;line-height:1.8;">'],
    [/<li(?:\s+[^>]*)?>/giu, '<li style="margin:5px 0;">'],
    [/<code(?:\s+[^>]*)?>/giu, '<code style="font-family:Menlo,Monaco,Consolas,monospace;font-size:13.5px;background:#f3f4f6;color:#c7254e;padding:2px 5px;border-radius:4px;">'],
    [/<table(?:\s+[^>]*)?>/giu, '<table style="border-collapse:collapse;width:100%;margin:16px 0;font-size:14px;">'],
    [/<th(?:\s+[^>]*)?>/giu, '<th style="border:1px solid #d0d7de;background:#f6f8fa;padding:8px 10px;text-align:left;font-weight:600;">'],
    [/<td(?:\s+[^>]*)?>/giu, '<td style="border:1px solid #d0d7de;padding:8px 10px;text-align:left;">'],
    [/<hr(?:\s+[^>]*)?\/?>/giu, '<hr style="border:0;border-top:1px solid #e5e7eb;margin:22px 0;">'],
    [/<img\b([^>]*)>/giu, '<img$1 style="max-width:100%;height:auto;border-radius:6px;display:block;margin:14px auto;">']
  ];
  for (const [pattern, replacement] of tagRules) {
    html = html.replace(pattern, replacement);
  }
  html = html.replace(/\u0000CODEBLOCK_(\d+)\u0000/gu, (_m, idx) => codeBlocks[Number(idx)] || '');

  const headerHTML = title && title.trim()
    ? `<h1 style="font-size:22px;font-weight:700;color:#111;margin:0 0 18px;padding-bottom:10px;border-bottom:2px solid ${primary};line-height:1.4;">${escapeHTML(title.trim())}</h1>\n`
    : '';
  const refsHTML = externalLinks.length
    ? `\n<section style="margin-top:26px;padding-top:14px;border-top:1px solid #e5e7eb;font-size:13px;color:#555;"><p style="font-weight:600;margin:0 0 8px;">参考链接</p><ol style="margin:0;padding-left:20px;line-height:1.7;">${externalLinks.map(u => `<li style="word-break:break-all;">${escapeHTML(u)}</li>`).join('')}</ol></section>`
    : '';
  const wrapped = `<section style="font-family:-apple-system,BlinkMacSystemFont,'PingFang SC','Hiragino Sans GB','Microsoft YaHei',sans-serif;font-size:15px;line-height:1.8;color:#2b2b2b;letter-spacing:0.4px;word-break:break-word;">${headerHTML}${html}${refsHTML}</section>`;
  return {
    html: wrapped,
    plainText: body,
    preset: target,
    externalLinksCount: externalLinks.length
  };
}
