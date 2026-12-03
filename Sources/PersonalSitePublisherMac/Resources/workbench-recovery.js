'use strict';

(() => {
  const COPY_FIELDS = [
    ['title', '标题'], ['summary', '摘要'], ['slug', '网址别名'], ['date', '日期'],
    ['tags', '标签'], ['categories', '分类'], ['authors', '作者'], ['coverAttachmentID', '封面'],
    ['siteDraft', '网站草稿']
  ];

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

    function renderCopyComparison(mac, copy) {
      UI.renderCopyComparison($('copy-mac'), $('copy-local'), mac, copy, COPY_FIELDS, ui, Core.diffLineWindow);
    }

    function chooseOfflineCopy(mac, copies) {
      const list = $('copy-list');
      list.replaceChildren(...copies.map((copy, index) => {
        const at = copy.checkpoint?.savedAt;
        const time = at ? new Date(at).toLocaleString(document.documentElement.lang) : ui('时间未知');
        return new Option((index + 1) + ' · ' + time, String(index));
      }));
      $('copy-article').textContent = mac.title;
      list.onchange = () => renderCopyComparison(mac, copies[list.selectedIndex]);
      list.onchange();
      copyDialog.returnValue = '';
      copyDialog.showModal();
      return new Promise(resolve => copyDialog.addEventListener('close', () => {
        const choice = { action: copyDialog.returnValue, copy: copies[list.selectedIndex] };
        list.onchange = null;
        list.replaceChildren();
        for (const id of ['copy-mac', 'copy-local', 'copy-article']) $(id).replaceChildren();
        resolve(choice);
      }, { once: true }));
    }

    $('load-copy').onclick = () => copyDialog.close('load');
    $('keep-mac').onclick = () => copyDialog.close('mac');
    $('cancel-copy').onclick = () => copyDialog.close();
    window.addEventListener('workbench-disconnect', () => copyDialog.close());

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
      close: () => copyDialog.close(),
      chooseOfflineCopy,
      resolveCopyForOpen
    };
  }

  const exported = {
    COPY_FIELDS,
    collectOfflineCandidates,
    shouldResumeOwnTab,
    sortRecoveryOptions,
    shouldRotateWriterID,
    connect
  };

  if (typeof window !== 'undefined') window.RepoPressRecovery = exported;
  if (typeof module !== 'undefined' && module.exports) module.exports = exported;
})();
