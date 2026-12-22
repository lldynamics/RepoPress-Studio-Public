import { createHash, randomUUID } from 'node:crypto';
import { WorkbenchError } from './errors.mjs';

const reviews = new WeakMap();
export function replaceMedia(store, { scope, replacePath: path, review, confirmReplace }, prepared, write) {
  if (scope !== store.scope || typeof path !== 'string' || !/\.(?:png|webp|jpe?g)$/iu.test(path) ||
      !store.configuredAssetDirs().some(root => path.startsWith(root + '/'))) {
    throw new WorkbenchError(412, 'Refresh the media catalog before replacing an image.');
  }
  const catalog = store.listMedia();
  const item = catalog.images.find(image => image.path === path);
  if (!item) throw new WorkbenchError(404, 'Image unavailable in this catalog.');
  const { bytes, mimeType } = store.readPreviewImage(path);
  if (mimeType !== prepared.mimeType) throw new WorkbenchError(422, 'Choose the same image format.');
  const impact = { path, articles: item.articles, before: bytes.length, after: prepared.bytes.length };
  const version = createHash('sha256').update(JSON.stringify(impact)).update(bytes).update(prepared.bytes).digest('hex');
  const tickets = reviews.get(store) || new Map();
  reviews.set(store, tickets);
  for (const [id, ticket] of tickets) if (ticket.until < Date.now()) tickets.delete(id);
  if (confirmReplace !== true) {
    if (tickets.size >= 32) tickets.delete(tickets.keys().next().value);
    const id = randomUUID();
    tickets.set(id, { version, until: Date.now() + 120000 });
    return { ...impact, review: id };
  }
  const ticket = tickets.get(review);
  tickets.delete(review);
  if (ticket?.version !== version) throw new WorkbenchError(409, 'Image or references changed. Preview again.');
  write(store.resolveAllowedMediaPath(path), prepared.bytes, { replace: true });
  return { path, bytes: prepared.bytes.length, replaced: true };
}

export function extractInternalLinks(body) {
  const links = [];
  const lines = String(body || '').split('\n');
  let fence = null;
  for (let idx = 0; idx < lines.length; idx++) {
    const line = lines[idx];
    const fm = /^[ \t]{0,3}(`{3,}|~{3,})/u.exec(line);
    if (fm) {
      if (!fence) fence = fm[1][0];
      else if (fm[1][0] === fence && fm[1].length >= 3) fence = null;
      continue;
    }
    if (fence) continue;
    const re = /(?<!!)\[([^\]]+)\]\(([^\s)]+)(?:\s+"[^"]*")?\)/gu;
    let m;
    while ((m = re.exec(line)) !== null) {
      const href = m[2];
      if (href.startsWith('/') && !href.startsWith('//')) {
        links.push({ line: idx + 1, label: m[1], rawPath: href.split('#')[0].split('?')[0] });
      }
    }
  }
  return links;
}
