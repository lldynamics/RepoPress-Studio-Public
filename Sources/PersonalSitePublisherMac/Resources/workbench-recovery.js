'use strict';

(() => {
  const maximumBodyBytes = 1024 * 1024;
  const conflictMarker = /^<{7,}(?:\s|$)/m;
  const COPY_FIELDS = [
    ['title', '标题'], ['summary', '摘要'], ['slug', '网址别名'], ['date', '日期'],
    ['tags', '标签'], ['categories', '分类'], ['authors', '作者'], ['coverAttachmentID', '封面'],
    ['siteDraft', '网站草稿'], ['isPrivate', '私密文章']
  ];

  // Use only lines unique in both versions as anchors. Keep ambiguous gaps
  // together instead of pairing repeated lines or guessing how a move maps.
  function lineEdits(base, draft) {
    function positions(lines) {
      const map = new Map();
      lines.forEach((line, i) => {
        if (line.trim()) map.set(line, map.has(line) ? -1 : i);
      });
      return map;
    }
    const before = positions(base), after = positions(draft);
    const edits = [];
    let a = 0, b = 0, ambiguous = false;
    function gap(end, next) {
      let i = a, j = b;
      a = end + 1;
      b = next + 1;
      while (i < end && j < next && base[i] === draft[j]) { i++; j++; }
      while (i < end && j < next && base[end - 1] === draft[next - 1]) { end--; next--; }
      if (i === end && j === next) return;
      // A change to one of several identical lines may align with a different
      // copy on the other device. Never silently choose which one was edited.
      for (let k = i; k < end; k++) {
        if (before.get(base[k]) === -1 && after.has(base[k])) ambiguous = true;
      }
      for (let k = j; k < next; k++) {
        if (after.get(draft[k]) === -1 && before.has(draft[k])) ambiguous = true;
      }
      // A blank line alone is not a unique anchor. When line counts agree,
      // matching paragraph breaks can still separate two independent edits.
      if (end - i === next - j) {
        for (let k = i; k < end; k++) {
          const other = j + k - i;
          if (base[k].trim() || base[k] !== draft[other]) continue;
          if (k > i) edits.push({ start: i, end: k, lines: draft.slice(j, other) });
          i = k + 1;
          j = other + 1;
        }
      }
      if (i < end || j < next) edits.push({ start: i, end, lines: draft.slice(j, next) });
    }
    for (const [line, i] of before) {
      const j = after.get(line);
      if (i < 0 || j === undefined || j < 0) continue;
      if (j < b) return null;
      gap(i, j);
    }
    gap(base.length, draft.length);
    return ambiguous ? null : edits;
  }

  function planBody(original, local, remote, conflicts) {
    const [base, mine, latest] = [original, local, remote].map(s => s.replace(/\r\n?/g, '\n'));
    if (mine === latest || latest === base) return () => mine;
    if (mine === base) return () => latest;
    // Bound work on the UI thread. No quadratic line matrix or partial result.
    const versions = [base, mine, latest];
    if (versions.some(text => text.length > maximumBodyBytes || conflictMarker.test(text))) return null;
    // Deleting the entire article leaves zero lines. Treating it as a single
    // blank line would prepend a stray newline to an independent append.
    const [lines, left, right] = versions.map(text => text ? text.split('\n', 20001) : []);
    if ([lines, left, right].some(rows => rows.length > 20000)) return null;
    const a = lineEdits(lines, left), b = lineEdits(lines, right);
    if (!a || !b) return null;
    // Each cluster uses coordinates from the common version. If a deletion
    // spans multiple edits on the other side, present the whole span once.
    const edits = [...a.map(e => ({...e, side:'mine'})), ...b.map(e => ({...e, side:'latest'}))]
      .sort((x, y) => x.start - y.start);
    const pieces = [];
    let cursor = 0;
    for (let i = 0; i < edits.length;) {
      const { start } = edits[i];
      let end = edits[i].end;
      const first = i++;
      while (i < edits.length && (edits[i].start === start || edits[i].start < end)) {
        end = Math.max(end, edits[i++].end);
      }
      pieces.push(lines.slice(cursor, start));
      cursor = end;
      if (i === first + 1) {
        pieces.push(edits[first].lines);
        continue;
      }
      function variant(side) {
        const result = [];
        let at = start;
        for (let j = first; j < i; j++) {
          const edit = edits[j];
          if (edit.side !== side) continue;
          result.push(...lines.slice(at, edit.start), ...edit.lines);
          at = edit.end;
        }
        return result.concat(lines.slice(at, end));
      }
      const here = variant('mine'), there = variant('latest');
      if (here.length === there.length && here.every((line, index) => line === there[index])) {
        pieces.push(here);
      } else {
        pieces.push(conflicts.length);
        conflicts.push({key:'body', start, end, base:lines.slice(start, end), mine:here, latest:there});
      }
    }
    pieces.push(lines.slice(cursor));
    return choices => pieces.flatMap(piece => {
      if (typeof piece !== 'number') return piece;
      const choice = choices[piece];
      if (typeof choice === 'string') return conflicts[piece][choice];
      // Empty input removes the range, without introducing a blank line.
      return choice.text === '' ? [] : [choice.text];
    }).join('\n');
  }

  // Only the server version actually opened in this tab can be the common
  // ancestor. An old checkpoint alone has insufficient information to merge.
  function planArticleMerge(base, mine, latest) {
    if (!base?.id || !base.version || !latest?.version || base.version === latest.version ||
        mine?.version !== base.version || base.id !== mine.id || latest.id !== base.id ||
        Boolean(base.sourceOnly) !== Boolean(latest.sourceOnly) ||
        Boolean(base.isLocalDraft ?? base.localDraft) !== Boolean(latest.isLocalDraft ?? latest.localDraft) ||
        ![base, mine, latest].every(doc => typeof doc.body === 'string')) return null;
    const conflicts = [];
    const bodyFor = planBody(base.body, mine.body, latest.body, conflicts);
    if (!bodyFor) return null;
    const fields = { id: latest.id, version: latest.version };
    const fieldStart = conflicts.length;
    for (const [key, label] of COPY_FIELDS) {
      if (mine[key] === undefined) continue;
      const empty = Array.isArray(mine[key]) ? [] : typeof mine[key] === 'boolean' ? false : '';
      const initial = base[key] ?? empty, current = latest[key] ?? empty;
      const changedHere = JSON.stringify(mine[key]) !== JSON.stringify(initial);
      if (changedHere && JSON.stringify(current) !== JSON.stringify(initial) &&
          JSON.stringify(current) !== JSON.stringify(mine[key])) {
        conflicts.push({key, label, base:initial, mine:mine[key], latest:current});
      } else {
        fields[key] = changedHere ? mine[key] : current;
      }
    }
    function preview(choices = []) {
      if (!Array.isArray(choices)) return null;
      const normalized = choices.slice();
      let customLength = 0;
      for (const [i, conflict] of conflicts.entries()) {
        const choice = choices[i];
        if (choice === 'mine' || choice === 'latest') continue;
        if (conflict.key !== 'body' || typeof choice?.text !== 'string') return null;
        const text = choice.text.replace(/\r\n?/g, '\n');
        if (conflictMarker.test(text)) return null;
        normalized[i] = {text};
        customLength += text.length;
        if (customLength > maximumBodyBytes) return { tooLarge:true };
      }
      const result = { ...fields, body:bodyFor(normalized) };
      for (let i = fieldStart; i < conflicts.length; i++) {
        const conflict = conflicts[i];
        result[conflict.key] = conflict[choices[i]];
      }
      if (new TextEncoder().encode(result.body).length > maximumBodyBytes) return { tooLarge:true };
      if (result.coverAttachmentID && result.coverAttachmentID !== latest.coverAttachmentID &&
          !latest.attachments?.some(item => item.id === result.coverAttachmentID)) return null;
      return { article:result };
    }
    return { conflicts, preview, resolve:choices => preview(choices)?.article ?? null };
  }

  function combineArticleEdits(base, mine, latest, choices) {
    return planArticleMerge(base, mine, latest)?.resolve(choices) ?? null;
  }

  function collectOfflineCandidates({ copy, records, id, site, serverDoc, stashDiffersFromServer }) {
    const candidates = new Map();
    for (const record of [...(copy ? [copy] : []), ...(Array.isArray(records) ? records : [])]) {
      const body = record.bodyMarkdown ?? record.body;
      if (typeof body !== 'string' || (record.siteId && record.siteId !== site) ||
          !stashDiffersFromServer(record, serverDoc)) {
        continue;
      }
      const checkpoint = record.checkpoint ?? { key: record.draftId || id, savedAt: record.savedAt };
      if (!candidates.has(checkpoint.key)) {
        candidates.set(checkpoint.key, { ...record, body, checkpoint });
      }
    }
    return candidates;
  }

  function shouldResumeOwnTab({ hasOpenArticle, forceReview, copy, candidates, ownKey }) {
    return Boolean(
      hasOpenArticle && !forceReview && !copy?.reviewBeforeSave &&
      copy?.checkpoint?.key === ownKey && candidates.size === 1 && candidates.has(copy.checkpoint.key)
    );
  }

  function sortRecoveryOptions(candidates) {
    return [...candidates.values()].sort(
      (a, b) => (b.checkpoint?.savedAt || 0) - (a.checkpoint?.savedAt || 0)
    );
  }

  function shouldRotateWriterID({ candidates, ownKey, chosenCopy }) {
    return Boolean(candidates.has(ownKey) && chosenCopy?.checkpoint?.key !== ownKey);
  }

  function connect(ctx) {
    const { $, UI, Core, ui, stashStore } = ctx;
    const copyDialog = $('copy-dialog');
    const mergeDialog = $('merge-dialog');

    function conflictText(conflict, side) {
      const value = conflict[side];
      if (conflict.key === 'body') {
        if (!value.length) return side === 'base' ? ui('此处原本没有文字') : ui('删除此段');
        return value.join('\n') || ui('空行');
      }
      if (typeof value === 'boolean') return value ? ui('是') : ui('否');
      return (Array.isArray(value) ? value.join(' · ') : value) || ui('未填写');
    }

    function previewMerge(base, copy, latest) {
      if (mergeDialog.open) return Promise.resolve(null);
      const plan = planArticleMerge(base, copy, latest);
      const conflicts = plan?.conflicts ?? [];
      const choices = Array(conflicts.length).fill(null);
      const drafts = new Map();
      const editor = $('merge-custom-text');
      let merged = null, index = 0, remaining = conflicts.length;
      let pendingPreview;
      function clearResult() {
        clearTimeout(pendingPreview);
        merged = null;
        $('merge-apply').hidden = $('merge-columns').hidden = true;
        $('merge-remote').replaceChildren();
        $('merge-result').replaceChildren();
      }
      function refreshResult() {
        clearResult();
        const preview = !remaining && plan ? plan.preview(choices) : null;
        merged = preview?.article ?? null;
        $('merge-apply').hidden = $('merge-columns').hidden = !merged;
        if (remaining) {
          $('merge-summary').textContent = ui('还有 {count} 处需要选择。其他修改已自动合并。')
            .replace('{count}', remaining);
        } else if (merged) {
          $('merge-summary').textContent = conflicts.length
            ? ui('已完成选择。请核对合并结果，载入后仍需手动保存。')
            : ui('已合并不同位置的修改。请核对差异，载入后仍需手动保存。');
          UI.renderCopyComparison($('merge-remote'), $('merge-result'), latest, merged,
            COPY_FIELDS, ui, Core.diffLineWindow);
        } else if (preview?.tooLarge) {
          $('merge-summary').textContent = ui('正文超过 1 MiB，请缩短后重试。');
        } else {
          $('merge-summary').textContent =
            ui('无法安全合并这两个版本。请返回对照原文，手动整理有分歧的内容。');
        }
      }
      function displayEditor() {
        const manual = conflicts[index].key === 'body' && typeof choices[index]?.text === 'string';
        $('merge-manual').hidden = conflicts[index].key !== 'body';
        $('merge-custom').checked = manual;
        editor.hidden = !manual;
        editor.value = manual ? choices[index].text : '';
      }
      function choose(choice) {
        if (!choices[index]) remaining--;
        choices[index] = choice;
        displayEditor();
        refreshResult();
      }
      function edited(event) {
        if (!mergeDialog.open || editor.hidden) return;
        choices[index] = {text:editor.value};
        drafts.set(index, choices[index]);
        // Never apply a previously rendered preview while typing or composing.
        // Rebuild the full comparison only once the current edit settles.
        clearResult();
        if (remaining) return;
        $('merge-summary').textContent = ui('正在更新合并预览…');
        if (!event.isComposing) pendingPreview = setTimeout(refreshResult, 120);
      }
      function showConflict(at) {
        if (merged === null && !remaining) refreshResult();
        index = at;
        const conflict = conflicts[index];
        const label = conflict.key === 'body'
          ? ui('正文第 {line} 行').replace('{line}', conflict.start + 1)
          : ui(conflict.label);
        $('merge-location').textContent = (index + 1) + ' / ' + conflicts.length + ' · ' + label;
        $('merge-prev').disabled = index === 0;
        $('merge-next').disabled = index === conflicts.length - 1;
        $('merge-original').open = false;
        for (const side of ['base', 'mine', 'latest']) {
          const panel = $('merge-' + side + '-text');
          panel.textContent = conflictText(conflict, side);
          panel.scrollTop = 0;
          if (side !== 'base') $('merge-' + side).checked = choices[index] === side;
        }
        displayEditor();
      }
      $('merge-choice').hidden = !conflicts.length;
      if (conflicts.length) {
        $('merge-navigation').hidden = conflicts.length === 1;
        $('merge-prev').onclick = () => showConflict(index - 1);
        $('merge-next').onclick = () => showConflict(index + 1);
        for (const side of ['mine', 'latest']) {
          $('merge-' + side).onchange = () => choose(side);
        }
        $('merge-custom').onchange = () => {
          if (conflicts[index].key !== 'body') return;
          const side = choices[index] === 'latest' ? 'latest' : 'mine';
          choose(drafts.get(index) ?? {text:conflicts[index][side].join('\n')});
          editor.focus();
        };
        editor.oninput = editor.oncompositionend = edited;
        showConflict(0);
      }
      refreshResult();
      mergeDialog.returnValue = '';
      mergeDialog.showModal();
      mergeDialog.scrollTop = 0;
      return new Promise(resolve => mergeDialog.addEventListener('close', () => {
        clearTimeout(pendingPreview);
        drafts.clear();
        editor.oninput = editor.oncompositionend = null;
        editor.value = '';
        editor.hidden = $('merge-manual').hidden = true;
        $('merge-custom').onchange = null;
        $('merge-custom').checked = false;
        $('merge-prev').onclick = $('merge-next').onclick = null;
        $('merge-mine').onchange = $('merge-latest').onchange = null;
        for (const panel of mergeDialog.querySelectorAll('pre')) panel.replaceChildren();
        $('merge-location').textContent = '';
        resolve(mergeDialog.returnValue === 'apply' ? merged : null);
      }, { once: true }));
    }

    mergeDialog.addEventListener('keydown', event => {
      // Keep writing shortcuts in the underlying editor out of this dialog.
      event.stopPropagation();
      if ((event.ctrlKey || event.metaKey) && event.key.toLowerCase() === 's') event.preventDefault();
    });
    $('merge-apply').onclick = () => {
      if (!$('merge-apply').hidden) mergeDialog.close('apply');
    };
    $('merge-cancel').onclick = () => mergeDialog.close();

    function renderCopyComparison(mac, copy) {
      UI.renderCopyComparison($('copy-mac'), $('copy-local'), mac, copy, COPY_FIELDS, ui, Core.diffLineWindow);
      $('copy-merge').hidden = !ctx.mergeBaseFor(copy, mac);
    }

    function chooseOfflineCopy(mac, copies) {
      const list = $('copy-list');
      list.replaceChildren(...copies.map((copy, index) => {
        const at = copy.checkpoint?.savedAt;
        const time = at ? new Date(at).toLocaleString(document.documentElement.lang) : ui('时间未知');
        return new Option((index + 1) + ' · ' + time, String(index));
      }));
      $('copy-article').textContent = mac.title;
      let combined = null;
      $('copy-merge').onclick = async () => {
        const original = copies[list.selectedIndex];
        const base = ctx.mergeBaseFor(original, mac);
        if (!base) return;
        const result = await previewMerge(base, original, mac);
        if (!result || !copyDialog.open || copies[list.selectedIndex] !== original ||
            ctx.mergeBaseFor(original, mac) !== base) return;
        combined = { ...result, checkpoint: original.checkpoint, sourceCheckpoint: original.sourceCheckpoint,
          mergedForManualSave: true };
        copyDialog.close('load');
      };
      list.onchange = () => renderCopyComparison(mac, copies[list.selectedIndex]);
      list.onchange();
      copyDialog.returnValue = '';
      copyDialog.showModal();
      return new Promise(resolve => copyDialog.addEventListener('close', () => {
        const choice = { action: copyDialog.returnValue, copy: combined || copies[list.selectedIndex] };
        $('copy-merge').onclick = null;
        list.onchange = null;
        list.replaceChildren();
        for (const id of ['copy-mac', 'copy-local', 'copy-article']) $(id).replaceChildren();
        resolve(choice);
      }, { once: true }));
    }

    $('load-copy').onclick = () => copyDialog.close('load');
    $('keep-mac').onclick = () => copyDialog.close('mac');
    $('cancel-copy').onclick = () => copyDialog.close();
    function close() {
      mergeDialog.close();
      copyDialog.close();
    }
    window.addEventListener('workbench-disconnect', close);

    async function resolveCopyForOpen({ id, site, serverDoc, forceReview, stillViewing }) {
      let copy = ctx.readStash(id, site);
      if (!(forceReview || copy?.reviewBeforeSave || ctx.getOpenArticleID() !== id)) {
        return { cancelled: false, copy };
      }
      const records = await stashStore.copies(id);
      if (!stillViewing()) return { cancelled: true, copy: null };
      copy = ctx.readStash(id, site); // Include typing that occurred while reading IndexedDB.
      const candidates = collectOfflineCandidates({
        copy,
        records,
        id,
        site,
        serverDoc,
        stashDiffersFromServer: ctx.stashDiffersFromServer
      });
      const ownKey = ctx.ownCheckpointKey(id, site);
      const resumeThisTab = shouldResumeOwnTab({
        hasOpenArticle: Boolean(ctx.getOpenArticleID()),
        forceReview,
        copy,
        candidates,
        ownKey
      });
      if (!resumeThisTab) copy = null;
      if (!candidates.size && forceReview) ctx.notice(ui('没有需要找回的浏览器修改。'));
      if (candidates.size && !resumeThisTab) {
        const options = sortRecoveryOptions(candidates);
        const choice = await chooseOfflineCopy(serverDoc, options);
        if (!stillViewing() || !['mac', 'load'].includes(choice.action)) {
          return { cancelled: true, copy: null };
        }
        if (choice.action === 'load') {
          copy = { ...choice.copy, version: serverDoc.version, reviewBeforeSave: false, recoveredForManualSave: true };
        }
        // Preserve the unselected window's checkpoint, including when this tab authored it.
        if (shouldRotateWriterID({ candidates, ownKey, chosenCopy: copy })) {
          ctx.rotateWriterID();
        }
      }
      return { cancelled: false, copy };
    }

    return {
      close,
      previewMerge,
      chooseOfflineCopy,
      resolveCopyForOpen
    };
  }

  function restorePreview(result, ui = key => key) {
    // The API describes changes since the snapshot. Show the effect of replacing today's text.
    const marks = {added: '− ', removed: '+ ', unchanged: '  '};
    const fieldValue = value => typeof value === 'boolean' ? (value ? ui("是") : ui("否"))
      : (Array.isArray(value) ? value.join(', ') : String(value)) || '—';
    const fieldChanges = result.changes?.map(({label, current, restored}) =>
      ui(label) + ' · ' + fieldValue(current) + ' → ' + fieldValue(restored))
      ?? result.fields.map(field => ui("已修改 · ") + field);
    return [ui("替换后") + " · " + ui("新增 ") + result.removed + ui(" 行，删除 ") + result.added + ui(" 行"),
      ...fieldChanges,
      ...result.lines.map(line => line.kind === 'skipped' ? '… ' + line.text + ui(" 行 …") : marks[line.kind] + line.text)].join('\n');
  }

  // An explicit, confirmed logout owns the origin's offline data. Expiration
  // and transient network errors must leave unsent changes recoverable.
  async function clearPairedContent({ stash, session, reader, host = globalThis }) {
    const results = await Promise.allSettled([
      (async () => {
        const db = await stash.openDB();
        if (!db && host.indexedDB) throw new Error('Draft storage unavailable');
        if (db) await new Promise((resolve, reject) => {
          const tx = db.transaction('drafts', 'readwrite');
          tx.oncomplete = resolve;
          tx.onabort = tx.onerror = reject;
          tx.objectStore('drafts').clear();
        });
      })(),
      (async () => { await host.caches?.delete('repopress-pending-share-v1'); })(),
      (async () => { await reader?.clearAll(); })(),
      (async () => {
        const storage = host.localStorage;
        let failed = false;
        for (const key of Object.keys(storage)) {
          if (/^repopress\.(?:standalone\.)?rememberedBrowser$/u.test(key) ||
              key === 'repopress.offlineCaptureQueue' || key === 'repopress.offline.readingActions' ||
              ['repopress.idbStash.', 'repopress.offlineCaptureQueue.', 'repopress.studio.offline.']
                .some(prefix => key.startsWith(prefix))) {
            try { storage.removeItem(key); } catch { failed = true; }
          }
        }
        if (failed) throw new Error('Browser storage unavailable');
      })(),
      (async () => {
        if (!session.clearPaired()) throw new Error('Session storage unavailable');
      })()
    ]);
    return results.every(result => result.status === 'fulfilled');
  }

  const exported = {
    clearPairedContent,
    restorePreview,
    COPY_FIELDS,
    planArticleMerge,
    combineArticleEdits,
    collectOfflineCandidates,
    shouldResumeOwnTab,
    sortRecoveryOptions,
    shouldRotateWriterID,
    connect
  };

  if (typeof window !== 'undefined') window.RepoPressRecovery = exported;
  if (typeof module !== 'undefined' && module.exports) module.exports = exported;
})();
