import { randomUUID } from 'node:crypto';
import { historyKey } from './article-history.mjs';
import { WorkbenchError } from './errors.mjs';

const scopes = new Set(['all', 'siteDraft', 'article', 'ready', 'published', 'pushed', 'pendingChanges',
  'attention', 'checkFailed', 'localOnly', 'private', 'unsaved', 'pinned']);
const sorts = new Set(['updatedDesc', 'updatedAsc', 'dateDesc', 'dateAsc', 'titleAsc', 'titleDesc']);
const fields = new Set(['weekly', 'filters', 'commands', 'presets', 'plans']);
const record = value => value !== null && typeof value === 'object' && !Array.isArray(value);
const text = (value, max) => typeof value === 'string' && value.length <= max;
const invalid = () => new WorkbenchError(400, 'Invalid writing preferences.');
const conflict = () => new WorkbenchError(409, 'Writing preferences have changed. Refresh and try again.');
// The configured site ID survives container recreation. The recovery scope
// includes the host and inode, and only guards requests from the current client.
const key = store => 'writing-preferences:' + store.siteID;

function named(items, convert) {
  if (!Array.isArray(items) || items.length > 16) throw invalid();
  const names = new Set();
  return items.map(item => {
    if (!record(item) || !text(item.name, 40) || !item.name || item.name.trim() !== item.name ||
        /[\u0000-\u001f\u007f-\u009f]/u.test(item.name) || names.has(item.name.normalize())) throw invalid();
    names.add(item.name.normalize());
    return convert(item);
  });
}

function patchCollections(current, changes) {
  if (!record(changes) || !Object.keys(changes).length ||
      Object.keys(changes).some(field => !fields.has(field)) ||
      Buffer.byteLength(JSON.stringify(changes)) > 524288) throw invalid();
  if (Object.hasOwn(changes, 'weekly')) {
    if (!Number.isInteger(changes.weekly) || changes.weekly < 0 || changes.weekly > 1000000) throw invalid();
    current.weekly = changes.weekly;
  }
  if (Object.hasOwn(changes, 'filters')) {
    current.filters = named(changes.filters, ({ name, scope, sort, group, query }) => {
      if (!scopes.has(scope) || !sorts.has(sort) || !['none', 'folder', 'date'].includes(group) ||
          !text(query, 2048)) throw invalid();
      return { name, scope, sort, group, query };
    });
  }
  if (Object.hasOwn(changes, 'commands')) {
    const ids = changes.commands;
    if (!Array.isArray(ids) || ids.length > 24 || new Set(ids).size !== ids.length ||
        !ids.every(id => typeof id === 'string' && /^[a-zA-Z0-9_.:-]{1,100}$/.test(id))) throw invalid();
    current.commands = ids;
  }
  if (Object.hasOwn(changes, 'presets')) {
    current.presets = named(changes.presets, ({ name, instruction, example }) => {
      if (!text(instruction, 4000) || !instruction.trim() || !text(example, 2800)) throw invalid();
      return { name, instruction, example };
    });
  }
}

function validDay(day) {
  if (day === '') return true;
  if (typeof day !== 'string' || !/^\d{4}-\d{2}-\d{2}$/.test(day) || day.startsWith('0000')) return false;
  const date = new Date(day + 'T00:00:00Z');
  return Number.isFinite(date.valueOf()) && date.toISOString().slice(0, 10) === day;
}

function load(db, store) {
  const raw = db.getState(key(store));
  return raw ? JSON.parse(raw) : { revision: '0', weekly: 0, filters: [], commands: [], presets: [], plans: {} };
}

// One query for the whole list. Plans follow the same stable document IDs as
// revision history through slug edits, local-to-site moves and recycle/restore.
function project(db, store, rows, value) {
  const plans = Object.create(null);
  if (Object.keys(value.plans).length) {
    const visible = new Set(rows.filter(row => !row.isPrivate).map(row => row.id));
    const identities = db.db.prepare('SELECT locator, document_id FROM article_identities WHERE site_id = ?').all(store.siteID);
    for (const { locator, document_id } of identities) {
      if (visible.has(locator) && value.plans[document_id]) plans[locator] = value.plans[document_id];
    }
  }
  return { ...value, plans, unit: 'lines' };
}

export function writingListExtras(db, store, rows, payload) {
  const handoff = store.writingHandoff(rows);
  const extras = handoff ? { handoff } : {};
  if (payload.writingSync === true && db) extras.writingPreferences = project(db, store, rows, load(db, store));
  return extras;
}

export function writingPreferences(db, store, payload, caps) {
  if (payload.siteID !== store.siteID || payload.recoveryScope !== store.recoveryScope) {
    throw new WorkbenchError(412, 'The current workspace has changed.');
  }
  const includeLocal = Boolean(payload.includeLocal === true && caps.localDrafts);
  if (!Object.hasOwn(payload, 'changes')) {
    const value = load(db, store);
    if (payload.knownRevision === value.revision) return { unchanged: true };
    return project(db, store, store.list({ includeLocal }).drafts, value);
  }
  const rows = store.list({ includeLocal }).drafts;
  const visible = new Set(rows.filter(row => !row.isPrivate).map(row => row.id));
  db.db.exec('SAVEPOINT writing_preferences');
  try {
    const current = load(db, store);
    if (current.revision !== payload.revision) throw conflict();
    const { changes } = payload;
    patchCollections(current, changes);
    if (Object.hasOwn(changes, 'plans')) {
      if (!Array.isArray(changes.plans) || changes.plans.length > 128) throw invalid();
      const seen = new Set();
      for (const change of changes.plans) {
        if (!record(change) || !visible.has(change.id) || seen.has(change.id) ||
            !record(change.previous) || !record(change.value)) throw invalid();
        seen.add(change.id);
        const { series, date } = change.value;
        if (!text(series, 60) || series.trim() !== series || !validDay(date)) throw invalid();
        const id = historyKey(db.db, store.siteID, change.id, true);
        const old = current.plans[id] ?? { series: '', date: '' };
        if (old.series !== change.previous.series || old.date !== change.previous.date) throw conflict();
        if (!series && !date) delete current.plans[id];
        else current.plans[id] = { series, date };
      }
    }
    current.revision = randomUUID();
    db.setState(key(store), JSON.stringify(current));
    const result = project(db, store, rows, current);
    db.db.exec('RELEASE writing_preferences');
    return result;
  } catch (error) {
    db.db.exec('ROLLBACK TO writing_preferences; RELEASE writing_preferences');
    throw error;
  }
}
