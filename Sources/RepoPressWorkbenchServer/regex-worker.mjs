import { parentPort } from 'node:worker_threads';
import { WorkbenchError } from './errors.mjs';

function evaluateRuleMatch(rule, item, feedTitle = '') {
  if (!rule || !rule.enabled) return false;
  if (rule.feed_id && rule.feed_id !== item.feed_id) return false;
  const pattern = String(rule.pattern || '');
  if (!pattern) return false;
  let haystack = '';
  if (rule.field === 'title') haystack = String(item.title || '');
  else if (rule.field === 'body') haystack = String(item.body || '');
  else if (rule.field === 'author') haystack = String(item.author || '');
  else if (rule.field === 'feedTitle') haystack = String(feedTitle || '');
  else if (rule.field === 'tag') {
    const tags = Array.isArray(item.tags) ? item.tags : JSON.parse(item.tags_json || '[]');
    haystack = tags.join(' ');
  }
  const lowerHay = haystack.toLowerCase();
  const lowerPat = pattern.toLowerCase();
  if (rule.operator === 'contains') return lowerHay.includes(lowerPat);
  if (rule.operator === 'notContains') return !lowerHay.includes(lowerPat);
  if (rule.operator === 'equals') return lowerHay.trim() === lowerPat.trim();
  if (rule.operator === 'regex') {
    if (pattern.length > 200) return false;
    try {
      return new RegExp(pattern, 'iu').test(haystack.slice(0, 16_000));
    } catch {
      return false;
    }
  }
  return false;
}

function applyRulesToEntry(rules, item, feedTitle = '') {
  let read = Boolean(item.read);
  let starred = Boolean(item.starred);
  const tags = Array.isArray(item.tags) ? [...item.tags] : JSON.parse(item.tags_json || '[]');
  for (const rule of rules) {
    if (!evaluateRuleMatch(rule, { ...item, tags }, feedTitle)) continue;
    if (rule.action === 'markRead') read = true;
    else if (rule.action === 'star') starred = true;
    else if (rule.action === 'addTag') {
      const tag = String(rule.action_value || '').trim();
      if (tag && !tags.some(t => t.toLowerCase() === tag.toLowerCase())) tags.push(tag);
    }
  }
  return { read: read ? 1 : 0, starred: starred ? 1 : 0, tags };
}

function replace({ source, flags, body, replacement, regex, confirm, maxBytes }) {
  const matcher = new RegExp(source, flags);
  let count = 0, nextBody, sampleBefore = '', sampleAfter = '';
  matcher.lastIndex = 0;
  let match;
  while ((match = matcher.exec(body)) !== null) {
    if (count === 0) {
      sampleBefore = body.slice(Math.max(0, match.index - 25), match.index + match[0].length + 25).replace(/\n/gu, ' ');
    }
    count++;
    if (count > 10_000) throw new WorkbenchError(400, 'Too many matches in a single article.');
    if (!match[0].length) matcher.lastIndex += body.codePointAt(matcher.lastIndex) > 0xffff ? 2 : 1;
  }
  if (!count) return { count };
  matcher.lastIndex = 0;
  nextBody = regex
    ? body.replace(matcher, replacement)
    : body.replace(matcher, () => replacement);
  if (Buffer.byteLength(nextBody) > maxBytes) {
    throw new WorkbenchError(413, 'The replaced Markdown file exceeds 1 MiB.');
  }
  if (!confirm) {
    matcher.lastIndex = 0;
    sampleAfter = regex
      ? sampleBefore.replace(matcher, replacement)
      : sampleBefore.replace(matcher, () => replacement);
  }
  return { count, sampleBefore, sampleAfter, nextBody: confirm ? nextBody : undefined };
}

parentPort.on('message', job => {
  try {
    const value = job.kind === 'feed'
      ? job.items.map(item => applyRulesToEntry(job.rules, item, job.feedTitle))
      : replace(job);
    parentPort.postMessage({ value });
  } catch (error) {
    parentPort.postMessage(error instanceof WorkbenchError
      ? { status: error.status, error: error.message }
      : { status: 422, error: 'Matching could not complete.' });
  }
});
