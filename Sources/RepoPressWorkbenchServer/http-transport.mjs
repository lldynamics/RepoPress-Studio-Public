import { promisify } from 'node:util';
import { gzip } from 'node:zlib';

const MAIN_CSP = "default-src 'none'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'; frame-src 'self'; script-src 'self'; worker-src 'self'; style-src 'self'; img-src 'self' data: blob:; media-src https:; connect-src 'self'; manifest-src 'self'";
const DIAGRAM_CSP = "sandbox allow-scripts; default-src 'none'; base-uri 'none'; form-action 'none'; frame-ancestors 'self'; script-src 'self'; style-src 'unsafe-inline'; img-src data:";

export const baseHeaders = {
  'Cache-Control': 'no-store',
  'Content-Security-Policy': MAIN_CSP,
  'Referrer-Policy': 'no-referrer',
  'X-Content-Type-Options': 'nosniff',
  'X-Frame-Options': 'DENY'
};

const compressAsset = promisify(gzip);

// Static asset tags are strong, generated hex values with an optional encoding suffix.
function matchesETag(header, etag) {
  if (!header) return false;
  return header.trim() === '*' || header.split(',').some(value =>
    value.trim().replace(/^W\//iu, '').trim() === etag);
}

export async function sendAsset(req, res, asset) {
  const acceptsGzip = typeof req.headers['accept-encoding'] === 'string' &&
    /\bgzip\b/iu.test(req.headers['accept-encoding']);
  let payload = asset.body;
  if (acceptsGzip && asset.body.length >= 256) {
    asset.compression ??= compressAsset(asset.body, { level: 6 })
      .then(bytes => bytes.length < asset.body.length ? bytes : null)
      .catch(() => { asset.compression = null; return null; });
    payload = await asset.compression ?? asset.body;
  }
  const useGzip = payload !== asset.body;
  const etag = useGzip ? asset.gzipEtag : asset.etag;
  const assetHeaders = asset.diagram
    ? {
      'Cache-Control': 'no-cache',
      'Content-Security-Policy': DIAGRAM_CSP,
      'Referrer-Policy': 'no-referrer',
      'X-Content-Type-Options': 'nosniff',
      'X-Frame-Options': 'SAMEORIGIN',
      'Content-Type': asset.type,
      ETag: etag,
      Vary: 'Accept-Encoding'
    }
    : {
      ...baseHeaders,
      'Cache-Control': 'no-cache',
      ...(asset.serviceWorker ? { 'Service-Worker-Allowed': '/' } : {}),
      'Content-Type': asset.type,
      ETag: etag,
      Vary: 'Accept-Encoding'
    };

  if (matchesETag(req.headers['if-none-match'], etag)) {
    res.writeHead(304, assetHeaders);
    res.end();
    return;
  }
  if (useGzip) assetHeaders['Content-Encoding'] = 'gzip';
  assetHeaders['Content-Length'] = payload.length;
  res.writeHead(200, assetHeaders);
  res.end(payload);
}

// Match SSEClient in BrowserWorkbenchServer+Streaming.swift. A false write result
// means Node accepted the data but has reached its internal high-water mark.
// Bound all outstanding writes, including the ones below that mark.
export function eventWriter(response) {
  let count = 0;
  let bytes = 0;
  return message => {
    if (response.destroyed || response.writableEnded) return;
    const size = Buffer.byteLength(message);
    if (count >= 64 || bytes + size > 1_048_576) {
      response.destroy();
      return;
    }
    count++;
    bytes += size;
    response.write(message, error => {
      count--;
      bytes -= size;
      if (error) response.destroy();
    });
  };
}
