'use strict';

(() => {
  const PREFLIGHT_FIELDS = new Map([
    ['title', '#edit-title'], ['summary', '#edit-summary'], ['slug', '#edit-slug'], ['path', '#edit-slug'],
    ['date', '#date-local'], ['draft', '#site-draft'], ['cover', '#metaCover'], ['coverAlt', '#galleryList'],
    ['tags', '.taxonomy-editor[data-taxonomy="tags"] input'],
    ['categories', '.taxonomy-editor[data-taxonomy="categories"] input'],
    ['body', '#body'], ['attachments', '#galleryList'], ['jsonLD', '#seoCards']
  ]);
  const SITE_PREFLIGHT_FIELDS = new Set([
    'repository', 'repositoryPath', 'repositoryToken', 'contentRoot',
    'assetRoot', 'markdownPathPattern', 'translationMarkdownPathPattern', 'siteKind'
  ]);
  const VALID_RECEIPT_PHASES = new Set(['waiting', 'unknown', 'verificationRequired', 'committedLocally', 'pushed']);

  function validatePublishPlan(result, before, articleSiteID) {
    const warnings = result?.warnings ?? [];
    return Boolean(
      result &&
      typeof result.plan === 'string' && result.plan &&
      typeof result.version === 'string' && result.version &&
      (result.version === before.version || result.previousVersion === before.version) &&
      result.siteID === articleSiteID &&
      typeof result.title === 'string' && typeof result.branch === 'string' &&
      typeof result.siteName === 'string' && typeof result.path === 'string' && result.path &&
      Array.isArray(warnings) && warnings.every(text => typeof text === 'string') &&
      Array.isArray(result.files) && result.files.length && result.files.every(path => typeof path === 'string')
    );
  }

  // Describe only evidence for the current editor contents. A previous
  // commit or a failed browser checkpoint cannot describe newer typing.
  function savePresentation(state, ui = key => key) {
    const { article, local, linux, dirty, offline, conflict, saving, composing,
      pendingCheckpoint, checkpointFailed, review, merged, recovered } = state;
    const result = (status, dot = 'saved') => ({ status, dot });
    if (dirty && checkpointFailed) return result(ui("修改仅在内存中，请先复制正文再离开"), 'conflict');
    if (conflict) return result(ui("版本冲突，修改待核对"), 'conflict');
    if (composing) return result(ui("正在输入，尚未确认"), 'dirty');
    if (saving) return result(ui("正在保存到 Mac…"), 'saving');
    if (dirty) {
      if (pendingCheckpoint) return result(ui("有修改，尚未保存到 Mac"), 'dirty');
      if (review || offline) return result(ui("修改已暂存于浏览器，尚未保存到 Mac"), 'offline');
      if (merged) return result(ui("合并结果已载入，请核对后手动保存。"), 'dirty');
      if (recovered) return result(ui("离线副本已载入，请手动保存到 Mac"), 'dirty');
      return result(ui("修改已暂存于浏览器，尚未保存到 Mac"), 'dirty');
    }
    if (offline) return result(ui("离线，等待重新连接"), 'offline');
    if (local) return result(ui("已保存到本地草稿。"));
    if (article.filePending) return result(ui("工作区已保存，项目文件待写入"));
    if (['waitingForDeployment', 'verifyingArticle'].includes(article.publicationStage)) {
      return result(ui("已推送，尚未确认上线"));
    }
    if (['verifiedOnline', 'deployed'].includes(article.publicationStage)) return result(ui("线上版本与此提交一致"));
    if (article.publicationStage === 'pushed') return result(ui("已推送，尚未确认上线"));
    if (article.publicationStage === 'committedLocally') return result(ui("仅保存在本地仓库"));
    return result(linux ? ui("已写入站点文件。") : ui("当前为 Mac 已保存版本"));
  }

  function formatPublishReceiptStatus(receipt, uiFn = key => key) {
    if (!receipt) return '';
    const phases = {
      committedLocally: uiFn("仅保存在本地仓库"),
      waiting: uiFn("Mac 正在处理这次发布。"),
      unknown: uiFn("暂时无法确认这次发布。请先在 Mac 的发布历史中核对。"),
      verificationRequired: uiFn("已记录本次提交，尚未核实推送结果。请先在 Mac 核对。"),
      pushed: uiFn("Git 推送已确认")
    };
    return [...new Set([phases[receipt.phase], receipt.commit, receipt.status && uiFn(receipt.status)]
      .filter(Boolean))].join(' · ');
  }

  function formatPublishStatusBanner(status, uiFn = key => key) {
    const parts = [];
    if (status?.running) parts.push(uiFn("正在执行：") + (status.message || status.phase || uiFn("处理中")));
    else if (status?.message) parts.push(status.message);
    if (status?.deployChecking) parts.push(uiFn("正在检查部署状态…"));
    else if (status?.deployMessage) parts.push(status.deployMessage);
    return parts.join(' · ') || uiFn("当前没有正在进行的发布任务。");
  }

  function formatPreflightSummary(pf, uiFn = key => key) {
    return pf.canPublish
      ? (pf.warningCount ? uiFn("可发布（含 ") + pf.warningCount + uiFn(" 项提醒）") : uiFn("检查通过，可准备发布"))
      : (pf.errorCount + uiFn(" 项错误，") + pf.warningCount + uiFn(" 项警告"));
  }

  function isSiteLevelPreflightIssue(issue) {
    return Boolean(issue && (issue.source === 'site' || SITE_PREFLIGHT_FIELDS.has(issue.field)));
  }

  function connect(ctx) {
    const { $, UI, ui, api, stored, remember } = ctx;
    let plan = null;
    let preflightBusy = false;
    let publishReceiptEpoch = 0;

    function clearPlan() {
      plan = null;
      $('publish-panel').hidden = true;
      $('publish-files').replaceChildren();
      $('publish-warnings').replaceChildren();
      $('warning-panel').hidden = true;
      $('acknowledge').checked = false;
      if ($('publishDiffList')) {
        $('publishDiffList').hidden = true;
        $('publishDiffList').replaceChildren();
      }
      if ($('publishCommitsList')) {
        $('publishCommitsList').hidden = true;
        $('publishCommitsList').replaceChildren();
      }
    }

    function renderPublishDetails(result) {
      UI.renderPublishDetails($('publishDiffList'), $('publishCommitsList'), result);
    }

    async function transferDraftToSite() {
      const article = ctx.getArticle();
      const articleSiteID = ctx.getArticleSiteID();
      const currentSiteID = ctx.getCurrentSiteID();
      if (!article || !ctx.isLocalDraft() || ctx.changed() || ctx.hasConflict() || articleSiteID !== currentSiteID) return;
      const before = ctx.snapshot();
      const siteID = articleSiteID;
      const siteName = $('site-name').textContent;
      if (!siteID || !window.confirm(ui("将这篇文章加入当前站点并保留为网站草稿？") + '\n' + siteName)) return;
      const rawResult = await ctx.watchVersion(() => api('transfer-to-site', {
        id: before.id, version: before.version, siteID, confirmed: true
      }));
      const expectedID = rawResult?.previousID === before.id ? undefined : before.id;
      const result = ctx.validateDoc(rawResult, expectedID);
      if (!ctx.getToken() || ctx.getArticle()?.id !== before.id || ctx.getArticleSiteID() !== siteID || ctx.getCurrentSiteID() !== siteID) return;
      if (result.isLocalDraft !== false || result.siteDraft !== true) {
        throw new Error(ui("无法将文章加入当前站点，请在 Mac 上核对目标站点或文章路径。"));
      }
      const newer = ctx.editorStillMatches(before) ? null : {
        ...ctx.snapshot(), id: result.id, version: result.version, siteDraft: true, localDraft: false, reviewBeforeSave: ctx.getReviewBeforeSave()
      };
      ctx.showArticle(result, newer);
      ctx.notice(ui("已加入当前站点，保留为网站草稿。"));
    }

    async function preparePublish() {
      const article = ctx.getArticle();
      if (!article || ctx.isLocalDraft() || article.siteDraft || ctx.changed() || ctx.hasConflict()) return;
      const before = ctx.snapshot();
      const result = await ctx.watchVersion(() => api('publish/prepare', {
        id: before.id,
        version: before.version
      }));
      if (!ctx.editorStillMatches(before) || ctx.getArticle()?.version !== before.version) {
        ctx.notice(ui("正文已更改，请保存后重新准备发布。"));
        return;
      }
      if (!validatePublishPlan(result, before, ctx.getArticleSiteID())) {
        throw new Error(ui("发布文件清单不完整，请在 Mac 核对。"));
      }
      const warnings = result.warnings ?? [];
      article.version = result.version;
      plan = { id: before.id, version: result.version, plan: result.plan };
      $('publish-summary').textContent = [
        ui("《") + result.title + ui("》"), result.siteName, result.branch, result.path,
        result.files.length + ui(" 个文件")
      ].join(' · ');
      const files = result.files.map(path => {
        const li = document.createElement('li');
        li.textContent = path;
        return li;
      });
      $('publish-files').replaceChildren(...files);
      renderPublishDetails(result);
      $('publish-warnings').replaceChildren(...warnings.map(text => {
        const li = document.createElement('li');
        li.textContent = text;
        return li;
      }));
      $('warning-panel').hidden = warnings.length === 0;
      $('acknowledge').checked = false;
      ctx.revealEditorPanel($('publish-panel'));
      ctx.recordTask(ui("准备发布"), ui("待确认"));
      ctx.notice();
    }

    function publishReceiptKey() {
      const article = ctx.getArticle();
      const scope = ctx.getAreaRecoveryScope();
      const articleSiteID = ctx.getArticleSiteID();
      return ctx.getToken() && scope && articleSiteID && article?.id && !ctx.isLocalDraft()
        ? 'repopress.publishReceipt.' + scope + '.' + articleSiteID + '.' + article.id : '';
    }

    function renderPublishReceipt(receipt) {
      const panel = $('publish-receipt');
      panel.hidden = !receipt;
      panel.dataset.id = receipt?.id || '';
      panel.dataset.phase = receipt?.phase || '';
      const status = $('publish-receipt-status');
      const history = $('publish-receipt-history');
      history.hidden = !['pushed', 'committedLocally'].includes(receipt?.phase) || $('site-nav').hidden;
      status.textContent = formatPublishReceiptStatus(receipt, ui);
    }

    async function refreshPublishReceipt() {
      const key = publishReceiptKey();
      const session = ctx.getToken();
      const receiptID = key && stored(key);
      const request = ++publishReceiptEpoch;
      if (!receiptID) { renderPublishReceipt(null); return; }
      if ($('publish-receipt').dataset.id !== receiptID) {
        renderPublishReceipt({ id: receiptID, phase: 'unknown' });
      }
      try {
        const result = await api('publish/receipt', { id: receiptID });
        if (request === publishReceiptEpoch && key === publishReceiptKey() && session === ctx.getToken() &&
            receiptID === stored(key) && result.id === receiptID &&
            VALID_RECEIPT_PHASES.has(result.phase)) {
          renderPublishReceipt(result);
        }
      } catch { /* Keep the last result available when the connection is lost. */ }
    }

    async function confirmPublish() {
      const request = plan;
      const article = ctx.getArticle();
      if (!request || ctx.changed() || ctx.hasConflict() || article?.id !== request.id || article.version !== request.version) return;
      if (!$('warning-panel').hidden) {
        if (!$('acknowledge').checked) return;
        request.acknowledgeWarnings = true;
      }
      const key = publishReceiptKey();
      const session = ctx.getToken();
      const receipt = { id: request.plan, phase: 'waiting' };
      if (key) remember(key, receipt.id);
      renderPublishReceipt(receipt);
      const stillViewing = () => ctx.getToken() === session && ctx.getArticle()?.id === request.id && publishReceiptKey() === key;
      clearPlan();
      let result;
      try { result = await api('publish/confirm', request); }
      catch (error) {
        ctx.recordTask(ui("提交发布"), error.message, true);
        if (stillViewing()) {
          renderPublishReceipt({ ...receipt, phase: 'unknown' });
          if (ctx.isOnline()) await refreshPublishReceipt();
        }
        throw new Error(error.message + ui(" 请先在 Mac 的发布历史中核对这次提交。"));
      }
      const localOnly = result.phase === 'committedLocally' && result.published === false;
      if ((!localOnly && result.published !== true) || typeof result.commit !== 'string') {
        ctx.recordTask(ui("提交发布"), ui("待核对"), true);
        if (stillViewing()) {
          renderPublishReceipt({ ...receipt, phase: 'unknown' });
          await refreshPublishReceipt();
        }
        throw new Error(ui("发布结果待核对，请在 Mac 发布历史中检查后再操作。"));
      }
      ctx.recordTask(ui("提交发布"), ui("已完成"));
      if (stillViewing() && result.receiptID === receipt.id) {
        renderPublishReceipt({ ...receipt, phase: localOnly ? 'committedLocally' : 'pushed', commit: result.commit.slice(0, 8), status: localOnly ? '' : ui("等待部署检查") });
      }
      ctx.notice(localOnly ? ui("仅保存在本地仓库") : ui("已推送提交 ") + result.commit + ui("。网站上线状态可在 Mac 发布历史中查看。"));
      if (stillViewing()) await refreshPublishReceipt();
    }

    function renderPublishStatusBanner(status) {
      const banner = $('publishStatusBanner');
      if (!banner) return;
      banner.textContent = formatPublishStatusBanner(status, ui);
    }

    async function refreshPublishStatusOnly() {
      if (!ctx.getToken()) return;
      try {
        const status = await api('publish/status', {});
        renderPublishStatusBanner(status);
      } catch {}
    }

    function focusPreflightField(selector, inspectedBody, range) {
      const field = document.querySelector(selector);
      if (!field) return;
      if (selector === '#body') {
        if (ctx.isNarrow()) {
          ctx.hideInspectorOnNarrow();
        }
        if (typeof inspectedBody === 'string' && field.value === inspectedBody &&
            Number.isSafeInteger(range?.location) && range.location >= 0 &&
            Number.isSafeInteger(range?.length) && range.length > 0 &&
            range.location + range.length <= field.value.length) {
          ctx.jumpToHeading(range.location, range.length);
          return;
        }
      } else {
        ctx.openInspectorTab('info');
        for (let group = field.closest('details'); group; group = group.parentElement?.closest('details')) {
          group.open = true;
        }
      }
      field.scrollIntoView({ block: 'nearest' });
      field.focus({ preventScroll: true });
    }

    function attachPreflightAction(row, issue, before) {
      const selector = PREFLIGHT_FIELDS.get(issue.field);
      if (issue.draftID && selector) {
        const button = document.createElement('button');
        button.type = 'button';
        button.dataset.preflightField = issue.field;
        button.textContent = ui("定位问题");
        button.setAttribute('aria-label', button.textContent + ' · ' + issue.title);
        button.onclick = () => {
          if (ctx.getArticle()?.id === issue.draftID) {
            focusPreflightField(selector, before?.id === issue.draftID ? before.body : undefined, issue.range);
          } else {
            void ctx.perform(async () => {
              if (await ctx.openArticle(issue.draftID)) focusPreflightField(selector);
            });
          }
        };
        row.append(button);
      } else if (isSiteLevelPreflightIssue(issue)) {
        const hint = document.createElement('small');
        hint.textContent = ui("请在 Mac 的站点项目配置中处理。");
        row.append(hint);
      }
    }

    async function refreshPreflightAndStatus() {
      if (!ctx.getToken() || preflightBusy) return;
      preflightBusy = true;
      const refreshBtn = $('preflightRefresh');
      if (refreshBtn) refreshBtn.disabled = true;
      const before = ctx.getArticle() ? ctx.snapshot() : null;
      const session = ctx.getToken();
      const site = ctx.getCurrentSiteID();
      const summaryEl = $('preflightSummary');
      const listEl = $('preflightIssues');
      listEl.replaceChildren();
      summaryEl.textContent = ui("正在检查发布条件…");
      let reload = false;
      try {
        const [statusResult, preflightResult] = await Promise.allSettled([
          api('publish/status', {}),
          api('publish/preflight', before || {})
        ]);
        if (ctx.getToken() !== session || site !== ctx.getCurrentSiteID() || ctx.getArticle()?.id !== before?.id) {
          reload = Boolean(ctx.getToken() && !$('inspector').hidden && ctx.getActiveInspectorTab() === 'preflight');
          return;
        }
        if (statusResult.status === 'fulfilled') {
          renderPublishStatusBanner(statusResult.value);
        }
        if (before && !ctx.editorStillMatches(before)) {
          summaryEl.textContent = ui("文章已更改，请刷新检查。");
          return;
        }
        if (preflightResult.status === 'fulfilled') {
          const pf = preflightResult.value;
          if (summaryEl) summaryEl.textContent = formatPreflightSummary(pf, ui);
          if (listEl) {
            listEl.replaceChildren();
            const issues = Array.isArray(pf.issues) ? pf.issues : [];
            if (!issues.length) {
              const li = document.createElement('li');
              li.className = 'preflight-issue';
              li.textContent = ui("未发现发布或 SEO 问题。");
              listEl.append(li);
            } else {
              for (const issue of issues) {
                const li = document.createElement('li');
                li.className = 'preflight-issue ' + (issue.severity === 'error' ? 'error' : issue.severity === 'warning' ? 'warning' : '');
                const title = document.createElement('strong');
                title.textContent = issue.title || '';
                const msg = document.createElement('span');
                msg.textContent = issue.message || '';
                li.append(title, msg);
                attachPreflightAction(li, issue, before);
                listEl.append(li);
              }
            }
          }
        } else if ($('preflightSummary')) {
          $('preflightSummary').textContent = preflightResult.reason?.message || ui("检查失败。");
        }
      } finally {
        preflightBusy = false;
        if (refreshBtn) refreshBtn.disabled = false;
        if (reload) void refreshPreflightAndStatus();
      }
    }

    return {
      hasPlan: () => Boolean(plan),
      clearPlan,
      transferDraftToSite,
      preparePublish,
      confirmPublish,
      renderPublishReceipt,
      refreshPublishReceipt,
      renderPublishStatusBanner,
      refreshPublishStatusOnly,
      refreshPreflightAndStatus
    };
  }

  const exported = {
    PREFLIGHT_FIELDS,
    validatePublishPlan,
    savePresentation,
    formatPublishReceiptStatus,
    formatPublishStatusBanner,
    formatPreflightSummary,
    isSiteLevelPreflightIssue,
    connect
  };

  if (typeof window !== 'undefined') window.RepoPressPublish = exported;
  if (typeof module !== 'undefined' && module.exports) module.exports = exported;
})();
