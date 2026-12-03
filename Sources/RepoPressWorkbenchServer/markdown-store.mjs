import { createHash, randomUUID } from 'node:crypto';
import {
  closeSync, constants, fchmodSync, fsyncSync, fstatSync, linkSync, lstatSync, opendirSync, openSync,
  readSync, realpathSync, renameSync, unlinkSync, writeFileSync
} from 'node:fs';
import { hostname } from 'node:os';
import { basename, dirname, extname, join, resolve } from 'node:path';

export const maximumMarkdownBytes = 1024 * 1024;
const maximumFiles = 1000;
const maximumEntries = 5000;
const maximumDepth = 12;
const maximumSearchBytes = 16 * maximumMarkdownBytes;
const utf8 = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true });
const bom = '\uFEFF';

export class WorkbenchError extends Error {
  constructor(status, message) {
    super(message);
    this.status = status;
  }
}

function conflict() {
  return new WorkbenchError(409, 'The file changed. Reopen it and compare your browser copy before saving.');
}

function missing() {
  return new WorkbenchError(404, 'This Markdown file is no longer available.');
}

function digest(bytes) {
  return createHash('sha256').update(bytes).digest('hex');
}

function eligibleName(name) {
  return name.length > 0 && !name.startsWith('.') && !/[\\\x00-\x1f\x7f]/u.test(name);
}

function isMarkdown(name) {
  return eligibleName(name) && extname(name).toLowerCase() === '.md';
}

function fileID(relative) {
  return Buffer.from(relative).toString('base64url');
}

function relativePath(id) {
  if (typeof id !== 'string' || id.length > 4096 || !/^[\w-]+$/u.test(id)) throw missing();
  let path;
  try { path = utf8.decode(Buffer.from(id, 'base64url')); } catch { throw missing(); }
  const components = path.split('/');
  if (fileID(path) !== id || components.length > maximumDepth + 1 ||
      !components.every(eligibleName) || !isMarkdown(components.at(-1))) throw missing();
  return components;
}

function revision(info, bytes) {
  return digest(Buffer.concat([
    Buffer.from(`${info.dev}:${info.ino}:${info.mode}:${info.mtimeNs}:${info.ctimeNs}:`),
    bytes
  ]));
}

function unchanged(first, last) {
  return first.dev === last.dev && first.ino === last.ino && first.size === last.size &&
    first.mtimeNs === last.mtimeNs && first.ctimeNs === last.ctimeNs;
}

function readFile(path, limit) {
  const descriptor = openSync(path, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK);
  try {
    const info = fstatSync(descriptor, { bigint: true });
    if (!info.isFile() || info.nlink !== 1n || info.size > BigInt(maximumMarkdownBytes)) throw missing();
    const count = Math.min(Number(info.size), limit);
    const bytes = Buffer.alloc(count);
    let offset = 0;
    while (offset < count) {
      const received = readSync(descriptor, bytes, offset, count - offset, null);
      if (!received) throw conflict();
      offset += received;
    }
    if (!unchanged(info, fstatSync(descriptor, { bigint: true }))) throw conflict();
    return { bytes, info };
  } finally {
    closeSync(descriptor);
  }
}

function markdownTitle(relative, text) {
  const lines = text.replace(/^\uFEFF/u, '').split(/\r?\n/u, 96);
  const fence = ['---', '+++'].includes(lines[0]?.trim()) ? lines[0].trim() : null;
  const end = fence ? lines.findIndex((line, index) => index > 0 && line.trim() === fence) : -1;
  if (end > 0) {
    const entry = lines.slice(1, end).find(line => /^title\s*[:=]/iu.test(line));
    const value = entry?.replace(/^title\s*[:=]\s*/iu, '').trim().replace(/^(['"])(.*)\1$/u, '$2');
    if (value) return value.slice(0, 500);
  }
  const heading = lines.slice(end + 1).find(line => /^# [^\s]/u.test(line));
  return heading?.slice(2, 502).trim() || basename(relative, extname(relative));
}

function visibleBody(bytes) {
  let text;
  try { text = utf8.decode(bytes); } catch {
    throw new WorkbenchError(422, 'Only valid UTF-8 Markdown can be edited.');
  }
  return text.replace(/^\uFEFF/u, '').replace(/\r\n?/gu, '\n');
}

function encodedEdit(original, body) {
  const old = utf8.decode(original);
  const oldBreaks = old.match(/\r\n|\n|\r/gu) ?? [];
  const style = new Set(oldBreaks);
  if (style.size > 1) {
    throw new WorkbenchError(422, 'This file mixes line endings. Normalize it in a text editor before saving.');
  }
  const ending = oldBreaks[0] ?? '\n';
  const prefix = old.startsWith(bom) ? bom : '';
  return Buffer.from(prefix + body.replace(/\r\n?|\n/gu, ending));
}

function writeFileAtomically(path, bytes, { previous, mode, parentDescriptor }) {
  const directory = dirname(path);
  const temporary = join(directory, `.repopress-${randomUUID()}.tmp`);
  const descriptor = openSync(temporary, 'wx', 0o600);
  try {
    try {
      writeFileSync(descriptor, bytes);
      if (mode !== undefined) fchmodSync(descriptor, Number(mode & 0o777n));
      fsyncSync(descriptor);
    } finally {
      closeSync(descriptor);
    }
    if (previous) {
      const latest = readFile(path, maximumMarkdownBytes);
      if (revision(latest.info, latest.bytes) !== previous) throw conflict();
      renameSync(temporary, path);
    } else {
      // A different writer creating the same name wins without being overwritten.
      linkSync(temporary, path);
    }
  } finally {
    try { unlinkSync(temporary); } catch (error) { if (error.code !== 'ENOENT') throw error; }
  }
  if (parentDescriptor !== undefined) {
    fsyncSync(parentDescriptor);
  } else {
    const parent = openSync(directory, directoryOpenFlags);
    try { fsyncSync(parent); } finally { closeSync(parent); }
  }
}

const directoryOpenFlags = constants.O_RDONLY | constants.O_DIRECTORY | constants.O_NOFOLLOW;
const usesDescriptorPaths = process.platform === 'linux';

function withOpenDirectory(path, operation) {
  const descriptor = openSync(path, directoryOpenFlags);
  try {
    return operation(`/proc/self/fd/${descriptor}`, descriptor);
  } finally {
    closeSync(descriptor);
  }
}

export class MarkdownStore {
  constructor(contentDirectory, siteName) {
    this.root = realpathSync(resolve(contentDirectory));
    const info = lstatSync(this.root, { bigint: true });
    if (!info.isDirectory()) throw new Error('The content path must be an existing directory.');
    this.rootIdentity = { dev: info.dev, ino: info.ino };
    this.siteName = siteName ?? basename(this.root);
    this.recoveryScope = digest(JSON.stringify([
      'RepoPress standalone', hostname(), this.root, String(info.dev), String(info.ino)
    ]));
    const scope = this.recoveryScope;
    this.siteID = `${scope.slice(0, 8)}-${scope.slice(8, 12)}-4${scope.slice(13, 16)}-8${scope.slice(17, 20)}-${scope.slice(20, 32)}`;
  }

  checkRoot() {
    const current = lstatSync(this.root, { bigint: true });
    if (!current.isDirectory() || current.dev !== this.rootIdentity.dev || current.ino !== this.rootIdentity.ino ||
        realpathSync(this.root) !== this.root) {
      throw new WorkbenchError(503, 'The content directory changed. Restart the workbench to confirm its location.');
    }
  }

  withRoot(operation) {
    this.checkRoot();
    // Linux is the supported standalone host. Keep each ancestor open while
    // resolving the next component so replacing a pathname cannot redirect I/O.
    if (!usesDescriptorPaths) return operation(this.root);
    return withOpenDirectory(this.root, (path, descriptor) => {
      const current = fstatSync(descriptor, { bigint: true });
      if (current.dev !== this.rootIdentity.dev || current.ino !== this.rootIdentity.ino) {
        throw new WorkbenchError(503, 'The content directory changed. Restart the workbench to confirm its location.');
      }
      return operation(path, descriptor);
    });
  }

  paths() {
    const files = [];
    let visited = 0;
    const walk = (directoryPath, relative, depth) => {
      const directory = opendirSync(directoryPath);
      try {
        for (let entry = directory.readSync(); entry; entry = directory.readSync()) {
          if (++visited > maximumEntries) {
            throw new WorkbenchError(413, 'This directory is too large. Choose a smaller article directory.');
          }
          if (!eligibleName(entry.name)) continue;
          const path = relative ? `${relative}/${entry.name}` : entry.name;
          if (fileID(path).length > 4096) continue;
          if (entry.isDirectory() && depth < maximumDepth) {
            const childPath = join(directoryPath, entry.name);
            if (usesDescriptorPaths) {
              try {
                withOpenDirectory(childPath, anchored => walk(anchored, path, depth + 1));
              } catch (error) {
                if (!['ENOENT', 'ENOTDIR', 'ELOOP'].includes(error.code)) throw error;
              }
            } else {
              walk(childPath, path, depth + 1);
            }
          } else if (entry.isFile() && isMarkdown(entry.name)) {
            if (files.length >= maximumFiles) {
              throw new WorkbenchError(413, 'There are too many Markdown files. Choose a smaller article directory.');
            }
            files.push(path);
          }
        }
      } finally {
        directory.closeSync();
      }
    };
    this.withRoot(path => walk(path, '', 0));
    return files;
  }

  withFile(id, operation) {
    const components = relativePath(id);
    const relative = components.join('/');
    const walk = (parent, descriptor, index) => {
      const path = join(parent, components[index]);
      if (index === components.length - 1) return operation(path, relative, descriptor);
      if (usesDescriptorPaths) {
        return withOpenDirectory(path, (child, fd) => walk(child, fd, index + 1));
      }
      if (!lstatSync(path).isDirectory()) throw missing();
      return walk(path, undefined, index + 1);
    };
    try {
      return this.withRoot((parent, descriptor) => walk(parent, descriptor, 0));
    } catch (error) {
      if (['ENOENT', 'ENOTDIR', 'ELOOP'].includes(error.code)) throw missing();
      throw error;
    }
  }

  read(id, limit = maximumMarkdownBytes) {
    return this.withFile(id, (path, relative) => ({ relative, ...readFile(path, limit) }));
  }

  row(file, id, body) {
    const folder = file.relative.includes('/') ? file.relative.slice(0, file.relative.lastIndexOf('/')) : '';
    return {
      id, title: markdownTitle(file.relative, body), summary: '', folder,
      updatedAt: new Date(Number(file.info.mtimeMs)).toISOString()
    };
  }

  list() {
    const drafts = this.paths().flatMap(relative => {
      const id = fileID(relative);
      try {
        const file = this.read(id, 8192);
        return [this.row(file, id, file.bytes.toString('utf8'))];
      } catch (error) {
        if (error.status === 404 || error.status === 409) return [];
        throw error;
      }
    });
    drafts.sort((first, second) => second.updatedAt.localeCompare(first.updatedAt) || first.title.localeCompare(second.title));
    return {
      drafts, siteID: this.siteID, siteName: this.siteName, recoveryScope: this.recoveryScope,
      areas: ['writing'], templates: [], tags: [], categories: []
    };
  }

  open(id) {
    const file = this.read(id);
    return this.document(file, id);
  }

  document(file, id) {
    const body = visibleBody(file.bytes);
    return { ...this.row(file, id, body), body, version: revision(file.info, file.bytes) };
  }

  create(title, requestID = randomUUID()) {
    if (typeof title !== 'string' || !title.isWellFormed() || !title.trim() ||
        title.length > 500 || /[\r\n\u0000]/u.test(title)) {
      throw new WorkbenchError(400, 'Enter a title on a single line.');
    }
    if (typeof requestID !== 'string' || !/^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$/u.test(requestID)) {
      throw new WorkbenchError(400, 'The create request ID is invalid.');
    }
    const stem = title.normalize('NFKD').toLowerCase().replace(/[^a-z0-9]+/gu, '-')
      .replace(/^-|-$/gu, '').slice(0, 64) || 'article';
    const relative = `${stem}-${requestID}.md`;
    const id = fileID(relative);
    return this.withFile(id, (path, _, parentDescriptor) => {
      try {
        writeFileAtomically(path, Buffer.from(`# ${title.trim()}\n\n`), { parentDescriptor });
      } catch (error) {
        if (error.code !== 'EEXIST') throw error;
      }
      return this.document({ relative, ...readFile(path, maximumMarkdownBytes) }, id);
    });
  }

  save({ id, body, version }) {
    if (typeof body !== 'string' || !body.isWellFormed() || body.includes('\0') || typeof version !== 'string') {
      throw new WorkbenchError(400, 'The article text or revision is invalid.');
    }
    if (Buffer.byteLength(body) > maximumMarkdownBytes) {
      throw new WorkbenchError(413, 'The Markdown file exceeds 1 MiB.');
    }
    return this.withFile(id, (path, relative, parentDescriptor) => {
      const file = { relative, ...readFile(path, maximumMarkdownBytes) };
      if (revision(file.info, file.bytes) !== version) throw conflict();
      if (visibleBody(file.bytes) === body) return this.document(file, id);
      const encoded = encodedEdit(file.bytes, body);
      if (encoded.length > maximumMarkdownBytes) {
        throw new WorkbenchError(413, 'The Markdown file exceeds 1 MiB.');
      }
      writeFileAtomically(path, encoded, { previous: version, mode: file.info.mode, parentDescriptor });
      const written = { relative, ...readFile(path, maximumMarkdownBytes) };
      if (!written.bytes.equals(encoded)) throw conflict();
      return this.document(written, id);
    });
  }

  search(query) {
    if (typeof query !== 'string' || !query.trim() || query.length > 256) {
      throw new WorkbenchError(400, 'Enter a search term of up to 256 characters.');
    }
    const escaped = query.replace(/[.*+?^${}()|[\]\\]/gu, '\\$&');
    const pattern = new RegExp(escaped, 'iu');
    const hits = [];
    let total = 0;
    for (const relative of this.paths()) {
      const id = fileID(relative);
      let document;
      try { document = this.open(id); } catch (error) {
        if ([404, 409, 422].includes(error.status)) continue;
        throw error;
      }
      total += Buffer.byteLength(document.body);
      if (total > maximumSearchBytes) {
        throw new WorkbenchError(413, 'There is too much Markdown for a workspace search. Choose a smaller directory.');
      }
      for (const field of ['title', 'body']) {
        const text = document[field];
        const match = pattern.exec(text);
        if (!match) continue;
        hits.push({
          id, field, match: match[0], start: match.index,
          snippet: text.slice(Math.max(0, match.index - 45), match.index + match[0].length + 65)
        });
        break;
      }
    }
    return { hits };
  }
}
