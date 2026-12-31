import assert from 'node:assert/strict';
import { mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { openWorkbenchDatabase } from '../../Sources/RepoPressWorkbenchServer/database.mjs';
import { fileID, MarkdownStore, maximumMarkdownBytes } from '../../Sources/RepoPressWorkbenchServer/markdown-store.mjs';

async function articles(t) {
  const dir = await mkdtemp(join(tmpdir(), 'repopress-article-edits-'));
  const database = openWorkbenchDatabase(null);
  t.after(async () => {
    database.close();
    await rm(dir, { recursive: true });
  });
  const store = new MarkdownStore(dir, 'Site', { structured: true, database });
  const put = async (name, text) => {
    await writeFile(join(dir, name), text);
    return store.open(fileID(name));
  };
  return { store, put, read: name => readFile(join(dir, name), 'utf8'), db: database.db };
}

const yaml = '---\ntitle: Article\nslug: original\ndraft: true\nprivate: true\ncustom: gallery\naliases:\n  - /prior/\n---\n\nOriginal body.\n';
const toml = '+++\ntitle = "Article"\nslug = "original"\ndraft = true\nprivate = true\ncustom = "gallery"\naliases = ["/prior/"]\n+++\n\nOriginal body.\n';
const broken = '---\ntitle: Broken\ndraft: true\nprivate: true\nMissing closing delimiter.\n';

const wordCases = JSON.parse(await readFile(new URL('../Fixtures/markdown-whole-word.json', import.meta.url), 'utf8'));
for (const [index, example] of wordCases.entries()) {
  test('whole-word preview and confirmation match the Mac corpus #' + (index + 1), async t => {
    const { store, put } = await articles(t);
    const original = await put('word.md', example.text);
    const options = {
      query: example.query, replacement: example.replacement, wholeWord: true, regex: Boolean(example.regex),
      caseSensitive: example.caseSensitive ?? true, targets: [{ id: original.id, version: original.version }]
    };
    const preview = await store.replacePreview(options);
    assert.equal(preview.items[0]?.count ?? 0, example.count);
    assert.equal(store.open(original.id).body, example.text);
    const result = await store.replaceConfirm(options);
    assert.equal(result.updated, example.count ? 1 : 0);
    assert.equal(store.open(original.id).body, example.expected);
  });
}

for (const [format, original] of [['YAML', yaml], ['TOML', toml]]) {
  test('full restore repairs malformed ' + format + ' without losing metadata, BOM or line endings', async t => {
    const { store, put, read, db } = await articles(t);
    const disk = text => '\uFEFF' + text.replaceAll('\n', '\r\n');
    const first = await put('article.md', disk(original));
    const snapshot = store.createSnapshot(first).id;
    const damaged = original.replace(/\n(---|\+\+\+)\n\n/u, '\n').replace('Original', 'Damaged');
    const current = await put('article.md', disk(damaged));
    assert.equal(current.sourceOnly, true);
    const payload = { id: current.id, version: current.version, snapshot };
    assert.throws(() => store.restoreVersion({ ...payload, version: first.version }), { status: 409 });
    const restored = store.restoreVersion(payload);
    assert.equal(restored.siteDraft, true);
    assert.equal(restored.isPrivate, true);
    assert.equal(restored.sourceOnly, false);
    assert.equal(await read('article.md'), disk(original));
    assert.deepEqual(store.open(first.id).aliases, ['/prior/']);
    const backup = db.prepare("SELECT raw_markdown FROM article_snapshots WHERE reason='恢复前自动备份'").get();
    assert.equal(backup.raw_markdown, damaged);
  });
}

test('a malformed snapshot cannot become article body or be partially spliced into a valid file', async t => {
  const { store, put, read } = await articles(t);
  const snapshot = store.createSnapshot(await put('article.md', broken)).id;
  const current = await put('article.md', yaml);
  const payload = { ...current, snapshot };
  assert.throws(() => store.restoreVersion(payload), { status: 422 });
  assert.throws(() => store.partialRestoreVersion({ ...payload, bodyMode: 'all' }), { status: 422 });
  assert.equal(await read('article.md'), yaml);
  assert.equal(store.listVersions(current).versions.length, 1);
});

test('restore refuses unsafe metadata fallback and mismatched snapshot source before changing any file', async t => {
  const { store, put, read, db } = await articles(t);
  const snapshot = store.createSnapshot(await put('article.md', yaml)).id;
  const current = await put('article.md', broken);
  const payload = { ...current, snapshot };
  assert.throws(() => store.partialRestoreVersion({ ...payload, restoreFields: ['title'] }), { status: 422 });
  db.prepare('UPDATE article_snapshots SET raw_markdown = NULL WHERE id = ?').run(snapshot);
  assert.throws(() => store.restoreVersion(payload), { status: 422 });
  assert.equal(await read('article.md'), broken);
  const valid = await put('article.md', toml);
  db.prepare('UPDATE article_snapshots SET raw_markdown = ? WHERE id = ?').run(yaml.replace('private: true', 'private: false'), snapshot);
  assert.throws(() => store.restoreVersion({ ...valid, snapshot }), { status: 422 });
  assert.equal(await read('article.md'), toml);
  assert.equal(store.listVersions(valid).versions.length, 1);
});

test('full restore reinstates exact aliases and custom fields, selected restore only changes checked fields', async t => {
  const { store, put, read } = await articles(t);
  const original = await put('article.md', yaml);
  const snapshot = store.createSnapshot(original).id;
  const revised = yaml.replace('gallery', 'table').replace('/prior/', '/other/').replace('Original', 'Other');
  const changed = await put('article.md', revised);
  const diff = store.diffVersion({ ...changed, snapshot });
  assert.deepEqual(diff.fieldChanges.find(c => c.key === 'aliases')?.restored, ['/prior/']);
  const partial = store.partialRestoreVersion({ ...changed, snapshot, restoreFields: ['aliases'] });
  assert.deepEqual(partial.aliases, ['/prior/']);
  assert.match(await read('article.md'), /custom: table/u);
  assert.equal(partial.body, 'Other body.\n');
  store.restoreVersion({ ...partial, snapshot });
  assert.equal(await read('article.md'), yaml);
});

test('full restore rolls files, backups and history back on late activity failure', async t => {
  const { store, put, read, db } = await articles(t);
  const snapshot = store.createSnapshot(await put('article.md', yaml)).id;
  const current = await put('article.md', broken);
  db.exec("CREATE TEMP TRIGGER blocked BEFORE INSERT ON edit_activity BEGIN SELECT RAISE(ABORT, 'activity failed'); END");
  assert.throws(() => store.restoreVersion({ ...current, snapshot }), /activity failed/u);
  assert.equal(await read('article.md'), broken);
  assert.equal(store.listVersions(current).versions.length, 1);
});

const ref = '---\ntitle: Ref\n---\n\n[Read](/original/)\n';
function reviewed(store, article, slug, selected) {
  const impact = store.slugImpact({ id: article.id, slug });
  return { id: article.id, version: impact.version, slug, expected: impact.digest, confirmed: true,
    updateArticleIDs: selected ?? impact.impactedArticles.map(item => item.id) };
}

test('slug edits bind preview scope, target, destination and referring revisions before any write', async t => {
  const { store, put, read, db } = await articles(t);
  const article = await put('article.md', yaml);
  const source = await put('ref.md', ref);
  const plan = reviewed(store, article, 'new-address');
  const reject = update => assert.throws(() => store.applySlugChange({ ...plan, ...update }), { status: 409 });
  reject({ expected: undefined });
  reject({ version: undefined });
  reject({ slug: 'a-different-address' });
  reject({ updateArticleIDs: [source.id, fileID('missing.md')] });
  const later = ref + '[Added after preview](/original/)\n';
  await put('ref.md', later);
  reject({});
  assert.equal(await read('ref.md'), later);
  const again = reviewed(store, article, 'new-address');
  await put('new.md', ref);
  assert.throws(() => store.applySlugChange(again), { status: 409 });
  assert.equal(await read('article.md'), yaml);
  assert.equal(db.prepare('SELECT COUNT(*) AS n FROM article_snapshots').get().n, 0);
});

test('slug preflight measures serialized bytes including original CRLF, without changing any revisions', async t => {
  const { store, put, read } = await articles(t);
  const article = await put('article.md', yaml);
  const large = ref.replaceAll('\n', '\r\n').padEnd(maximumMarkdownBytes - 1, 'x');
  const source = await put('ref.md', large);
  const plan = reviewed(store, article, 'original-xx');
  assert.throws(() => store.applySlugChange(plan), { status: 413 });
  assert.equal(store.open(article.id).version, article.version);
  assert.equal(store.open(source.id).version, source.version);
  assert.equal(await read('article.md'), yaml);
  assert.equal(await read('ref.md'), large);
  assert.equal(store.listVersions(article).versions.length, 0);
});

test('a slug edit compensates all earlier writes if a later reference cannot be saved', async t => {
  const { store, put, read, db } = await articles(t);
  const article = await put('article.md', yaml);
  await put('first.md', ref);
  await put('second.md', ref);
  const plan = reviewed(store, article, 'redirect');
  db.exec("CREATE TEMP TRIGGER failed BEFORE INSERT ON edit_activity WHEN (SELECT COUNT(*) FROM edit_activity) = 1 BEGIN SELECT RAISE(ABORT, 'late failure'); END");
  assert.throws(() => store.applySlugChange(plan), /late failure/u);
  assert.equal(await read('article.md'), yaml);
  assert.equal(await read('first.md'), ref);
  assert.equal(await read('second.md'), ref);
  assert.equal(db.prepare('SELECT COUNT(*) AS n FROM article_snapshots').get().n, 0);
  assert.equal(db.prepare('SELECT COUNT(*) AS n FROM edit_activity').get().n, 0);
});

test('slug edits reject source-only targets and selected raw references, and protect unselected documents', async t => {
  const { store, put, read } = await articles(t);
  const article = await put('article.md', broken);
  assert.throws(() => store.slugImpact({ id: article.id, slug: 'new' }), { status: 422 });
  const valid = await put('article.md', yaml);
  const raw = broken + '[Read](/original/)\n';
  await put('raw.md', raw);
  const source = await put('ref.md', ref + '[[original#section|label]]\n');
  assert.throws(() => store.applySlugChange(reviewed(store, valid, 'new')), { status: 422 });
  assert.equal(await read('article.md'), yaml);
  const result = store.applySlugChange(reviewed(store, valid, 'new', [source.id]));
  assert.deepEqual(result.article.aliases, ['/prior/', '/original/']);
  assert.equal(result.article.route, '/new');
  assert.deepEqual(result.updatedReferences.map(item => item.replacements), [2]);
  assert.equal(await read('ref.md'), ref.replace('/original/', '/new/') + '[[new#section|label]]\n');
  assert.equal(await read('raw.md'), raw);
  const before = store.listVersions(valid).versions[0];
  const restored = store.restoreVersion({ ...result.article, snapshot: before.id });
  assert.equal(restored.route, '/original');
  assert.deepEqual(restored.aliases, ['/prior/']);
});
