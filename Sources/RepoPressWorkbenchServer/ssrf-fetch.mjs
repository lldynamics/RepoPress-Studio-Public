import { lookup } from 'node:dns/promises';
import { Readable } from 'node:stream';
import http from 'node:http';
import https from 'node:https';
import { isIP } from 'node:net';
import { WorkbenchError } from './errors.mjs';

const MAX_REDIRECTS = 5;
const DEFAULT_MAX_BYTES = 6 * 1024 * 1024;
const DEFAULT_TIMEOUT_MS = 20_000;

export function isBlockedIPv4(ip) {
  const parts = ip.split('.').map(Number);
  if (parts.length !== 4 || parts.some(n => !Number.isInteger(n) || n < 0 || n > 255)) return true;
  const [a, b, c] = parts;
  if (a === 0) return true; // 0.0.0.0/8
  if (a === 10) return true; // 10.0.0.0/8 private
  if (a === 100 && b >= 64 && b <= 127) return true; // 100.64.0.0/10 CGNAT
  if (a === 127) return true; // 127.0.0.0/8 loopback
  if (a === 169 && b === 254) return true; // 169.254.0.0/16 link-local & cloud metadata
  if (a === 172 && b >= 16 && b <= 31) return true; // 172.16.0.0/12 private
  if (a === 192 && b === 0 && c === 0) return true; // 192.0.0.0/24
  if (a === 192 && b === 0 && c === 2) return true; // 192.0.2.0/24 TEST-NET-1
  if (a === 192 && b === 168) return true; // 192.168.0.0/16 private
  if (a === 198 && (b === 18 || b === 19)) return true; // 198.18.0.0/15 benchmark
  if (a === 198 && b === 51 && c === 100) return true; // 198.51.100.0/24 TEST-NET-2
  if (a === 203 && b === 0 && c === 113) return true; // 203.0.113.0/24 TEST-NET-3
  if (a >= 224) return true; // multicast & reserved
  return false;
}

function parseIPv6ToBigInt(rawIP) {
  const ip = rawIP.toLowerCase().split('%')[0];
  if (!ip) return null;
  const doubleColonParts = ip.split('::');
  if (doubleColonParts.length > 2) return null;

  const parseGroups = segment => {
    if (!segment) return [];
    const tokens = segment.split(':');
    const out = [];
    for (let i = 0; i < tokens.length; i++) {
      const tok = tokens[i];
      if (tok.includes('.')) {
        if (i !== tokens.length - 1 || isIP(tok) !== 4) return null;
        const v4 = tok.split('.').map(Number);
        out.push((v4[0] << 8) | v4[1], (v4[2] << 8) | v4[3]);
      } else {
        if (!/^[0-9a-f]{1,4}$/u.test(tok)) return null;
        out.push(Number.parseInt(tok, 16));
      }
    }
    return out;
  };

  let groups;
  if (doubleColonParts.length === 2) {
    const left = parseGroups(doubleColonParts[0]);
    const right = parseGroups(doubleColonParts[1]);
    if (!left || !right || left.length + right.length >= 8) return null;
    groups = [...left, ...new Array(8 - left.length - right.length).fill(0), ...right];
  } else {
    groups = parseGroups(ip);
    if (!groups || groups.length !== 8) return null;
  }

  let value = 0n;
  for (const g of groups) {
    value = (value << 16n) | BigInt(g);
  }
  return value;
}

function inIPv6CIDR(value, prefixHex, prefixBits) {
  const shift = BigInt(128 - prefixBits);
  return (value >> shift) === (prefixHex >> shift);
}

function ipv4FromLow32(value) {
  const low = Number(value & 0xffff_ffffn);
  return `${(low >>> 24) & 0xff}.${(low >>> 16) & 0xff}.${(low >>> 8) & 0xff}.${low & 0xff}`;
}

export function isBlockedIPv6(rawIP) {
  const value = parseIPv6ToBigInt(rawIP);
  if (value === null) return true;
  // ::/128 (unspecified), ::1/128 (loopback), ::/96 (deprecated IPv4-compatible)
  if (value === 0n || value === 1n) return true;
  if (inIPv6CIDR(value, 0n, 96)) {
    return isBlockedIPv4(ipv4FromLow32(value));
  }
  // ::ffff:0:0/96 (IPv4-mapped) & ::ffff:0:0:0/96 (RFC 2765 IPv4-translated)
  if (inIPv6CIDR(value, 0x0000_0000_0000_0000_0000_ffff_0000_0000n, 96)) {
    return isBlockedIPv4(ipv4FromLow32(value));
  }
  if (inIPv6CIDR(value, 0x0000_0000_0000_0000_ffff_0000_0000_0000n, 96)) {
    return isBlockedIPv4(ipv4FromLow32(value));
  }
  // 64:ff9b::/96 (NAT64 well-known prefix) & 64:ff9b:1::/48 (NAT64 local-use)
  if (inIPv6CIDR(value, 0x0064_ff9b_0000_0000_0000_0000_0000_0000n, 96)) {
    return isBlockedIPv4(ipv4FromLow32(value));
  }
  if (inIPv6CIDR(value, 0x0064_ff9b_0001_0000_0000_0000_0000_0000n, 48)) return true;
  // 100::/64 (discard-only)
  if (inIPv6CIDR(value, 0x0100_0000_0000_0000_0000_0000_0000_0000n, 64)) return true;
  // 2001::/32 (Teredo) & 2001:db8::/32 (documentation) & 2001:10::/28 (ORCHID)
  if (inIPv6CIDR(value, 0x2001_0000_0000_0000_0000_0000_0000_0000n, 32)) return true;
  if (inIPv6CIDR(value, 0x2001_0db8_0000_0000_0000_0000_0000_0000n, 32)) return true;
  // 2002::/16 (6to4 — embeds IPv4 in bits 16..47)
  if (inIPv6CIDR(value, 0x2002_0000_0000_0000_0000_0000_0000_0000n, 16)) return true;
  // fc00::/7 (ULA), fe80::/10 (link-local), fec0::/10 (site-local), ff00::/8 (multicast)
  if (inIPv6CIDR(value, 0xfc00_0000_0000_0000_0000_0000_0000_0000n, 7)) return true;
  if (inIPv6CIDR(value, 0xfe80_0000_0000_0000_0000_0000_0000_0000n, 10)) return true;
  if (inIPv6CIDR(value, 0xfec0_0000_0000_0000_0000_0000_0000_0000n, 10)) return true;
  if (inIPv6CIDR(value, 0xff00_0000_0000_0000_0000_0000_0000_0000n, 8)) return true;
  return false;
}

export function isBlockedIP(ip) {
  const kind = isIP(ip);
  if (kind === 4) return isBlockedIPv4(ip);
  if (kind === 6) return isBlockedIPv6(ip);
  return true;
}

async function resolveAndValidateRemoteURL(rawURL, { allowHttp = false, allowLoopbackForTest = false } = {}) {
  let parsed;
  try {
    parsed = new URL(String(rawURL || '').trim());
  } catch {
    throw new WorkbenchError(400, 'Enter a valid URL.');
  }
  const host = parsed.hostname.replace(/^\[|\]$/gu, '').toLowerCase();
  const isTestLoopback = allowLoopbackForTest && (host === '127.0.0.1' || host === '::1' || host === 'localhost');
  const okProto = parsed.protocol === 'https:' || ((allowHttp || isTestLoopback) && parsed.protocol === 'http:');
  if (!okProto) {
    throw new WorkbenchError(400, allowHttp ? 'Only HTTP and HTTPS URLs are allowed.' : 'Only public HTTPS URLs are allowed.');
  }
  if (!host) throw new WorkbenchError(400, 'URL hostname is missing.');
  if (parsed.username || parsed.password) {
    throw new WorkbenchError(400, 'URLs with embedded credentials are not allowed.');
  }

  if (isTestLoopback) {
    const pinnedAddress = host === 'localhost' ? '127.0.0.1' : host;
    const pinnedFamily = isIP(pinnedAddress);
    return { url: parsed, pinnedAddress, pinnedFamily };
  }

  if (host === 'localhost' || host.endsWith('.localhost') || host.endsWith('.local') || host.endsWith('.internal')) {
    throw new WorkbenchError(403, 'Access to local or internal hostnames is blocked.');
  }

  const hostIPKind = isIP(host);
  if (hostIPKind) {
    if (isBlockedIP(host)) {
      throw new WorkbenchError(403, 'Access to private, loopback, or link-local IP addresses is blocked.');
    }
    return { url: parsed, pinnedAddress: host, pinnedFamily: hostIPKind };
  }

  let resolved;
  try {
    resolved = await lookup(host, { all: true, verbatim: true });
  } catch {
    throw new WorkbenchError(502, `Could not resolve hostname: ${host}`);
  }
  if (!resolved.length) {
    throw new WorkbenchError(502, `No DNS records found for hostname: ${host}`);
  }
  for (const record of resolved) {
    if (isBlockedIP(record.address)) {
      throw new WorkbenchError(403, 'Target hostname resolves to a private, loopback, or reserved IP address.');
    }
  }
  return { url: parsed, pinnedAddress: resolved[0].address, pinnedFamily: resolved[0].family };
}

export async function assertSafeRemoteURL(rawURL, options = {}) {
  const { url } = await resolveAndValidateRemoteURL(rawURL, options);
  return url;
}

// Keep the original host for TLS and the HTTP Host header. Never follow provider redirects.
export async function pinnedRemotePost(rawURL, { headers, body, signal, allowLoopbackForTest = false }) {
  const target = await resolveAndValidateRemoteURL(rawURL, { allowLoopbackForTest });
  return pinnedHttpRequest(target.url, {
    ...target, method: 'POST', accept: '*/*', headers, body, signal, streamResponse: true
  });
}

function pinnedHttpRequest(targetURL, { streamResponse = false, pinnedAddress, pinnedFamily, method = 'GET', accept, headers: extraHeaders = null, body = null, maxBytes, signal }) {
  return new Promise((resolve, reject) => {
    const isHttps = targetURL.protocol === 'https:';
    const transport = isHttps ? https : http;
    const hostname = targetURL.hostname.replace(/^\[|\]$/gu, '');
    const reqHeaders = {
      Host: targetURL.host,
      'User-Agent': 'RepoPress-Workbench/1.0',
      Accept: accept,
      ...(extraHeaders || {})
    };
    const bodyBuf = body !== null && body !== undefined
      ? (Buffer.isBuffer(body) ? body : Buffer.from(String(body), 'utf8'))
      : null;
    if (bodyBuf) reqHeaders['Content-Length'] = bodyBuf.length;
    const requestOptions = {
      protocol: targetURL.protocol,
      hostname,
      port: targetURL.port || (isHttps ? 443 : 80),
      path: `${targetURL.pathname}${targetURL.search}`,
      method,
      headers: reqHeaders,
      agent: false,
      // Pin the already-validated IP directly to prevent DNS rebinding TOCTOU.
      lookup: (_host, opts, cb) => {
        const callback = typeof opts === 'function' ? opts : cb;
        if (typeof opts === 'object' && opts?.all) {
          callback(null, [{ address: pinnedAddress, family: pinnedFamily }]);
        } else {
          callback(null, pinnedAddress, pinnedFamily);
        }
      },
      ...(isHttps && !isIP(hostname) ? { servername: hostname } : {}),
      signal
    };

    const req = transport.request(requestOptions, res => {
      const status = res.statusCode || 0;
      const headers = res.headers;

      if (streamResponse) {
        if (status < 200 || (status >= 300 && status < 400)) {
          res.destroy();
          reject(new WorkbenchError(502, 'Unexpected AI provider response or redirect.'));
          return;
        }
        const body = status === 204 || status === 205 ? null : Readable.toWeb(res);
        if (!body) res.resume();
        resolve(new Response(body, { status, headers }));
        return;
      }

      if (status === 304 || (status >= 300 && status < 400)) {
        res.resume();
        resolve({ status, headers, bytes: Buffer.alloc(0) });
        return;
      }

      const declaredLength = Number(headers['content-length'] || '0');
      if (Number.isFinite(declaredLength) && declaredLength > maxBytes) {
        res.destroy();
        reject(new WorkbenchError(413, 'Remote response exceeds maximum size limit.'));
        return;
      }

      const chunks = [];
      let total = 0;
      res.on('data', chunk => {
        total += chunk.byteLength;
        if (total > maxBytes) {
          res.destroy();
          reject(new WorkbenchError(413, 'Remote response exceeds maximum size limit.'));
          return;
        }
        chunks.push(chunk);
      });
      res.on('end', () => {
        resolve({ status, headers, bytes: Buffer.concat(chunks) });
      });
      res.on('error', err => {
        reject(err instanceof WorkbenchError ? err : new WorkbenchError(502, `Remote fetch failed: ${err.message || 'network error'}`));
      });
    });

    req.on('error', err => {
      if (err?.name === 'AbortError' || signal?.aborted) {
        reject(new WorkbenchError(504, 'Remote request timed out.'));
        return;
      }
      reject(err instanceof WorkbenchError ? err : new WorkbenchError(502, `Remote fetch failed: ${err.message || 'network error'}`));
    });
    if (bodyBuf) req.write(bodyBuf);
    req.end();
  });
}

export async function safeRemoteFetch(rawURL, {
  method = 'GET',
  headers = null,
  body = null,
  allowHttp = false,
  allowNotModified = false,
  allowRedirects = true,
  maxBytes = DEFAULT_MAX_BYTES,
  timeoutMs = DEFAULT_TIMEOUT_MS,
  signal: callerSignal,
  accept = 'text/html,application/xhtml+xml,application/xml,text/plain;q=0.9,*/*;q=0.5',
  allowLoopbackForTest = false,
  allowErrorStatus = false
} = {}) {
  const timeout = AbortSignal.timeout(timeoutMs);
  const signal = callerSignal ? AbortSignal.any([callerSignal, timeout]) : timeout;
  let target = await resolveAndValidateRemoteURL(rawURL, { allowHttp, allowLoopbackForTest });
  const initialOrigin = target.url.origin;
  let currentMethod = String(method || 'GET').toUpperCase();
  let currentBody = body;
  let currentHeaders = headers ? { ...headers } : null;
  const sensitiveRedirectHeaders = new Set([
    'authorization',
    'cookie',
    'proxy-authorization',
    'x-api-key',
    'x-auth-token',
    'x-goog-api-key'
  ]);

  for (let hop = 0; hop <= MAX_REDIRECTS; hop++) {
    if (signal.aborted) {
      throw new WorkbenchError(504, 'Remote request timed out.');
    }
    const response = await pinnedHttpRequest(target.url, {
      pinnedAddress: target.pinnedAddress,
      pinnedFamily: target.pinnedFamily,
      method: currentMethod,
      accept,
      headers: currentHeaders,
      body: currentBody,
      maxBytes,
      signal
    });

    if (allowNotModified && response.status === 304) {
      return {
        url: target.url.href,
        status: 304,
        notModified: true,
        etag: String(response.headers.etag || ''),
        lastModified: String(response.headers['last-modified'] || ''),
        contentType: String(response.headers['content-type'] || ''),
        bytes: Buffer.alloc(0)
      };
    }

    if (response.status >= 300 && response.status < 400) {
      if (!allowRedirects) throw new WorkbenchError(502, 'The configured endpoint returned a redirect.');
      const location = response.headers.location;
      if (!location || hop === MAX_REDIRECTS) {
        throw new WorkbenchError(502, 'Too many redirects or invalid redirect target.');
      }
      let next;
      try {
        next = new URL(location, target.url);
      } catch {
        throw new WorkbenchError(502, 'Invalid redirect target.');
      }
      if (target.url.protocol === 'https:' && next.protocol !== 'https:') {
        throw new WorkbenchError(502, 'An HTTPS redirect must remain HTTPS.');
      }
      if (next.origin !== initialOrigin && currentHeaders) {
        for (const key of Object.keys(currentHeaders)) {
          if (sensitiveRedirectHeaders.has(key.toLowerCase())) {
            delete currentHeaders[key];
          }
        }
      }
      if (
        (response.status === 301 || response.status === 302 || response.status === 303)
        && currentMethod !== 'GET'
        && currentMethod !== 'HEAD'
      ) {
        currentMethod = 'GET';
        currentBody = null;
        if (currentHeaders) {
          for (const key of Object.keys(currentHeaders)) {
            const lower = key.toLowerCase();
            if (lower === 'content-length' || lower === 'content-type') {
              delete currentHeaders[key];
            }
          }
        }
      }
      target = await resolveAndValidateRemoteURL(next.href, { allowHttp, allowLoopbackForTest });
      continue;
    }

    if (!allowErrorStatus && (response.status < 200 || response.status >= 300)) {
      throw new WorkbenchError(502, `Remote server returned HTTP ${response.status}.`);
    }

    return {
      url: target.url.href,
      status: response.status,
      notModified: false,
      etag: String(response.headers.etag || ''),
      lastModified: String(response.headers['last-modified'] || ''),
      contentType: String(response.headers['content-type'] || ''),
      bytes: response.bytes
    };
  }
  throw new WorkbenchError(502, 'Redirect limit exceeded.');
}
