import { createHash, randomBytes } from 'node:crypto';
import { WorkbenchError } from './errors.mjs';

const PAIRING_TTL_MS = 2 * 60_000;
const SESSION_TTL_MS = 8 * 60 * 60_000;
const REMEMBER_HTTPS_TTL_MS = 365 * 24 * 60 * 60_000;
const REMEMBER_PLAIN_HTTP_TTL_MS = 14 * 24 * 60 * 60_000;
const MAX_PAIRINGS = 24;
const MAX_SESSIONS = 32;
const MAX_REMEMBERED_DEVICES = 32;
const PAIR_RATE_WINDOW_MS = 60_000;
const MAX_FAILED_PAIR_ATTEMPTS = 20;
const MAX_GLOBAL_FAILURES = 200;
export const DEVICE_COOKIE_NAME = '__Host-RepoPressDevice';
const DEVICE_KEY_RE = /^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/iu;
const HEX64_RE = /^[a-f0-9]{64}$/u;
const SHORT_ID_RE = /^[0-9A-F]{8}$/u;

export function parseCookieHeader(rawHeader) {
  const cookies = new Map();
  if (typeof rawHeader !== 'string' || !rawHeader) return cookies;
  for (const part of rawHeader.split(';')) {
    const idx = part.indexOf('=');
    if (idx <= 0) continue;
    const name = part.slice(0, idx).trim();
    const val = part.slice(idx + 1).trim();
    if (name && !cookies.has(name)) cookies.set(name, val);
  }
  return cookies;
}

function deviceCookieName(origin) {
  return origin?.startsWith('http:') ? 'RepoPressLoopbackDevice' : DEVICE_COOKIE_NAME;
}

export function buildDeviceCookieHeader(token, maxAgeSeconds, origin) {
  return `${deviceCookieName(origin)}=${token}; Path=/; HttpOnly;${origin?.startsWith('http:') ? '' : ' Secure;'} SameSite=Strict; Max-Age=${maxAgeSeconds}`;
}

export function buildClearDeviceCookieHeader(origin) {
  return buildDeviceCookieHeader('', 0, origin);
}

export function randomSecretHex(bytes = 32) {
  return randomBytes(bytes).toString('hex');
}

export function sha256Hex(value) {
  return createHash('sha256').update(value).digest('hex');
}

export function shortDeviceID(seed) {
  return sha256Hex(seed).slice(0, 8).toUpperCase();
}

export function validateDeviceName(raw) {
  if (raw === undefined || raw === null) return '';
  if (typeof raw !== 'string' || !raw.isWellFormed()) {
    throw new WorkbenchError(400, 'Enter a single-line device name up to 40 characters.');
  }
  const trimmed = raw.trim();
  if (trimmed.length > 40 || /[\r\n\u0000-\u001f\u007f]/u.test(trimmed)) {
    throw new WorkbenchError(400, 'Enter a single-line device name up to 40 characters.');
  }
  return trimmed;
}

export class AuthStore {
  constructor({ database = null, now = () => Date.now() } = {}) {
    this.database = database;
    this.now = now;
    this.pairings = new Map();
    this.sessions = new Map();
    this.failedPairAttempts = [];
    this.lastDevicePruneAt = 0;
  }

  prune({ forceDB = false } = {}) {
    const t = this.now();
    for (const [key, entry] of this.pairings) {
      if (entry.expiresAt <= t) this.pairings.delete(key);
    }
    for (const [key, entry] of this.sessions) {
      if (entry.expiresAt <= t) this.sessions.delete(key);
    }
    while (this.failedPairAttempts.length && this.failedPairAttempts[0].time <= t - PAIR_RATE_WINDOW_MS) {
      this.failedPairAttempts.shift();
    }
    if (this.database?.persistent && (forceDB || t - this.lastDevicePruneAt >= 60_000)) {
      this.lastDevicePruneAt = t;
      this.database.db.prepare('DELETE FROM devices WHERE expires_at <= ?').run(t);
    }
  }

  issuePairing({ origin, plainHTTP = false }) {
    this.prune();
    if (this.pairings.size >= MAX_PAIRINGS) {
      throw new Error('Wait for the earlier pairing links to expire.');
    }
    const code = randomSecretHex(32);
    const expiresAt = this.now() + PAIRING_TTL_MS;
    this.pairings.set(sha256Hex(code), { origin, plainHTTP: Boolean(plainHTTP), expiresAt });
    return { code, link: `${origin}/#code=${code}`, origin, expiresAt };
  }

  pair({ code, name, origin, plainHTTP = false, peer = "unknown" }) {
    this.prune();
    if (this.failedPairAttempts.length >= MAX_GLOBAL_FAILURES ||
        this.failedPairAttempts.filter(entry => entry.peer === peer).length >= MAX_FAILED_PAIR_ATTEMPTS) {
      throw new WorkbenchError(429, 'Too many failed pairing attempts. Try again shortly.');
    }
    const key = typeof code === 'string' && HEX64_RE.test(code) ? sha256Hex(code) : null;
    const entry = key ? this.pairings.get(key) : null;
    if (!entry || entry.origin !== origin || entry.plainHTTP !== Boolean(plainHTTP)) {
      this.failedPairAttempts.push({ time: this.now(), peer });
      throw new WorkbenchError(401, 'The pairing link is invalid or expired.');
    }
    if (this.sessions.size >= MAX_SESSIONS) {
      throw new WorkbenchError(429, 'Sign out of an existing browser session first.');
    }
    const safeName = validateDeviceName(name || '');
    this.pairings.delete(key);
    const token = randomSecretHex(32);
    const tokenHash = sha256Hex(token);
    const shortID = shortDeviceID(`session:${tokenHash}`);
    const nowMs = this.now();
    const nowISO = new Date(nowMs).toISOString();
    const grant = {
      key: `session:${tokenHash}`,
      tokenHash,
      shortID,
      name: safeName,
      origin,
      plainHTTP: Boolean(plainHTTP),
      remembered: false,
      createdAt: nowISO,
      lastSeenAt: nowISO,
      expiresAt: nowMs + SESSION_TTL_MS
    };
    this.sessions.set(tokenHash, grant);
    return { token, device: { id: grant.shortID, name: grant.name } };
  }

  authenticate(req, { origin, plainHTTP = false }) {
    this.prune();
    const authHeader = req.headers.authorization ?? '';
    const bearer = /^Bearer ([a-f0-9]{64})$/u.exec(authHeader)?.[1];
    if (req.headers.authorization !== undefined && !bearer) {
      throw new WorkbenchError(401, 'Invalid authorization header.');
    }
    if (bearer) {
      const tokenHash = sha256Hex(bearer);
      const grant = this.sessions.get(tokenHash);
      if (!grant || grant.origin !== origin || grant.plainHTTP !== Boolean(plainHTTP) || grant.expiresAt <= this.now()) {
        throw new WorkbenchError(401, 'The session expired. Generate a new pairing link in the server terminal.');
      }
      grant.lastSeenAt = new Date(this.now()).toISOString();
      return grant;
    }

    if (this.database?.persistent) {
      const headerName = plainHTTP ? 'x-repopress-lan-device' : 'x-repopress-device';
      const rawKey = req.headers[headerName];
      const validFormat = plainHTTP ? HEX64_RE.test(rawKey ?? '') : DEVICE_KEY_RE.test(rawKey ?? '');
      if (validFormat) {
        let secretMaterial = null;
        if (plainHTTP) {
          secretMaterial = 'http:' + rawKey;
        } else {
          const cookieToken = parseCookieHeader(req.headers.cookie).get(deviceCookieName(origin));
          if (cookieToken && HEX64_RE.test(cookieToken)) {
            secretMaterial = `${cookieToken}:${rawKey}`;
          }
        }
        if (secretMaterial) {
          let tokenHash = sha256Hex(secretMaterial);
          const lookup = this.database.db.prepare(
            'SELECT token_hash, short_id, name, origin, plain_http, created_at, expires_at, last_seen_at FROM devices WHERE token_hash = ?'
          );
          let row = lookup.get(tokenHash);
          // Existing LAN grants remain usable until expiration or rotation.
          if (!row && plainHTTP) {
            tokenHash = sha256Hex(rawKey);
            row = lookup.get(tokenHash);
          }
          if (row && row.origin === origin && Boolean(row.plain_http) === Boolean(plainHTTP) && row.expires_at > this.now()) {
            const nowISO = new Date(this.now()).toISOString();
            this.database.db.prepare('UPDATE devices SET last_seen_at = ? WHERE token_hash = ?').run(nowISO, tokenHash);
            return {
              key: `device:${tokenHash}`,
              tokenHash,
              shortID: row.short_id,
              name: row.name,
              origin: row.origin,
              plainHTTP: Boolean(row.plain_http),
              remembered: true,
              createdAt: row.created_at,
              lastSeenAt: nowISO,
              expiresAt: row.expires_at
            };
          }
        }
      }
    }

    throw new WorkbenchError(401, 'The session expired. Generate a new pairing link in the server terminal.');
  }

  rememberDevice(req, auth) {
    if (!this.database?.persistent) {
      throw new WorkbenchError(403, 'Remembering devices requires a persistent --data-dir.');
    }
    this.prune({ forceDB: true });
    const replacingExisting = Boolean(auth.remembered && auth.tokenHash);
    const countRow = this.database.db.prepare('SELECT COUNT(*) AS cnt FROM devices').get();
    if (!replacingExisting && (countRow?.cnt ?? 0) >= MAX_REMEMBERED_DEVICES) {
      throw new WorkbenchError(429, 'Maximum number of remembered devices reached. Revoke an unused device first.');
    }
    let secretMaterial;
    let plainDeviceKey = null;
    let setCookie = null;
    if (auth.plainHTTP) {
      plainDeviceKey = randomSecretHex(32);
      secretMaterial = 'http:' + plainDeviceKey;
    } else {
      const provided = req.headers['x-repopress-device'];
      if (typeof provided !== 'string' || !DEVICE_KEY_RE.test(provided)) {
        throw new WorkbenchError(400, 'Missing or invalid X-RepoPress-Device header.');
      }
      const cookieToken = randomSecretHex(32);
      secretMaterial = `${cookieToken}:${provided}`;
      setCookie = buildDeviceCookieHeader(cookieToken, Math.floor(REMEMBER_HTTPS_TTL_MS / 1000), auth.origin);
    }
    const tokenHash = sha256Hex(secretMaterial);
    const existing = this.database.db.prepare('SELECT 1 FROM devices WHERE token_hash = ?').get(tokenHash);
    if (existing) {
      throw new WorkbenchError(409, 'This device credential is already registered.');
    }
    const nowMs = this.now();
    const nowISO = new Date(nowMs).toISOString();
    const ttl = auth.plainHTTP ? REMEMBER_PLAIN_HTTP_TTL_MS : REMEMBER_HTTPS_TTL_MS;
    const expiresAt = nowMs + ttl;
    const shortID = auth.shortID && SHORT_ID_RE.test(auth.shortID) ? auth.shortID : shortDeviceID(`device:${tokenHash}`);
    const name = auth.name || '';
    this.database.db.exec('BEGIN IMMEDIATE');
    try {
      if (replacingExisting) {
        this.database.db.prepare('DELETE FROM devices WHERE token_hash = ?').run(auth.tokenHash);
      }
      this.database.db.prepare(`
        INSERT INTO devices (token_hash, short_id, name, origin, plain_http, created_at, expires_at, last_seen_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?)
      `).run(tokenHash, shortID, name, auth.origin, auth.plainHTTP ? 1 : 0, nowISO, expiresAt, nowISO);
      this.database.db.exec('COMMIT');
    } catch (error) {
      try { this.database.db.exec('ROLLBACK'); } catch {}
      throw error;
    }

    // Drop the temporary bearer session now that the browser switches to its remembered device key.
    if (!auth.remembered) {
      this.sessions.delete(auth.tokenHash);
    }
    const body = { device: { id: shortID, name } };
    if (auth.plainHTTP) body.deviceKey = plainDeviceKey;
    return { body, setCookie };
  }

  renameDevice(auth, rawName) {
    const name = validateDeviceName(rawName);
    if (auth.remembered && this.database?.persistent) {
      this.database.db.prepare('UPDATE devices SET name = ? WHERE token_hash = ?').run(name, auth.tokenHash);
    } else {
      const live = this.sessions.get(auth.tokenHash);
      if (live) live.name = name;
    }
    auth.name = name;
    return { device: { id: auth.shortID, name } };
  }

  logout(req, auth) {
    const revokedKeys = [auth.key];
    if (auth.remembered && this.database?.persistent) {
      this.database.db.prepare('DELETE FROM devices WHERE token_hash = ?').run(auth.tokenHash);
    } else {
      this.sessions.delete(auth.tokenHash);
    }
    if (this.database?.persistent) {
      const cookieToken = parseCookieHeader(req.headers.cookie).get(deviceCookieName(auth.origin));
      const rawHTTPS = req.headers['x-repopress-device'];
      if (cookieToken && HEX64_RE.test(cookieToken) && typeof rawHTTPS === 'string' && DEVICE_KEY_RE.test(rawHTTPS)) {
        const hash = sha256Hex(`${cookieToken}:${rawHTTPS}`);
        const info = this.database.db.prepare('DELETE FROM devices WHERE token_hash = ?').run(hash);
        if (info.changes > 0) revokedKeys.push(`device:${hash}`);
      }
      const rawLAN = req.headers['x-repopress-lan-device'];
      if (typeof rawLAN === 'string' && HEX64_RE.test(rawLAN)) {
        for (const hash of [sha256Hex('http:' + rawLAN), sha256Hex(rawLAN)]) {
          const info = this.database.db.prepare('DELETE FROM devices WHERE token_hash = ?').run(hash);
          if (info.changes > 0) revokedKeys.push(`device:${hash}`);
        }
      }
    }
    return revokedKeys;
  }

  isKeyLive(key) {
    // Keep SSE broadcast/heartbeat checks strictly read-only (no SQLite writes per stream).
    const t = this.now();
    if (key.startsWith('session:')) {
      const grant = this.sessions.get(key.slice(8));
      return Boolean(grant && grant.expiresAt > t);
    }
    if (key.startsWith('device:') && this.database?.persistent) {
      const row = this.database.db.prepare('SELECT expires_at FROM devices WHERE token_hash = ?').get(key.slice(7));
      return Boolean(row && row.expires_at > t);
    }
    return false;
  }

  listDevices(onlineKeySet = new Set()) {
    this.prune({ forceDB: true });
    const list = [];
    for (const grant of this.sessions.values()) {
      list.push({
        id: grant.shortID,
        name: grant.name,
        origin: grant.origin,
        remembered: false,
        plainHTTP: grant.plainHTTP,
        online: onlineKeySet.has(grant.key),
        createdAt: grant.createdAt,
        lastSeenAt: grant.lastSeenAt,
        expiresAt: new Date(grant.expiresAt).toISOString()
      });
    }
    if (this.database?.persistent) {
      const rows = this.database.db.prepare(
        'SELECT token_hash, short_id, name, origin, plain_http, created_at, expires_at, last_seen_at FROM devices ORDER BY last_seen_at DESC'
      ).all();
      for (const row of rows) {
        const key = `device:${row.token_hash}`;
        list.push({
          id: row.short_id,
          name: row.name,
          origin: row.origin,
          remembered: true,
          plainHTTP: Boolean(row.plain_http),
          online: onlineKeySet.has(key),
          createdAt: row.created_at,
          lastSeenAt: row.last_seen_at,
          expiresAt: new Date(row.expires_at).toISOString()
        });
      }
    }
    return list;
  }

  revoke({ id, all = false, excludeKey = null }) {
    this.prune();
    const revokedKeys = [];
    if (all) {
      for (const [hash, grant] of [...this.sessions.entries()]) {
        if (excludeKey && grant.key === excludeKey) continue;
        revokedKeys.push(`session:${hash}`);
        this.sessions.delete(hash);
      }
      if (!excludeKey) this.pairings.clear();
      if (this.database?.persistent) {
        const rows = this.database.db.prepare('SELECT token_hash FROM devices').all();
        for (const row of rows) {
          const key = `device:${row.token_hash}`;
          if (excludeKey && key === excludeKey) continue;
          revokedKeys.push(key);
          this.database.db.prepare('DELETE FROM devices WHERE token_hash = ?').run(row.token_hash);
        }
      }
      return revokedKeys;
    }
    const target = String(id || '').trim().toUpperCase();
    if (!SHORT_ID_RE.test(target)) {
      throw new WorkbenchError(400, 'Specify a valid 8-character device ID or --all.');
    }
    for (const [hash, grant] of this.sessions) {
      if (grant.shortID === target) {
        this.sessions.delete(hash);
        revokedKeys.push(`session:${hash}`);
      }
    }
    if (this.database?.persistent) {
      const rows = this.database.db.prepare('SELECT token_hash FROM devices WHERE short_id = ?').all(target);
      for (const row of rows) revokedKeys.push(`device:${row.token_hash}`);
      this.database.db.prepare('DELETE FROM devices WHERE short_id = ?').run(target);
    }
    return revokedKeys;
  }
}
