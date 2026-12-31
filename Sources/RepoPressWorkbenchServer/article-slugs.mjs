import { basename, dirname, join } from 'node:path';
import { WorkbenchError } from './errors.mjs';

export function routeForFile(relative, slug) {
  const slash = relative.lastIndexOf('/');
  const folder = relative.slice(0, slash + 1);
  const stem = relative.slice(slash + 1, -3); // All callers have a validated .md path.
  const custom = slug?.trim();
  const leaf = custom ? custom.replace(/^\/+|\/+$/gu, '') : (stem === 'index' ? '' : stem);
  return '/' + (leaf ? folder + leaf : folder.slice(0, -1));
}

export function slugImpactFor(targetDoc, relative, nextSlug, sources) {
  const id = targetDoc.id;
  const oldRoute = routeForFile(relative, targetDoc.slug);
  const newRoute = routeForFile(relative, nextSlug);
  const normOld = oldRoute.replace(/\/+$/u, '').toLowerCase();
  const oldStem = basename(relative, '.md').toLowerCase();
  const oldSlugNorm = (targetDoc.slug || '').trim().replace(/^\/+|\/+$/gu, '').toLowerCase();
  const newSlugLeaf = nextSlug.replace(/^\/+|\/+$/gu, '') || (oldStem === 'index' ? '' : oldStem);
  const existingAliases = Array.isArray(targetDoc.aliases) ? targetDoc.aliases : [];

  const maskCodeInBody = body => {
    const lines = String(body || '').split('\n');
    let fence = null;
    return lines.map(line => {
      const marker = /^[ \t]{0,3}(`{3,}|~{3,})(.*)$/u.exec(line);
      if (fence) {
        if (marker && marker[1][0] === fence[0] && marker[1].length >= fence.length && !marker[2].trim()) fence = null;
        return ' '.repeat(line.length);
      }
      if (marker) { fence = marker[1]; return ' '.repeat(line.length); }
      return line.replace(/(`+)([^`]*?)\1/gu, span => ' '.repeat(span.length));
    }).join('\n');
  };

  const impactedArticles = [];
  if (oldRoute !== newRoute) {
    for (const { rel, source } of sources) {
      const sourceID = source.id;
      const body = source.body || '';
      const prose = maskCodeInBody(body);
      const matches = [];
      for (const m of prose.matchAll(/(?<!!)\[([^\]]*)\]\(([^)\s]+)\)/gu)) {
        const fullHref = m[2];
        if (/^[a-z][a-z0-9+.-]*:|^\/\//iu.test(fullHref)) continue;
        const suffixIdx = fullHref.search(/[?#]/u);
        const rawPath = suffixIdx >= 0 ? fullHref.slice(0, suffixIdx) : fullHref;
        const suffix = suffixIdx >= 0 ? fullHref.slice(suffixIdx) : '';
        let decoded;
        try { decoded = decodeURIComponent(rawPath).replace(/\/+$/u, '').toLowerCase(); }
        catch { continue; }
        const resolved = decoded.startsWith('/')
          ? decoded
          : '/' + join(dirname(rel), decoded).replace(/\\/gu, '/').replace(/^\/+/u, '').replace(/\/+$/u, '');
        if (resolved === normOld) {
          const hrefStart = m.index + m[0].lastIndexOf('(') + 1;
          const trailingSlash = rawPath.endsWith('/') && newRoute !== '/' ? '/' : '';
          matches.push({
            kind: 'link',
            start: hrefStart,
            end: hrefStart + fullHref.length,
            raw: fullHref,
            replacement: newRoute + trailingSlash + suffix,
            excerpt: body.slice(Math.max(0, m.index - 24), m.index + m[0].length + 32).replace(/\s+/gu, ' ').trim()
          });
        }
      }
      for (const m of prose.matchAll(/\[\[([^\]|\n]+)(\|[^\]\n]+)?\]\]/gu)) {
        const rawTarget = m[1];
        const trimmed = rawTarget.trim();
        const suffixIdx = trimmed.search(/[?#]/u);
        const basePart = (suffixIdx >= 0 ? trimmed.slice(0, suffixIdx) : trimmed).replace(/\/+$/u, '').toLowerCase();
        const suffix = suffixIdx >= 0 ? trimmed.slice(suffixIdx) : '';
        const matchedOld = basePart === normOld || (oldSlugNorm && basePart === oldSlugNorm);
        if (matchedOld) {
          const targetStart = m.index + 2;
          const replacementCore = trimmed.startsWith('/') ? newRoute : (newSlugLeaf || newRoute);
          matches.push({
            kind: 'wikilink',
            start: targetStart,
            end: targetStart + rawTarget.length,
            raw: rawTarget,
            replacement: replacementCore + suffix,
            excerpt: body.slice(Math.max(0, m.index - 24), m.index + m[0].length + 32).replace(/\s+/gu, ' ').trim()
          });
        }
      }
      if (matches.length) {
        impactedArticles.push({
          id: sourceID,
          title: source.title || basename(rel, '.md'),
          relativePath: rel,
          version: source.version,
          sourceOnly: source.sourceOnly,
          matchCount: matches.length,
          matches
        });
      }
    }
  }

  return {
    id,
    title: targetDoc.title,
    version: targetDoc.version,
    oldSlug: targetDoc.slug || '',
    newSlug: nextSlug,
    oldRoute,
    newRoute,
    unchanged: oldRoute === newRoute,
    existingAliases,
    impactedArticles
  };
}

function stalePreview() {
  return new WorkbenchError(409, '文章或引用已变化，请重新检查改名影响。');
}

export function slugEdits(impact, target, { addAlias = true, updateArticleIDs = [] }, open) {
  if (typeof addAlias !== 'boolean' || !Array.isArray(updateArticleIDs)) {
    throw new WorkbenchError(400, 'Invalid slug edit selection.');
  }
  const selected = new Set(updateArticleIDs);
  const references = impact.impactedArticles.filter(item => selected.has(item.id));
  if (references.length !== selected.size || selected.size !== updateArticleIDs.length) throw stalePreview();
  if (impact.unchanged) return { edits: [], aliasAdded: false };
  const aliases = [...impact.existingAliases];
  const normalized = value => value.replace(/\/+$/u, '').toLowerCase();
  const aliasAdded = addAlias && impact.oldRoute !== '/' &&
    !aliases.some(alias => normalized(alias) === normalized(impact.oldRoute));
  if (aliasAdded) aliases.push(impact.oldRoute.replace(/\/+$/u, '') + '/');

  const edits = [{ payload: {
    id: target.id, version: target.version, body: target.body, slug: impact.newSlug, aliases
  } }];
  for (const item of references) {
    const source = open(item.id);
    if (source.version !== item.version) throw stalePreview();
    if (source.sourceOnly) throw new WorkbenchError(422, '引用文章的头部无法解析，请先修复或取消勾选。');
    // Rebuild from non-overlapping spans in the original text. Abort on even
    // one mismatch rather than leaving a partly rewritten article.
    const pieces = [];
    let cursor = 0;
    for (const match of [...item.matches].sort((a, b) => a.start - b.start)) {
      if (match.start < cursor || source.body.slice(match.start, match.end) !== match.raw) throw stalePreview();
      pieces.push(source.body.slice(cursor, match.start), match.replacement);
      cursor = match.end;
    }
    pieces.push(source.body.slice(cursor));
    edits.push({
      payload: { id: source.id, version: source.version, body: pieces.join('') },
      reference: { id: source.id, title: item.title, replacements: item.matches.length }
    });
  }
  return { edits, aliasAdded };
}

export function verifySlugEdit(payload, metadata, body, sourceOnly) {
  if (sourceOnly || body !== payload.body || (payload.slug !== undefined &&
      (metadata.slug !== payload.slug || JSON.stringify(metadata.aliases) !== JSON.stringify(payload.aliases)))) {
    throw new WorkbenchError(422, '改名后的文章与预览不一致，已停止写入。');
  }
}
