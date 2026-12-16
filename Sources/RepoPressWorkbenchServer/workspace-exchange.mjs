import { createHash, randomUUID } from 'node:crypto';
import { extname, basename } from 'node:path';
import { WorkbenchError } from './errors.mjs';

export const WORKSPACE_EXCHANGE_FORMAT = 'com.repopress.workspace-exchange';
export const MAX_EXCHANGE_BYTES = 16 * 1024 * 1024;
export const MAX_EXCHANGE_ATTACHMENT_BYTES = 12 * 1024 * 1024;
export const MAX_EXCHANGE_DRAFTS_IMPORT = 200;

const RECOGNIZED_SITE_KINDS = new Set([
  'zola', 'jinfang', 'astro', 'hugo', 'hexo', 'jekyll',
  'vitePress', 'nextJS', 'quartz', 'foam', 'docusaurus', 'mkDocs'
]);

const SSG_TO_SITE_KIND = {
  zola: 'zola',
  jinfang: 'jinfang',
  astro: 'astro',
  hugo: 'hugo',
  hexo: 'hexo',
  jekyll: 'jekyll',
  vitepress: 'vitePress',
  nextjs: 'nextJS',
  quartz: 'quartz',
  foam: 'foam',
  docusaurus: 'docusaurus',
  mkdocs: 'mkDocs'
};

const MIME_BY_EXT = {
  '.png': 'image/png',
  '.jpg': 'image/jpeg',
  '.jpeg': 'image/jpeg',
  '.webp': 'image/webp',
  '.gif': 'image/gif',
  '.svg': 'image/svg+xml'
};

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/iu;
const ISO_UTC_SECOND_RE = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$/u;
const SHA256_HEX_RE = /^[0-9a-f]{64}$/u;

function sha256Hex(data) {
  return createHash('sha256').update(data).digest('hex');
}

function hasControlChars(str) {
  return /[\u0000-\u001f\u007f]/u.test(String(str ?? ''));
}

export function isSafeRelativePublishPath(rawPath) {
  if (typeof rawPath !== 'string' || !rawPath.length) return false;
  if (rawPath.startsWith('/') || rawPath.includes('\\') || hasControlChars(rawPath)) return false;
  const parts = rawPath.split('/');
  return parts.length > 0 && parts.every(seg => seg.length > 0 && seg !== '.' && seg !== '..');
}

export function canonicalJSONStringify(value) {
  if (value === null || typeof value !== 'object') {
    return JSON.stringify(value);
  }
  if (Array.isArray(value)) {
    return '[' + value.map(item => canonicalJSONStringify(item)).join(',') + ']';
  }
  const keys = Object.keys(value).filter(k => value[k] !== undefined).sort();
  return '{' + keys.map(k => `${JSON.stringify(k)}:${canonicalJSONStringify(value[k])}`).join(',') + '}';
}

function rejectNulls(value) {
  if (value === null) throw new WorkbenchError(400, 'Workspace exchange package contains invalid null values.');
  if (Array.isArray(value)) {
    for (const item of value) rejectNulls(item);
  } else if (typeof value === 'object') {
    for (const child of Object.values(value)) rejectNulls(child);
  }
}

function assertAllowedKeys(obj, required, optional = []) {
  if (!obj || typeof obj !== 'object' || Array.isArray(obj)) {
    throw new WorkbenchError(400, 'Invalid workspace exchange JSON object.');
  }
  const allowed = new Set([...required, ...optional]);
  for (const key of required) {
    if (!Object.prototype.hasOwnProperty.call(obj, key)) {
      throw new WorkbenchError(400, `Workspace exchange missing required field "${key}".`);
    }
  }
  for (const key of Object.keys(obj)) {
    if (!allowed.has(key)) {
      throw new WorkbenchError(400, `Workspace exchange contains unrecognized field "${key}".`);
    }
  }
}

function assertUTCDate(value, label) {
  if (typeof value !== 'string' || !ISO_UTC_SECOND_RE.test(value) || !Number.isFinite(Date.parse(value))) {
    throw new WorkbenchError(400, `Workspace exchange has an invalid timestamp for "${label}".`);
  }
}

function formatWholeSecondUTC(raw) {
  const parsed = raw ? Date.parse(String(raw)) : NaN;
  const dt = Number.isFinite(parsed) ? new Date(parsed) : new Date();
  return dt.toISOString().replace(/\.\d{3}Z$/u, 'Z');
}

function normalizeSiteKind(ssg) {
  const key = String(ssg || '').trim().toLowerCase();
  return SSG_TO_SITE_KIND[key] || 'hugo';
}

function slugifyText(text) {
  const s = String(text || '')
    .normalize('NFKD')
    .toLowerCase()
    .replace(/[^a-z0-9\u4e00-\u9fff-]+/gu, '-')
    .replace(/-+/gu, '-')
    .replace(/^-|-$/gu, '');
  return s.slice(0, 80) || 'imported-draft';
}

function extractRawPayloadJSONSlice(rawText) {
  const idx = rawText.indexOf('"payload"');
  if (idx < 0) return null;
  const colon = rawText.indexOf(':', idx + 9);
  if (colon < 0) return null;
  let pos = colon + 1;
  while (pos < rawText.length && /\s/u.test(rawText[pos])) pos += 1;
  if (rawText[pos] !== '{') return null;
  let depth = 0;
  let inStr = false;
  let escaped = false;
  for (let i = pos; i < rawText.length; i += 1) {
    const ch = rawText[i];
    if (inStr) {
      if (escaped) escaped = false;
      else if (ch === '\\') escaped = true;
      else if (ch === '"') inStr = false;
      continue;
    }
    if (ch === '"') { inStr = true; continue; }
    if (ch === '{') depth += 1;
    else if (ch === '}') {
      depth -= 1;
      if (depth === 0) return rawText.slice(pos, i + 1);
    }
  }
  return null;
}

export function decodeWorkspaceExchange(rawInput) {
  let rawBytes;
  if (Buffer.isBuffer(rawInput)) {
    rawBytes = rawInput;
  } else if (typeof rawInput === 'string') {
    const trimmed = rawInput.trim();
    if (!trimmed) throw new WorkbenchError(400, 'Provide a .rpworkspaceexchange file.');
    if (trimmed.startsWith('{')) {
      rawBytes = Buffer.from(trimmed, 'utf8');
    } else {
      const cleaned = trimmed.replace(/\s+/gu, '');
      if (!/^[A-Za-z0-9+/]*={0,2}$/u.test(cleaned)) {
        throw new WorkbenchError(400, 'Invalid workspace exchange file encoding.');
      }
      rawBytes = Buffer.from(cleaned, 'base64');
    }
  } else {
    throw new WorkbenchError(400, 'Provide a .rpworkspaceexchange file.');
  }

  if (!rawBytes.length || rawBytes.length > MAX_EXCHANGE_BYTES) {
    throw new WorkbenchError(413, 'Workspace exchange file is empty or exceeds the 16 MiB browser transfer limit.');
  }

  const rawText = rawBytes.toString('utf8');
  let pkg;
  try {
    pkg = JSON.parse(rawText);
  } catch {
    throw new WorkbenchError(400, 'The file is not valid JSON.');
  }

  rejectNulls(pkg);
  assertAllowedKeys(pkg, ['manifest', 'payload']);
  const { manifest, payload } = pkg;
  assertAllowedKeys(manifest, ['format', 'version', 'createdAt', 'payloadSHA256', 'itemCounts']);
  if (manifest.format !== WORKSPACE_EXCHANGE_FORMAT) {
    throw new WorkbenchError(400, 'Unrecognized workspace exchange format.');
  }
  if (!Number.isInteger(manifest.version) || manifest.version < 1 || manifest.version > 3) {
    throw new WorkbenchError(400, `Unsupported workspace exchange version: ${manifest.version}.`);
  }
  assertUTCDate(manifest.createdAt, 'manifest.createdAt');
  if (typeof manifest.payloadSHA256 !== 'string' || !SHA256_HEX_RE.test(manifest.payloadSHA256)) {
    throw new WorkbenchError(400, 'Invalid manifest payloadSHA256.');
  }
  assertAllowedKeys(manifest.itemCounts, ['profiles', 'drafts', 'attachments']);
  assertAllowedKeys(payload, ['profiles', 'drafts']);
  if (!Array.isArray(payload.profiles) || !Array.isArray(payload.drafts)) {
    throw new WorkbenchError(400, 'Workspace exchange payload must contain profiles and drafts arrays.');
  }
  if (!payload.profiles.length && !payload.drafts.length) {
    throw new WorkbenchError(400, 'Workspace exchange package is empty.');
  }
  if (payload.profiles.length > 1000 || payload.drafts.length > 10_000) {
    throw new WorkbenchError(413, 'Workspace exchange exceeds item limits.');
  }

  // Verify manifest payload SHA-256 against canonical sorted-key JSON (and allow v3 exact canonical raw slice for fractional timestamps)
  const canonicalPayload = canonicalJSONStringify(payload);
  let hashOK = sha256Hex(Buffer.from(canonicalPayload, 'utf8')) === manifest.payloadSHA256;
  if (!hashOK && manifest.version === 3) {
    const rawSlice = extractRawPayloadJSONSlice(rawText);
    if (rawSlice && sha256Hex(Buffer.from(rawSlice, 'utf8')) === manifest.payloadSHA256) {
      hashOK = true;
    }
  }
  if (!hashOK) {
    throw new WorkbenchError(400, 'Workspace exchange integrity check failed (payload SHA-256 mismatch).');
  }

  const profileIDs = new Set();
  for (const profile of payload.profiles) {
    assertAllowedKeys(profile, ['id', 'name', 'siteKind', 'repoOwner', 'repoName', 'branch']);
    if (typeof profile.id !== 'string' || !UUID_RE.test(profile.id) || profileIDs.has(profile.id.toLowerCase())) {
      throw new WorkbenchError(400, 'Workspace exchange contains an invalid or duplicate profile ID.');
    }
    profileIDs.add(profile.id.toLowerCase());
    if (!RECOGNIZED_SITE_KINDS.has(profile.siteKind) || typeof profile.name !== 'string' || !profile.name.trim() || hasControlChars(profile.name)) {
      throw new WorkbenchError(400, 'Workspace exchange contains an invalid site profile.');
    }
    for (const k of ['repoOwner', 'repoName', 'branch']) {
      if (typeof profile[k] !== 'string' || hasControlChars(profile[k])) {
        throw new WorkbenchError(400, 'Workspace exchange contains invalid repository metadata.');
      }
    }
  }

  const draftIDs = new Set();
  const attachmentIDs = new Set();
  let totalAttachments = 0;
  let totalAttachmentBytes = 0;
  const version = manifest.version;

  for (const draft of payload.drafts) {
    const required = [
      'id', 'scope', 'title', 'date', 'slug', 'tags', 'categories', 'authors',
      'visibility', 'summary', 'bodyMarkdown', 'createdAt', 'updatedAt', 'attachments'
    ];
    const optional = ['sourceProfileID', 'coverAttachmentID', 'targetWordCount'];
    if (version >= 2) {
      required.push('sourceDraft');
      optional.push('origin', 'frontMatter', 'customFrontMatterPresetFields');
    }
    if (version >= 3) {
      optional.push('editingActivity');
    }
    assertAllowedKeys(draft, required, optional);
    if (typeof draft.id !== 'string' || !UUID_RE.test(draft.id) || draftIDs.has(draft.id.toLowerCase())) {
      throw new WorkbenchError(400, 'Workspace exchange contains an invalid or duplicate draft ID.');
    }
    draftIDs.add(draft.id.toLowerCase());
    if (!['general', 'site'].includes(draft.scope)) {
      throw new WorkbenchError(400, 'Workspace exchange draft has an invalid scope.');
    }
    if (draft.scope === 'site' && (typeof draft.sourceProfileID !== 'string' || !UUID_RE.test(draft.sourceProfileID))) {
      throw new WorkbenchError(400, 'Site-scoped draft is missing a valid sourceProfileID.');
    }
    if (draft.scope === 'general' && draft.sourceProfileID !== undefined) {
      throw new WorkbenchError(400, 'General-scoped draft must not carry sourceProfileID.');
    }
    if (!['public', 'private'].includes(draft.visibility)) {
      throw new WorkbenchError(400, 'Workspace exchange draft has an invalid visibility.');
    }
    if (typeof draft.slug !== 'string' || hasControlChars(draft.slug)) {
      throw new WorkbenchError(400, 'Workspace exchange draft has an invalid slug.');
    }
    assertUTCDate(draft.date, 'draft.date');
    assertUTCDate(draft.createdAt, 'draft.createdAt');
    assertUTCDate(draft.updatedAt, 'draft.updatedAt');
    if (version >= 2 && typeof draft.sourceDraft !== 'boolean') {
      throw new WorkbenchError(400, 'Workspace exchange v2+ draft requires boolean sourceDraft.');
    }
    if (draft.targetWordCount !== undefined) {
      if (!Number.isInteger(draft.targetWordCount) || draft.targetWordCount < 1 || draft.targetWordCount > 1_000_000) {
        throw new WorkbenchError(400, 'Workspace exchange draft has an invalid targetWordCount.');
      }
    }
    if (draft.origin !== undefined) {
      assertAllowedKeys(draft.origin, ['platform', 'draftID']);
      if (!['ios', 'macos'].includes(draft.origin.platform) || !UUID_RE.test(String(draft.origin.draftID || ''))) {
        throw new WorkbenchError(400, 'Workspace exchange draft has an invalid origin.');
      }
    }
    if (draft.frontMatter !== undefined) {
      assertAllowedKeys(draft.frontMatter, ['syntax', 'rawBlock', 'sourceSiteKind']);
      if (!['yaml', 'toml'].includes(draft.frontMatter.syntax) ||
          !RECOGNIZED_SITE_KINDS.has(draft.frontMatter.sourceSiteKind) ||
          typeof draft.frontMatter.rawBlock !== 'string' || !draft.frontMatter.rawBlock.length) {
        throw new WorkbenchError(400, 'Workspace exchange draft has invalid raw frontMatter metadata.');
      }
    }
    for (const arrKey of ['tags', 'categories', 'authors']) {
      if (!Array.isArray(draft[arrKey]) || !draft[arrKey].every(v => typeof v === 'string')) {
        throw new WorkbenchError(400, `Workspace exchange draft "${arrKey}" must be a string array.`);
      }
    }
    if (!Array.isArray(draft.attachments)) {
      throw new WorkbenchError(400, 'Workspace exchange draft attachments must be an array.');
    }

    const publishPaths = new Set();
    let coverCount = 0;
    for (const att of draft.attachments) {
      assertAllowedKeys(att, ['id', 'originalFilename', 'mimeType', 'relativePublishPath', 'role', 'bytes', 'sha256'], ['altText', 'caption']);
      if (typeof att.id !== 'string' || !UUID_RE.test(att.id) || attachmentIDs.has(att.id.toLowerCase())) {
        throw new WorkbenchError(400, 'Workspace exchange contains an invalid or duplicate attachment ID.');
      }
      attachmentIDs.add(att.id.toLowerCase());
      if (!['inline', 'cover'].includes(att.role)) {
        throw new WorkbenchError(400, 'Workspace exchange attachment has an invalid role.');
      }
      if (att.role === 'cover') coverCount += 1;
      if (typeof att.originalFilename !== 'string' || !att.originalFilename || hasControlChars(att.originalFilename) ||
          typeof att.mimeType !== 'string' || !att.mimeType || hasControlChars(att.mimeType) ||
          !isSafeRelativePublishPath(att.relativePublishPath)) {
        throw new WorkbenchError(400, `Unsafe attachment path in workspace exchange: ${att.relativePublishPath}`);
      }
      const lowerPath = att.relativePublishPath.toLowerCase();
      if (publishPaths.has(lowerPath)) {
        throw new WorkbenchError(400, `Duplicate attachment publish path: ${att.relativePublishPath}`);
      }
      publishPaths.add(lowerPath);
      if (typeof att.bytes !== 'string' || typeof att.sha256 !== 'string' || !SHA256_HEX_RE.test(att.sha256)) {
        throw new WorkbenchError(400, `Invalid attachment payload or hash for ${att.originalFilename}.`);
      }
      const decodedBytes = Buffer.from(att.bytes, 'base64');
      totalAttachmentBytes += decodedBytes.length;
      if (totalAttachmentBytes > MAX_EXCHANGE_ATTACHMENT_BYTES) {
        throw new WorkbenchError(413, 'Workspace exchange attachments exceed the 12 MiB limit.');
      }
      if (sha256Hex(decodedBytes) !== att.sha256) {
        throw new WorkbenchError(400, `Attachment SHA-256 mismatch for ${att.originalFilename}.`);
      }
      totalAttachments += 1;
    }
    if (coverCount > 1) {
      throw new WorkbenchError(400, 'Workspace exchange draft cannot declare multiple cover attachments.');
    }
    if (draft.coverAttachmentID !== undefined) {
      const okCover = draft.attachments.some(a => a.id === draft.coverAttachmentID && a.role === 'cover');
      if (!okCover) {
        throw new WorkbenchError(400, 'Workspace exchange draft coverAttachmentID does not reference a cover attachment.');
      }
    }
  }

  if (manifest.itemCounts.profiles !== payload.profiles.length ||
      manifest.itemCounts.drafts !== payload.drafts.length ||
      manifest.itemCounts.attachments !== totalAttachments) {
    throw new WorkbenchError(400, 'Workspace exchange manifest itemCounts do not match payload.');
  }

  return pkg;
}

function compareDraftAgainstLocal(incoming, existing) {
  const norm = s => String(s || '').replace(/\r\n?/gu, '\n').trim();
  const normArr = a => (Array.isArray(a) ? a.map(x => String(x).trim()).filter(Boolean) : []);
  const changedFields = [];
  if (norm(incoming.title) !== norm(existing.title)) changedFields.push('title');
  if (norm(incoming.summary) !== norm(existing.summary)) changedFields.push('summary');
  if (norm(incoming.slug).toLowerCase() !== norm(existing.slug).toLowerCase()) changedFields.push('slug');
  if (JSON.stringify(normArr(incoming.tags)) !== JSON.stringify(normArr(existing.tags))) changedFields.push('tags');
  if (JSON.stringify(normArr(incoming.categories)) !== JSON.stringify(normArr(existing.categories))) changedFields.push('categories');
  if (JSON.stringify(normArr(incoming.authors)) !== JSON.stringify(normArr(existing.authors))) changedFields.push('authors');
  if ((incoming.visibility === 'private') !== Boolean(existing.isPrivate)) changedFields.push('visibility');
  if (norm(incoming.bodyMarkdown) !== norm(existing.body)) changedFields.push('bodyMarkdown');
  return changedFields;
}

export function previewWorkspaceExchange({ data, markdownStore }) {
  const pkg = decodeWorkspaceExchange(data);
  const profileByID = new Map(pkg.payload.profiles.map(p => [p.id, p]));

  const existingSite = [];
  const existingBySlug = new Map();
  const existingByTitle = new Map();
  const listed = markdownStore.list({ includeLocal: true }).drafts || [];
  for (const row of listed) {
    let opened;
    try { opened = markdownStore.open(row.id, { localDraft: Boolean(row.localDraft) }); }
    catch { continue; }
    existingSite.push(opened);
    const normSlug = String(opened.slug || '').trim().toLowerCase();
    const normTitle = String(opened.title || '').trim().toLowerCase();
    if (normSlug && !existingBySlug.has(normSlug)) existingBySlug.set(normSlug, opened);
    if (normTitle && !existingByTitle.has(normTitle)) existingByTitle.set(normTitle, opened);
  }

  let newCount = 0;
  let identicalCount = 0;
  let modifiedCount = 0;
  let conflictCount = 0;
  const items = pkg.payload.drafts.map(draft => {
    const srcProfile = draft.sourceProfileID ? profileByID.get(draft.sourceProfileID) : null;
    const normSlug = String(draft.slug || '').trim().toLowerCase();
    const normTitle = String(draft.title || '').trim().toLowerCase();
    const bySlug = normSlug ? existingBySlug.get(normSlug) : null;
    const byTitle = normTitle ? existingByTitle.get(normTitle) : null;
    const candidate = bySlug || byTitle || null;

    let status = 'new';
    let changedFields = [];
    if (candidate) {
      changedFields = compareDraftAgainstLocal(draft, candidate);
      if (changedFields.length === 0) {
        status = 'identical';
        identicalCount += 1;
      } else if (bySlug && normTitle && String(bySlug.title || '').trim().toLowerCase() !== normTitle) {
        status = 'slug-conflict';
        conflictCount += 1;
      } else {
        status = 'modified';
        modifiedCount += 1;
      }
    } else {
      newCount += 1;
    }

    const isPrivate = draft.visibility === 'private' || Boolean(candidate?.isPrivate);
    return {
      id: draft.id,
      title: draft.title || draft.slug || 'Untitled',
      slug: draft.slug || '',
      scope: draft.scope,
      visibility: draft.visibility,
      sourceProfileName: srcProfile?.name || '',
      sourceSiteKind: srcProfile?.siteKind || draft.frontMatter?.sourceSiteKind || '',
      date: draft.date,
      updatedAt: draft.updatedAt,
      targetWordCount: draft.targetWordCount || 0,
      attachmentCount: draft.attachments.length,
      status,
      changedFields: isPrivate ? [] : changedFields,
      privateMasked: isPrivate,
      matchedLocalID: candidate?.id || '',
      matchedLocalTitle: candidate?.title || '',
      matchedIsLocalDraft: Boolean(candidate?.isLocalDraft),
      recommendedImport: status !== 'identical'
    };
  });

  return {
    manifest: pkg.manifest,
    profiles: pkg.payload.profiles,
    items,
    summary: {
      total: items.length,
      newCount,
      identicalCount,
      modifiedCount,
      conflictCount,
      attachmentCount: pkg.manifest.itemCounts.attachments
    }
  };
}

export async function importWorkspaceExchange({
  data,
  selectedDraftIDs = [],
  destination = 'localDraft',
  slugOverrides = {},
  confirmed = false,
  markdownStore,
  mediaStore = null,
  database = null
}) {
  if (confirmed !== true) {
    throw new WorkbenchError(400, 'Confirm importing the selected drafts from this workspace exchange package.');
  }
  const dest = destination === 'siteDraft' ? 'siteDraft' : 'localDraft';
  const pkg = decodeWorkspaceExchange(data);

  const selectedSet = Array.isArray(selectedDraftIDs) && selectedDraftIDs.length
    ? new Set(selectedDraftIDs.map(id => String(id || '').trim()).filter(Boolean))
    : null;
  const toImport = selectedSet
    ? pkg.payload.drafts.filter(d => selectedSet.has(d.id))
    : pkg.payload.drafts;
  if (!toImport.length) {
    throw new WorkbenchError(400, 'Select at least one draft to import.');
  }
  if (toImport.length > MAX_EXCHANGE_DRAFTS_IMPORT) {
    throw new WorkbenchError(400, `At most ${MAX_EXCHANGE_DRAFTS_IMPORT} drafts can be imported in one batch.`);
  }

  const imported = [];
  const skipped = [];
  let attachmentsWritten = 0;

  const mediaCatalog = dest === 'siteDraft' && mediaStore ? mediaStore.listMedia() : null;
  const defaultMediaDir = mediaCatalog?.directories?.[0] || '';

  for (const draft of toImport) {
    const title = String(draft.title || '').trim() || draft.slug || 'Imported Draft';
    const overrideSlug = typeof slugOverrides?.[draft.id] === 'string' ? slugOverrides[draft.id].trim() : '';
    const desiredSlug = overrideSlug || draft.slug || '';

    if (dest === 'localDraft') {
      if (!database) {
        throw new WorkbenchError(403, 'Importing as local drafts requires a persistent database.');
      }
      const created = markdownStore.create(title, randomUUID(), { localDraft: true });
      const saved = markdownStore.save({
        id: created.id,
        version: created.version,
        localDraft: true,
        title,
        summary: draft.summary || '',
        slug: desiredSlug,
        date: draft.date,
        tags: draft.tags,
        categories: draft.categories,
        authors: draft.authors,
        body: draft.bodyMarkdown || ''
      });
      if (draft.targetWordCount && database) {
        database.setState(`wordGoal:${markdownStore.siteID}:${saved.id}`, String(draft.targetWordCount));
      }
      imported.push({ sourceID: draft.id, id: saved.id, title: saved.title, localDraft: true });
      continue;
    }

    // Destination: unpublished siteDraft (non-destructive new Markdown file)
    const created = markdownStore.create(title, randomUUID(), { localDraft: false });
    const saved = markdownStore.save({
      id: created.id,
      version: created.version,
      localDraft: false,
      title,
      summary: draft.summary || '',
      slug: desiredSlug,
      date: draft.date,
      tags: draft.tags,
      categories: draft.categories,
      authors: draft.authors,
      siteDraft: true,
      isPrivate: draft.visibility === 'private',
      body: draft.bodyMarkdown || ''
    });

    if (draft.targetWordCount && database) {
      database.setState(`wordGoal:${markdownStore.siteID}:${saved.id}`, String(draft.targetWordCount));
    }

    if (mediaStore && mediaCatalog && defaultMediaDir && draft.attachments.length) {
      for (const att of draft.attachments) {
        try {
          await mediaStore.importMedia({
            directory: defaultMediaDir,
            scope: mediaCatalog.scope,
            name: basename(att.originalFilename || att.relativePublishPath),
            data: att.bytes,
            autoRename: true,
            allowSVG: att.mimeType === 'image/svg+xml'
          });
          attachmentsWritten += 1;
        } catch {
          // Keep draft imported even if an optional attachment format is unsupported by media policies
        }
      }
    }

    imported.push({ sourceID: draft.id, id: saved.id, title: saved.title, localDraft: false });
  }

  database?.logOperation?.({
    siteID: markdownStore.siteID,
    category: 'site',
    action: 'exchange-import',
    summary: `导入 .rpworkspaceexchange（${imported.length} 篇，${dest === 'localDraft' ? '本地草稿' : '站点草稿'}）`
  });

  return { ok: true, destination: dest, imported, skipped, attachmentsWritten };
}

export function exportWorkspaceExchange({
  draftIDs = [],
  includeSite = true,
  includeLocal = true,
  includeAttachments = true,
  markdownStore,
  mediaStore = null,
  siteConfig,
  database = null
}) {
  const siteUUID = (UUID_RE.test(String(siteConfig?.id || '')) ? siteConfig.id : randomUUID()).toUpperCase();
  const siteKind = normalizeSiteKind(siteConfig?.ssg);
  const profile = {
    id: siteUUID,
    name: String(siteConfig?.name || markdownStore.siteName || 'RepoPress Site').trim().slice(0, 120) || 'RepoPress Site',
    siteKind,
    repoOwner: '',
    repoName: '',
    branch: 'main'
  };

  const listed = markdownStore.list({ includeLocal: Boolean(includeLocal) }).drafts || [];
  const requestedSet = Array.isArray(draftIDs) && draftIDs.length
    ? new Set(draftIDs.map(x => String(x || '').trim()).filter(Boolean))
    : null;

  const selectedRows = listed.filter(row => {
    if (requestedSet) return requestedSet.has(row.id);
    if (row.localDraft) return Boolean(includeLocal);
    return Boolean(includeSite);
  }).slice(0, 500);

  if (!selectedRows.length) {
    throw new WorkbenchError(400, 'No articles or drafts selected to export.');
  }

  let remainingAttachmentBytes = MAX_EXCHANGE_ATTACHMENT_BYTES;
  const exportedDrafts = [];
  let totalAttachments = 0;

  for (const row of selectedRows) {
    let doc;
    try { doc = markdownStore.open(row.id, { localDraft: Boolean(row.localDraft) }); }
    catch { continue; }

    const attachments = [];
    if (includeAttachments && mediaStore && !doc.isLocalDraft && Array.isArray(doc.attachments)) {
      const usedPaths = new Set();
      for (const att of doc.attachments) {
        if (!att?.repositoryPath || remainingAttachmentBytes <= 0) continue;
        try {
          const preview = mediaStore.readPreviewImage(att.repositoryPath);
          if (!preview?.bytes?.length || preview.bytes.length > remainingAttachmentBytes) continue;
          const relPub = String(att.relativePath || att.repositoryPath).replace(/^\/+/u, '').replace(/\\/gu, '/');
          if (!isSafeRelativePublishPath(relPub) || usedPaths.has(relPub.toLowerCase())) continue;
          usedPaths.add(relPub.toLowerCase());
          remainingAttachmentBytes -= preview.bytes.length;
          const ext = extname(relPub).toLowerCase();
          attachments.push({
            id: randomUUID().toUpperCase(),
            originalFilename: basename(relPub),
            mimeType: preview.mimeType || MIME_BY_EXT[ext] || 'application/octet-stream',
            relativePublishPath: relPub,
            role: 'inline',
            bytes: preview.bytes.toString('base64'),
            sha256: sha256Hex(preview.bytes)
          });
          totalAttachments += 1;
        } catch {}
      }
    }

    const nowUTC = formatWholeSecondUTC(doc.updatedAt || new Date().toISOString());
    const dateUTC = formatWholeSecondUTC(doc.date || doc.updatedAt || nowUTC);
    const draftObj = {
      id: randomUUID().toUpperCase(),
      scope: doc.isLocalDraft ? 'general' : 'site',
      ...(doc.isLocalDraft ? {} : { sourceProfileID: siteUUID }),
      title: String(doc.title || '').slice(0, 500),
      date: dateUTC,
      slug: String(doc.slug || '').replace(/[\u0000-\u001f\u007f]/gu, '').slice(0, 200),
      tags: Array.isArray(doc.tags) ? doc.tags.map(String) : [],
      categories: Array.isArray(doc.categories) ? doc.categories.map(String) : [],
      authors: Array.isArray(doc.authors) ? doc.authors.map(String) : [],
      visibility: doc.isPrivate ? 'private' : 'public',
      summary: String(doc.summary || '').slice(0, 2000),
      bodyMarkdown: String(doc.body || ''),
      createdAt: dateUTC,
      updatedAt: nowUTC,
      attachments,
      sourceDraft: doc.isLocalDraft ? true : Boolean(doc.siteDraft)
    };

    if (database) {
      const rawGoal = database.getState(`wordGoal:${markdownStore.siteID}:${doc.id}`);
      const goalNum = Number(rawGoal);
      if (Number.isInteger(goalNum) && goalNum >= 1 && goalNum <= 1_000_000) {
        draftObj.targetWordCount = goalNum;
      }
    }

    exportedDrafts.push(draftObj);
  }

  if (!exportedDrafts.length) {
    throw new WorkbenchError(400, 'No readable articles were available to export.');
  }

  const payload = {
    profiles: [profile],
    drafts: exportedDrafts
  };
  const payloadCanonical = canonicalJSONStringify(payload);
  const manifest = {
    format: WORKSPACE_EXCHANGE_FORMAT,
    version: 2,
    createdAt: formatWholeSecondUTC(),
    payloadSHA256: sha256Hex(Buffer.from(payloadCanonical, 'utf8')),
    itemCounts: {
      profiles: payload.profiles.length,
      drafts: payload.drafts.length,
      attachments: totalAttachments
    }
  };
  const pkg = { manifest, payload };
  const content = canonicalJSONStringify(pkg);
  const bytes = Buffer.from(content, 'utf8');
  if (bytes.length > MAX_EXCHANGE_BYTES) {
    throw new WorkbenchError(413, 'Exported workspace exchange exceeds 16 MiB. Try exporting without attachments or fewer articles.');
  }

  const stamp = manifest.createdAt.replace(/[:T]/gu, '-').slice(0, 19);
  const filename = `${slugifyText(profile.name)}-${stamp}.rpworkspaceexchange`;
  return {
    filename,
    mimeType: 'application/json',
    size: bytes.length,
    sha256: sha256Hex(bytes),
    manifest,
    content
  };
}
