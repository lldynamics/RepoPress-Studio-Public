'use strict';

(() => {
  function connect(ctx) {
    const { $, ui, perform, api, notice, state, document } = ctx;
    const list = $('version-list'), diff = $('version-diff'), restoreButton = $('restore-version');
    let owner = null, comparison = null, partialButton = null;

    // Reopening even the same id and version starts a different editor lifetime.
    function capture() {
      const paired = ctx.capturePairing();
      const { article, site, articleSite, token, localDraft } = state();
      if (!paired() || !article || !token || articleSite !== site) return null;
      const { id, version } = article;
      const sameDocument = () => {
        const now = state();
        return paired() && token === now.token && site === now.site && site === now.articleSite &&
          article === now.article && id === now.article.id && localDraft === now.localDraft;
      };
      return { payload: { id, version, localDraft }, sameDocument,
        current: () => sameDocument() && version === article.version };
    }

    // Stale failures must not put an old document's error in the new editor.
    async function request(path, payload, current) {
      try {
        const response = await api(path, payload);
        if (current()) return response;
      } catch (error) {
        if (current()) throw error;
      }
    }

    function clearPreview() {
      comparison = partialButton = null;
      delete diff.dataset.snapshot;
      diff.textContent = '';
      $('version-partial-box')?.remove();
      restoreButton.disabled = true;
    }

    function clearList() {
      owner = null;
      clearPreview();
      list.replaceChildren();
      list.hidden = restoreButton.hidden = true;
    }

    function reset() {
      clearList();
      $('version-panel').open = false;
    }

    function ready(view) {
      return Boolean(view && view.restorable !== false && comparison === view &&
        view.current() && diff.dataset.snapshot === view.snapshot);
    }

    function update(blocked, dirty) {
      const { article, conflict } = state();
      if (owner && !owner.current()) reset();
      const unavailable = blocked || !article;
      list.disabled = $('load-versions').disabled = unavailable;
      $('create-version').disabled = unavailable || dirty;
      restoreButton.disabled = unavailable || dirty || Boolean(conflict) || !ready(comparison);
      if (partialButton) partialButton.disabled = restoreButton.disabled;
    }

    async function create() {
      const target = capture();
      if (!target || state().composing || ctx.changed()) return;
      await request('snapshot', target.payload, target.current);
      if (target.current()) notice(ui("已保存版本快照。"));
    }

    async function load() {
      clearList();
      const target = owner = capture();
      if (!target) return;
      const current = () => owner === target && target.current();
      const result = await request('versions', target.payload, current);
      if (!current()) return;
      const options = result.versions.map(version => {
        const option = document.createElement('option');
        option.value = version.id;
        option.textContent = new Date(version.at).toLocaleString(document.documentElement.lang) + ' · ' + version.reason;
        return option;
      });
      list.replaceChildren(...options);
      if (!options.length) {
        diff.textContent = ui("这篇文章还没有历史版本。");
        return;
      }
      list.hidden = restoreButton.hidden = false;
      await compare();
    }

    async function compare() {
      clearPreview();
      const target = owner, snapshot = list.value;
      if (!target?.current() || !snapshot) return;
      // Object identity also disambiguates a quick A → B → A selection.
      const view = comparison = { target, snapshot, current: () =>
        comparison === view && owner === target && target.current() && list.value === snapshot };
      const result = await request('version-diff', { ...target.payload, snapshot }, view.current);
      if (!view.current()) return;
      diff.textContent = ctx.restorePreview(result, ui);
      view.restorable = result.restorable;
      if (view.restorable === false) {
        diff.textContent = ui("此快照无法安全恢复，仅供对比。") + '\n' + diff.textContent;
      } else if (ctx.allowPartial && result.partial !== false) renderPartial(result, view);
      diff.dataset.snapshot = snapshot;
    }

    function canRestore(view) {
      return ready(view) && !state().composing && !state().conflict && !ctx.changed();
    }

    async function restore(view, selection) {
      if (!canRestore(view)) return;
      const message = selection ? ui("仅恢复所选的字段与正文段落？当前版本将先保存为快照。")
        : ui("恢复所选版本？当前内容将先保存为快照。");
      if (!ctx.confirm(message) || !canRestore(view)) return;
      const { target, snapshot } = view;
      const before = ctx.snapshot(), revision = state().revision;
      const result = await request(selection ? 'version-partial-restore' : 'version-restore',
        { ...target.payload, snapshot, ...selection }, target.sameDocument);
      if (!target.sameDocument()) return;
      ctx.queueDraftRefresh();
      const now = state();
      if (now.composing || now.conflict || now.revision !== revision ||
          now.article.version !== before.version || !ctx.editorStillMatches(before)) {
        ctx.preserveEdits();
        notice(ui("版本已恢复，刚输入的内容已保留。请对比后再保存。"));
        return;
      }
      if (!ready(view)) return;
      ctx.showArticle(ctx.validateDoc(result, before.id), null);
      notice(selection ? ui("已按所选项完成局部恢复。") : ui("已恢复所选版本。"));
    }

    function renderPartial(result, view) {
      const fields = Array.isArray(result.fieldChanges) ? result.fieldChanges :
        (result.changes ?? []).filter(change => change.key);
      const hunks = Array.isArray(result.hunks) ? result.hunks : [];
      if (!fields.length && !hunks.length) return;
      const box = document.createElement('div');
      box.id = box.className = 'version-partial-box';
      const details = document.createElement('details');
      details.className = 'version-partial-details';
      const summary = document.createElement('summary');
      summary.textContent = ui("局部恢复（按字段或正文段落选择）");
      const choices = document.createElement('div');
      choices.className = 'version-partial-list';
      function checkbox(text) {
        const label = document.createElement('label');
        label.className = 'inline-check version-partial-item';
        const input = document.createElement('input');
        input.type = 'checkbox';
        label.append(input, document.createTextNode(' ' + text));
        choices.append(label);
        return input;
      }
      const fieldChecks = fields.map(field => {
        const input = checkbox(ui("元数据：") + ui(field.label));
        input.dataset.fieldKey = field.key;
        return input;
      });
      const hunkChecks = hunks.map(hunk => {
        const text = (hunk.restoredLines[0] || hunk.currentLines[0] || '').slice(0, 48);
        const input = checkbox(ui("正文变更 #") + (hunk.index + 1) + ' (L' + (hunk.currentStart + 1) + ')：' + text);
        input.dataset.hunkIndex = String(hunk.index);
        return input;
      });
      const apply = partialButton = document.createElement('button');
      apply.type = 'button';
      apply.textContent = ui("仅恢复所选项");
      apply.onclick = () => perform(async () => {
        if (!canRestore(view)) return;
        const restoreFields = fields.filter((_, i) => fieldChecks[i].checked).map(field => field.key);
        const bodyHunkIndices = hunks.filter((_, i) => hunkChecks[i].checked).map(hunk => hunk.index);
        if (!restoreFields.length && !bodyHunkIndices.length) {
          notice(ui("请至少勾选一项要恢复的字段或正文变更。"));
          return;
        }
        // NAS caps its diff at 64 hunks. Never expand a capped selection to hidden changes.
        const all = hunks.length < 64 && bodyHunkIndices.length === hunks.length;
        const bodyMode = bodyHunkIndices.length ? (all ? 'all' : 'selected') : 'none';
        await restore(view, { restoreFields, bodyMode, bodyHunkIndices });
      }, ui("正在局部恢复…"));
      details.append(summary, choices, apply);
      box.append(details);
      diff.after(box);
    }

    // A redirect preview and its confirmation belong to one editor lifetime.
    // Keep the original document version even when another save finishes later.
    function beginSlugReview(routes) {
      const target = capture();
      if (!target || target.payload.localDraft || state().article.sourceOnly) return null;
      const { id, version } = target.payload;
      const before = ctx.snapshot(), revision = state().revision;
      const clean = () => target.current() && !state().conflict && !state().composing &&
        revision === state().revision && !ctx.changed() && ctx.editorStillMatches(before);
      if (!clean()) return null;
      let generation = 0, reviewed;
      function invalidate() { generation++; reviewed = undefined; }
      const stale = () => notice(ui("文章已变化，请返回重新预览。"));
      async function preview(slug) {
        invalidate();
        if (!clean()) { stale(); return; }
        const sequence = generation;
        const current = () => sequence === generation && target.current();
        const result = await request(routes.preview, { id, slug }, current);
        if (!current()) return;
        if (!clean() || result?.id !== id || result.version !== version || result.newSlug !== slug || !result.digest) {
          stale();
          return;
        }
        reviewed = result;
        return result;
      }
      async function apply(impact, slug, addAlias, updateArticleIDs) {
        if (!reviewed || impact !== reviewed || slug !== reviewed.newSlug || !clean()) {
          stale();
          return;
        }
        const expected = reviewed.digest;
        invalidate();
        const result = await request(routes.apply,
          { id, version, slug, addAlias, updateArticleIDs, expected, confirmed: true }, target.sameDocument);
        if (!target.sameDocument()) return;
        ctx.queueDraftRefresh();
        if (!clean()) {
          ctx.preserveEdits();
          notice(ui("网址已更改，刚输入的内容已保留。请对比后再保存。"));
          return;
        }
        ctx.showArticle(ctx.validateDoc(result.article, id), null);
        return result;
      }
      return { invalidate, preview, apply };
    }

    $('create-version').addEventListener('click', () => perform(create, ui("正在保存版本…")));
    $('load-versions').addEventListener('click', () => perform(load, ui("正在读取版本…")));
    list.addEventListener('change', () => perform(compare, ui("正在对比版本…")));
    restoreButton.onclick = () => perform(() => restore(comparison));
    return { reset, update, beginSlugReview };
  }

  const exported = { connect };
  if (typeof module !== 'undefined') module.exports = exported;
  if (typeof window !== 'undefined') window.RepoPressVersions = exported;
})();
