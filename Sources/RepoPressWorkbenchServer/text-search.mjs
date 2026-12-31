import { WorkbenchError } from './errors.mjs';

export function escapeLike(value) {
  return String(value ?? '').replace(/[\\%_]/gu, '\\$&');
}

// One joined row per indexed document. The outer scope, filters, limits and
// offsets apply to both kinds of hits. Keep MATCH out of the outer OR clause.
function rankedSource(table, index, parameter) {
  return table + ' LEFT JOIN (SELECT id AS match_id, rank AS relevance, rowid AS ordinal' +
    ' FROM ' + index + ' WHERE ' + index + ' MATCH ' + parameter + ' LIMIT -1) AS matches' +
    ' ON matches.match_id = ' + table + '.id';
}

function literalCondition(fields, parameter) {
  return '(' + fields.map(field => field + ' LIKE ' + parameter + " ESCAPE '\\'").join(' OR ') + ')';
}

const libraryFields = ['library_items.title', 'library_items.summary', 'library_items.tags_json', 'library_items.body'];
const readingFields = ['reading_entries.title', 'reading_entries.author', 'reading_entries.tags_json', 'reading_entries.body'];
const cjk = /[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}\p{Script=Hangul}]/u;

function libraryTerms(raw) {
  return String(raw || '').trim().split(/\s+/u)
    .map(term => term.replace(/["*^():]/gu, '').trim()).filter(Boolean);
}

function allTerms(terms) {
  return terms.map(term => '"' + term + '"').join(' AND ');
}

export function sanitizeFTSQuery(raw) {
  return allTerms(libraryTerms(raw));
}

export function relatedSearch(query) {
  const terms = libraryTerms(query);
  const fts = allTerms(terms);
  // Keep a single statement shape for any number of words. A compound
  // substring in the body can satisfy one term while the title satisfies another.
  const multiple = terms.length > 1;
  const pattern = value => '%' + escapeLike(value) + '%';
  const args = multiple
    ? { patterns: JSON.stringify(terms.map(pattern)) }
    : { pattern: pattern(terms[0] || query) };
  const literal = multiple
    ? 'NOT EXISTS (SELECT 1 FROM json_each(:patterns) AS terms WHERE NOT ' +
        literalCondition(libraryFields, 'terms.value') + ')'
    : literalCondition(libraryFields, ':pattern');
  const order = 'library_items.updated_at DESC, library_items.rowid ASC';
  if (!fts) return { source: 'library_items', condition: literal, order, args };
  return {
    source: rankedSource('library_items', 'library_fts', ':fts'),
    condition: '(matches.match_id IS NOT NULL OR ' + literal + ')',
    order: 'matches.match_id IS NULL, matches.relevance, matches.ordinal, ' + order,
    args: { ...args, fts }
  };
}

// Preserve the RSS grammar and use the same parsed terms for the literal
// fallback. A minus sign or OR between terms must never become search text.
function readingTerms(input) {
  const terms = [];
  let or = false;
  for (const match of input.matchAll(/(-?)"([^"]+)"|(\S+)/gu)) {
    const word = match[3];
    if (word === 'OR' || word === '||') { or = true; continue; }
    if (word === 'AND' || word === '&&') { or = false; continue; }
    const negative = word ? word.startsWith('-') && word.length > 1 : match[1] === '-';
    const value = word
      ? (negative ? word.slice(1) : word).replace(/["*^():]/gu, '').trim()
      : match[2].replace(/["*^():]/gu, ' ').replace(/\s+/gu, ' ').trim();
    if (!value) continue;
    if (!negative || terms.length) {
      const op = !terms.length ? '' : negative ? 'NOT' : or ? 'OR' : 'AND';
      terms.push({ value, op, expression: '"' + value + '"' });
    }
    or = false;
  }
  return terms;
}

export function readingSearch(query) {
  const terms = readingTerms(query);
  const order = 'published_at DESC, id';
  const params = [];
  const literal = value => {
    const pattern = '%' + escapeLike(value) + '%';
    params.push(...readingFields.map(() => pattern));
    return literalCondition(readingFields, '?');
  };
  if (!terms.length) {
    return { source: 'reading_entries', condition: literal(query), params, order };
  }
  const fts = terms.map(({ op, expression }) => (op ? op + ' ' : '') + expression).join(' ');
  const source = rankedSource('reading_entries', 'reading_fts', '?');
  let condition = 'matches.match_id IS NOT NULL';
  if (terms.length === 1) {
    condition = '(' + condition + ' OR ' + literal(terms[0].value) + ')';
  } else if (cjk.test(query)) {
    // For mixed expressions, retain token semantics for other languages and
    // apply exclusions to embedded CJK words as well as stand-alone matches.
    if (terms.length > 128) throw new WorkbenchError(400, 'Too many reading search terms.');
    const parts = terms.map(({ op, expression, value }) => {
      params.push(expression);
      const indexed = 'reading_entries.id IN (SELECT id FROM reading_fts WHERE reading_fts MATCH ?)';
      const term = cjk.test(value) ? '(' + indexed + ' OR ' + literal(value) + ')' : indexed;
      return (op === 'NOT' ? 'AND NOT ' : op ? op + ' ' : '') + term;
    });
    condition = '(' + parts.join(' ') + ')';
  }
  return { source, condition, params, fts, order: 'matches.match_id IS NULL, matches.relevance, ' + order };
}
