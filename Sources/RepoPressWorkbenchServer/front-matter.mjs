import { basename, extname } from 'node:path';

const MANAGED_YAML_KEYS = new Set([
  'title', 'summary', 'description', 'slug', 'date', 'draft', 'private',
  'tags', 'categories', 'authors', 'author', 'cover', 'image', 'aliases'
]);

const MANAGED_TOML_KEYS = new Set([
  'title', 'summary', 'description', 'slug', 'date', 'draft', 'private',
  'tags', 'categories', 'authors', 'author', 'cover', 'image', 'aliases'
]);

function fileStem(relativePath) {
  return basename(relativePath, extname(relativePath));
}

function stripLeadingHeadingTitle(body, relativePath) {
  const heading = /(?:^|\n)# (\S[^\n]*)/u.exec(body);
  return heading ? heading[1].slice(0, 500).trim() : fileStem(relativePath);
}

function unquoteYAML(raw) {
  const s = raw.trim();
  if (!s) return '';
  if (s.startsWith('"')) {
    if (!s.endsWith('"') || s.length < 2) throw new Error('Unterminated double-quoted YAML string.');
    return JSON.parse(s);
  }
  if (s.startsWith("'")) {
    if (!s.endsWith("'") || s.length < 2) throw new Error('Unterminated single-quoted YAML string.');
    return s.slice(1, -1).replace(/''/gu, "'");
  }
  return s;
}

function parseYAMLInlineList(raw) {
  const s = raw.trim();
  if (s === '[]') return [];
  if (!s.startsWith('[') || !s.endsWith(']')) throw new Error('Invalid YAML inline list.');
  const inner = s.slice(1, -1).trim();
  if (!inner) return [];
  const items = [];
  let i = 0;
  while (i < inner.length) {
    while (i < inner.length && /\s/u.test(inner[i])) i++;
    if (i >= inner.length) break;
    let value = '';
    if (inner[i] === '"' || inner[i] === "'") {
      const quote = inner[i++];
      const start = i - 1;
      let escaped = false;
      while (i < inner.length) {
        const ch = inner[i++];
        if (quote === '"' && ch === '\\' && !escaped) { escaped = true; continue; }
        if (quote === "'" && ch === "'" && inner[i] === "'") { i++; continue; }
        if (ch === quote && !escaped) break;
        escaped = false;
      }
      value = unquoteYAML(inner.slice(start, i));
      while (i < inner.length && /\s/u.test(inner[i])) i++;
      if (i < inner.length) {
        if (inner[i] !== ',') throw new Error('Expected comma in YAML list.');
        i++;
      }
    } else {
      const comma = inner.indexOf(',', i);
      const token = (comma < 0 ? inner.slice(i) : inner.slice(i, comma)).trim();
      value = token;
      i = comma < 0 ? inner.length : comma + 1;
    }
    if (value) items.push(value);
  }
  return items;
}

function quoteYAMLString(value) {
  const str = String(value ?? '');
  return JSON.stringify(str);
}

function serializeYAMLField(key, value) {
  if (Array.isArray(value)) {
    return [`${key}: [${value.map(v => quoteYAMLString(v)).join(', ')}]`];
  }
  if (typeof value === 'boolean') {
    return [`${key}: ${value ? 'true' : 'false'}`];
  }
  return [`${key}: ${quoteYAMLString(value)}`];
}

function parseTOMLString(raw) {
  const s = raw.trim();
  if (!s) return '';
  if (s.startsWith('"')) {
    if (!s.endsWith('"') || s.length < 2) throw new Error('Unterminated TOML string.');
    return JSON.parse(s);
  }
  if (s.startsWith("'")) {
    if (!s.endsWith("'") || s.length < 2) throw new Error('Unterminated TOML literal string.');
    return s.slice(1, -1);
  }
  // Allow bare ISO date / datetime values in TOML (e.g. date = 2026-12-03T10:00:00Z)
  if (/^\d{4}-\d{2}-\d{2}(?:[T ]\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:\d{2})?)?$/u.test(s)) {
    return s;
  }
  throw new Error('Unsupported TOML scalar value.');
}

function stripTOMLInlineComment(raw) {
  let inSingle = false;
  let inDouble = false;
  let escaped = false;
  for (let i = 0; i < raw.length; i++) {
    const ch = raw[i];
    if (inDouble) {
      if (escaped) escaped = false;
      else if (ch === '\\') escaped = true;
      else if (ch === '"') inDouble = false;
    } else if (inSingle) {
      if (ch === "'") inSingle = false;
    } else {
      if (ch === '"') inDouble = true;
      else if (ch === "'") inSingle = true;
      else if (ch === '#') return raw.slice(0, i).trimEnd();
    }
  }
  return raw.trimEnd();
}

function parseTOMLArray(raw) {
  const cleaned = stripTOMLInlineComment(raw).trim();
  if (cleaned === '[]') return [];
  if (!cleaned.startsWith('[') || !cleaned.endsWith(']')) throw new Error('Invalid TOML array.');
  const inner = cleaned.slice(1, -1).trim();
  if (!inner) return [];
  const items = [];
  let i = 0;
  while (i < inner.length) {
    while (i < inner.length && /[\s,]/u.test(inner[i])) i++;
    if (i >= inner.length) break;
    const quote = inner[i];
    if (quote !== '"' && quote !== "'") throw new Error('Unsupported TOML array item.');
    const start = i++;
    let escaped = false;
    while (i < inner.length) {
      const ch = inner[i++];
      if (quote === '"' && ch === '\\' && !escaped) { escaped = true; continue; }
      if (ch === quote && !escaped) break;
      escaped = false;
    }
    items.push(parseTOMLString(inner.slice(start, i)));
    while (i < inner.length && /\s/u.test(inner[i])) i++;
    if (i < inner.length && inner[i] !== ',') throw new Error('Expected comma in TOML array.');
    if (inner[i] === ',') i++;
  }
  return items;
}

function serializeTOMLField(key, value) {
  if (Array.isArray(value)) {
    return [`${key} = [${value.map(v => JSON.stringify(String(v))).join(', ')}]`];
  }
  if (typeof value === 'boolean') {
    return [`${key} = ${value ? 'true' : 'false'}`];
  }
  return [`${key} = ${JSON.stringify(String(value ?? ''))}`];
}

function parseYAMLFrontMatter(fmLines, keepLayout) {
  const entries = keepLayout ? [] : null;
  const keyMap = new Map();
  let i = 0;
  while (i < fmLines.length) {
    const line = fmLines[i];
    if (!line.trim() || /^\s*#/u.test(line)) {
      entries?.push({ kind: 'raw', lines: [line] });
      i++;
      continue;
    }
    const keyMatch = /^([A-Za-z_][A-Za-z0-9_-]*)\s*:(.*)$/u.exec(line);
    if (!keyMatch) {
      throw new Error('Malformed YAML front matter line.');
    }
    const key = keyMatch[1];
    const lower = key.toLowerCase();
    const rest = keyMatch[2].trim();
    const startIdx = i;
    i++;
    // Collect indented continuation lines (lists, nested mappings, block scalars)
    while (i < fmLines.length && (/^[ \t]+/u.test(fmLines[i]) || (!fmLines[i].trim() && i + 1 < fmLines.length && /^[ \t]+/u.test(fmLines[i + 1])))) {
      i++;
    }
    if (!MANAGED_YAML_KEYS.has(lower)) {
      entries?.push({ kind: 'raw', lines: fmLines.slice(startIdx, i) });
      continue;
    }
    if (keyMap.has(lower)) {
      throw new Error(`Duplicate managed front matter key: ${key}`);
    }
    let parsedValue;
    if (lower === 'draft' || lower === 'private') {
      if (i - startIdx > 1) throw new Error(`Invalid multiline ${lower} flag.`);
      if (rest === 'true' || rest === 'false') parsedValue = rest === 'true';
      else throw new Error(`Invalid YAML boolean for ${lower}.`);
    } else if (lower === 'tags' || lower === 'categories' || lower === 'authors' || lower === 'aliases') {
      if (rest) {
        if (i - startIdx > 1) throw new Error(`Mixed inline and block list for ${key}.`);
        parsedValue = parseYAMLInlineList(rest);
      } else {
        const items = [];
        for (let n = startIdx + 1; n < i; n++) {
          const sub = fmLines[n];
          if (!sub.trim() || /^\s*#/u.test(sub)) continue;
          const m = /^\s*-\s+(.*)$/u.exec(sub);
          if (!m) throw new Error(`Unsupported YAML list entry under ${key}.`);
          items.push(unquoteYAML(m[1]));
        }
        parsedValue = items;
      }
    } else {
      if (i - startIdx > 1) {
        // Reject folded/literal block scalars or nested objects (e.g. cover: { image: ... }) for managed keys
        // so we fall back cleanly instead of clobbering rich structures.
        if (lower === 'cover' || lower === 'image') {
          entries?.push({ kind: 'raw', lines: fmLines.slice(startIdx, i) });
          continue;
        }
        throw new Error(`Unsupported multiline managed YAML field: ${key}`);
      }
      if (rest === '|' || rest === '>' || rest === '|-' || rest === '>-') {
        throw new Error(`Unsupported block scalar for ${key}.`);
      }
      parsedValue = unquoteYAML(rest);
    }
    const entry = keepLayout
      ? { kind: 'managed', section: '', key, lower, lines: fmLines.slice(startIdx, i), value: parsedValue }
      : { value: parsedValue };
    entries?.push(entry);
    keyMap.set(lower, entry);
  }
  return { entries, keyMap, hasTaxonomiesSection: false };
}

function parseTOMLFrontMatter(fmLines, keepLayout) {
  const entries = keepLayout ? [] : null;
  const keyMap = new Map();
  let currentSection = '';
  let hasTaxonomiesSection = false;
  let i = 0;
  while (i < fmLines.length) {
    const line = fmLines[i];
    const trimmed = line.trim();
    if (!trimmed || trimmed.startsWith('#')) {
      entries?.push({ kind: 'raw', section: currentSection, lines: [line] });
      i++;
      continue;
    }
    const sectionMatch = /^\[([A-Za-z0-9_.-]+)\]\s*(?:#.*)?$/u.exec(trimmed);
    if (sectionMatch) {
      currentSection = sectionMatch[1];
      if (currentSection === 'taxonomies') hasTaxonomiesSection = true;
      entries?.push({ kind: 'section', section: currentSection, lines: [line] });
      i++;
      continue;
    }
    const eqIdx = line.indexOf('=');
    if (eqIdx < 0) {
      throw new Error('Malformed TOML front matter line.');
    }
    const key = line.slice(0, eqIdx).trim();
    if (!/^[A-Za-z_][A-Za-z0-9_-]*$/u.test(key)) {
      throw new Error(`Invalid TOML key: ${key}`);
    }
    const lower = key.toLowerCase();
    const startIdx = i;
    let rhs = stripTOMLInlineComment(line.slice(eqIdx + 1)).trim();
    i++;
    // Handle multiline TOML arrays [...]
    if (rhs.startsWith('[') && !rhs.endsWith(']')) {
      const parts = [rhs];
      while (i < fmLines.length) {
        const nextLine = stripTOMLInlineComment(fmLines[i]).trim();
        parts.push(nextLine);
        i++;
        if (nextLine.endsWith(']')) break;
      }
      rhs = parts.join(' ');
    }
    const inRoot = currentSection === '';
    const inTaxonomies = currentSection === 'taxonomies';
    const isManaged = (inRoot && MANAGED_TOML_KEYS.has(lower)) ||
      (inTaxonomies && (lower === 'tags' || lower === 'categories' || lower === 'authors'));
    if (!isManaged) {
      entries?.push({ kind: 'raw', section: currentSection, lines: fmLines.slice(startIdx, i) });
      continue;
    }
    if (keyMap.has(lower)) {
      throw new Error(`Duplicate managed TOML key: ${key}`);
    }
    let parsedValue;
    if (lower === 'draft' || lower === 'private') {
      if (rhs === 'true' || rhs === 'false') parsedValue = rhs === 'true';
      else throw new Error(`Invalid TOML boolean for ${lower}.`);
    } else if (lower === 'tags' || lower === 'categories' || lower === 'authors' || lower === 'aliases') {
      parsedValue = parseTOMLArray(rhs);
    } else {
      parsedValue = parseTOMLString(rhs);
    }
    const entry = keepLayout
      ? { kind: 'managed', section: currentSection, key, lower, lines: fmLines.slice(startIdx, i), value: parsedValue }
      : { value: parsedValue };
    entries?.push(entry);
    keyMap.set(lower, entry);
  }
  return { entries, keyMap, hasTaxonomiesSection };
}

function emptyDocumentMetadata(title, { slug, siteDraft }) {
  return {
    title, summary: '', slug, date: '', tags: [], categories: [], authors: [], aliases: [],
    coverAttachmentID: '', siteDraft, isPrivate: false
  };
}

function rawMarkdownDocument(text, relativePath, fallbackReason, hasFrontMatter = false, isPrivate = false) {
  const header = fallbackReason === undefined
    ? { rawFallback: false, format: null, hasFrontMatter: false, leadingBlankLines: '' }
    : { rawFallback: true, fallbackReason, format: null, hasFrontMatter };
  return {
    structured: false,
    ...header,
    body: text,
    meta: { ...emptyDocumentMetadata(quickExtractTitle(text, fileStem(relativePath)), { slug: null }), isPrivate },
    _parsed: null
  };
}

export function parseMarkdownDocument(text, relativePath, { defaultFormat = 'yaml', structured = true, metadataOnly = false, linkOnly = false } = {}) {
  if (!structured) return rawMarkdownDocument(text, relativePath);

  const firstBreak = text.indexOf('\n');
  const firstFence = (firstBreak < 0 ? text : text.slice(0, firstBreak)).trim();
  if (firstFence !== '---' && firstFence !== '+++') {
    const title = stripLeadingHeadingTitle(text, relativePath);
    return {
      structured: true,
      rawFallback: false,
      format: defaultFormat,
      hasFrontMatter: false,
      body: text,
      meta: emptyDocumentMetadata(title, { slug: '', siteDraft: false }),
      _parsed: {
        format: defaultFormat,
        hasFrontMatter: false,
        entries: [],
        keyMap: new Map(),
        hasTaxonomiesSection: defaultFormat === 'toml',
        separatorAfterFence: '\n'
      }
    };
  }

  // The closing delimiter occupies its own LF-delimited line, with optional trim whitespace.
  const closingLine = firstFence === '---'
    ? /\n[^\S\n]*---[^\S\n]*(?=\n|$)/u
    : /\n[^\S\n]*\+\+\+[^\S\n]*(?=\n|$)/u;
  const close = closingLine.exec(text);
  // Keep the outbound privacy flag when another managed field cannot be edited.
  const privateDeclaration = /^[ \t]*(?:private|"private"|'private')[ \t]*[:=][ \t]*true[ \t]*(?:#.*)?$/imu;
  if (!close) return rawMarkdownDocument(text, relativePath, 'Unclosed front matter fence.', false,
    privateDeclaration.test(text.slice(firstBreak + 1)));

  const format = firstFence === '+++' ? 'toml' : 'yaml';
  const fmLines = close.index === firstBreak ? [] : text.slice(firstBreak + 1, close.index).split('\n');
  let parsed;
  try {
    const parse = format === 'toml' ? parseTOMLFrontMatter : parseYAMLFrontMatter;
    parsed = parse(fmLines, !metadataOnly && !linkOnly);
  } catch (error) {
    return rawMarkdownDocument(text, relativePath, error.message, true, privateDeclaration.test(text.slice(firstBreak + 1, close.index)));
  }

  const afterFence = close.index + close[0].length;
  let bodyStart = afterFence + 1;
  const blankSeparator = afterFence < text.length && (bodyStart === text.length || text[bodyStart] === '\n');
  if (blankSeparator) bodyStart++;
  const separatorAfterFence = blankSeparator ? '\n' : '';
  const km = parsed.keyMap;
  const body = metadataOnly && km.has('title') ? '' : text.slice(bodyStart);
  const title = km.has('title') ? String(km.get('title').value) : stripLeadingHeadingTitle(body, relativePath);
  const slug = km.has('slug') ? String(km.get('slug').value) : '';
  if (linkOnly) return { structured: true, meta: { title, slug } };
  const summaryKey = km.has('summary') ? 'summary' : (km.has('description') ? 'description' : (format === 'toml' ? 'description' : 'summary'));
  const authorsKey = km.has('authors') ? 'authors' : (km.has('author') ? 'author' : 'authors');
  const coverKey = km.has('cover') ? 'cover' : (km.has('image') ? 'image' : 'cover');
  const rawAuthor = km.get('author')?.value;
  const authors = km.has('authors')
    ? [...km.get('authors').value]
    : (typeof rawAuthor === 'string' && rawAuthor ? [rawAuthor] : []);

  const meta = {
    title,
    summary: km.has(summaryKey) ? String(km.get(summaryKey).value) : '',
    slug,
    date: km.has('date') ? String(km.get('date').value) : '',
    tags: km.has('tags') ? [...km.get('tags').value] : [],
    categories: km.has('categories') ? [...km.get('categories').value] : [],
    authors,
    aliases: km.has('aliases') ? [...km.get('aliases').value] : [],
    coverAttachmentID: km.has(coverKey) ? String(km.get(coverKey).value) : '',
    siteDraft: km.has('draft') ? Boolean(km.get('draft').value) : false,
    isPrivate: km.has('private') ? Boolean(km.get('private').value) : privateDeclaration.test(text.slice(firstBreak + 1, close.index))
  };

  if (metadataOnly) return { structured: true, meta };
  return {
    structured: true,
    rawFallback: false,
    format,
    hasFrontMatter: true,
    body,
    meta,
    _parsed: {
      format,
      hasFrontMatter: true,
      entries: parsed.entries,
      keyMap: km,
      hasTaxonomiesSection: parsed.hasTaxonomiesSection,
      separatorAfterFence,
      aliases: { summaryKey, authorsKey, coverKey },
      initialMeta: structuredClone(meta)
    }
  };
}

export function quickExtractTitle(text, fallbackName) {
  const lines = text.replace(/^\uFEFF/u, '').split(/\r?\n/u, 96);
  const fence = ['---', '+++'].includes(lines[0]?.trim()) ? lines[0].trim() : null;
  const end = fence ? lines.findIndex((line, index) => index > 0 && line.trim() === fence) : -1;
  if (end > 0) {
    const entry = lines.slice(1, end).find(line => /^title\s*[:=]/iu.test(line));
    const value = entry?.replace(/^title\s*[:=]\s*/iu, '').trim().replace(/^(['"])(.*)\1$/u, '$2');
    if (value) return value.slice(0, 500);
  }
  const heading = lines.slice(end + 1).find(line => /^# [^\s]/u.test(line));
  return heading?.slice(2, 502).trim() || fallbackName;
}

function sameValue(a, b) {
  if (Array.isArray(a) || Array.isArray(b)) {
    return JSON.stringify(a || []) === JSON.stringify(b || []);
  }
  return a === b;
}

export function serializeMarkdownDocument(parsedDoc, updates = {}, { defaultFormat = 'yaml' } = {}) {
  if (!parsedDoc.structured || !parsedDoc._parsed) {
    return typeof updates.body === 'string' ? updates.body : parsedDoc.body;
  }

  const nextBody = typeof updates.body === 'string' ? updates.body : parsedDoc.body;
  const state = parsedDoc._parsed;
  const initial = state.initialMeta || parsedDoc.meta;
  const nextMeta = {
    title: updates.title !== undefined ? String(updates.title) : initial.title,
    summary: updates.summary !== undefined ? String(updates.summary) : initial.summary,
    slug: updates.slug !== undefined && updates.slug !== null ? String(updates.slug) : initial.slug,
    date: updates.date !== undefined ? String(updates.date) : initial.date,
    tags: Array.isArray(updates.tags) ? updates.tags.map(String) : initial.tags,
    categories: Array.isArray(updates.categories) ? updates.categories.map(String) : initial.categories,
    authors: Array.isArray(updates.authors) ? updates.authors.map(String) : initial.authors,
    aliases: Array.isArray(updates.aliases) ? updates.aliases.map(String) : (initial.aliases || []),
    coverAttachmentID: updates.coverAttachmentID !== undefined ? String(updates.coverAttachmentID) : initial.coverAttachmentID,
    siteDraft: typeof updates.siteDraft === 'boolean' ? updates.siteDraft : initial.siteDraft,
    isPrivate: typeof updates.isPrivate === 'boolean' ? updates.isPrivate : Boolean(initial.isPrivate)
  };

  const anyMetaChanged =
    nextMeta.title !== initial.title ||
    nextMeta.summary !== initial.summary ||
    nextMeta.slug !== initial.slug ||
    nextMeta.date !== initial.date ||
    !sameValue(nextMeta.tags, initial.tags) ||
    !sameValue(nextMeta.categories, initial.categories) ||
    !sameValue(nextMeta.authors, initial.authors) ||
    !sameValue(nextMeta.aliases, initial.aliases || []) ||
    nextMeta.coverAttachmentID !== initial.coverAttachmentID ||
    nextMeta.siteDraft !== initial.siteDraft ||
    Boolean(nextMeta.isPrivate) !== Boolean(initial.isPrivate);

  if (!state.hasFrontMatter && !anyMetaChanged) {
    return nextBody;
  }

  const format = state.format || defaultFormat;
  const fence = format === 'toml' ? '+++' : '---';
  const serializeField = format === 'toml' ? serializeTOMLField : serializeYAMLField;
  const aliases = state.aliases || {
    summaryKey: format === 'toml' ? 'description' : 'summary',
    authorsKey: 'authors',
    coverKey: 'cover'
  };

  // A scalar author cannot encode multiple names. Replace the existing
  // managed entry in place, leaving all unrelated front matter untouched.
  const expandAuthor = aliases.authorsKey === 'author' && nextMeta.authors.length > 1;
  const desiredFields = [
    { lower: 'title', key: state.keyMap.get('title')?.key || 'title', value: nextMeta.title, prev: initial.title, emitIfEmpty: true, taxonomy: false },
    { lower: aliases.summaryKey, key: state.keyMap.get(aliases.summaryKey)?.key || aliases.summaryKey, value: nextMeta.summary, prev: initial.summary, emitIfEmpty: false, taxonomy: false },
    { lower: 'slug', key: state.keyMap.get('slug')?.key || 'slug', value: nextMeta.slug, prev: initial.slug, emitIfEmpty: false, taxonomy: false },
    { lower: 'date', key: state.keyMap.get('date')?.key || 'date', value: nextMeta.date, prev: initial.date, emitIfEmpty: false, taxonomy: false },
    { lower: 'draft', key: state.keyMap.get('draft')?.key || 'draft', value: Boolean(nextMeta.siteDraft), prev: Boolean(initial.siteDraft), emitIfEmpty: true, taxonomy: false },
    { lower: 'private', key: state.keyMap.get('private')?.key || 'private', value: Boolean(nextMeta.isPrivate), prev: Boolean(initial.isPrivate), emitIfEmpty: false, taxonomy: false },
    { lower: 'tags', key: state.keyMap.get('tags')?.key || 'tags', value: nextMeta.tags, prev: initial.tags, emitIfEmpty: false, taxonomy: true },
    { lower: 'categories', key: state.keyMap.get('categories')?.key || 'categories', value: nextMeta.categories, prev: initial.categories, emitIfEmpty: false, taxonomy: true },
    {
      lower: aliases.authorsKey,
      key: expandAuthor ? 'authors' : state.keyMap.get(aliases.authorsKey)?.key || aliases.authorsKey,
      value: aliases.authorsKey === 'author' && !expandAuthor ? (nextMeta.authors[0] || '') : nextMeta.authors,
      prev: aliases.authorsKey === 'author' ? (initial.authors[0] || '') : initial.authors,
      emitIfEmpty: false,
      taxonomy: aliases.authorsKey !== 'author'
    },
    { lower: aliases.coverKey, key: state.keyMap.get(aliases.coverKey)?.key || aliases.coverKey, value: nextMeta.coverAttachmentID, prev: initial.coverAttachmentID, emitIfEmpty: false, taxonomy: false },
    { lower: 'aliases', key: state.keyMap.get('aliases')?.key || 'aliases', value: nextMeta.aliases, prev: initial.aliases || [], emitIfEmpty: false, taxonomy: false }
  ];

  const desiredByLower = new Map(desiredFields.map(f => [f.lower, f]));
  const emitted = new Set();
  const rootAppends = [];
  const taxonomyAppends = [];

  const outLines = [];
  const entries = state.entries || [];
  let inTaxonomiesIdx = -1;

  for (const entry of entries) {
    if (entry.kind === 'managed') {
      const spec = desiredByLower.get(entry.lower);
      emitted.add(entry.lower);
      if (!spec || sameValue(spec.value, spec.prev)) {
        outLines.push(...entry.lines);
      } else {
        const isEmpty = Array.isArray(spec.value) ? spec.value.length === 0 : (spec.value === '' || (spec.lower === 'private' && spec.value === false));
        if (isEmpty && !spec.emitIfEmpty) {
          // Drop emptied optional field cleanly.
          continue;
        }
        outLines.push(...serializeField(spec.key, spec.value));
      }
      if (entry.section === 'taxonomies') inTaxonomiesIdx = outLines.length;
    } else {
      outLines.push(...entry.lines);
      if (entry.section === 'taxonomies') inTaxonomiesIdx = outLines.length;
    }
  }

  for (const spec of desiredFields) {
    if (emitted.has(spec.lower)) continue;
    if (state.hasFrontMatter && sameValue(spec.value, spec.prev)) continue;
    const isEmpty = Array.isArray(spec.value) ? spec.value.length === 0 : spec.value === '';
    if (isEmpty && !(spec.lower === 'title' && !state.hasFrontMatter)) continue;
    if (spec.lower === 'draft' && spec.value === false && state.hasFrontMatter) continue;
    if (spec.lower === 'private' && spec.value === false) continue;
    const lines = serializeField(spec.key, spec.value);
    if (format === 'toml' && spec.taxonomy && state.hasTaxonomiesSection) {
      taxonomyAppends.push(...lines);
    } else {
      rootAppends.push(...lines);
    }
  }

  if (rootAppends.length) {
    // Insert new root fields before the first TOML section header so they remain at root level.
    const firstSectionLine = format === 'toml' ? outLines.findIndex(l => /^\s*\[[A-Za-z0-9_.-]+\]/u.test(l)) : -1;
    if (firstSectionLine >= 0) {
      outLines.splice(firstSectionLine, 0, ...rootAppends);
      if (inTaxonomiesIdx >= firstSectionLine) inTaxonomiesIdx += rootAppends.length;
    } else {
      outLines.push(...rootAppends);
    }
  }

  if (taxonomyAppends.length) {
    if (inTaxonomiesIdx >= 0) {
      outLines.splice(inTaxonomiesIdx, 0, ...taxonomyAppends);
    } else {
      if (outLines.length && outLines.at(-1) !== '') outLines.push('');
      outLines.push('[taxonomies]', ...taxonomyAppends);
    }
  }

  const sep = state.hasFrontMatter ? (state.separatorAfterFence ?? '\n') : '\n';
  return `${fence}\n${outLines.join('\n')}\n${fence}\n${sep}${nextBody}`;
}

export function buildArticleFrontMatter({ title, format = 'yaml', draft = true, date = new Date().toISOString() }) {
  const safeTitle = String(title || '').trim();
  if (format === 'toml') {
    return `+++\ntitle = ${JSON.stringify(safeTitle)}\ndate = ${JSON.stringify(date)}\ndraft = ${draft ? 'true' : 'false'}\n+++\n\n`;
  }
  return `---\ntitle: ${JSON.stringify(safeTitle)}\ndate: ${JSON.stringify(date)}\ndraft: ${draft ? 'true' : 'false'}\n---\n\n`;
}

export function buildSEO(meta, body, route, siteUrl = '') {
  const title = (meta?.title || '').trim();
  const fallbackDesc = String(body || '')
    .replace(/```[\s\S]*?```/gu, ' ')
    .replace(/[#>*`[\]()!_-]+/gu, ' ')
    .replace(/\s+/gu, ' ')
    .trim()
    .slice(0, 160);
  const description = (meta?.summary || '').trim() || fallbackDesc;
  const base = siteUrl ? siteUrl.replace(/\/+$/u, '') : '';
  const canonicalURL = base && route ? `${base}${route}` : (route || '');
  const titleLen = [...title].length;
  const descLen = [...description].length;
  return {
    canonicalURL,
    cards: [
      {
        kind: 'search',
        displayName: 'Search Engine',
        title,
        url: canonicalURL,
        description,
        titleBudget: `${titleLen}/60`,
        titleWithinBudget: titleLen > 0 && titleLen <= 60,
        descriptionBudget: `${descLen}/160`,
        descriptionWithinBudget: descLen > 0 && descLen <= 160
      },
      {
        kind: 'og',
        displayName: 'Open Graph / Social',
        title,
        url: canonicalURL,
        description,
        titleBudget: `${titleLen}/70`,
        titleWithinBudget: titleLen > 0 && titleLen <= 70,
        descriptionBudget: `${descLen}/200`,
        descriptionWithinBudget: descLen > 0 && descLen <= 200
      }
    ]
  };
}
