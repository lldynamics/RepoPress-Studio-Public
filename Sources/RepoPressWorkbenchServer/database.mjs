import { randomUUID } from 'node:crypto';
import { chmodSync, mkdirSync, mkdtempSync, rmSync, statfsSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { noteCreationSchema } from './library-note-creation.mjs';
const SCHEMA_SQL = `
CREATE TABLE IF NOT EXISTS schema_meta (
  key TEXT PRIMARY KEY,
  value TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS runtime_state (
  key TEXT PRIMARY KEY,
  value TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS ai_conversation_copies (
  site_id TEXT NOT NULL,
  article_id TEXT NOT NULL,
  digest TEXT NOT NULL,
  title TEXT NOT NULL,
  messages_json TEXT NOT NULL,
  created_at TEXT NOT NULL,
  PRIMARY KEY (site_id, article_id, digest)
);

CREATE TABLE IF NOT EXISTS devices (
  token_hash TEXT PRIMARY KEY,
  short_id TEXT NOT NULL,
  name TEXT NOT NULL,
  origin TEXT NOT NULL,
  plain_http INTEGER NOT NULL DEFAULT 0,
  created_at TEXT NOT NULL,
  expires_at INTEGER NOT NULL,
  last_seen_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_devices_short_id ON devices(short_id);
CREATE INDEX IF NOT EXISTS idx_devices_expires_at ON devices(expires_at);
CREATE TABLE IF NOT EXISTS local_drafts (
  id TEXT PRIMARY KEY,
  site_id TEXT NOT NULL,
  title TEXT NOT NULL,
  summary TEXT NOT NULL DEFAULT '',
  slug TEXT,
  date TEXT NOT NULL DEFAULT '',
  tags_json TEXT NOT NULL DEFAULT '[]',
  categories_json TEXT NOT NULL DEFAULT '[]',
  authors_json TEXT NOT NULL DEFAULT '[]',
  cover_attachment_id TEXT NOT NULL DEFAULT '',
  body TEXT NOT NULL DEFAULT '',
  version TEXT NOT NULL,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL,
  request_id TEXT
);
CREATE INDEX IF NOT EXISTS idx_local_drafts_site ON local_drafts(site_id, updated_at DESC);
CREATE UNIQUE INDEX IF NOT EXISTS idx_local_drafts_request ON local_drafts(site_id, request_id) WHERE request_id IS NOT NULL;

CREATE TABLE IF NOT EXISTS article_identities (
  site_id TEXT NOT NULL,
  locator TEXT NOT NULL,
  document_id TEXT NOT NULL,
  PRIMARY KEY (site_id, locator),
  UNIQUE (site_id, document_id)
);

CREATE TABLE IF NOT EXISTS article_snapshots (
  id TEXT PRIMARY KEY,
  site_id TEXT NOT NULL,
  article_id TEXT NOT NULL,
  is_local_draft INTEGER NOT NULL DEFAULT 0,
  reason TEXT NOT NULL,
  created_at TEXT NOT NULL,
  title TEXT NOT NULL,
  summary TEXT NOT NULL DEFAULT '',
  slug TEXT,
  date TEXT NOT NULL DEFAULT '',
  tags_json TEXT NOT NULL DEFAULT '[]',
  categories_json TEXT NOT NULL DEFAULT '[]',
  authors_json TEXT NOT NULL DEFAULT '[]',
  site_draft INTEGER,
  body TEXT NOT NULL,
  raw_markdown TEXT
);
CREATE INDEX IF NOT EXISTS idx_snapshots_article ON article_snapshots(site_id, article_id, is_local_draft, created_at DESC);

CREATE TABLE IF NOT EXISTS recycle_bin (
  id TEXT NOT NULL,
  site_id TEXT NOT NULL,
  relative_path TEXT NOT NULL,
  title TEXT NOT NULL,
  version TEXT NOT NULL,
  deleted_at TEXT NOT NULL,
  trash_file TEXT NOT NULL,
  mode INTEGER NOT NULL DEFAULT 420,
  PRIMARY KEY (site_id, id)
);
CREATE INDEX IF NOT EXISTS idx_recycle_site ON recycle_bin(site_id, deleted_at DESC);

CREATE TABLE IF NOT EXISTS edit_activity (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  site_id TEXT NOT NULL,
  article_id TEXT NOT NULL,
  title TEXT NOT NULL,
  day TEXT NOT NULL,
  added INTEGER NOT NULL DEFAULT 0,
  removed INTEGER NOT NULL DEFAULT 0,
  saved_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_edit_activity_site_day ON edit_activity(site_id, day);

CREATE TABLE IF NOT EXISTS publish_plans (
  id TEXT PRIMARY KEY,
  site_id TEXT NOT NULL,
  article_id TEXT NOT NULL,
  article_version TEXT NOT NULL,
  title TEXT NOT NULL,
  branch TEXT NOT NULL,
  article_path TEXT NOT NULL,
  files_json TEXT NOT NULL,
  warnings_json TEXT NOT NULL,
  tab_id TEXT NOT NULL DEFAULT '',
  created_at TEXT NOT NULL,
  expires_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_publish_plans_site ON publish_plans(site_id, expires_at);

CREATE TABLE IF NOT EXISTS publish_receipts (
  id TEXT PRIMARY KEY,
  site_id TEXT NOT NULL,
  article_id TEXT,
  title TEXT NOT NULL,
  kind TEXT NOT NULL,
  phase TEXT NOT NULL,
  status TEXT NOT NULL,
  commit_sha TEXT NOT NULL DEFAULT '',
  branch TEXT NOT NULL DEFAULT '',
  files_json TEXT NOT NULL DEFAULT '[]',
  needs_attention INTEGER NOT NULL DEFAULT 0,
  error_message TEXT NOT NULL DEFAULT '',
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_publish_receipts_site ON publish_receipts(site_id, created_at DESC);

CREATE TABLE IF NOT EXISTS library_folders (
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL COLLATE NOCASE UNIQUE,
  parent_id TEXT REFERENCES library_folders(id) ON DELETE SET NULL,
  default_corpus_role TEXT NOT NULL DEFAULT '',
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS library_items (
  id TEXT PRIMARY KEY,
  kind TEXT NOT NULL,
  title TEXT NOT NULL,
  summary TEXT NOT NULL DEFAULT '',
  body TEXT NOT NULL DEFAULT '',
  folder TEXT NOT NULL DEFAULT '',
  tags_json TEXT NOT NULL DEFAULT '[]',
  author TEXT NOT NULL DEFAULT '',
  source_url TEXT NOT NULL DEFAULT '',
  domain TEXT NOT NULL DEFAULT '',
  allow_remote_ai INTEGER NOT NULL DEFAULT 0,
  pinned INTEGER NOT NULL DEFAULT 0,
  version TEXT NOT NULL,
  bytes INTEGER NOT NULL DEFAULT 0,
  deleted_at TEXT,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_library_items_active ON library_items(deleted_at, updated_at DESC);
CREATE INDEX IF NOT EXISTS idx_library_metadata_search
  ON library_items(folder, updated_at DESC, title, summary, tags_json) WHERE deleted_at IS NULL;
CREATE VIRTUAL TABLE IF NOT EXISTS library_fts USING fts5(
  id UNINDEXED,
  title,
  summary,
  tags,
  body,
  tokenize='unicode61'
);

CREATE TABLE IF NOT EXISTS library_revisions (
  id TEXT PRIMARY KEY,
  item_id TEXT NOT NULL,
  body TEXT NOT NULL,
  created_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_library_revisions_item ON library_revisions(item_id, created_at DESC);
${noteCreationSchema}
CREATE TABLE IF NOT EXISTS library_archived_notes (
  item_id TEXT PRIMARY KEY REFERENCES library_items(id) ON DELETE CASCADE
);
CREATE TABLE IF NOT EXISTS library_note_attachments (
  id TEXT PRIMARY KEY,
  item_id TEXT NOT NULL REFERENCES library_items(id) ON DELETE CASCADE,
  file_name TEXT NOT NULL,
  mime_type TEXT NOT NULL,
  sha256 TEXT NOT NULL,
  data BLOB NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_note_attachments_item ON library_note_attachments(item_id);

CREATE TABLE IF NOT EXISTS library_annotations (
  id TEXT PRIMARY KEY,
  item_id TEXT NOT NULL,
  version TEXT NOT NULL,
  quote TEXT NOT NULL,
  note TEXT NOT NULL DEFAULT '',
  locator TEXT NOT NULL DEFAULT '',
  created_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_library_annotations_item ON library_annotations(item_id, created_at ASC);

CREATE TABLE IF NOT EXISTS library_backlinks (
  id TEXT PRIMARY KEY,
  item_id TEXT NOT NULL,
  site_id TEXT NOT NULL,
  article_id TEXT NOT NULL,
  article_title TEXT NOT NULL,
  revision_id TEXT NOT NULL DEFAULT '',
  quoted_excerpt TEXT NOT NULL DEFAULT '',
  created_at TEXT NOT NULL
);
CREATE UNIQUE INDEX IF NOT EXISTS idx_library_backlinks_unique ON library_backlinks(item_id, site_id, article_id);

CREATE TABLE IF NOT EXISTS library_collections (
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL,
  mode TEXT NOT NULL DEFAULT 'all',
  rules_json TEXT NOT NULL DEFAULT '[]',
  created_at TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS publish_followup (
  receipt_id TEXT PRIMARY KEY REFERENCES publish_receipts(id) ON DELETE CASCADE,
  reversible INTEGER NOT NULL DEFAULT 0, rollback_sha TEXT, verified_sha TEXT, checked_at TEXT
);

CREATE TABLE IF NOT EXISTS library_embeddings (
  id TEXT PRIMARY KEY REFERENCES library_items(id) ON DELETE CASCADE, version TEXT NOT NULL, model TEXT NOT NULL, vector TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS library_item_media (
  item_id TEXT PRIMARY KEY REFERENCES library_items(id) ON DELETE CASCADE,
  mime_type TEXT NOT NULL,
  width INTEGER,
  height INTEGER,
  data BLOB NOT NULL,
  created_at TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS reading_rules (
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL,
  enabled INTEGER NOT NULL DEFAULT 1,
  feed_id TEXT NOT NULL DEFAULT '',
  field TEXT NOT NULL DEFAULT 'title',
  operator TEXT NOT NULL DEFAULT 'contains',
  pattern TEXT NOT NULL,
  action TEXT NOT NULL DEFAULT 'markRead',
  action_value TEXT NOT NULL DEFAULT '',
  created_at TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS reading_smart_views (
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL,
  filter_json TEXT NOT NULL DEFAULT '{}',
  created_at TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS reading_image_cache (
  url_hash TEXT PRIMARY KEY,
  url TEXT NOT NULL,
  mime_type TEXT NOT NULL,
  data BLOB NOT NULL,
  bytes INTEGER NOT NULL,
  fetched_at TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS writing_templates (
  id TEXT PRIMARY KEY,
  site_id TEXT NOT NULL DEFAULT '',
  kind TEXT NOT NULL DEFAULT 'template',
  key TEXT NOT NULL DEFAULT '',
  title TEXT NOT NULL,
  detail TEXT NOT NULL DEFAULT '',
  body TEXT NOT NULL,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_writing_templates_site ON writing_templates(site_id, kind);

CREATE TABLE IF NOT EXISTS site_writing_styles (
  site_id TEXT PRIMARY KEY,
  preset TEXT NOT NULL DEFAULT 'default',
  tone TEXT NOT NULL DEFAULT '',
  audience TEXT NOT NULL DEFAULT '',
  glossary_json TEXT NOT NULL DEFAULT '[]',
  avoid_json TEXT NOT NULL DEFAULT '[]',
  extra_guidance TEXT NOT NULL DEFAULT '',
  updated_at TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS ai_custom_prompts (
  id TEXT PRIMARY KEY,
  scope TEXT NOT NULL DEFAULT 'writing',
  title TEXT NOT NULL,
  summary TEXT NOT NULL DEFAULT '',
  prompt_text TEXT NOT NULL,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS ai_usage_ledger (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  site_id TEXT NOT NULL DEFAULT '',
  profile_id TEXT NOT NULL DEFAULT '',
  provider TEXT NOT NULL DEFAULT '',
  model TEXT NOT NULL DEFAULT '',
  action TEXT NOT NULL DEFAULT 'chat',
  input_tokens INTEGER NOT NULL DEFAULT 0,
  output_tokens INTEGER NOT NULL DEFAULT 0,
  created_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_ai_usage_created ON ai_usage_ledger(created_at DESC);

CREATE TABLE IF NOT EXISTS media_recycle_bin (
  id TEXT NOT NULL,
  site_id TEXT NOT NULL,
  relative_path TEXT NOT NULL,
  file_name TEXT NOT NULL,
  bytes INTEGER NOT NULL DEFAULT 0,
  deleted_at TEXT NOT NULL,
  trash_file TEXT NOT NULL,
  PRIMARY KEY (site_id, id)
);
CREATE INDEX IF NOT EXISTS idx_media_recycle_site ON media_recycle_bin(site_id, deleted_at DESC);

CREATE TABLE IF NOT EXISTS operation_logs (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  site_id TEXT NOT NULL DEFAULT '',
  category TEXT NOT NULL DEFAULT 'system',
  action TEXT NOT NULL,
  summary TEXT NOT NULL DEFAULT '',
  status TEXT NOT NULL DEFAULT 'ok',
  detail TEXT NOT NULL DEFAULT '',
  created_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_operation_logs_created ON operation_logs(created_at DESC);

CREATE TABLE IF NOT EXISTS replace_rollbacks (
  id TEXT PRIMARY KEY,
  site_id TEXT NOT NULL,
  summary TEXT NOT NULL DEFAULT '',
  items_json TEXT NOT NULL,
  created_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_replace_rollbacks_site ON replace_rollbacks(site_id, created_at DESC);

CREATE TABLE IF NOT EXISTS reading_feeds (
  id TEXT PRIMARY KEY,
  url TEXT NOT NULL UNIQUE,
  title TEXT NOT NULL,
  folder TEXT NOT NULL DEFAULT '',
  last_refreshed_at TEXT,
  created_at TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS reading_entries (
  id TEXT PRIMARY KEY,
  feed_id TEXT NOT NULL,
  guid TEXT NOT NULL,
  title TEXT NOT NULL,
  author TEXT NOT NULL DEFAULT '',
  tags_json TEXT NOT NULL DEFAULT '[]',
  summary TEXT NOT NULL DEFAULT '',
  body TEXT NOT NULL DEFAULT '',
  markup TEXT NOT NULL DEFAULT '',
  original_url TEXT NOT NULL DEFAULT '',
  source_kind TEXT NOT NULL DEFAULT 'feed',
  audio_json TEXT NOT NULL DEFAULT '[]',
  published_at TEXT NOT NULL,
  read INTEGER NOT NULL DEFAULT 0,
  starred INTEGER NOT NULL DEFAULT 0,
  version TEXT NOT NULL,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL
);
CREATE UNIQUE INDEX IF NOT EXISTS idx_reading_entries_feed_guid ON reading_entries(feed_id, guid);
CREATE INDEX IF NOT EXISTS idx_reading_entries_pub ON reading_entries(published_at DESC);
CREATE INDEX IF NOT EXISTS idx_reading_entries_read_pub ON reading_entries(read, published_at DESC);
CREATE INDEX IF NOT EXISTS idx_reading_entries_starred_pub ON reading_entries(starred, published_at DESC);
CREATE INDEX IF NOT EXISTS idx_reading_entries_feed_pub ON reading_entries(feed_id, published_at DESC);
CREATE VIRTUAL TABLE IF NOT EXISTS reading_fts USING fts5(
  id UNINDEXED,
  title,
  author,
  tags,
  body,
  tokenize='unicode61'
);

CREATE TABLE IF NOT EXISTS reading_highlights (
  id TEXT PRIMARY KEY,
  entry_id TEXT NOT NULL,
  version TEXT NOT NULL,
  quote TEXT NOT NULL,
  note TEXT NOT NULL DEFAULT '',
  color TEXT NOT NULL DEFAULT 'amber',
  locator TEXT NOT NULL DEFAULT '',
  created_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_reading_highlights_entry ON reading_highlights(entry_id, created_at ASC);
`;

const busyTimeoutMs = 5000;

function enableWriteAheadLogging(db) {
  const deadline = performance.now() + busyTimeoutMs;
  let retried = false;
  while (true) {
    try {
      db.exec('PRAGMA journal_mode = WAL;');
      break;
    } catch (error) {
      // SQLite can decline its busy handler when concurrent openers upgrade a journal lock.
      const remaining = deadline - performance.now();
      if ((error.errcode & 0xff) !== 5 || remaining < 1) throw error;
      Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, Math.min(10, remaining));
      const timeout = Math.floor(deadline - performance.now());
      if (timeout < 1) throw error;
      db.exec(`PRAGMA busy_timeout = ${timeout};`);
      retried = true;
    }
  }
  if (retried) db.exec(`PRAGMA busy_timeout = ${busyTimeoutMs};`);
}

export function openWorkbenchDatabase(dataDir) {
  let dbPath = ':memory:';
  let trashDir = null;
  if (dataDir) {
    mkdirSync(dataDir, { recursive: true, mode: 0o700 });
    try { chmodSync(dataDir, 0o700); } catch {}
    trashDir = join(dataDir, 'trash');
    mkdirSync(trashDir, { recursive: true, mode: 0o700 });
    try { chmodSync(trashDir, 0o700); } catch {}
    dbPath = join(dataDir, 'workbench.db');
  }
  const db = new DatabaseSync(dbPath);
  db.exec(`PRAGMA busy_timeout = ${busyTimeoutMs};`);
  if (dataDir) {
    try { chmodSync(dbPath, 0o600); } catch {}
    try {
      enableWriteAheadLogging(db);
    } catch (error) {
      db.close();
      throw error;
    }
    db.exec('PRAGMA synchronous = NORMAL;');
  }
  db.exec('PRAGMA foreign_keys = ON;');
  const newLibrary = !db.prepare("SELECT 1 FROM sqlite_schema WHERE type = 'table' AND name = 'library_items'").get();
  db.exec(SCHEMA_SQL);
  const ensureColumn = (table, column, definition) => {
    const cols = db.prepare(`PRAGMA table_info(${table})`).all().map(c => c.name);
    if (!cols.includes(column)) {
      db.exec(`ALTER TABLE ${table} ADD COLUMN ${column} ${definition}`);
    }
  };
  ensureColumn('reading_feeds', 'refresh_minutes', 'INTEGER NOT NULL DEFAULT 0');
  ensureColumn('reading_feeds', 'last_attempt_at', 'TEXT');
  ensureColumn('reading_feeds', 'etag', "TEXT NOT NULL DEFAULT ''");
  ensureColumn('reading_feeds', 'last_modified', "TEXT NOT NULL DEFAULT ''");
  ensureColumn('reading_feeds', 'pinned', 'INTEGER NOT NULL DEFAULT 0');
  ensureColumn('reading_feeds', 'muted', 'INTEGER NOT NULL DEFAULT 0');
  ensureColumn('reading_feeds', 'last_error', "TEXT NOT NULL DEFAULT ''");
  ensureColumn('reading_feeds', 'last_error_at', 'TEXT');
  ensureColumn('reading_feeds', 'external_source', "TEXT NOT NULL DEFAULT ''");
  ensureColumn('reading_feeds', 'external_id', "TEXT NOT NULL DEFAULT ''");
  ensureColumn('reading_entries', 'original_summary', "TEXT NOT NULL DEFAULT ''");
  ensureColumn('reading_entries', 'original_body', "TEXT NOT NULL DEFAULT ''");
  ensureColumn('reading_entries', 'original_markup', "TEXT NOT NULL DEFAULT ''");
  ensureColumn('reading_entries', 'read_progress', 'REAL NOT NULL DEFAULT 0');
  ensureColumn('reading_entries', 'audio_position', 'REAL NOT NULL DEFAULT 0');
  ensureColumn('reading_entries', 'ai_summary_json', "TEXT NOT NULL DEFAULT ''");
  ensureColumn('reading_entries', 'external_id', "TEXT NOT NULL DEFAULT ''");
  ensureColumn('reading_entries', 'external_account', "TEXT NOT NULL DEFAULT ''");
  ensureColumn('reading_entries', 'pending_external_read', 'INTEGER');
  ensureColumn('reading_entries', 'pending_external_starred', 'INTEGER');
  db.exec("CREATE INDEX IF NOT EXISTS idx_reading_external_id ON reading_entries(external_account, external_id) WHERE external_account <> ''");
  db.exec('CREATE INDEX IF NOT EXISTS idx_reading_feed_original ON reading_entries(feed_id, original_url)');
  ensureColumn('reading_highlights', 'tags_json', "TEXT NOT NULL DEFAULT '[]'");
  ensureColumn('library_items', 'recycle_token', 'TEXT');
  ensureColumn('publish_receipts', 'origin_digest', 'TEXT');
  ensureColumn('article_snapshots', 'cover_attachment_id', 'TEXT');
  ensureColumn('article_snapshots', 'is_private', 'INTEGER');
  ensureColumn('local_drafts', 'is_private', 'INTEGER NOT NULL DEFAULT 0');
  ensureColumn('library_items', 'pinned', 'INTEGER NOT NULL DEFAULT 0');
  ensureColumn('library_items', 'language', "TEXT NOT NULL DEFAULT ''");
  ensureColumn('library_items', 'original_html', "TEXT NOT NULL DEFAULT ''");
  ensureColumn('library_items', 'ocr_status', "TEXT NOT NULL DEFAULT ''");
  if (newLibrary) db.exec(`CREATE INDEX IF NOT EXISTS idx_library_metadata_search_recent
    ON library_items(updated_at DESC, title, summary, tags_json) WHERE deleted_at IS NULL`);
  const metadataIndexes = db.prepare(`SELECT
    EXISTS(SELECT 1 FROM sqlite_schema WHERE name = 'idx_library_metadata_search_recent') AS recent,
    EXISTS(SELECT 1 FROM pragma_index_info('idx_library_metadata_search')
      WHERE seqno = 1 AND name = 'updated_at') AS folderRecent`).get();
  // Migrate legacy single-PK recycle_bin table to composite (site_id, id) PK if needed.
  const recycleInfo = db.prepare('PRAGMA table_info(recycle_bin)').all();
  const pkCols = recycleInfo.filter(c => c.pk > 0).map(c => c.name);
  if (pkCols.length === 1 && pkCols[0] === 'id') {
    db.exec(`
      BEGIN IMMEDIATE;
      CREATE TABLE recycle_bin_v2 (
        id TEXT NOT NULL,
        site_id TEXT NOT NULL,
        relative_path TEXT NOT NULL,
        title TEXT NOT NULL,
        version TEXT NOT NULL,
        deleted_at TEXT NOT NULL,
        trash_file TEXT NOT NULL,
        mode INTEGER NOT NULL DEFAULT 420,
        PRIMARY KEY (site_id, id)
      );
      INSERT OR REPLACE INTO recycle_bin_v2 (id, site_id, relative_path, title, version, deleted_at, trash_file, mode)
      SELECT id, site_id, relative_path, title, version, deleted_at, trash_file, mode FROM recycle_bin;
      DROP TABLE recycle_bin;
      ALTER TABLE recycle_bin_v2 RENAME TO recycle_bin;
      CREATE INDEX IF NOT EXISTS idx_recycle_site ON recycle_bin(site_id, deleted_at DESC);
      COMMIT;
    `);
  }
  // Adopt older recycled generations in deletion order. Leave snapshots
  // created after a deletion with the later occupant of the same path.
  db.exec('SAVEPOINT adopt_recycled_versions');
  try {
    for (const row of db.prepare(`SELECT r.* FROM recycle_bin r WHERE NOT EXISTS
        (SELECT 1 FROM article_identities a WHERE a.site_id=r.site_id AND a.locator='recycled:'||r.id)
        ORDER BY deleted_at, rowid`).all()) {
      const key = 'document:' + randomUUID();
      db.prepare('INSERT INTO article_identities VALUES (?,?,?)').run(row.site_id, 'recycled:' + row.id, key);
      db.prepare(`UPDATE article_snapshots SET article_id=? WHERE site_id=? AND article_id=?
        AND is_local_draft=0 AND created_at<=?`)
        .run(key, row.site_id, Buffer.from(row.relative_path).toString('base64url'), row.deleted_at);
    }
    db.exec('RELEASE adopt_recycled_versions');
  } catch (error) {
    db.exec('ROLLBACK TO adopt_recycled_versions; RELEASE adopt_recycled_versions');
    throw error;
  }
  db.prepare(`INSERT OR REPLACE INTO schema_meta (key, value) VALUES ('version', '2')`).run();

  let closed = false;
  return {
    db,
    dbPath,
    metadataIndexes,
    trashDir,
    persistent: Boolean(dataDir),
    getState(key) {
      const row = db.prepare('SELECT value FROM runtime_state WHERE key = ?').get(key);
      return row ? row.value : null;
    },
    setState(key, value) {
      if (value === null || value === undefined) {
        db.prepare('DELETE FROM runtime_state WHERE key = ?').run(key);
      } else {
        db.prepare('INSERT OR REPLACE INTO runtime_state (key, value) VALUES (?, ?)').run(key, String(value));
      }
    },
    logOperation({ siteID = '', category = 'system', action = '', summary = '', status = 'ok', detail = '' } = {}) {
      if (!action) return;
      try {
        db.prepare(`INSERT INTO operation_logs (site_id, category, action, summary, status, detail, created_at)
          VALUES (?, ?, ?, ?, ?, ?, ?)`).run(
          String(siteID || ''), String(category || 'system').slice(0, 40), String(action).slice(0, 80),
          String(summary || '').slice(0, 300), String(status || 'ok').slice(0, 32),
          String(detail || '').slice(0, 2000), new Date().toISOString()
        );
        db.prepare('DELETE FROM operation_logs WHERE id NOT IN (SELECT id FROM operation_logs ORDER BY id DESC LIMIT 500)').run();
      } catch {}
    },
    listOperations({ siteID = '', category = '', limit = 100 } = {}) {
      const clauses = [];
      const params = [];
      if (siteID) { clauses.push('(site_id = ? OR site_id = \'\')'); params.push(String(siteID)); }
      if (category && category !== 'all') { clauses.push('category = ?'); params.push(String(category)); }
      const where = clauses.length ? `WHERE ${clauses.join(' AND ')}` : '';
      const maxRows = Math.max(1, Math.min(Number(limit) || 100, 300));
      return db.prepare(`SELECT id, site_id AS siteID, category, action, summary, status, detail, created_at AS createdAt
        FROM operation_logs ${where} ORDER BY id DESC LIMIT ?`).all(...params, maxRows);
    },
    async withBackupSnapshot(consume) {
      const parent = dataDir || tmpdir();
      const volume = statfsSync(parent);
      const pages = db.prepare('PRAGMA page_count').get().page_count;
      const pageSize = db.prepare('PRAGMA page_size').get().page_size;
      if (volume.bavail * volume.bsize < pages * pageSize * 2) {
        throw new Error('Insufficient free space on the workspace backup volume.');
      }
      const work = mkdtempSync(join(parent, '.repopress-db-backup-'));
      try {
        const target = join(work, 'workbench-backup.db');
        const escaped = target.replace(/'/gu, "''");
        db.exec(`VACUUM INTO '${escaped}'`);
        const snapshot = new DatabaseSync(target);
        try {
          // Drop authorization records only from the snapshot and discard their old pages.
          snapshot.exec('PRAGMA journal_mode = DELETE; PRAGMA secure_delete = ON; DELETE FROM devices; DELETE FROM publish_plans; VACUUM;');
        } finally {
          snapshot.close();
        }
        return await consume(target);
      } finally {
        rmSync(work, { recursive: true, force: true });
      }
    },
    close() {
      if (closed) return;
      closed = true;
      db.close();
    }
  };
}
