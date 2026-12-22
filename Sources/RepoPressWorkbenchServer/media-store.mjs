import { extractMarkdownImages, rewriteMarkdownImagePaths } from './editor-helpers.mjs';
import { execFile } from 'node:child_process';
import { createHash, randomUUID } from 'node:crypto';
import {
  closeSync, constants, existsSync, fstatSync, fsyncSync, linkSync, lstatSync, mkdirSync,
  mkdtempSync, opendirSync, openSync, readFileSync, readSync, realpathSync, renameSync, rmSync,
  unlinkSync, writeFileSync
} from 'node:fs';
import { tmpdir } from 'node:os';
import { basename, dirname, extname, join, relative as pathRelative } from 'node:path';
import { promisify } from 'node:util';
import { WorkbenchError } from './errors.mjs';

const execFileAsync = promisify(execFile);

const SAFE_MEDIA_TOOL_ENV_KEYS = ['PATH', 'LANG', 'LC_ALL', 'TMPDIR', 'TEMP', 'TMP'];

export function buildSafeMediaToolEnv() {
  const env = {};
  for (const key of SAFE_MEDIA_TOOL_ENV_KEYS) {
    if (process.env[key] !== undefined) env[key] = process.env[key];
  }
  return env;
}

export const MAX_IMAGE_BYTES = 6 * 1024 * 1024;
const MAX_SVG_BYTES = 2 * 1024 * 1024;
const MAX_SVG_NODES = 2000;
const MAX_SVG_DEPTH = 32;
const MAX_MEDIA_FILES = 2000;
const MAX_MEDIA_ENTRIES = 10000;
const MAX_MEDIA_DEPTH = 10;

const IMAGE_EXTENSIONS = new Set(['.png', '.jpg', '.jpeg', '.webp', '.svg', '.heic', '.heif']);
const PREVIEWABLE_MIMES = new Set(['image/png', 'image/jpeg', 'image/webp', 'image/svg+xml']);

const ALLOWED_SVG_TAGS = new Set([
  'svg', 'g', 'defs', 'symbol', 'use', 'title', 'desc',
  'metadata', 'path', 'rect', 'circle', 'ellipse', 'line', 'polyline',
  'polygon', 'text', 'tspan', 'textpath', 'lineargradient', 'radialgradient', 'stop',
  'clippath', 'mask', 'pattern', 'marker', 'switch', 'filter', 'fegaussianblur',
  'feoffset', 'femerge', 'femergenode', 'feblend', 'fecolormatrix', 'fecomponenttransfer', 'fefuncr',
  'fefuncg', 'fefuncb', 'fefunca', 'fecomposite', 'feflood', 'fedropshadow'
]);

const ALLOWED_SVG_ATTRS = new Set([
  'id', 'class', 'lang', 'space', 'viewbox', 'width', 'height',
  'version', 'preserveaspectratio', 'color', 'fill', 'fill-rule', 'fill-opacity', 'stroke',
  'stroke-width', 'stroke-linecap', 'stroke-linejoin', 'stroke-dasharray', 'stroke-dashoffset', 'stroke-miterlimit', 'stroke-opacity',
  'opacity', 'visibility', 'display', 'overflow', 'transform', 'd', 'x',
  'y', 'x1', 'y1', 'x2', 'y2', 'cx', 'cy',
  'r', 'rx', 'ry', 'fx', 'fy', 'fr', 'points',
  'pathlength', 'offset', 'stop-color', 'stop-opacity', 'gradientunits', 'gradienttransform', 'spreadmethod',
  'clip-path', 'clip-rule', 'clippathunits', 'mask', 'maskunits', 'maskcontentunits', 'patternunits',
  'patterncontentunits', 'patterntransform', 'markerwidth', 'markerheight', 'markerunits', 'refx', 'refy',
  'orient', 'marker-start', 'marker-mid', 'marker-end', 'font-family', 'font-size', 'font-weight',
  'font-style', 'letter-spacing', 'word-spacing', 'text-anchor', 'text-decoration', 'dominant-baseline', 'alignment-baseline',
  'dx', 'dy', 'rotate', 'startoffset', 'textlength', 'lengthadjust', 'href',
  'role', 'focusable', 'tabindex', 'filter', 'filterunits', 'primitiveunits', 'in',
  'in2', 'result', 'stddeviation', 'mode', 'type', 'values', 'operator',
  'k1', 'k2', 'k3', 'k4', 'flood-color', 'flood-opacity', 'slope',
  'intercept', 'amplitude', 'exponent', 'tablevalues', 'edge-mode', 'edgemode', 'color-interpolation-filters',
  'shape-rendering', 'text-rendering', 'vector-effect', 'paint-order', 'xmlns', 'xmlns:xlink', 'xlink:href'
]);

const LOCAL_REF_RE = /^#[A-Za-z_][A-Za-z0-9_.:-]*$/u;
const LOCAL_URL_FUNC_RE = /^url\(\s*#[A-Za-z_][A-Za-z0-9_.:-]*\s*\)$/u;
const MAX_SVG_USE_ELEMENTS = 32;
const MAX_RASTER_DIMENSION = 32_768;
const MAX_RASTER_PIXELS = 64_000_000;
const MAX_TICKETS = 16;

function decodeXMLEntities(raw) {
  return String(raw ?? '').replace(/&(?:#x([0-9a-fA-F]+)|#([0-9]+)|([a-zA-Z]+));/gu, (match, hex, dec, named) => {
    if (hex) {
      const code = Number.parseInt(hex, 16);
      return Number.isFinite(code) && code > 0 && code <= 0x10ffff ? String.fromCodePoint(code) : '';
    }
    if (dec) {
      const code = Number.parseInt(dec, 10);
      return Number.isFinite(code) && code > 0 && code <= 0x10ffff ? String.fromCodePoint(code) : '';
    }
    switch (named.toLowerCase()) {
      case 'amp': return '&';
      case 'lt': return '<';
      case 'gt': return '>';
      case 'quot': return '"';
      case 'apos': return "'";
      default: return match;
    }
  });
}

export function probeRasterDimensions(buf, mimeType) {
  if (!Buffer.isBuffer(buf)) return null;
  if (mimeType === 'image/png' && buf.length >= 24 && buf.subarray(12, 16).toString('ascii') === 'IHDR') {
    return { width: buf.readUInt32BE(16), height: buf.readUInt32BE(20) };
  }
  if (mimeType === 'image/jpeg') {
    let offset = 2;
    while (offset + 4 < buf.length) {
      if (buf[offset] !== 0xff) break;
      while (offset < buf.length && buf[offset] === 0xff) offset++;
      if (offset >= buf.length) break;
      const marker = buf[offset++];
      if (marker === 0xd9 || marker === 0xda) break;
      if (marker === 0x01 || (marker >= 0xd0 && marker <= 0xd8)) continue;
      if (offset + 2 > buf.length) break;
      const segLen = buf.readUInt16BE(offset);
      if (segLen < 2 || offset + segLen > buf.length) break;
      const isSOF = (marker >= 0xc0 && marker <= 0xc3) || (marker >= 0xc5 && marker <= 0xc7) ||
        (marker >= 0xc9 && marker <= 0xcb) || (marker >= 0xcd && marker <= 0xcf);
      if (isSOF && segLen >= 7) {
        return { height: buf.readUInt16BE(offset + 3), width: buf.readUInt16BE(offset + 5) };
      }
      offset += segLen;
    }
  }
  if (mimeType === 'image/webp' && buf.length >= 20) {
    let offset = 12;
    for (let chunkIndex = 0; chunkIndex < 64 && offset + 8 <= buf.length; chunkIndex++) {
      const chunk = buf.subarray(offset, offset + 4).toString('ascii');
      const chunkSize = buf.readUInt32LE(offset + 4);
      const dataOffset = offset + 8;
      if (chunk === 'VP8X' && dataOffset + 10 <= buf.length) {
        const width = 1 + (buf[dataOffset + 4] | (buf[dataOffset + 5] << 8) | (buf[dataOffset + 6] << 16));
        const height = 1 + (buf[dataOffset + 7] | (buf[dataOffset + 8] << 8) | (buf[dataOffset + 9] << 16));
        return { width, height };
      }
      if (chunk === 'VP8 ' && dataOffset + 10 <= buf.length &&
          buf[dataOffset + 3] === 0x9d && buf[dataOffset + 4] === 0x01 && buf[dataOffset + 5] === 0x2a) {
        return { width: buf.readUInt16LE(dataOffset + 6) & 0x3fff, height: buf.readUInt16LE(dataOffset + 8) & 0x3fff };
      }
      if (chunk === 'VP8L' && dataOffset + 5 <= buf.length && buf[dataOffset] === 0x2f) {
        const bits = buf.readUInt32LE(dataOffset + 1);
        return { width: (bits & 0x3fff) + 1, height: ((bits >>> 14) & 0x3fff) + 1 };
      }
      const paddedSize = chunkSize + (chunkSize & 1);
      if (paddedSize <= 0 || dataOffset + paddedSize > buf.length) break;
      offset = dataOffset + paddedSize;
    }
  }
  if (mimeType === 'image/heic') {
    return probeISOBMFFDimensions(buf, 0, buf.length, 0);
  }
  return null;
}

function probeISOBMFFDimensions(buf, start, end, depth) {
  if (depth > 8) return null;
  let offset = start;
  let best = null;
  for (let boxIndex = 0; boxIndex < 256 && offset + 8 <= end; boxIndex++) {
    let size = buf.readUInt32BE(offset);
    const type = buf.subarray(offset + 4, offset + 8).toString('ascii');
    let headerSize = 8;
    if (size === 1) {
      if (offset + 16 > end) break;
      const bigSize = Number(buf.readBigUInt64BE(offset + 8));
      if (!Number.isSafeInteger(bigSize) || bigSize < 16) break;
      size = bigSize;
      headerSize = 16;
    } else if (size === 0) {
      size = end - offset;
    }
    if (size < headerSize || offset + size > end) break;
    const payloadStart = offset + headerSize;
    const payloadEnd = offset + size;
    if (type === 'ispe' && payloadStart + 12 <= payloadEnd) {
      const width = buf.readUInt32BE(payloadStart + 4);
      const height = buf.readUInt32BE(payloadStart + 8);
      if (!best || (width * height > best.width * best.height)) {
        best = { width, height };
      }
    } else if (type === 'meta' && payloadStart + 4 <= payloadEnd) {
      const nested = probeISOBMFFDimensions(buf, payloadStart + 4, payloadEnd, depth + 1);
      if (nested && (!best || nested.width * nested.height > best.width * best.height)) best = nested;
    } else if (type === 'iprp' || type === 'ipco') {
      const nested = probeISOBMFFDimensions(buf, payloadStart, payloadEnd, depth + 1);
      if (nested && (!best || nested.width * nested.height > best.width * best.height)) best = nested;
    }
    offset = payloadEnd;
  }
  return best;
}

export function assertBoundedRasterDimensions(buf, mimeType) {
  const dims = probeRasterDimensions(buf, mimeType);
  if (!dims) {
    throw new WorkbenchError(422, 'Unable to verify image dimensions safely.');
  }
  if (dims.width <= 0 || dims.height <= 0 ||
      dims.width > MAX_RASTER_DIMENSION || dims.height > MAX_RASTER_DIMENSION ||
      dims.width * dims.height > MAX_RASTER_PIXELS) {
    throw new WorkbenchError(422, 'Image dimensions exceed safe decoding limits (max 32768px / 64 megapixels).');
  }
}

function pruneBoundedMap(map, maxEntries = MAX_TICKETS) {
  const now = Date.now();
  for (const [k, v] of map) {
    if (!v || v.expiresAt <= now) map.delete(k);
  }
  while (map.size >= maxEntries) {
    const oldest = map.keys().next().value;
    if (oldest === undefined) break;
    map.delete(oldest);
  }
}

export function detectImageMagic(buf) {
  if (!Buffer.isBuffer(buf) || buf.length < 12) return null;
  if (buf[0] === 0x89 && buf[1] === 0x50 && buf[2] === 0x4e && buf[3] === 0x47 &&
      buf[4] === 0x0d && buf[5] === 0x0a && buf[6] === 0x1a && buf[7] === 0x0a) {
    return { mimeType: 'image/png', ext: '.png' };
  }
  if (buf[0] === 0xff && buf[1] === 0xd8 && buf[2] === 0xff) {
    return { mimeType: 'image/jpeg', ext: '.jpg' };
  }
  if (buf.subarray(0, 4).toString('ascii') === 'RIFF' && buf.subarray(8, 12).toString('ascii') === 'WEBP') {
    return { mimeType: 'image/webp', ext: '.webp' };
  }
  if (buf.subarray(4, 8).toString('ascii') === 'ftyp') {
    const brand = buf.subarray(8, 12).toString('ascii').toLowerCase();
    if (['heic', 'heix', 'hevc', 'hevx', 'mif1', 'msf1', 'heif'].includes(brand)) {
      return { mimeType: 'image/heic', ext: '.heic' };
    }
  }
  return null;
}

export function validateStaticSVG(bytes) {
  if (!Buffer.isBuffer(bytes) || !bytes.length || bytes.length > MAX_SVG_BYTES) {
    throw new WorkbenchError(422, 'SVG exceeds size limit or is empty.');
  }
  let text;
  try {
    text = new TextDecoder('utf-8', { fatal: true }).decode(bytes);
  } catch {
    throw new WorkbenchError(422, 'SVG must be valid UTF-8.');
  }
  if (text.includes('\0')) throw new WorkbenchError(422, 'SVG contains null bytes.');
  // Reject DOCTYPE, ENTITY, CDATA, and non-xml processing instructions (e.g. xml-stylesheet).
  if (/<!(?:DOCTYPE|ENTITY|ELEMENT|ATTLIST|\[CDATA\[)/iu.test(text)) {
    throw new WorkbenchError(422, 'SVG cannot contain DOCTYPE, ENTITY, or CDATA declarations.');
  }
  if (/<\?(?!xml[\s?])/iu.test(text)) {
    throw new WorkbenchError(422, 'SVG contains disallowed XML processing instructions.');
  }

  // Strip optional leading BOM and at most one anchored XML declaration, then reject any remaining PIs before stripping comments.
  const withoutDecl = text
    .replace(/^\uFEFF/u, '')
    .replace(/^\s*<\?xml\s[^?<>]*\?>/iu, '');
  if (withoutDecl.includes('<?')) {
    throw new WorkbenchError(422, 'SVG contains disallowed XML processing instructions.');
  }
  const stripped = withoutDecl.replace(/<!--[\s\S]*?-->/gu, '').trim();
  if (stripped.includes('<!--') || stripped.includes('-->')) {
    throw new WorkbenchError(422, 'SVG contains malformed XML comments.');
  }

  if (!stripped.startsWith('<svg') && !stripped.startsWith('<SVG')) {
    throw new WorkbenchError(422, 'Static SVG must have a root <svg> element.');
  }

  const tagPattern = /<(\/?)([A-Za-z_][A-Za-z0-9:._-]*)((?:\s+[^<>]*?)?)(\/?)>/gu;
  const stack = [];
  const ancestorIDs = [];
  const ids = new Set();
  let nodeCount = 0;
  let useCount = 0;
  const useGraph = new Map();
  const idsContainingUse = new Set();
  const allUseTargets = new Set();
  let rootSeen = false;
  let lastIndex = 0;

  let match;
  while ((match = tagPattern.exec(stripped)) !== null) {
    const between = stripped.slice(lastIndex, match.index);
    if (between.includes('<') || between.includes('>')) {
      throw new WorkbenchError(422, 'Malformed XML syntax in SVG.');
    }
    if (!rootSeen && between.trim()) {
      throw new WorkbenchError(422, 'Unexpected text before root <svg> element.');
    }
    lastIndex = tagPattern.lastIndex;

    const closing = match[1] === '/';
    const rawName = match[2];
    const lowerName = rawName.toLowerCase();
    const rawAttrs = match[3] || '';
    const selfClosing = match[4] === '/';

    if (rawName.includes(':')) {
      throw new WorkbenchError(422, `Disallowed namespaced SVG element: <${rawName}>.`);
    }
    if (!ALLOWED_SVG_TAGS.has(lowerName)) {
      throw new WorkbenchError(422, `Disallowed SVG element: <${rawName}>.`);
    }

    if (closing) {
      if (rawAttrs.trim() || selfClosing) throw new WorkbenchError(422, 'Invalid SVG closing tag.');
      const top = stack.pop();
      ancestorIDs.pop();
      if (top !== rawName) throw new WorkbenchError(422, 'Unbalanced XML tags in SVG.');
      continue;
    }

    nodeCount++;
    if (nodeCount > MAX_SVG_NODES) {
      throw new WorkbenchError(422, 'SVG exceeds maximum allowed element count.');
    }
    if (lowerName === 'use') {
      useCount++;
      if (useCount > MAX_SVG_USE_ELEMENTS) {
        throw new WorkbenchError(422, 'SVG exceeds maximum allowed <use> element count.');
      }
    }
    if (!rootSeen) {
      if (lowerName !== 'svg') throw new WorkbenchError(422, 'SVG root element must be <svg>.');
      rootSeen = true;
    } else if (stack.length === 0) {
      throw new WorkbenchError(422, 'SVG cannot contain multiple root elements.');
    }

    // Parse and validate every attribute strictly (decoding XML character entities first).
    let attrPos = 0;
    const seenAttributes = new Set();
    let elementID = '';
    const useTargets = [];
    const attrRegex = /\s+([A-Za-z_][A-Za-z0-9:._-]*)\s*=\s*(?:"([^"]*)"|'([^']*)')/gu;
    let attrMatch;
    while ((attrMatch = attrRegex.exec(rawAttrs)) !== null) {
      if (rawAttrs.slice(attrPos, attrMatch.index).trim()) {
        throw new WorkbenchError(422, 'Malformed attribute syntax in SVG.');
      }
      attrPos = attrRegex.lastIndex;
      const attrName = attrMatch[1].toLowerCase();
      const attrVal = decodeXMLEntities(attrMatch[2] ?? attrMatch[3] ?? '').trim();

      if (attrName.startsWith('on') || attrName === 'style' || (!ALLOWED_SVG_ATTRS.has(attrName) && !attrName.startsWith('aria-'))) {
        throw new WorkbenchError(422, `Disallowed SVG attribute: ${attrMatch[1]}.`);
      }
      if (seenAttributes.has(attrName)) throw new WorkbenchError(422, 'Duplicate SVG attribute.');
      seenAttributes.add(attrName);
      if (attrName === 'id') {
        if (!attrVal || ids.has(attrVal)) throw new WorkbenchError(422, 'Invalid or duplicate SVG id.');
        ids.add(attrVal);
        elementID = attrVal;
      }
      if (attrName === 'xmlns' && attrVal !== 'http://www.w3.org/2000/svg') {
        throw new WorkbenchError(422, 'Disallowed SVG namespace.');
      }
      if (attrName === 'xmlns:xlink' && attrVal !== 'http://www.w3.org/1999/xlink') {
        throw new WorkbenchError(422, 'Disallowed XLink namespace.');
      }
      if (attrName === 'href' || attrName === 'xlink:href') {
        if (!LOCAL_REF_RE.test(attrVal)) {
          throw new WorkbenchError(422, 'SVG href attributes may only reference local #id fragments.');
        }
        if (lowerName === 'use') useTargets.push(attrVal.slice(1));
      }
      if (attrVal.includes('\\') || attrVal.includes('/*')) {
        throw new WorkbenchError(422, 'Disallowed CSS escape or comment in SVG attribute.');
      }
      if (/url\s*\(/iu.test(attrVal) && !LOCAL_URL_FUNC_RE.test(attrVal)) {
        throw new WorkbenchError(422, 'SVG url() references must only target local #id fragments.');
      }
      if (/(?:javascript|vbscript|data)\s*:/iu.test(attrVal)) {
        throw new WorkbenchError(422, 'Disallowed URI scheme in SVG attribute.');
      }
    }
    if (rawAttrs.slice(attrPos).trim()) {
      throw new WorkbenchError(422, 'Invalid or unquoted attribute in SVG.');
    }

    if (lowerName === 'use') {
      for (const owner of [...ancestorIDs.filter(Boolean), ...(elementID ? [elementID] : [])]) {
        idsContainingUse.add(owner);
      }
    }

    if (useTargets.length) {
      const owners = [...ancestorIDs.filter(Boolean), ...(elementID ? [elementID] : [])];
      for (const target of useTargets) {
        allUseTargets.add(target);
        if (owners.includes(target)) {
          throw new WorkbenchError(422, 'SVG <use> cannot form a self-referential cycle.');
        }
        for (const owner of owners) {
          if (!useGraph.has(owner)) useGraph.set(owner, new Set());
          useGraph.get(owner).add(target);
        }
      }
    }

    if (stack.length >= MAX_SVG_DEPTH) throw new WorkbenchError(422, 'SVG nesting depth exceeds limit.');
    if (!selfClosing) {
      stack.push(rawName);
      ancestorIDs.push(elementID);
    }
  }

  // Detect indirect cycles in <use> reference graph.
  const visiting = new Set();
  const visited = new Set();
  function checkCycle(node) {
    if (visiting.has(node)) throw new WorkbenchError(422, 'SVG <use> reference cycle is not allowed.');
    if (visited.has(node)) return;
    visiting.add(node);
    for (const next of useGraph.get(node) || []) checkCycle(next);
    visiting.delete(node);
    visited.add(node);
  }
  for (const node of useGraph.keys()) checkCycle(node);
  for (const target of allUseTargets) {
    if (idsContainingUse.has(target)) {
      throw new WorkbenchError(422, 'SVG <use> cannot reference an element that contains another <use>.');
    }
  }

  const trailing = stripped.slice(lastIndex);
  if (trailing.includes('<') || trailing.includes('>') || trailing.trim() || !rootSeen || stack.length !== 0) {
    throw new WorkbenchError(422, 'Malformed or unclosed SVG document.');
  }

  return { mimeType: 'image/svg+xml', ext: '.svg' };
}

function decodeBase64Payload(raw) {
  if (typeof raw !== 'string' || !raw.length) {
    throw new WorkbenchError(400, 'Image data is missing.');
  }
  const cleaned = raw.replace(/\s+/gu, '');
  if (!/^[A-Za-z0-9+/]*={0,2}$/u.test(cleaned) || cleaned.length % 4 !== 0) {
    throw new WorkbenchError(400, 'Image data is not valid base64.');
  }
  const estimatedBytes = Math.floor((cleaned.length * 3) / 4);
  if (estimatedBytes > MAX_IMAGE_BYTES + 16) {
    throw new WorkbenchError(413, 'Image exceeds the 6 MiB limit.');
  }
  const buf = Buffer.from(cleaned, 'base64');
  if (buf.length === 0 || buf.length > MAX_IMAGE_BYTES) {
    throw new WorkbenchError(413, 'Image exceeds the 6 MiB limit.');
  }
  return buf;
}

function sanitizeImageBaseName(name, fallbackExt) {
  const base = basename(String(name || 'image'), extname(String(name || '')))
    .normalize('NFKD')
    .toLowerCase()
    .replace(/[^a-z0-9_-]+/gu, '-')
    .replace(/^-+|-+$/gu, '')
    .slice(0, 64) || 'image';
  return `${base}${fallbackExt}`;
}

function eligibleName(name) {
  return name.length > 0 && !name.startsWith('.') && !/[\\\x00-\x1f\x7f]/u.test(name);
}

function safeReadFile(fullPath, limit = MAX_IMAGE_BYTES) {
  const fd = openSync(fullPath, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK);
  try {
    const info = fstatSync(fd, { bigint: true });
    if (!info.isFile() || info.nlink !== 1n || info.size > BigInt(limit)) {
      throw new WorkbenchError(404, 'Image file is unavailable.');
    }
    const size = Number(info.size);
    const buf = Buffer.alloc(size);
    let offset = 0;
    while (offset < size) {
      const n = readSync(fd, buf, offset, size - offset, null);
      if (!n) break;
      offset += n;
    }
    return { bytes: buf.subarray(0, offset), info };
  } finally {
    closeSync(fd);
  }
}

function writeAtomicNewOrReplace(targetPath, bytes, { replace = false } = {}) {
  const dir = dirname(targetPath);
  const tmp = join(dir, `.repopress-img-${randomUUID()}.tmp`);
  const fd = openSync(tmp, 'wx', 0o644);
  try {
    try {
      writeFileSync(fd, bytes);
      fsyncSync(fd);
    } finally {
      closeSync(fd);
    }
    if (replace) {
      renameSync(tmp, targetPath);
    } else {
      linkSync(tmp, targetPath);
    }
  } finally {
    try { unlinkSync(tmp); } catch (e) { if (e.code !== 'ENOENT') throw e; }
  }
}

function extractInternalLinks(body) {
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

function tiffHasGPS(bytes) {
  const tiff = bytes.subarray(0, 6).equals(Buffer.from('Exif\0\0')) ? bytes.subarray(6) : bytes;
  if (tiff.length < 10) return false;
  const order = tiff.toString('ascii', 0, 2);
  if (order !== 'II' && order !== 'MM') return false;
  const uint16 = off => order === 'II' ? tiff.readUInt16LE(off) : tiff.readUInt16BE(off);
  const uint32 = off => order === 'II' ? tiff.readUInt32LE(off) : tiff.readUInt32BE(off);
  if (uint16(2) !== 42) return false;
  const ifd = uint32(4);
  if (ifd < 8 || ifd + 2 > tiff.length) return false;
  const end = Math.min(tiff.length, ifd + 2 + uint16(ifd) * 12);
  for (let off = ifd + 2; off + 12 <= end; off += 12) {
    if (uint16(off) === 0x8825) return true;
  }
  return false;
}

function xmpHasGPS(bytes) {
  return /GPS(?:Latitude|Longitude|Altitude|DestLatitude|DestLongitude)\b/iu.test(bytes.toString('latin1'));
}

export function inspectImageEXIF(buf, mimeType) {
  const result = { hasExif: false, hasGPS: false, segments: [] };
  if (!Buffer.isBuffer(buf) || buf.length < 12) return result;
  if (mimeType === 'image/jpeg') {
    let offset = 2;
    while (offset + 4 < buf.length) {
      if (buf[offset] !== 0xff) break;
      while (offset < buf.length && buf[offset] === 0xff) offset++;
      if (offset >= buf.length) break;
      const marker = buf[offset++];
      if (marker === 0xd9 || marker === 0xda) break;
      if (marker === 0x01 || (marker >= 0xd0 && marker <= 0xd8)) continue;
      if (offset + 2 > buf.length) break;
      const segLen = buf.readUInt16BE(offset);
      if (segLen < 2 || offset + segLen > buf.length) break;
      const payload = buf.subarray(offset + 2, offset + segLen);
      if (marker === 0xe1 && payload.length >= 6 && payload.subarray(0, 6).toString('ascii') === 'Exif\0\0') {
        result.hasExif = true;
        result.segments.push('APP1:EXIF');
        result.hasGPS ||= tiffHasGPS(payload);
      } else if (marker === 0xe1 && payload.subarray(0, 29).toString('ascii').includes('http://ns.adobe.com/xap')) {
        result.hasExif = true;
        result.segments.push('APP1:XMP');
        result.hasGPS ||= xmpHasGPS(payload);
      } else if (marker === 0xed) {
        result.hasExif = true;
        result.segments.push('APP13:IPTC');
      }
      offset += segLen;
    }
  } else if (mimeType === 'image/png') {
    let offset = 8;
    while (offset + 12 <= buf.length) {
      const chunkLen = buf.readUInt32BE(offset);
      const type = buf.subarray(offset + 4, offset + 8).toString('ascii');
      if (type === 'eXIf') {
        result.hasExif = true;
        result.segments.push('PNG:eXIf');
        result.hasGPS ||= tiffHasGPS(buf.subarray(offset + 8, offset + 8 + chunkLen));
      } else if (type === 'iTXt' || type === 'tEXt') {
        const txt = buf.subarray(offset + 8, Math.min(buf.length, offset + 8 + Math.min(chunkLen, 256))).toString('latin1');
        if (/XML:com\.adobe\.xmp|exif|camera|gps/iu.test(txt)) {
          result.hasExif = true;
          result.segments.push(`PNG:${type}`);
          result.hasGPS ||= xmpHasGPS(buf.subarray(offset + 8, offset + 8 + chunkLen));
        }
      }
      if (type === 'IEND' || offset + 12 + chunkLen > buf.length) break;
      offset += 12 + chunkLen;
    }
  } else if (mimeType === 'image/webp' && buf.length >= 20) {
    let offset = 12;
    while (offset + 8 <= buf.length) {
      const chunk = buf.subarray(offset, offset + 4).toString('ascii');
      const chunkSize = buf.readUInt32LE(offset + 4);
      if (chunk === 'EXIF' || chunk === 'XMP ') {
        result.hasExif = true;
        result.segments.push(`WEBP:${chunk.trim()}`);
        const payload = buf.subarray(offset + 8, offset + 8 + chunkSize);
        result.hasGPS ||= chunk === 'EXIF' ? tiffHasGPS(payload) : xmpHasGPS(payload);
      }
      const padded = chunkSize + (chunkSize & 1);
      if (padded <= 0 || offset + 8 + padded > buf.length) break;
      offset += 8 + padded;
    }
  }
  if (result.hasGPS) result.segments.push('GPS');
  return result;
}

export function optimizeStaticSVGBytes(bytes) {
  validateStaticSVG(bytes);
  const text = new TextDecoder('utf-8', { fatal: true }).decode(bytes);
  const optimized = text
    .replace(/^\uFEFF/u, '')
    .replace(/^\s*<\?xml\s[^?<>]*\?>\s*/iu, '')
    .replace(/<!--[\s\S]*?-->/gu, '')
    .replace(/>\s+</gu, '><')
    .trim();
  const out = Buffer.from(optimized, 'utf8');
  validateStaticSVG(out);
  return out;
}

export class MediaStore {
  constructor({ siteConfig, markdownStore, database = null, tools = {} }) {
    this.siteConfig = siteConfig;
    this.markdownStore = markdownStore;
    this.database = database || markdownStore?.database || null;
    this.repoRoot = realpathSync(siteConfig.repoPath || siteConfig.contentPath);
    const info = lstatSync(this.repoRoot, { bigint: true });
    this.rootIdentity = { dev: info.dev, ino: info.ino };
    this.scope = createHash('sha256').update(`media:${siteConfig.id}:${this.repoRoot}`).digest('hex').slice(0, 32);
    this.toolsConfig = tools || {};
    this._detectedProcessor = undefined;
    this._repairTickets = new Map();
  }

  defaultAssetRootRel() {
    if (this.siteConfig.assetDirs?.length) return this.siteConfig.assetDirs[0];
    switch (this.siteConfig.ssg) {
      case 'hugo':
      case 'zola':
      case 'jinfang':
        return 'static/images';
      case 'docusaurus':
        return 'static/img';
      case 'astro':
      case 'nextjs':
        return 'public/images';
      case 'vitepress':
        return 'docs/public/images';
      case 'mkdocs':
        return 'docs/assets';
      case 'quartz':
        return 'content/attachments';
      case 'foam':
        return 'attachments';
      case 'jekyll':
        return 'assets/images';
      case 'hexo':
        return 'source/images';
      default:
        return 'images';
    }
  }

  configuredAssetDirs() {
    const list = this.siteConfig.assetDirs?.length ? [...this.siteConfig.assetDirs] : [this.defaultAssetRootRel()];
    const existing = list.filter(rel => {
      try {
        const full = this.resolveRepoRelative(rel);
        return lstatSync(full).isDirectory();
      } catch {
        return false;
      }
    });
    if (existing.length) return existing;
    return [this.defaultAssetRootRel()];
  }

  checkRoot() {
    const cur = lstatSync(this.repoRoot, { bigint: true });
    if (!cur.isDirectory() || cur.dev !== this.rootIdentity.dev || cur.ino !== this.rootIdentity.ino ||
        realpathSync(this.repoRoot) !== this.repoRoot) {
      throw new WorkbenchError(503, 'The repository directory changed. Restart the workbench.');
    }
  }

  resolveRepoRelative(relPath) {
    this.checkRoot();
    if (typeof relPath !== 'string' || !relPath.trim()) {
      throw new WorkbenchError(400, 'Asset path is required.');
    }
    const clean = relPath.replace(/\\/gu, '/').replace(/^\/+|\/+$/gu, '');
    const parts = clean.split('/');
    if (!parts.length || parts.length > MAX_MEDIA_DEPTH + 2 || !parts.every(p => eligibleName(p) && p !== '.' && p !== '..')) {
      throw new WorkbenchError(400, 'Asset path is invalid.');
    }
    let current = this.repoRoot;
    for (let i = 0; i < parts.length; i++) {
      current = join(current, parts[i]);
      if (existsSync(current)) {
        const st = lstatSync(current);
        if (st.isSymbolicLink()) throw new WorkbenchError(404, 'Symbolic links are not allowed.');
        if (i < parts.length - 1 && !st.isDirectory()) throw new WorkbenchError(404, 'Asset path is unavailable.');
      }
    }
    return current;
  }

  publicAssetPrefixes() {
    const roots = {
      vitepress: ['docs/public/'], mkdocs: ['docs/'], quartz: ['content/', 'quartz/']
    };
    return [...(roots[this.siteConfig.ssg] || []), 'static/', 'public/', 'source/'];
  }

  publicURLForAsset(repoRelPath) {
    const clean = repoRelPath.replace(/^\/+/u, '');
    const prefix = this.publicAssetPrefixes().find(base => clean.startsWith(base)) || '';
    return '/' + clean.slice(prefix.length);
  }

  resolveImageReference(rawPath, articleRelPath) {
    if (typeof rawPath !== 'string' || !rawPath || /^[a-z][a-z0-9+.-]*:|^\/\//iu.test(rawPath)) return null;
    let cleanRef;
    try { cleanRef = decodeURIComponent(rawPath.split(/[?#]/u, 1)[0]); } catch { return null; }
    if (cleanRef.includes('\\') || cleanRef.startsWith('//')) return null;
    if (!cleanRef) return null;
    if (cleanRef.startsWith('/')) {
      const stripped = cleanRef.slice(1);
      const candidates = [...this.publicAssetPrefixes().map(prefix => prefix + stripped), stripped, `assets/${stripped}`];
      for (const cand of candidates) {
        try {
          const full = this.resolveRepoRelative(cand);
          const st = lstatSync(full);
          if (st.isFile() && st.nlink === 1) return cand;
        } catch {}
      }
      return null;
    }
    // Relative reference (e.g. page bundle ./cover.jpg)
    if (articleRelPath) {
      const contentRelFromRepo = pathRelative(this.repoRoot, this.markdownStore.root).replace(/\\/gu, '/');
      const articleDirRel = dirname(contentRelFromRepo ? `${contentRelFromRepo}/${articleRelPath}` : articleRelPath);
      const joined = join(articleDirRel === '.' ? '' : articleDirRel, cleanRef).replace(/\\/gu, '/');
      try {
        const full = this.resolveRepoRelative(joined);
        const st = lstatSync(full);
        if (st.isFile() && st.nlink === 1) return joined;
      } catch {}
    }
    return null;
  }

  async detectImageProcessor() {
    if (this._detectedProcessor !== undefined) return this._detectedProcessor;
    const pref = String(this.toolsConfig.imageProcessor ?? 'auto').toLowerCase();
    if (pref === 'none' || pref === 'false' || pref === 'disabled') {
      this._detectedProcessor = null;
      return null;
    }
    const candidates = pref === 'magick'
      ? [['magick', ['-version']]]
      : pref === 'ffmpeg'
        ? [['ffmpeg', ['-version']]]
        : [['magick', ['-version']], ['ffmpeg', ['-version']]];
    for (const [bin, args] of candidates) {
      try {
        await execFileAsync(bin, args, { shell: false, timeout: 3000, env: buildSafeMediaToolEnv() });
        this._detectedProcessor = bin;
        return bin;
      } catch {}
    }
    this._detectedProcessor = null;
    return null;
  }

  async transcodeHEICToJPEG(bytes) {
    const proc = await this.detectImageProcessor();
    if (!proc) {
      throw new WorkbenchError(
        422,
        'HEIC/HEIF conversion requires ImageMagick (magick) or ffmpeg on the Linux host. Upload PNG, JPEG, or WebP instead.'
      );
    }
    assertBoundedRasterDimensions(bytes, 'image/heic');
    const workDir = mkdtempSync(join(tmpdir(), 'repopress-heic-'));
    try {
      const inputPath = join(workDir, 'input.heic');
      const outputPath = join(workDir, 'output.jpg');
      writeFileSync(inputPath, bytes, { mode: 0o600 });
      const args = proc === 'magick'
        ? ['-limit', 'memory', '128MiB', '-limit', 'map', '256MiB', '-limit', 'area', '64MP', '-limit', 'time', '30', inputPath, '-quality', '88', outputPath]
        : ['-nostdin', '-protocol_whitelist', 'file', '-y', '-i', inputPath, '-frames:v', '1', '-q:v', '3', outputPath];
      await execFileAsync(proc, args, { shell: false, timeout: 25_000, env: buildSafeMediaToolEnv() });
      const out = readFileSync(outputPath);
      const magic = detectImageMagic(out);
      if (!magic || magic.mimeType !== 'image/jpeg' || out.length > MAX_IMAGE_BYTES) {
        throw new WorkbenchError(422, 'HEIC/HEIF conversion failed to produce a valid JPEG.');
      }
      assertBoundedRasterDimensions(out, magic.mimeType);
      return { bytes: out, mimeType: 'image/jpeg', ext: '.jpg' };
    } finally {
      rmSync(workDir, { recursive: true, force: true });
    }
  }

  async makeThumbnail(bytes, mimeType) {
    if (mimeType === 'image/svg+xml' || bytes.length <= 64 * 1024) {
      return { bytes, mimeType };
    }
    const proc = await this.detectImageProcessor();
    if (!proc) return { bytes, mimeType };
    try {
      assertBoundedRasterDimensions(bytes, mimeType);
    } catch {
      return { bytes, mimeType };
    }
    const workDir = mkdtempSync(join(tmpdir(), 'repopress-thumb-'));
    try {
      const ext = mimeType === 'image/png' ? '.png' : (mimeType === 'image/webp' ? '.webp' : '.jpg');
      const inputPath = join(workDir, `in${ext}`);
      const outputPath = join(workDir, 'thumb.jpg');
      writeFileSync(inputPath, bytes, { mode: 0o600 });
      const args = proc === 'magick'
        ? ['-limit', 'memory', '128MiB', '-limit', 'map', '256MiB', '-limit', 'area', '64MP', '-limit', 'time', '15', inputPath, '-auto-orient', '-thumbnail', '360x360>', '-quality', '80', outputPath]
        : ['-nostdin', '-protocol_whitelist', 'file', '-y', '-i', inputPath, '-vf', "scale='min(360,iw)':'min(360,ih)':force_original_aspect_ratio=decrease", '-frames:v', '1', '-q:v', '5', outputPath];
      await execFileAsync(proc, args, { shell: false, timeout: 15_000, env: buildSafeMediaToolEnv() });
      const out = readFileSync(outputPath);
      if (detectImageMagic(out)?.mimeType === 'image/jpeg') {
        return { bytes: out, mimeType: 'image/jpeg' };
      }
      return { bytes, mimeType };
    } catch {
      return { bytes, mimeType };
    } finally {
      rmSync(workDir, { recursive: true, force: true });
    }
  }

  async optimizeJPEGFile(fullPath) {
    const proc = await this.detectImageProcessor();
    if (!proc) {
      throw new WorkbenchError(503, 'JPEG optimization requires ImageMagick (magick) or ffmpeg on the Linux host.');
    }
    const { bytes } = safeReadFile(fullPath, MAX_IMAGE_BYTES);
    if (detectImageMagic(bytes)?.mimeType !== 'image/jpeg') {
      throw new WorkbenchError(422, 'Selected file is not a valid JPEG image.');
    }
    assertBoundedRasterDimensions(bytes, 'image/jpeg');
    const workDir = mkdtempSync(join(tmpdir(), 'repopress-opt-'));
    try {
      const inputPath = join(workDir, 'in.jpg');
      const outputPath = join(workDir, 'out.jpg');
      writeFileSync(inputPath, bytes, { mode: 0o600 });
      const args = proc === 'magick'
        ? ['-limit', 'memory', '128MiB', '-limit', 'map', '256MiB', '-limit', 'area', '64MP', '-limit', 'time', '30', inputPath, '-strip', '-interlace', 'Plane', '-quality', '82', outputPath]
        : ['-nostdin', '-protocol_whitelist', 'file', '-y', '-i', inputPath, '-frames:v', '1', '-q:v', '4', outputPath];
      await execFileAsync(proc, args, { shell: false, timeout: 25_000, env: buildSafeMediaToolEnv() });
      const out = readFileSync(outputPath);
      if (detectImageMagic(out)?.mimeType !== 'image/jpeg') {
        throw new WorkbenchError(422, 'Optimized output was not a valid JPEG.');
      }
      if (out.length < bytes.length) {
        writeAtomicNewOrReplace(fullPath, out, { replace: true });
        return { savedBytes: bytes.length - out.length };
      }
      return { savedBytes: 0 };
    } finally {
      rmSync(workDir, { recursive: true, force: true });
    }
  }

  async transcodeToWebPBuffer(bytes, sourceExt) {
    const proc = await this.detectImageProcessor();
    if (!proc) return null;
    const workDir = mkdtempSync(join(tmpdir(), 'repopress-autowebp-'));
    try {
      const inputPath = join(workDir, `input${sourceExt || '.jpg'}`);
      const outputPath = join(workDir, 'output.webp');
      writeFileSync(inputPath, bytes, { mode: 0o600 });
      const args = proc === 'magick'
        ? ['-limit', 'memory', '128MiB', '-limit', 'map', '256MiB', '-limit', 'area', '64MP', '-limit', 'time', '30', inputPath, '-quality', '84', outputPath]
        : ['-nostdin', '-protocol_whitelist', 'file', '-y', '-i', inputPath, '-frames:v', '1', '-c:v', 'libwebp', '-quality', '84', outputPath];
      await execFileAsync(proc, args, { shell: false, timeout: 25_000, env: buildSafeMediaToolEnv() });
      const out = readFileSync(outputPath);
      const magic = detectImageMagic(out);
      if (!magic || magic.mimeType !== 'image/webp' || out.length > MAX_IMAGE_BYTES || out.length >= bytes.length) {
        return null;
      }
      assertBoundedRasterDimensions(out, magic.mimeType);
      return { bytes: out, mimeType: 'image/webp', ext: '.webp' };
    } catch {
      return null;
    } finally {
      rmSync(workDir, { recursive: true, force: true });
    }
  }

  async validateAndPrepareUpload({ name, data, allowSVG = false, autoWebP = false }) {
    const rawBytes = decodeBase64Payload(data);
    const magic = detectImageMagic(rawBytes);
    if (magic) {
      let prepared;
      if (magic.mimeType === 'image/heic') {
        prepared = await this.transcodeHEICToJPEG(rawBytes);
      } else {
        assertBoundedRasterDimensions(rawBytes, magic.mimeType);
        prepared = { bytes: rawBytes, mimeType: magic.mimeType, ext: magic.ext };
      }
      if (autoWebP && prepared.mimeType !== 'image/webp') {
        const webp = await this.transcodeToWebPBuffer(prepared.bytes, prepared.ext);
        if (webp) return { ...webp, convertedToWebP: true };
      }
      return prepared;
    }
    if (allowSVG && extname(String(name || '')).toLowerCase() === '.svg') {
      const svg = validateStaticSVG(rawBytes);
      return { bytes: rawBytes, mimeType: svg.mimeType, ext: svg.ext };
    }
    throw new WorkbenchError(
      422,
      allowSVG
        ? 'Unsupported or invalid image. Upload PNG, JPEG, WebP, HEIC/HEIF, or static SVG up to 6 MiB.'
        : 'Unsupported or invalid image. Upload PNG, JPEG, WebP, or HEIC/HEIF up to 6 MiB.'
    );
  }

  ensureDirectory(repoRelDir) {
    const full = this.resolveRepoRelative(repoRelDir);
    if (!existsSync(full)) {
      mkdirSync(full, { recursive: true, mode: 0o755 });
    }
    const st = lstatSync(full);
    if (!st.isDirectory() || st.isSymbolicLink()) {
      throw new WorkbenchError(400, 'Target image directory is invalid.');
    }
    return full;
  }

  allocateTargetFile(dirRel, desiredName, autoRename = true) {
    this.ensureDirectory(dirRel);
    const ext = extname(desiredName);
    const stem = basename(desiredName, ext);
    let candidateName = desiredName;
    let candidateRel = `${dirRel}/${candidateName}`;
    let full = this.resolveRepoRelative(candidateRel);
    if (!existsSync(full)) return { rel: candidateRel, full, name: candidateName };
    if (!autoRename) throw new WorkbenchError(409, 'An image with this name already exists.');
    for (let attempt = 0; attempt < 20; attempt++) {
      candidateName = `${stem}-${randomUUID().slice(0, 6)}${ext}`;
      candidateRel = `${dirRel}/${candidateName}`;
      full = this.resolveRepoRelative(candidateRel);
      if (!existsSync(full)) return { rel: candidateRel, full, name: candidateName };
    }
    throw new WorkbenchError(409, 'Could not allocate a unique image filename.');
  }

  scanAssets() {
    this.checkRoot();
    const roots = [...new Set(this.configuredAssetDirs())];
    const directories = new Set(roots);
    const images = [];
    let visited = 0;
    let truncated = false;

    const walk = (fullDir, relDir, depth) => {
      if (!existsSync(fullDir)) return;
      const st = lstatSync(fullDir);
      if (!st.isDirectory() || st.isSymbolicLink()) return;
      const dir = opendirSync(fullDir);
      try {
        for (let entry = dir.readSync(); entry; entry = dir.readSync()) {
          if (++visited > MAX_MEDIA_ENTRIES) { truncated = true; return; }
          if (!eligibleName(entry.name)) continue;
          const childRel = relDir ? `${relDir}/${entry.name}` : entry.name;
          const childFull = join(fullDir, entry.name);
          const childStat = lstatSync(childFull);
          if (childStat.isSymbolicLink()) continue;
          if (childStat.isDirectory() && depth < MAX_MEDIA_DEPTH) {
            // Each configured root gets its own walk starting at depth zero.
            if (directories.has(childRel)) continue;
            directories.add(childRel);
            walk(childFull, childRel, depth + 1);
          } else if (childStat.isFile() && childStat.nlink === 1 && IMAGE_EXTENSIONS.has(extname(entry.name).toLowerCase())) {
            if (images.length >= MAX_MEDIA_FILES) { truncated = true; return; }
            const ext = extname(entry.name).toLowerCase();
            let width = null;
            let height = null;
            if (ext !== '.svg' && childStat.size <= MAX_IMAGE_BYTES) {
              try {
                const headerFd = openSync(childFull, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK);
                try {
                  const headLen = Math.min(childStat.size, 65536);
                  const headBuf = Buffer.alloc(headLen);
                  const n = readSync(headerFd, headBuf, 0, headLen, 0);
                  const slice = headBuf.subarray(0, n);
                  const magic = detectImageMagic(slice);
                  if (magic) {
                    const dims = probeRasterDimensions(slice, magic.mimeType);
                    if (dims) { width = dims.width; height = dims.height; }
                  }
                } finally {
                  closeSync(headerFd);
                }
              } catch {}
            }
            images.push({
              path: childRel,
              name: entry.name,
              bytes: childStat.size,
              ...(width && height ? { width, height } : {}),
              previewable: ['.png', '.jpg', '.jpeg', '.webp', '.svg'].includes(ext) && childStat.size <= MAX_IMAGE_BYTES
            });
          }
        }
      } finally {
        dir.closeSync();
      }
    };

    for (const rootRel of roots) {
      walk(this.resolveRepoRelative(rootRel), rootRel, 0);
    }
    images.sort((a, b) => a.path.localeCompare(b.path));
    return {
      root: roots[0],
      directories: [...directories].sort((a, b) => a.localeCompare(b)),
      images,
      truncated
    };
  }

  buildUsageIndex() {
    const usageByAsset = new Map();
    const brokenRefs = [];
    const articles = [];
    let incomplete = false;
    const sources = this.markdownStore.paths().map(relative => ({
      relative, id: Buffer.from(relative).toString('base64url')
    }));
    if (this.markdownStore.database) {
      const drafts = this.markdownStore.database.db.prepare('SELECT id FROM local_drafts WHERE site_id = ?')
        .all(this.markdownStore.siteID);
      for (const { id } of drafts) sources.push({ id, relative: 'draft.md' });
    }
    for (const { id, relative } of sources) {
      let doc;
      try { doc = this.markdownStore.open(id); } catch { incomplete = true; continue; }
      if (!doc.isLocalDraft) articles.push({ id, relative, doc });

      const refs = extractMarkdownImages(doc.body);
      for (const ref of refs) {
        if (/^[a-z][a-z0-9+.-]*:|^\/\//iu.test(ref.rawPath)) continue;
        const resolved = this.resolveImageReference(ref.rawPath, relative);
        if (resolved) {
          if (!usageByAsset.has(resolved)) usageByAsset.set(resolved, new Map());
          usageByAsset.get(resolved).set(id, { id, title: doc.title });
        } else {
          brokenRefs.push({
            id: createHash('sha256').update(`${id}:${ref.line}:${ref.rawPath}`).digest('hex').slice(0, 16),
            draftID: id,
            draftTitle: doc.title,
            path: relative,
            line: ref.line,
            rawPath: ref.rawPath,
            original: ref.rawPath,
            message: `Image not found: ${ref.rawPath}`
          });
        }
      }
      if (doc.coverAttachmentID && !/^[a-z][a-z0-9+.-]*:|^\/\//iu.test(doc.coverAttachmentID)) {
        const resolvedCover = this.resolveImageReference(doc.coverAttachmentID, relative);
        if (resolvedCover) {
          if (!usageByAsset.has(resolvedCover)) usageByAsset.set(resolvedCover, new Map());
          usageByAsset.get(resolvedCover).set(id, { id, title: doc.title });
        }
      }
    }

    // Also audit broken internal links (/slug)
    const knownRoutes = new Set(articles.map(a => (a.doc.route || '').replace(/\/+$/u, '')).filter(Boolean));
    for (const { id, relative, doc } of articles) {
      for (const link of extractInternalLinks(doc.body)) {
        const norm = link.rawPath.replace(/\/+$/u, '');
        if (!norm || norm === '/' || knownRoutes.has(norm)) continue;
        if (this.resolveImageReference(link.rawPath, relative)) continue;
        brokenRefs.push({
          id: createHash('sha256').update(`link:${id}:${link.line}:${link.rawPath}`).digest('hex').slice(0, 16),
          draftID: id,
          draftTitle: doc.title,
          path: relative,
          line: link.line,
          rawPath: link.rawPath,
          original: link.rawPath,
          message: `Broken internal link: ${link.rawPath}`,
          isLink: true
        });
      }
    }

    return { usageByAsset, brokenRefs, articles, incomplete };
  }

  listMedia() {
    const scan = this.scanAssets();
    const { usageByAsset } = this.buildUsageIndex();
    const images = scan.images.map(item => {
      const usedArticles = [...(usageByAsset.get(item.path)?.values() || [])];
      return {
        ...item,
        uses: usedArticles.map(a => a.title),
        articles: usedArticles
      };
    });
    return {
      scope: this.scope,
      root: scan.root,
      directories: scan.directories,
      truncated: scan.truncated,
      images
    };
  }

  isAllowedMediaRelPath(assetRel) {
    const norm = String(assetRel || '').replace(/^\/+/u, '').replace(/\\/gu, '/');
    const allowedRoots = this.configuredAssetDirs();
    if (allowedRoots.some(r => norm === r || norm.startsWith(`${r}/`))) return true;
    const contentRel = pathRelative(this.repoRoot, this.markdownStore.root).replace(/\\/gu, '/');
    if (contentRel && (norm === contentRel || norm.startsWith(`${contentRel}/`))) return true;
    if (!contentRel && IMAGE_EXTENSIONS.has(extname(norm).toLowerCase())) return true;
    return false;
  }

  resolveAllowedMediaPath(assetRel) {
    if (!this.isAllowedMediaRelPath(assetRel)) {
      throw new WorkbenchError(403, 'Image path is outside configured media and content directories.');
    }
    return this.resolveRepoRelative(assetRel);
  }

  async previewMedia({ path: assetRel, thumbnail = false, scope }) {
    if (scope && scope !== this.scope) {
      throw new WorkbenchError(412, 'The media catalog scope changed. Refresh and try again.');
    }
    const { bytes, mimeType } = this.readPreviewImage(assetRel);
    const out = thumbnail ? await this.makeThumbnail(bytes, mimeType) : { bytes, mimeType };
    return { mimeType: out.mimeType, image: out.bytes.toString('base64') };
  }

  readPreviewImage(assetRel) {
    const full = this.resolveAllowedMediaPath(assetRel);
    const { bytes } = safeReadFile(full, MAX_IMAGE_BYTES);
    let mimeType;
    const magic = detectImageMagic(bytes);
    if (magic && PREVIEWABLE_MIMES.has(magic.mimeType)) {
      mimeType = magic.mimeType;
    } else if (extname(assetRel).toLowerCase() === '.svg') {
      mimeType = validateStaticSVG(bytes).mimeType;
    } else {
      throw new WorkbenchError(415, 'This image format cannot be previewed directly.');
    }
    return { bytes, mimeType };
  }

  async importMedia({ directory, scope, name, data, autoRename = true, allowSVG = false, autoWebP = false }) {
    if (scope && scope !== this.scope) {
      throw new WorkbenchError(412, 'The media catalog scope changed. Refresh and try again.');
    }
    const targetDir = directory || this.defaultAssetRootRel();
    const allowedRoots = this.configuredAssetDirs();
    const withinAllowed = allowedRoots.some(r => targetDir === r || targetDir.startsWith(`${r}/`));
    if (!withinAllowed) {
      throw new WorkbenchError(403, 'Target directory is outside configured image folders.');
    }
    const prepared = await this.validateAndPrepareUpload({ name, data, allowSVG: Boolean(allowSVG), autoWebP: Boolean(autoWebP) });
    const safeName = sanitizeImageBaseName(name, prepared.ext);
    const allocated = this.allocateTargetFile(targetDir, safeName, Boolean(autoRename));
    writeAtomicNewOrReplace(allocated.full, prepared.bytes, { replace: false });
    return {
      path: allocated.rel,
      name: allocated.name,
      bytes: prepared.bytes.length,
      mimeType: prepared.mimeType,
      convertedToWebP: Boolean(prepared.convertedToWebP)
    };
  }

  async uploadInlineImage({ id, version, name, data, cursorOffset, bodyMarkdown, autoRename = true, localDraft = false, autoWebP = false }) {
    const doc = this.markdownStore.open(id, { localDraft: Boolean(localDraft) });
    if (version && doc.version !== version) {
      throw new WorkbenchError(409, 'The article changed before uploading the image. Reopen and compare.');
    }
    const prepared = await this.validateAndPrepareUpload({ name, data, allowSVG: false, autoWebP: Boolean(autoWebP) });
    const safeName = sanitizeImageBaseName(name, prepared.ext);

    let targetDir = this.defaultAssetRootRel();
    let useRelativeBundleRef = false;
    if (!doc.isLocalDraft) {
      const rel = Buffer.from(id, 'base64url').toString('utf8');
      const leaf = basename(rel).toLowerCase();
      if ((leaf === 'index.md' || leaf === '_index.md') && rel.includes('/')) {
        const contentRelFromRepo = pathRelative(this.repoRoot, this.markdownStore.root).replace(/\\/gu, '/');
        const bundleDir = dirname(contentRelFromRepo ? `${contentRelFromRepo}/${rel}` : rel).replace(/\\/gu, '/');
        targetDir = bundleDir;
        useRelativeBundleRef = true;
      }
    }

    const allocated = this.allocateTargetFile(targetDir, safeName, Boolean(autoRename));
    writeAtomicNewOrReplace(allocated.full, prepared.bytes, { replace: false });
    const refURL = useRelativeBundleRef ? `./${allocated.name}` : this.publicURLForAsset(allocated.rel);
    const altText = basename(allocated.name, extname(allocated.name)).replace(/[-_]+/gu, ' ');
    const snippet = `![${altText}](${refURL})`;

    const baseBody = typeof bodyMarkdown === 'string' ? bodyMarkdown : doc.body;
    const pos = Math.max(0, Math.min(baseBody.length, Number.isInteger(cursorOffset) ? cursorOffset : baseBody.length));
    const nextBody = baseBody.slice(0, pos) + snippet + baseBody.slice(pos);
    const nextCursor = pos + snippet.length;

    const saved = this.markdownStore.save({
      id: doc.id,
      version: doc.version,
      localDraft: doc.isLocalDraft,
      body: nextBody
    });
    return {
      ...saved,
      bodyMarkdown: saved.body,
      cursorOffset: nextCursor,
      uploadedPath: allocated.rel,
      publicURL: refURL
    };
  }

  async previewAttachment({ id, localDraft = false, attachmentID }) {
    const doc = this.markdownStore.open(id, { localDraft: Boolean(localDraft) });
    const rel = doc.isLocalDraft ? null : Buffer.from(id, 'base64url').toString('utf8');
    let resolved = this.resolveImageReference(attachmentID, rel);
    if (!resolved && typeof attachmentID === 'string' && this.isAllowedMediaRelPath(attachmentID)) {
      try {
        const full = this.resolveAllowedMediaPath(attachmentID);
        const st = lstatSync(full);
        if (st.isFile() && st.nlink === 1) resolved = attachmentID.replace(/^\/+/u, '').replace(/\\/gu, '/');
      } catch {}
    }
    if (!resolved) throw new WorkbenchError(404, 'Attachment is unavailable.');
    return this.previewMedia({ path: resolved, thumbnail: false });
  }

  listTargets({ scope }) {
    if (scope && scope !== this.scope) {
      throw new WorkbenchError(412, 'The media catalog scope changed. Refresh and try again.');
    }
    const drafts = this.markdownStore.paths().flatMap(relative => {
      const id = Buffer.from(relative).toString('base64url');
      try {
        const doc = this.markdownStore.open(id);
        return [{ id: doc.id, title: doc.title, version: doc.version }];
      } catch {
        return [];
      }
    });
    return { drafts };
  }

  attachToArticle({ scope, id, version, path: singlePath, paths }) {
    if (scope && scope !== this.scope) {
      throw new WorkbenchError(412, 'The media catalog scope changed. Refresh and try again.');
    }
    const list = Array.isArray(paths) ? paths : (singlePath ? [singlePath] : []);
    if (!list.length) throw new WorkbenchError(400, 'Select at least one image.');
    const doc = this.markdownStore.open(id);
    if (doc.version !== version) throw new WorkbenchError(409, 'The target article changed.');

    let nextBody = doc.body;
    let added = 0;
    for (const assetRel of list) {
      const full = this.resolveAllowedMediaPath(assetRel);
      if (!lstatSync(full).isFile()) throw new WorkbenchError(404, `Image not found: ${assetRel}`);
      const url = this.publicURLForAsset(assetRel);
      if (nextBody.includes(`(${url})`)) continue;
      const alt = basename(assetRel, extname(assetRel)).replace(/[-_]+/gu, ' ');
      nextBody = (nextBody.endsWith('\n') || !nextBody ? nextBody : `${nextBody}\n`) + `\n![${alt}](${url})\n`;
      added++;
    }
    if (added > 0) {
      this.markdownStore.save({ id: doc.id, version: doc.version, body: nextBody });
    }
    return { message: added ? `已加入 ${added} 张图片到文章。` : '所选图片已在文章中引用。' };
  }

  setCover({ scope, id, version, path: assetRel }) {
    if (scope && scope !== this.scope) {
      throw new WorkbenchError(412, 'The media catalog scope changed. Refresh and try again.');
    }
    const full = this.resolveAllowedMediaPath(assetRel);
    if (!lstatSync(full).isFile()) throw new WorkbenchError(404, 'Image not found.');
    const doc = this.markdownStore.open(id);
    if (doc.version !== version) throw new WorkbenchError(409, 'The target article changed.');
    const url = this.publicURLForAsset(assetRel);
    this.markdownStore.save({ id: doc.id, version: doc.version, body: doc.body, coverAttachmentID: url });
    return { message: '已设为文章封面。' };
  }

  getGallery({ scope, id, version }) {
    if (scope && scope !== this.scope) {
      throw new WorkbenchError(412, 'The media catalog scope changed. Refresh and try again.');
    }
    const doc = this.markdownStore.open(id);
    if (version && doc.version !== version) throw new WorkbenchError(409, 'The target article changed.');
    const standalone = extractMarkdownImages(doc.body)
      .filter(r => r.standalone)
      .map((r, index) => ({ index, source: r.rawPath, alt: r.alt, caption: r.caption }));
    return { images: standalone };
  }

  saveGallery({ scope, id, version, images }) {
    if (scope && scope !== this.scope) {
      throw new WorkbenchError(412, 'The media catalog scope changed. Refresh and try again.');
    }
    if (!Array.isArray(images)) throw new WorkbenchError(400, 'Gallery list is invalid.');
    const doc = this.markdownStore.open(id);
    if (doc.version !== version) throw new WorkbenchError(409, 'The target article changed.');

    const lines = doc.body.split('\n');
    const standaloneLines = extractMarkdownImages(doc.body).filter(r => r.standalone);
    if (standaloneLines.length !== images.length) {
      throw new WorkbenchError(409, 'The article gallery changed. Reload and try again.');
    }
    const byOriginalIndex = new Map(standaloneLines.map((item, idx) => [idx, item]));
    const updatedLines = [...lines];
    for (let pos = 0; pos < standaloneLines.length; pos++) {
      const targetLineIdx = standaloneLines[pos].line - 1;
      const incoming = images[pos];
      const orig = byOriginalIndex.get(incoming.index);
      if (!orig) throw new WorkbenchError(409, 'Invalid gallery item index.');
      const safeCaption = String(incoming.caption ?? '').replace(/[\r\n"]/gu, ' ').trim();
      const alt = orig.alt;
      updatedLines[targetLineIdx] = safeCaption
        ? `![${alt}](${orig.rawPath} "${safeCaption}")`
        : `![${alt}](${orig.rawPath})`;
    }
    this.markdownStore.save({ id: doc.id, version: doc.version, body: updatedLines.join('\n') });
    return { ok: true };
  }

  listArticleAttachments({ scope }) {
    if (scope && scope !== this.scope) {
      throw new WorkbenchError(412, 'The media catalog scope changed. Refresh and try again.');
    }
    const drafts = [];
    for (const relative of this.markdownStore.paths()) {
      const id = Buffer.from(relative).toString('base64url');
      let doc;
      try { doc = this.markdownStore.open(id); } catch { continue; }
      const refs = extractMarkdownImages(doc.body);
      if (!refs.length) continue;
      const images = refs.map((r, idx) => {
        const resolved = this.resolveImageReference(r.rawPath, relative);
        return {
          id: `${idx}:${r.rawPath}`,
          name: basename(r.rawPath) || r.rawPath,
          path: resolved || r.rawPath,
          alt: r.alt,
          caption: r.caption,
          isJPEG: /\.jpe?g$/iu.test(r.rawPath)
        };
      });
      drafts.push({ id: doc.id, title: doc.title, version: doc.version, images });
    }
    return { drafts };
  }

  async processAttachments({ scope, id, version, attachments = [], operation, alt = '', caption = '' }) {
    if (scope && scope !== this.scope) {
      throw new WorkbenchError(412, 'The media catalog scope changed. Refresh and try again.');
    }
    const doc = this.markdownStore.open(id);
    if (doc.version !== version) throw new WorkbenchError(409, 'The target article changed.');
    const rel = Buffer.from(id, 'base64url').toString('utf8');
    const selected = new Set(Array.isArray(attachments) ? attachments : []);
    const refs = extractMarkdownImages(doc.body);

    if (operation === 'jpeg') {
      let optimized = 0;
      let savedTotal = 0;
      for (let i = 0; i < refs.length; i++) {
        const key = `${i}:${refs[i].rawPath}`;
        if (!selected.has(key)) continue;
        const resolved = this.resolveImageReference(refs[i].rawPath, rel);
        if (!resolved) continue;
        const { savedBytes } = await this.optimizeJPEGFile(this.resolveRepoRelative(resolved));
        optimized++;
        savedTotal += savedBytes;
      }
      return { message: `已处理 ${optimized} 张 JPEG（减少 ${Math.round(savedTotal / 1024)} KiB）。` };
    }

    const lines = doc.body.split('\n');
    let changed = 0;
    for (let i = 0; i < refs.length; i++) {
      const ref = refs[i];
      const key = `${i}:${ref.rawPath}`;
      if (!selected.has(key)) continue;
      let nextAlt = ref.alt;
      let nextCaption = ref.caption;
      if (operation === 'edit') {
        nextAlt = String(alt ?? '').replace(/[\r\n\]]/gu, ' ').trim();
        nextCaption = String(caption ?? '').replace(/[\r\n"]/gu, ' ').trim();
      } else if (operation === 'fill') {
        if (!nextAlt.trim()) {
          nextAlt = basename(ref.rawPath, extname(ref.rawPath)).replace(/[-_]+/gu, ' ');
        }
      } else {
        throw new WorkbenchError(400, `Unsupported attachment operation: ${operation}`);
      }
      const replacement = nextCaption
        ? `![${nextAlt}](${ref.rawPath} "${nextCaption}")`
        : `![${nextAlt}](${ref.rawPath})`;
      if (replacement !== ref.fullMatch) {
        lines[ref.line - 1] = lines[ref.line - 1].replace(ref.fullMatch, () => replacement);
        changed++;
      }
    }
    if (changed > 0) {
      this.markdownStore.save({ id: doc.id, version: doc.version, body: lines.join('\n') });
    }
    return { message: changed ? `已更新 ${changed} 处图片说明。` : '图片说明无需修改。' };
  }

  listRepairs({ scope }) {
    if (scope && scope !== this.scope) {
      throw new WorkbenchError(412, 'The media catalog scope changed. Refresh and try again.');
    }
    const { brokenRefs } = this.buildUsageIndex();
    const items = brokenRefs.filter(r => !r.isLink);
    return { items };
  }

  previewRepair({ scope, reference, replacement }) {
    if (scope && scope !== this.scope) {
      throw new WorkbenchError(412, 'The media catalog scope changed. Refresh and try again.');
    }
    const { items } = this.listRepairs({ scope });
    const ref = items.find(i => i.id === reference);
    if (!ref) throw new WorkbenchError(404, 'The broken image reference was not found.');
    const full = this.resolveAllowedMediaPath(replacement);
    if (!lstatSync(full).isFile()) throw new WorkbenchError(404, 'Replacement image not found.');
    const doc = this.markdownStore.open(ref.draftID);
    const toURL = this.publicURLForAsset(replacement);
    const ticket = randomUUID();
    pruneBoundedMap(this._repairTickets);
    this._repairTickets.set(ticket, {
      draftID: doc.id,
      version: doc.version,
      line: ref.line,
      from: ref.original,
      to: toURL,
      expiresAt: Date.now() + 5 * 60_000
    });
    return { from: ref.original, to: toURL, ticket };
  }

  confirmRepair({ scope, ticket, confirmed }) {
    if (!confirmed) throw new WorkbenchError(400, 'Confirm replacing the broken image reference.');
    if (scope && scope !== this.scope) {
      throw new WorkbenchError(412, 'The media catalog scope changed. Refresh and try again.');
    }
    const entry = this._repairTickets.get(ticket);
    this._repairTickets.delete(ticket);
    if (!entry || entry.expiresAt <= Date.now()) {
      throw new WorkbenchError(410, 'The repair preview expired. Preview again before confirming.');
    }
    const doc = this.markdownStore.open(entry.draftID);
    if (doc.version !== entry.version) throw new WorkbenchError(409, 'The article changed since repair preview.');
    const lines = doc.body.split('\n');
    const idx = entry.line - 1;
    if (!lines[idx]?.includes(entry.from)) {
      throw new WorkbenchError(409, 'The broken reference line changed.');
    }
    lines[idx] = lines[idx].replace(`(${entry.from}`, () => `(${entry.to}`);
    this.markdownStore.save({ id: doc.id, version: doc.version, body: lines.join('\n') });
    return { ok: true };
  }

  auditMedia({ scope } = {}) {
    if (scope && scope !== this.scope) {
      throw new WorkbenchError(412, 'The media catalog scope changed. Refresh and try again.');
    }
    const scan = this.scanAssets();
    const { usageByAsset, brokenRefs, incomplete } = this.buildUsageIndex();
    let totalBytes = 0;
    const orphanedPaths = [];
    const oversizedPaths = [];
    const exifPaths = [];
    const hashMap = new Map();
    for (const img of scan.images) {
      totalBytes += img.bytes;
      if (!incomplete && !usageByAsset.has(img.path)) orphanedPaths.push(img.path);
      if (img.bytes > 1024 * 1024) oversizedPaths.push({ path: img.path, bytes: img.bytes, width: img.width || null, height: img.height || null });
      if (img.bytes <= MAX_IMAGE_BYTES) {
        try {
          const full = this.resolveAllowedMediaPath(img.path);
          const { bytes } = safeReadFile(full, MAX_IMAGE_BYTES);
          const sha = createHash('sha256').update(bytes).digest('hex');
          if (!hashMap.has(sha)) hashMap.set(sha, []);
          hashMap.get(sha).push(img.path);
          const magic = detectImageMagic(bytes);
          if (magic) {
            const exif = inspectImageEXIF(bytes, magic.mimeType);
            if (exif.hasExif) exifPaths.push({ path: img.path, hasGPS: exif.hasGPS, segments: exif.segments });
          }
        } catch {}
      }
    }
    const duplicateGroups = [...hashMap.values()].filter(g => g.length > 1);
    return {
      totalAssetCount: scan.images.length,
      totalBytes,
      orphanedCount: orphanedPaths.length,
      orphanedPaths,
      oversizedCount: oversizedPaths.length,
      oversizedPaths,
      duplicateGroups,
      exifCount: exifPaths.length,
      exifPaths,
      brokenReferences: brokenRefs
    };
  }

  async getToolAvailability() {
    const processor = await this.detectImageProcessor();
    const hasRasterTool = Boolean(processor);
    return {
      processor: processor || 'none',
      available: hasRasterTool,
      features: {
        webp: hasRasterTool,
        resize: hasRasterTool,
        crop16x9: hasRasterTool,
        stripExif: hasRasterTool,
        jpegOptimize: hasRasterTool,
        heic: hasRasterTool,
        svgOptimize: true
      }
    };
  }

  checkEXIF({ scope, path: assetRel = '' } = {}) {
    if (scope && scope !== this.scope) {
      throw new WorkbenchError(412, 'The media catalog scope changed. Refresh and try again.');
    }
    const targets = assetRel
      ? [{ path: assetRel }]
      : this.scanAssets().images.filter(i => !i.path.toLowerCase().endsWith('.svg'));
    const items = [];
    for (const entry of targets) {
      try {
        const full = this.resolveAllowedMediaPath(entry.path);
        const { bytes } = safeReadFile(full, MAX_IMAGE_BYTES);
        const magic = detectImageMagic(bytes);
        if (!magic) continue;
        const exif = inspectImageEXIF(bytes, magic.mimeType);
        const dims = probeRasterDimensions(bytes, magic.mimeType);
        if (assetRel || exif.hasExif) {
          items.push({
            path: entry.path,
            bytes: bytes.length,
            width: dims?.width || null,
            height: dims?.height || null,
            ...exif
          });
        }
      } catch {}
    }
    return { items };
  }

  #rewriteMarkdownAssetReferences(oldRel, newRel) {
    return this.markdownStore.withAtomicArticleEdits(save => {
      let rewritten = 0;
      for (const relative of this.markdownStore.paths()) {
        const id = Buffer.from(relative).toString('base64url');
        const doc = this.markdownStore.open(id);
        const rewritePath = ref => {
          if (!ref) return ref;
          const [path] = ref.split(/[?#]/u, 1);
          if (path !== oldRel && this.resolveImageReference(path, relative) !== oldRel) return ref;
          return path.replace(/\.[^./]+$/u, extname(newRel)) + ref.slice(path.length);
        };
        const body = rewriteMarkdownImagePaths(doc.body, rewritePath);
        const coverAttachmentID = rewritePath(doc.coverAttachmentID);
        if (body === doc.body && coverAttachmentID === doc.coverAttachmentID) continue;
        if (this.database) {
          this.markdownStore.createSnapshot({ id, version: doc.version, reason: `图片优化引用重写 (${basename(oldRel)} → ${basename(newRel)})` });
        }
        save({ id, version: doc.version, body, coverAttachmentID });
        rewritten++;
      }
      return rewritten;
    });
  }

  async optimizeMedia({ scope, path: assetRel, operation, quality = 82, maxDimension = 1920, keepOriginal = false } = {}) {
    if (scope && scope !== this.scope) {
      throw new WorkbenchError(412, 'The media catalog scope changed. Refresh and try again.');
    }
    const full = this.resolveAllowedMediaPath(assetRel);
    const { bytes } = safeReadFile(full, MAX_IMAGE_BYTES);
    const ext = extname(assetRel).toLowerCase();
    const op = String(operation || '').trim().toLowerCase();

    if (op === 'optimize-svg' || op === 'svg') {
      if (ext !== '.svg') throw new WorkbenchError(422, 'Selected file is not an SVG image.');
      const out = optimizeStaticSVGBytes(bytes);
      const savedBytes = Math.max(0, bytes.length - out.length);
      if (out.length < bytes.length) writeAtomicNewOrReplace(full, out, { replace: true });
      this.database?.logOperation?.({ siteID: this.siteConfig.id, category: 'media', action: 'optimize-svg', summary: `优化 SVG ${assetRel}（节省 ${savedBytes} B）` });
      return { ok: true, path: assetRel, originalBytes: bytes.length, newBytes: Math.min(bytes.length, out.length), savedBytes };
    }

    if (op === 'optimize-jpeg' || op === 'jpeg') {
      const { savedBytes } = await this.optimizeJPEGFile(full);
      return { ok: true, path: assetRel, originalBytes: bytes.length, newBytes: bytes.length - savedBytes, savedBytes };
    }

    const magic = detectImageMagic(bytes);
    if (!magic || !['image/png', 'image/jpeg', 'image/webp'].includes(magic.mimeType)) {
      throw new WorkbenchError(422, 'Selected file must be a PNG, JPEG, or WebP raster image.');
    }
    assertBoundedRasterDimensions(bytes, magic.mimeType);
    const proc = await this.detectImageProcessor();
    if (!proc) {
      throw new WorkbenchError(503, 'Image processing requires ImageMagick (magick) or ffmpeg on the host.');
    }

    const safeQuality = Math.max(40, Math.min(98, Number(quality) || 82));
    const safeMaxDim = Math.max(320, Math.min(4096, Math.floor(Number(maxDimension) || 1920)));
    const workDir = mkdtempSync(join(tmpdir(), 'repopress-media-op-'));
    try {
      const inFile = join(workDir, `input${magic.ext}`);
      writeFileSync(inFile, bytes, { mode: 0o600 });

      if (op === 'webp') {
        const outFile = join(workDir, 'output.webp');
        const args = proc === 'magick'
          ? ['-limit', 'memory', '128MiB', '-limit', 'map', '256MiB', '-limit', 'area', '64MP', '-limit', 'time', '30', inFile, '-auto-orient', '-strip', '-quality', String(safeQuality), outFile]
          : ['-nostdin', '-protocol_whitelist', 'file', '-y', '-i', inFile, '-map_metadata', '-1', '-c:v', 'libwebp', '-quality', String(safeQuality), '-frames:v', '1', outFile];
        await execFileAsync(proc, args, { shell: false, timeout: 30_000, env: buildSafeMediaToolEnv() });
        const outBytes = readFileSync(outFile);
        if (detectImageMagic(outBytes)?.mimeType !== 'image/webp' || outBytes.length > MAX_IMAGE_BYTES) {
          throw new WorkbenchError(422, 'WebP conversion did not produce a valid WebP image.');
        }
        const dirRel = dirname(assetRel).replace(/\\/gu, '/');
        const stem = basename(assetRel, extname(assetRel));
        const targetRel = `${dirRel === '.' ? '' : `${dirRel}/`}${stem}.webp`;
        const targetFull = this.resolveAllowedMediaPath(targetRel);
        const samePath = targetRel === assetRel;
        if (!safeReadFile(full).bytes.equals(bytes)) throw new WorkbenchError(409, 'The source image changed during conversion.');
        try {
          writeAtomicNewOrReplace(targetFull, outBytes, { replace: samePath });
        } catch (error) {
          if (error.code === 'EEXIST') throw new WorkbenchError(409, 'A WebP file already exists at the destination.');
          throw error;
        }
        let rewritten = 0;
        if (!samePath) {
          try {
            rewritten = this.#rewriteMarkdownAssetReferences(assetRel, targetRel);
          } catch (error) {
            if (safeReadFile(targetFull).bytes.equals(outBytes)) unlinkSync(targetFull);
            throw error;
          }
          // A local draft or another editor may still need the source file.
          const usage = keepOriginal ? null : this.buildUsageIndex();
          if (usage && !usage.incomplete && !usage.usageByAsset.has(assetRel)) {
            if (this.database?.persistent && this.database.trashDir) {
              this.recycleMedia({ scope: this.scope, paths: [assetRel], confirmed: true });
            } else {
              try { unlinkSync(full); } catch {}
            }
          }
        }
        this.database?.logOperation?.({
          siteID: this.siteConfig.id, category: 'media', action: 'convert-webp',
          summary: `转换 WebP ${assetRel} → ${targetRel}（${bytes.length}→${outBytes.length} B，重写 ${rewritten} 篇引用）`
        });
        return {
          ok: true, path: targetRel, oldPath: assetRel,
          url: this.publicURLForAsset(targetRel),
          originalBytes: bytes.length, newBytes: outBytes.length,
          savedBytes: Math.max(0, bytes.length - outBytes.length),
          rewrittenArticles: rewritten
        };
      }

      if (op === 'resize' || op === 'crop16x9' || op === 'strip-exif') {
        const outFile = join(workDir, `output${magic.ext}`);
        let args;
        if (proc === 'magick') {
          const baseArgs = ['-limit', 'memory', '128MiB', '-limit', 'map', '256MiB', '-limit', 'area', '64MP', '-limit', 'time', '30', inFile, '-auto-orient', '-strip'];
          if (op === 'resize') {
            args = [...baseArgs, '-resize', `${safeMaxDim}x${safeMaxDim}>`, '-quality', String(safeQuality), outFile];
          } else if (op === 'crop16x9') {
            args = [...baseArgs, '-gravity', 'center', '-crop', '16:9', '+repage', '-resize', '1920x1080>', '-quality', String(safeQuality), outFile];
          } else {
            args = [...baseArgs, '-quality', '92', outFile];
          }
        } else {
          if (op === 'resize') {
            args = ['-nostdin', '-protocol_whitelist', 'file', '-y', '-i', inFile, '-map_metadata', '-1', '-vf', `scale='min(${safeMaxDim},iw)':'min(${safeMaxDim},ih)':force_original_aspect_ratio=decrease`, '-frames:v', '1', outFile];
          } else if (op === 'crop16x9') {
            args = ['-nostdin', '-protocol_whitelist', 'file', '-y', '-i', inFile, '-map_metadata', '-1', '-vf', "crop='min(iw,ih*16/9)':'min(ih,iw*9/16)',scale='min(1920,iw)':'min(1080,ih)':force_original_aspect_ratio=decrease", '-frames:v', '1', outFile];
          } else {
            args = ['-nostdin', '-protocol_whitelist', 'file', '-y', '-i', inFile, '-map_metadata', '-1', '-frames:v', '1', outFile];
          }
        }
        await execFileAsync(proc, args, { shell: false, timeout: 30_000, env: buildSafeMediaToolEnv() });
        const outBytes = readFileSync(outFile);
        const outMagic = detectImageMagic(outBytes);
        if (!outMagic || outBytes.length > MAX_IMAGE_BYTES) {
          throw new WorkbenchError(422, 'Image operation produced an invalid image.');
        }
        if (op === 'strip-exif' && inspectImageEXIF(outBytes, outMagic.mimeType).hasExif) {
          throw new WorkbenchError(422, 'Image processor retained private metadata.');
        }
        if (!safeReadFile(full).bytes.equals(bytes)) throw new WorkbenchError(409, 'The source image changed during processing.');
        writeAtomicNewOrReplace(full, outBytes, { replace: true });
        const dims = probeRasterDimensions(outBytes, outMagic.mimeType);
        this.database?.logOperation?.({
          siteID: this.siteConfig.id, category: 'media', action: op,
          summary: `处理图片 ${assetRel} (${op}, ${bytes.length}→${outBytes.length} B)`
        });
        return {
          ok: true, path: assetRel,
          originalBytes: bytes.length, newBytes: outBytes.length,
          savedBytes: Math.max(0, bytes.length - outBytes.length),
          width: dims?.width || null, height: dims?.height || null
        };
      }

      throw new WorkbenchError(400, `Unsupported media optimization operation: ${operation}`);
    } finally {
      rmSync(workDir, { recursive: true, force: true });
    }
  }

  recycleMedia({ scope, paths = [], confirmed = false } = {}) {
    if (!confirmed) throw new WorkbenchError(400, 'Confirm moving image files to the recycle bin.');
    if (scope && scope !== this.scope) {
      throw new WorkbenchError(412, 'The media catalog scope changed. Refresh and try again.');
    }
    if (!this.database?.persistent || !this.database.trashDir) {
      throw new WorkbenchError(403, 'Media recycle bin requires a persistent --data-dir.');
    }
    const list = Array.isArray(paths) ? [...new Set(paths.filter(p => typeof p === 'string' && p.trim()))] : [];
    if (!list.length || list.length > 200) throw new WorkbenchError(400, 'Select between 1 and 200 images.');
    const { usageByAsset: usage, incomplete } = this.buildUsageIndex();
    if (incomplete) throw new WorkbenchError(409, 'Some articles could not be scanned. Resolve read errors before recycling images.');
    const recycled = [];
    const skipped = [];
    for (const rel of list) {
      if (usage.has(rel)) {
        skipped.push({ path: rel, reason: '图片仍被文章引用' });
        continue;
      }
      if (!IMAGE_EXTENSIONS.has(extname(rel).toLowerCase())) throw new WorkbenchError(400, 'Select an image file.');
      const full = this.resolveAllowedMediaPath(rel);
      const { bytes } = safeReadFile(full, MAX_IMAGE_BYTES);
      const id = `media-${randomUUID().slice(0, 12)}`;
      const trashFile = `${id}${extname(rel).toLowerCase() || '.bin'}`;
      const trashPath = join(this.database.trashDir, trashFile);
      const fd = openSync(trashPath, 'wx', 0o600);
      try {
        writeFileSync(fd, bytes);
        fsyncSync(fd);
      } finally {
        closeSync(fd);
      }
      this.database.db.prepare(`
        INSERT OR REPLACE INTO media_recycle_bin (id, site_id, relative_path, file_name, bytes, deleted_at, trash_file)
        VALUES (?, ?, ?, ?, ?, ?, ?)
      `).run(id, this.siteConfig.id, rel, basename(rel), bytes.length, new Date().toISOString(), trashFile);
      unlinkSync(full);
      recycled.push({ id, path: rel, bytes: bytes.length });
    }
    if (recycled.length) {
      this.database.logOperation({
        siteID: this.siteConfig.id, category: 'media', action: 'media-recycle',
        summary: `移入图片回收站 ${recycled.length} 张`
      });
    }
    return { ok: true, recycled: recycled.length, items: recycled, skipped };
  }

  listRecycleBin({ scope } = {}) {
    if (scope && scope !== this.scope) {
      throw new WorkbenchError(412, 'The media catalog scope changed. Refresh and try again.');
    }
    if (!this.database?.persistent) return { items: [] };
    const rows = this.database.db.prepare(
      'SELECT id, relative_path AS path, file_name AS name, bytes, deleted_at AS deletedAt FROM media_recycle_bin WHERE site_id = ? ORDER BY deleted_at DESC'
    ).all(this.siteConfig.id);
    return { items: rows };
  }

  restoreMedia({ scope, id, confirmed = false } = {}) {
    if (!confirmed) throw new WorkbenchError(400, 'Confirm restoring the recycled image.');
    if (scope && scope !== this.scope) {
      throw new WorkbenchError(412, 'The media catalog scope changed. Refresh and try again.');
    }
    if (!this.database?.persistent || !this.database.trashDir) {
      throw new WorkbenchError(403, 'Media recycle bin requires a persistent --data-dir.');
    }
    const row = this.database.db.prepare(
      'SELECT * FROM media_recycle_bin WHERE id = ? AND site_id = ?'
    ).get(String(id || ''), this.siteConfig.id);
    if (!row) throw new WorkbenchError(404, 'Recycled image not found.');
    const trashPath = join(this.database.trashDir, basename(row.trash_file));
    const bytes = readFileSync(trashPath);
    const dirRel = dirname(row.relative_path).replace(/\\/gu, '/');
    if (dirRel && dirRel !== '.') this.ensureDirectory(dirRel);
    const targetFull = this.resolveAllowedMediaPath(row.relative_path);
    if (existsSync(targetFull)) throw new WorkbenchError(409, 'An image already exists at the original path.');
    writeAtomicNewOrReplace(targetFull, bytes, { replace: false });
    this.database.db.prepare('DELETE FROM media_recycle_bin WHERE id = ? AND site_id = ?').run(row.id, this.siteConfig.id);
    try { unlinkSync(trashPath); } catch {}
    return { ok: true, path: row.relative_path };
  }
}
