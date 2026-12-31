import assert from 'node:assert/strict';
import test from 'node:test';
import { openWorkbenchDatabase } from '../../Sources/RepoPressWorkbenchServer/database.mjs';
import { LibraryStore } from '../../Sources/RepoPressWorkbenchServer/library-store.mjs';
import { ReadingStore } from '../../Sources/RepoPressWorkbenchServer/reading-store.mjs';

const ids = page => page.items.map(item => item.id);

test('related search keeps scoped Chinese substrings when other folders gain exact hits', t => {
  const database = openWorkbenchDatabase(null);
  t.after(() => database.close());
  const library = new LibraryStore({ database });
  const folder = library.createFolder({ name: '文章' }).folder.id;
  const options = { mode: 'related', scope: folder, query: '编辑器' };
  // Keep the term outside the generated 200-character metadata summary.
  const partial = library.createNote({ title: '入门', body: '背景'.repeat(110) + '今天介绍编辑器的用法。', folderID: folder });
  assert.deepEqual(ids(library.list(options)), [partial.id]);
  const external = library.createNote({ title: '编辑器', body: '编辑器' });
  assert.deepEqual(ids(library.list(options)), [partial.id]);
  const exact = library.createNote({ title: '编辑器', body: '编辑器', folderID: folder });
  const page = library.list(options);
  assert.deepEqual(ids(page), [exact.id, partial.id]);
  assert.ok(page.items[1].snippet.includes('编辑器'));
  assert.ok(page.items[1].signals.includes('fullText'));
  assert.deepEqual(ids(library.list({ ...options, offset: 1 })), [partial.id]);
  assert.deepEqual(ids(library.list({ ...options, mode: 'metadata' })), [exact.id]);
  const ranked = library.rankedFullTextIDs('编辑器', -1);
  assert.deepEqual(new Set(ranked), new Set([external.id, exact.id, partial.id]));
  assert.equal(ranked.length, 3);
  assert.equal(ranked.at(-1), partial.id);
  assert.deepEqual(ids(library.list(options, ranked)), [exact.id, partial.id]);
  assert.deepEqual(ids(library.list({ ...options, query: '"编辑器"' })), [exact.id, partial.id]);
  assert.deepEqual(ids(library.list({ ...options, query: '编辑器 入门' })), [partial.id]);
  assert.deepEqual(ids(library.list({ ...options, query: '编辑器 不存在' })), []);
  library.setNoteArchived({ id: exact.id });
  assert.deepEqual(ids(library.list(options)), [partial.id]);
  assert.deepEqual(ids(library.list({ ...options, scope: 'archived' })), [exact.id]);
  assert.equal(library.rankedFullTextIDs('编辑器', -1).includes(exact.id), false);
});

test('related search merges exact and substring pages once, without treating literal wildcards as matches', t => {
  const database = openWorkbenchDatabase(null);
  t.after(() => database.close());
  const library = new LibraryStore({ database });
  const input = { query: '资料', mode: 'related' };
  for (let index = 0; index < 35; index++) {
    library.insertItem({ id: String(index), kind: 'note', title: '笔记', body: '这份资料很适合学习' });
  }
  library.insertItem({ id: 'exact', kind: 'note', title: '资料', body: '资料' });
  const first = library.list(input);
  const last = library.list({ ...input, offset: first.pageSize });
  assert.equal(first.more, true);
  assert.equal(last.more, false);
  assert.equal(ids(first)[0], 'exact');
  const all = [...ids(first), ...ids(last)];
  assert.equal(all.length, 36);
  assert.equal(new Set(all).size, 36);
  assert.deepEqual(ids(library.list(input)), ids(first));
  library.insertItem({ id: 'literal', kind: 'note', title: '进度', body: '已完成 50%_内容' });
  assert.deepEqual(ids(library.list({ ...input, query: '%_' })), ['literal']);
});

function readingFixture(t) {
  const database = openWorkbenchDatabase(null);
  t.after(() => database.close());
  const reading = new ReadingStore({ database });
  const db = database.db;
  const date = '2026-01-01T12:00:00Z';
  for (const id of ['books', 'other']) {
    db.prepare('INSERT INTO reading_feeds(id,url,title,folder,created_at) VALUES (?,?,?,?,?)')
      .run(id, 'https://example.invalid/' + id, id, id, date);
  }
  const insert = db.prepare('INSERT INTO reading_entries(id,feed_id,guid,title,author,tags_json,body,published_at,read,version,created_at,updated_at) VALUES (?,?,?,?,?,?,?,?,0,?,?,?)');
  const put = (id, body, feed = 'books', author = 'Lin', tag = 'writing') => {
    const tags = JSON.stringify([tag]);
    insert.run(id, feed, id, '笔记', author, tags, body, date, '1', date, date);
    reading.syncFTS({ id, title: '笔记', author, tags_json: tags, body });
  };
  return { reading, db, put };
}

test('RSS Chinese matches retain scope, facets, unread count and mark-all targets after exact hits appear', t => {
  const { reading, db, put } = readingFixture(t);
  const input = { scope: 'folder:books', query: '编辑器', includeUnreadCount: true };
  put('compound', '支持多种编辑器的应用。');
  assert.deepEqual(ids(reading.list(input)), ['compound']);
  put('outside', '编辑器', 'other', 'Other', 'elsewhere');
  assert.deepEqual(ids(reading.list(input)), ['compound']);
  put('exact', '编辑器', 'books', 'Zhang', 'testing');
  put('unrelated', '别的内容', 'books', 'Chen', 'unrelated');
  const page = reading.list(input);
  assert.deepEqual(ids(page), ['exact', 'compound']);
  assert.deepEqual(page.authors.sort(), ['Lin', 'Zhang']);
  assert.deepEqual(page.tags.sort(), ['testing', 'writing']);
  assert.equal(page.filteredUnreadCount, 2);
  assert.deepEqual(ids(reading.list({ ...input, author: 'Lin', tag: 'writing' })), ['compound']);
  assert.deepEqual(ids(reading.list({ ...input, offset: 1 })), ['compound']);
  assert.equal(reading.markAllRead({ ...input, author: 'Lin' }).marked, 1);
  assert.equal(reading.list(input).filteredUnreadCount, 1);
  assert.equal(reading.markAllRead(input).marked, 1);
  assert.equal(reading.markAllRead(input).marked, 0);
  assert.deepEqual(db.prepare('SELECT id FROM reading_entries WHERE read = 0 ORDER BY id').all().map(r => r.id), ['outside', 'unrelated']);
});

test('RSS substring search handles quoted Chinese, excludes unwanted articles and preserves Boolean operators', t => {
  const { reading, put } = readingFixture(t);
  put('first', '改进中文编辑器体验 Rust');
  put('second', '改进中文编辑器体验 Sponsored');
  put('third', '中文编辑器 Rust');
  put('fourth', '排版工具');
  put('fifth', '更新编辑器说明 广告内容');
  const find = query => ids(reading.list({ query, scope: 'books' })).sort();
  assert.deepEqual(find('"中文编辑器" -Sponsored'), ['first', 'third']);
  assert.deepEqual(find('中文编辑器 AND Rust'), ['first', 'third']);
  assert.deepEqual(find('中文编辑器 OR 排版工具'), ['first', 'fourth', 'second', 'third']);
  assert.deepEqual(find('Rust -Sponsored'), ['first', 'third']);
  assert.deepEqual(find('编辑器 -广告'), ['first', 'second', 'third']);
  assert.deepEqual(find('%_'), []);
});
