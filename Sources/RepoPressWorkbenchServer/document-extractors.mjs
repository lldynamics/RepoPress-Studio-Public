import { deflateRawSync, inflateRawSync } from 'node:zlib';
import { WorkbenchError } from './errors.mjs';

const NAMED_ENTITIES = {
  amp: '&', lt: '<', gt: '>', quot: '"', apos: "'", nbsp: ' ',
  mdash: '—', ndash: '–', hellip: '…', copy: '©', reg: '®', trade: '™',
  lsquo: '‘', rsquo: '’', ldquo: '“', rdquo: '”', bull: '•', middot: '·'
};

export function decodeHTMLEntities(raw) {
  return String(raw || '').replace(/&(?:#x([0-9a-fA-F]+)|#([0-9]+)|([a-zA-Z]+));/gu, (match, hex, dec, named) => {
    if (hex) {
      const code = Number.parseInt(hex, 16);
      return Number.isFinite(code) && code > 0 && code <= 0x10ffff ? String.fromCodePoint(code) : '';
    }
    if (dec) {
      const code = Number.parseInt(dec, 10);
      return Number.isFinite(code) && code > 0 && code <= 0x10ffff ? String.fromCodePoint(code) : '';
    }
    return NAMED_ENTITIES[named.toLowerCase()] ?? match;
  });
}

function safeResolveURL(href, baseURL = '') {
  const raw = decodeHTMLEntities(String(href || '')).trim();
  if (!raw || /^javascript:|^vbscript:|^data:/iu.test(raw)) return '';
  try {
    const resolved = baseURL ? new URL(raw, baseURL) : new URL(raw);
    if (resolved.protocol === 'http:' || resolved.protocol === 'https:') return resolved.href;
  } catch {
    if (raw.startsWith('/') || raw.startsWith('#')) return raw;
  }
  return '';
}

function extractMetaContent(html, attrName, attrValue) {
  const escaped = attrValue.replace(/[.*+?^${}()|[\]\\]/gu, '\\$&');
  const re1 = new RegExp(`<meta\\b[^>]*\\b${attrName}\\s*=\\s*["']${escaped}["'][^>]*\\bcontent\\s*=\\s*["']([^"']*)["'][^>]*>`, 'iu');
  const re2 = new RegExp(`<meta\\b[^>]*\\bcontent\\s*=\\s*["']([^"']*)["'][^>]*\\b${attrName}\\s*=\\s*["']${escaped}["'][^>]*>`, 'iu');
  const m = re1.exec(html) || re2.exec(html);
  return m ? decodeHTMLEntities(m[1]).replace(/\s+/gu, ' ').trim() : '';
}

function stripNoiseSections(html) {
  let out = String(html || '');
  // Remove non-content elements completely
  out = out.replace(/<!--[\s\S]*?-->/gu, '');
  out = out.replace(/<(script|style|noscript|svg|head|iframe|template|canvas|form|dialog)\b[^>]*>[\s\S]*?<\/\1>/giu, ' ');
  out = out.replace(/<(nav|footer|aside)\b[^>]*>[\s\S]*?<\/\1>/giu, ' ');
  // Remove obvious cookie/banner/share/comment/sidebar containers (single non-nested pass safely bounded)
  out = out.replace(/<(div|section|header)\b[^>]*(?:id|class)\s*=\s*["'][^"']*(?:cookie|consent|navbar|breadcrumb|sidebar|share-bar|social-share|related-posts|comment-list|advertisement|ad-slot|newsletter-signup)[^"']*["'][^>]*>[\s\S]{0,12000}?<\/\1>/giu, ' ');
  return out;
}

function pickMainContentHTML(cleaned) {
  const candidates = [];
  for (const tag of ['article', 'main']) {
    const re = new RegExp(`<${tag}\\b[^>]*>([\\s\\S]*?)<\\/${tag}>`, 'giu');
    for (const match of cleaned.matchAll(re)) {
      const textLen = match[1].replace(/<[^>]+>/gu, ' ').replace(/\s+/gu, ' ').trim().length;
      if (textLen >= 120) candidates.push({ html: match[1], score: textLen + (tag === 'article' ? 200 : 0) });
    }
  }
  if (candidates.length) {
    candidates.sort((a, b) => b.score - a.score);
    return candidates[0].html;
  }
  const bodyMatch = /<body\b[^>]*>([\s\S]*?)<\/body>/iu.exec(cleaned);
  return bodyMatch ? bodyMatch[1] : cleaned;
}

export function htmlToMarkdown(html, { baseURL = '' } = {}) {
  let text = stripNoiseSections(html);
  const codeBlocks = [];
  const stashCode = md => {
    const token = `\u0000CODE_${codeBlocks.length}\u0000`;
    codeBlocks.push(md);
    return token;
  };

  // Fenced code blocks (<pre><code class="language-x">...</code></pre> or <pre>...</pre>)
  text = text.replace(/<pre\b[^>]*>\s*(?:<code\b([^>]*)>)?([\s\S]*?)(?:<\/code>\s*)?<\/pre>/giu, (_, attrs = '', inner = '') => {
    const langMatch = /(?:language-|lang-)([a-zA-Z0-9_+-]+)/u.exec(attrs || '');
    const lang = langMatch ? langMatch[1] : '';
    const code = decodeHTMLEntities(inner.replace(/<[^>]+>/gu, '')).replace(/\r\n?/gu, '\n').trimEnd();
    return stashCode(`\n\n\`\`\`${lang}\n${code}\n\`\`\`\n\n`);
  });

  // Inline code
  text = text.replace(/<code\b[^>]*>([\s\S]*?)<\/code>/giu, (_, inner) => {
    const code = decodeHTMLEntities(inner.replace(/<[^>]+>/gu, '')).replace(/\s+/gu, ' ').trim();
    return code ? stashCode(`\`${code.replace(/`/gu, '\\`')}\``) : '';
  });

  // Headings
  text = text.replace(/<h([1-6])\b[^>]*>([\s\S]*?)<\/h\1>/giu, (_, level, inner) => {
    const clean = decodeHTMLEntities(inner.replace(/<[^>]+>/gu, ' ')).replace(/\s+/gu, ' ').trim();
    return clean ? `\n\n${'#'.repeat(Number(level))} ${clean}\n\n` : '\n\n';
  });

  // Images
  text = text.replace(/<img\b([^>]*)>/giu, (_, attrs) => {
    const alt = decodeHTMLEntities((/\balt\s*=\s*(?:"([^"]*)"|'([^']*)')/iu.exec(attrs)?.[1] ?? /\balt\s*=\s*(?:"([^"]*)"|'([^']*)')/iu.exec(attrs)?.[2] ?? '')).trim();
    const srcRaw = (/\bsrc\s*=\s*(?:"([^"]*)"|'([^']*)')/iu.exec(attrs)?.[1] ?? /\bsrc\s*=\s*(?:"([^"]*)"|'([^']*)')/iu.exec(attrs)?.[2] ?? '').trim();
    const safe = safeResolveURL(srcRaw, baseURL);
    return safe ? `![${alt.replace(/[\r\n\]]/gu, ' ')}](${safe})` : (alt ? `[${alt}]` : '');
  });

  // Links
  text = text.replace(/<a\b([^>]*)>([\s\S]*?)<\/a>/giu, (_, attrs, inner) => {
    const label = decodeHTMLEntities(inner.replace(/<[^>]+>/gu, ' ')).replace(/\s+/gu, ' ').trim();
    const hrefRaw = (/\bhref\s*=\s*(?:"([^"]*)"|'([^']*)')/iu.exec(attrs)?.[1] ?? /\bhref\s*=\s*(?:"([^"]*)"|'([^']*)')/iu.exec(attrs)?.[2] ?? '').trim();
    const safe = safeResolveURL(hrefRaw, baseURL);
    if (!label) return '';
    return safe ? `[${label}](${safe})` : label;
  });

  // Emphasis & Strong
  text = text.replace(/<(?:strong|b)\b[^>]*>([\s\S]*?)<\/(?:strong|b)>/giu, (_, inner) => {
    const clean = inner.replace(/<[^>]+>/gu, '').trim();
    return clean ? `**${clean}**` : '';
  });
  text = text.replace(/<(?:em|i)\b[^>]*>([\s\S]*?)<\/(?:em|i)>/giu, (_, inner) => {
    const clean = inner.replace(/<[^>]+>/gu, '').trim();
    return clean ? `*${clean}*` : '';
  });

  // Blockquotes
  text = text.replace(/<blockquote\b[^>]*>([\s\S]*?)<\/blockquote>/giu, (_, inner) => {
    const clean = decodeHTMLEntities(inner.replace(/<br\s*\/?>/giu, '\n').replace(/<\/p>/giu, '\n').replace(/<[^>]+>/gu, ' '))
      .split('\n').map(l => l.trim()).filter(Boolean).map(l => `> ${l}`).join('\n');
    return clean ? `\n\n${clean}\n\n` : '\n\n';
  });

  // List items & structural breaks
  text = text.replace(/<li\b[^>]*>([\s\S]*?)<\/li>/giu, (_, inner) => {
    const clean = decodeHTMLEntities(inner.replace(/<[^>]+>/gu, ' ')).replace(/\s+/gu, ' ').trim();
    return clean ? `\n- ${clean}` : '';
  });
  text = text.replace(/<hr\b[^>]*>/giu, '\n\n---\n\n');
  text = text.replace(/<br\s*\/?>/giu, '\n');
  text = text.replace(/<\/(?:p|div|section|article|ul|ol|table|tr|figure|figcaption|dt|dd)>/giu, '\n\n');
  text = text.replace(/<\/(?:td|th)>/giu, ' | ');
  text = text.replace(/<[^>]+>/gu, ' ');
  text = decodeHTMLEntities(text);

  // Restore stashed code blocks
  text = text.replace(/\u0000CODE_(\d+)\u0000/gu, (_, idx) => codeBlocks[Number(idx)] ?? '');

  return text
    .replace(/[ \t]+\n/gu, '\n')
    .replace(/\n[ \t]+/gu, '\n')
    .replace(/\n{3,}/gu, '\n\n')
    .trim();
}

export function extractReadableHTML(html, { baseURL = '' } = {}) {
  const raw = String(html || '');
  const title = extractMetaContent(raw, 'property', 'og:title')
    || extractMetaContent(raw, 'name', 'twitter:title')
    || decodeHTMLEntities(/<title[^>]*>([\s\S]*?)<\/title>/iu.exec(raw)?.[1] || '').replace(/\s+/gu, ' ').trim();
  const author = extractMetaContent(raw, 'name', 'author')
    || extractMetaContent(raw, 'property', 'article:author')
    || '';
  const summary = extractMetaContent(raw, 'property', 'og:description')
    || extractMetaContent(raw, 'name', 'description')
    || '';
  const langMatch = /<html\b[^>]*\blang\s*=\s*["']([^"']+)["']/iu.exec(raw);
  const language = langMatch ? langMatch[1].trim().slice(0, 32) : '';

  const cleaned = stripNoiseSections(raw);
  const mainMarkup = pickMainContentHTML(cleaned);
  const body = htmlToMarkdown(mainMarkup, { baseURL });
  return {
    title,
    author,
    summary: summary || body.slice(0, 220),
    language,
    markup: mainMarkup,
    body,
    originalHTML: raw
  };
}

// --- Pure-Node RTF Extractor ---
const RTF_SKIP_GROUPS = new Set([
  'fonttbl', 'colortbl', 'stylesheet', 'info', 'pict', 'object', 'header', 'footer',
  'headerl', 'headerr', 'headerf', 'footerl', 'footerr', 'footerf', 'listtable',
  'listoverridetable', 'revtbl', 'rsidtbl', 'mmathPr', 'themedata', 'colorschememapping',
  'latentstyles', 'datastore', 'xmlnstbl'
]);

export function extractRTFText(bytes) {
  const text = Buffer.isBuffer(bytes) ? bytes.toString('latin1') : String(bytes || '');
  if (!text.trimStart().startsWith('{\\rtf')) {
    throw new WorkbenchError(422, 'The selected file is not a valid RTF document.');
  }
  let codepage = 'windows-1252';
  const cpMatch = /\\ansicpg(\d+)/u.exec(text.slice(0, 2048));
  if (cpMatch) {
    const cp = cpMatch[1];
    if (cp === '936' || cp === '54936') codepage = 'gb18030';
    else if (cp === '950') codepage = 'big5';
    else if (cp === '932') codepage = 'shift_jis';
    else if (cp === '949') codepage = 'euc-kr';
    else if (cp === '65001') codepage = 'utf-8';
  }
  let hexDecoder;
  try { hexDecoder = new TextDecoder(codepage, { fatal: false }); }
  catch { hexDecoder = new TextDecoder('utf-8', { fatal: false }); }

  const stack = [];
  let skip = false;
  let ucCount = 1;
  const out = [];
  const hexBuf = [];
  const flushHex = () => {
    if (!hexBuf.length) return;
    out.push(hexDecoder.decode(Uint8Array.from(hexBuf)));
    hexBuf.length = 0;
  };

  let i = 0;
  const len = text.length;
  while (i < len) {
    const ch = text[i];
    if (ch === '{') {
      flushHex();
      stack.push({ skip, ucCount });
      i++;
      if (text[i] === '\\' && text[i + 1] === '*') {
        skip = true;
        i += 2;
      }
      continue;
    }
    if (ch === '}') {
      flushHex();
      const prev = stack.pop();
      if (prev) { skip = prev.skip; ucCount = prev.ucCount; }
      i++;
      continue;
    }
    if (ch === '\r' || ch === '\n') {
      i++;
      continue;
    }
    if (ch === '\\') {
      i++;
      if (i >= len) break;
      const next = text[i];
      if (next === '\\' || next === '{' || next === '}') {
        flushHex();
        if (!skip) out.push(next);
        i++;
        continue;
      }
      if (next === '~') { flushHex(); if (!skip) out.push(' '); i++; continue; }
      if (next === '-' || next === '_') { flushHex(); if (!skip) out.push('-'); i++; continue; }
      if (next === '\r' || next === '\n') { flushHex(); if (!skip) out.push('\n'); i++; continue; }
      if (next === "'") {
        const hex = text.slice(i + 1, i + 3);
        if (/^[0-9a-fA-F]{2}$/u.test(hex)) {
          if (!skip) hexBuf.push(Number.parseInt(hex, 16));
          i += 3;
          continue;
        }
        i++;
        continue;
      }
      flushHex();
      let word = '';
      while (i < len && /[a-zA-Z]/u.test(text[i])) word += text[i++];
      let paramStr = '';
      if (i < len && (text[i] === '-' || /[0-9]/u.test(text[i]))) {
        if (text[i] === '-') paramStr += text[i++];
        while (i < len && /[0-9]/u.test(text[i])) paramStr += text[i++];
      }
      if (i < len && text[i] === ' ') i++;
      if (RTF_SKIP_GROUPS.has(word)) {
        skip = true;
      } else if (word === 'uc' && paramStr) {
        ucCount = Math.max(0, Number.parseInt(paramStr, 10) || 0);
      } else if (!skip) {
        if (word === 'par' || word === 'line') out.push('\n');
        else if (word === 'tab') out.push('\t');
        else if (word === 'u' && paramStr) {
          let code = Number.parseInt(paramStr, 10);
          if (code < 0) code += 65536;
          if (code >= 0 && code <= 0x10ffff) out.push(String.fromCharCode(code));
          // Skip ucCount replacement characters/hex escapes
          for (let s = 0; s < ucCount && i < len; s++) {
            if (text[i] === '\\' && text[i + 1] === "'") i += 4;
            else if (text[i] === '{' || text[i] === '}') break;
            else i++;
          }
        }
      }
      continue;
    }
    flushHex();
    if (!skip) out.push(ch);
    i++;
  }
  flushHex();
  return out.join('').replace(/\n{3,}/gu, '\n\n').trim();
}

// --- Pure-Node MHTML Extractor ---
function decodeQuotedPrintable(raw) {
  const unfolded = raw.replace(/=\r?\n/gu, '');
  const bytes = [];
  for (let i = 0; i < unfolded.length; i++) {
    if (unfolded[i] === '=' && /^[0-9a-fA-F]{2}$/u.test(unfolded.slice(i + 1, i + 3))) {
      bytes.push(Number.parseInt(unfolded.slice(i + 1, i + 3), 16));
      i += 2;
    } else {
      bytes.push(unfolded.charCodeAt(i) & 0xff);
    }
  }
  return Buffer.from(bytes);
}

export function extractMHTML(bytes) {
  const raw = Buffer.isBuffer(bytes) ? bytes.toString('latin1') : String(bytes || '');
  const headerEnd = raw.search(/\r?\n\r?\n/u);
  if (headerEnd < 0) throw new WorkbenchError(422, 'Invalid MHTML archive.');
  const topHeaders = raw.slice(0, headerEnd);
  const boundaryMatch = /boundary\s*=\s*(?:"([^"]+)"|([^\s;]+))/iu.exec(topHeaders);
  if (!boundaryMatch) throw new WorkbenchError(422, 'MHTML boundary is missing.');
  const boundary = boundaryMatch[1] || boundaryMatch[2];
  const parts = raw.slice(headerEnd).split(`--${boundary}`);
  for (const part of parts) {
    const trimmed = part.trim();
    if (!trimmed || trimmed === '--') continue;
    const sep = part.search(/\r?\n\r?\n/u);
    if (sep < 0) continue;
    const partHeaders = part.slice(0, sep);
    const partBody = part.slice(sep).replace(/^\r?\n\r?\n/u, '');
    const ct = /content-type:\s*([^\r\n;]+)/iu.exec(partHeaders)?.[1]?.trim().toLowerCase() || '';
    if (!ct.includes('text/html')) continue;
    const enc = /content-transfer-encoding:\s*([^\r\n]+)/iu.exec(partHeaders)?.[1]?.trim().toLowerCase() || '';
    const charset = /charset\s*=\s*(?:"([^"]+)"|([^\s;]+))/iu.exec(partHeaders);
    const encodingName = (charset?.[1] || charset?.[2] || 'utf-8').trim();
    const loc = /content-location:\s*([^\r\n]+)/iu.exec(partHeaders)?.[1]?.trim() || '';
    let decodedBytes;
    if (enc === 'base64') decodedBytes = Buffer.from(partBody.replace(/\s+/gu, ''), 'base64');
    else if (enc === 'quoted-printable') decodedBytes = decodeQuotedPrintable(partBody);
    else decodedBytes = Buffer.from(partBody, 'latin1');
    let html;
    try { html = new TextDecoder(encodingName, { fatal: false }).decode(decodedBytes); }
    catch { html = new TextDecoder('utf-8', { fatal: false }).decode(decodedBytes); }
    const extracted = extractReadableHTML(html, { baseURL: /^https?:\/\//iu.test(loc) ? loc : '' });
    return { ...extracted, sourceURL: /^https?:\/\//iu.test(loc) ? loc : '' };
  }
  throw new WorkbenchError(422, 'No HTML document found inside MHTML archive.');
}

// --- Pure-Node BibTeX & RIS Extractor ---
export function extractBibliography(text, ext) {
  const normalized = String(text || '').replace(/\r\n?/gu, '\n').trim();
  if (!normalized) throw new WorkbenchError(422, 'Bibliography file is empty.');
  const entries = [];
  if (ext === '.ris') {
    let cur = null;
    for (const line of normalized.split('\n')) {
      const m = /^([A-Z0-9]{2})\s{2}-\s?(.*)$/u.exec(line);
      if (!m) continue;
      const [, tag, val] = m;
      if (tag === 'TY') { cur = { type: val.trim(), authors: [], keywords: [] }; entries.push(cur); continue; }
      if (!cur) continue;
      if (tag === 'ER') { cur = null; continue; }
      if (tag === 'TI' || tag === 'T1') cur.title = val.trim();
      else if (tag === 'AU' || tag === 'A1') cur.authors.push(val.trim());
      else if (tag === 'PY' || tag === 'Y1') cur.year = val.trim().slice(0, 4);
      else if (tag === 'AB' || tag === 'N2') cur.abstract = (cur.abstract ? `${cur.abstract} ` : '') + val.trim();
      else if (tag === 'KW') cur.keywords.push(val.trim());
      else if (tag === 'DO') cur.doi = val.trim();
      else if (tag === 'UR') cur.url = val.trim();
      else if (tag === 'JO' || tag === 'T2' || tag === 'JF') cur.venue = val.trim();
    }
  } else {
    // BibTeX entries: @type{key, field = {value} | "value" | bare}
    const entryRe = /@([a-zA-Z]+)\s*\{\s*([^,\s]+)\s*,([\s\S]*?)\n\s*\}/gu;
    for (const m of normalized.matchAll(entryRe)) {
      const entry = { type: m[1].toLowerCase(), key: m[2], authors: [], keywords: [] };
      const body = m[3];
      const fieldRe = /([a-zA-Z_-]+)\s*=\s*(?:\{((?:[^{}]|\{[^{}]*\})*)\}|"([^"]*)"|([^\s,}]+))/gu;
      for (const fm of body.matchAll(fieldRe)) {
        const key = fm[1].toLowerCase();
        const val = (fm[2] ?? fm[3] ?? fm[4] ?? '').replace(/\s+/gu, ' ').trim();
        if (key === 'title') entry.title = val.replace(/[{}]/gu, '');
        else if (key === 'author') entry.authors = val.split(/\s+and\s+/iu).map(s => s.trim()).filter(Boolean);
        else if (key === 'year') entry.year = val;
        else if (key === 'abstract') entry.abstract = val;
        else if (key === 'keywords') entry.keywords = val.split(/[,;]+/u).map(s => s.trim()).filter(Boolean);
        else if (key === 'doi') entry.doi = val;
        else if (key === 'url') entry.url = val;
        else if (key === 'journal' || key === 'booktitle') entry.venue = val;
      }
      if (entry.title || entry.authors.length) entries.push(entry);
    }
  }
  if (!entries.length) throw new WorkbenchError(422, 'No bibliography entries found.');
  const first = entries[0];
  const sections = entries.map((e, idx) => {
    const lines = [`## ${e.title || e.key || `Entry ${idx + 1}`}`];
    if (e.authors.length) lines.push(`- **Authors**: ${e.authors.join(', ')}`);
    if (e.year) lines.push(`- **Year**: ${e.year}`);
    if (e.venue) lines.push(`- **Venue**: ${e.venue}`);
    if (e.doi) lines.push(`- **DOI**: https://doi.org/${e.doi.replace(/^https?:\/\/doi\.org\//iu, '')}`);
    if (e.url) lines.push(`- **URL**: ${e.url}`);
    if (e.keywords.length) lines.push(`- **Keywords**: ${e.keywords.join(', ')}`);
    if (e.abstract) lines.push('', e.abstract);
    return lines.join('\n');
  });
  const tags = [...new Set(entries.flatMap(e => e.keywords))].slice(0, 20);
  const sourceURL = first.url || (first.doi ? `https://doi.org/${first.doi.replace(/^https?:\/\/doi\.org\//iu, '')}` : '');
  return {
    title: entries.length === 1 ? (first.title || first.key || 'Bibliography') : `${first.title || 'Bibliography'} (+${entries.length - 1})`,
    author: first.authors.join(', '),
    summary: first.abstract?.slice(0, 240) || '',
    tags,
    sourceURL: /^https?:\/\//iu.test(sourceURL) ? sourceURL : '',
    body: sections.join('\n\n---\n\n')
  };
}

// --- Pure-Node Zero-Dependency ZIP Writer & Reader (using node:zlib) ---
const CRC_TABLE = new Uint32Array(256);
for (let i = 0; i < 256; i++) {
  let c = i;
  for (let k = 0; k < 8; k++) c = (c & 1) ? (0xedb88320 ^ (c >>> 1)) : (c >>> 1);
  CRC_TABLE[i] = c >>> 0;
}

function crc32(buf) {
  let crc = 0xffffffff;
  for (let i = 0; i < buf.length; i++) crc = CRC_TABLE[(crc ^ buf[i]) & 0xff] ^ (crc >>> 8);
  return (crc ^ 0xffffffff) >>> 0;
}

export function zipEntryHeaders(nameBuf, method, crc, compressedSize, size, offset) {
  const local = Buffer.alloc(30);
  local.writeUInt32LE(0x04034b50, 0);
  local.writeUInt16LE(20, 4);
  local.writeUInt16LE(0x0800, 6); // UTF-8 filename flag
  local.writeUInt16LE(method, 8);
  local.writeUInt16LE(0, 10);
  local.writeUInt16LE(0, 12);
  local.writeUInt32LE(crc, 14);
  local.writeUInt32LE(compressedSize, 18);
  local.writeUInt32LE(size, 22);
  local.writeUInt16LE(nameBuf.length, 26);
  local.writeUInt16LE(0, 28);

  const central = Buffer.alloc(46);
  central.writeUInt32LE(0x02014b50, 0);
  central.writeUInt16LE(20, 4);
  central.writeUInt16LE(20, 6);
  central.writeUInt16LE(0x0800, 8);
  central.writeUInt16LE(method, 10);
  central.writeUInt16LE(0, 12);
  central.writeUInt16LE(0, 14);
  central.writeUInt32LE(crc, 16);
  central.writeUInt32LE(compressedSize, 20);
  central.writeUInt32LE(size, 24);
  central.writeUInt16LE(nameBuf.length, 28);
  central.writeUInt16LE(0, 30);
  central.writeUInt16LE(0, 32);
  central.writeUInt16LE(0, 34);
  central.writeUInt16LE(0, 36);
  central.writeUInt32LE(0, 38);
  central.writeUInt32LE(offset, 42);
  return { local, central };
}

export function zipDirectoryEnd(count, centralSize, offset) {
  const eocd = Buffer.alloc(22);
  eocd.writeUInt32LE(0x06054b50, 0);
  eocd.writeUInt16LE(0, 4);
  eocd.writeUInt16LE(0, 6);
  eocd.writeUInt16LE(count, 8);
  eocd.writeUInt16LE(count, 10);
  eocd.writeUInt32LE(centralSize, 12);
  eocd.writeUInt32LE(offset, 16);
  eocd.writeUInt16LE(0, 20);
  return eocd;
}

export function createZipBuffer(entries, { maxEntries = 65535, maxTotalBytes = 512 * 1024 * 1024, maxEntryBytes = maxTotalBytes } = {}) {
  if (entries.length > maxEntries || entries.length > 65535) throw new WorkbenchError(413, 'Too many ZIP entries.');
  const localParts = [];
  const centralParts = [];
  const names = new Set();
  let rawTotal = 0;
  let offset = 0;
  for (const { name, data } of entries) {
    const cleanName = String(name || '').replace(/\\/gu, '/');
    if (cleanName.split('/').some(part => !part || part === '.' || part === '..' || part.includes('\0')) ||
        names.has(cleanName) || Buffer.byteLength(cleanName) > 65535) {
      throw new WorkbenchError(400, `Invalid zip entry path: ${name}`);
    }
    names.add(cleanName);
    const nameBuf = Buffer.from(cleanName, 'utf8');
    const raw = data instanceof Uint8Array ? Buffer.from(data.buffer, data.byteOffset, data.byteLength) : Buffer.from(String(data ?? ''), 'utf8');
    rawTotal += raw.length + 76 + 2 * nameBuf.length;
    if (raw.length > maxEntryBytes || rawTotal > maxTotalBytes) throw new WorkbenchError(413, 'ZIP export exceeds size limit.');
    const crc = crc32(raw);
    const deflated = raw.length >= 64 ? deflateRawSync(raw, { level: 6 }) : null;
    const useDeflate = deflated && deflated.length < raw.length;
    const payload = useDeflate ? deflated : raw;
    const method = useDeflate ? 8 : 0;

    const { local, central } = zipEntryHeaders(nameBuf, method, crc, payload.length, raw.length, offset);
    localParts.push(local, nameBuf, payload);
    centralParts.push(central, nameBuf);
    offset += local.length + nameBuf.length + payload.length;
  }

  const centralBuf = Buffer.concat(centralParts);
  const eocd = zipDirectoryEnd(entries.length, centralBuf.length, offset);
  return Buffer.concat([...localParts, centralBuf, eocd]);
}

export function extractZipEntries(zipBuf, { maxEntries = 2048, maxTotalBytes = 32 * 1024 * 1024, maxEntryBytes = 8 * 1024 * 1024 } = {}) {
  const buf = Buffer.isBuffer(zipBuf) ? zipBuf : Buffer.from(zipBuf);
  if (buf.length < 22) throw new WorkbenchError(422, 'Invalid ZIP archive.');
  let eocdOffset = -1;
  const searchStart = Math.max(0, buf.length - 65557);
  for (let i = buf.length - 22; i >= searchStart; i--) {
    if (buf.readUInt32LE(i) === 0x06054b50 && i + 22 + buf.readUInt16LE(i + 20) === buf.length) { eocdOffset = i; break; }
  }
  if (eocdOffset < 0) throw new WorkbenchError(422, 'ZIP end-of-central-directory marker not found.');

  const totalEntries = buf.readUInt16LE(eocdOffset + 10);
  const centralSize = buf.readUInt32LE(eocdOffset + 12);
  const centralOffset = buf.readUInt32LE(eocdOffset + 16);
  if (totalEntries > maxEntries || centralOffset + centralSize > eocdOffset) {
    throw new WorkbenchError(422, 'ZIP central directory exceeds allowed limits.');
  }

  const result = new Map();
  let totalExpanded = 0;
  let cursor = centralOffset;
  for (let n = 0; n < totalEntries; n++) {
    if (cursor + 46 > centralOffset + centralSize || buf.readUInt32LE(cursor) !== 0x02014b50) {
      throw new WorkbenchError(422, 'Corrupt ZIP central directory entry.');
    }
    const method = buf.readUInt16LE(cursor + 10);
    const expectedCRC = buf.readUInt32LE(cursor + 16);
    const compressedSize = buf.readUInt32LE(cursor + 20);
    const uncompressedSize = buf.readUInt32LE(cursor + 24);
    const nameLen = buf.readUInt16LE(cursor + 28);
    const extraLen = buf.readUInt16LE(cursor + 30);
    const commentLen = buf.readUInt16LE(cursor + 32);
    const extAttrs = buf.readUInt32LE(cursor + 38);
    const localOffset = buf.readUInt32LE(cursor + 42);
    const name = buf.subarray(cursor + 46, cursor + 46 + nameLen).toString('utf8').replace(/\\/gu, '/');
    cursor += 46 + nameLen + extraLen + commentLen;
    if (cursor > centralOffset + centralSize) throw new WorkbenchError(422, 'Invalid ZIP central directory length.');

    // Reject symlinks (Unix mode 0120000 in upper 16 bits of external attrs)
    const unixMode = (extAttrs >>> 16) & 0o170000;
    if (unixMode === 0o120000) throw new WorkbenchError(422, `Symbolic link rejected in ZIP: ${name}`);
    if (name.endsWith('/')) continue;
    const parts = name.split('/');
    if (!name || name.startsWith('/') || parts.some(p => !p || p === '.' || p === '..' || p.includes('\0'))) {
      throw new WorkbenchError(422, `Unsafe path in ZIP archive: ${name}`);
    }
    if (result.has(name)) throw new WorkbenchError(422, `Duplicate entry in ZIP archive: ${name}`);
    if (uncompressedSize > maxEntryBytes) throw new WorkbenchError(422, `ZIP entry exceeds size limit: ${name}`);
    totalExpanded += uncompressedSize;
    if (totalExpanded > maxTotalBytes) throw new WorkbenchError(422, 'ZIP archive exceeds extraction size limit.');

    if (localOffset + 30 > buf.length || buf.readUInt32LE(localOffset) !== 0x04034b50) {
      throw new WorkbenchError(422, `Corrupt ZIP local header: ${name}`);
    }
    const localNameLen = buf.readUInt16LE(localOffset + 26);
    const localExtraLen = buf.readUInt16LE(localOffset + 28);
    const dataStart = localOffset + 30 + localNameLen + localExtraLen;
    const dataEnd = dataStart + compressedSize;
    if (dataEnd > centralOffset) throw new WorkbenchError(422, `Truncated ZIP entry: ${name}`);
    const slice = buf.subarray(dataStart, dataEnd);
    let data;
    if (method === 0) {
      data = slice;
    } else if (method === 8) {
      try { data = inflateRawSync(slice, { maxOutputLength: Math.max(1, uncompressedSize) }); }
      catch { throw new WorkbenchError(422, `Invalid ZIP deflate data: ${name}`); }
    } else {
      throw new WorkbenchError(422, `Unsupported ZIP compression method (${method}) for ${name}`);
    }
    if (data.length !== uncompressedSize || crc32(data) !== expectedCRC) {
      throw new WorkbenchError(422, `ZIP integrity check failed for ${name}`);
    }
    result.set(name, data);
  }
  return result;
}
