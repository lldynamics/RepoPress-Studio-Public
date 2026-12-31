'use strict';

(() => {
  // Keep undo stacks per article, while a native beforeinput selection
  // belongs only to the current document and the next committed edit.
  function createHistory(ctx) {
    const { $, Core, writing, editorChanged } = ctx;
    const articleHistories = new Map();
    let editHistory = null;
    let beforeSelection = null;

    function bodySelection() {
      const field = $('body');
      return [field.selectionStart, field.selectionEnd, field.selectionDirection];
    }

    function openHistory(id, text) {
      ctx.opened();
      let history = articleHistories.get(id);
      if (!history || history.text !== text) history = { text, undo: [], redo: [], typedAt: 0 };
      history.typedAt = 0;
      articleHistories.delete(id);
      articleHistories.set(id, history);
      if (articleHistories.size > 6) articleHistories.delete(articleHistories.keys().next().value);
      editHistory = history;
      beforeSelection = null;
    }

    function recordBodyEdit(inputType, selection) {
      const text = $('body').value;
      const previous = editHistory?.text;
      const step = Core.recordBodyEdit(editHistory, text, inputType, selection, bodySelection(), performance.now());
      if (step) ctx.updateMetrics(previous, text, step);
    }

    function replayEdit(redo) {
      if (!editHistory || !ctx.canReplay()) return;
      writing.closeCompletionPopover();
      const field = $('body');
      const source = redo ? editHistory.redo : editHistory.undo;
      if (!source.length || field.value !== editHistory.text) return;
      const step = source.pop();
      const removed = redo ? step.removed : step.added;
      const inserted = redo ? step.added : step.removed;
      field.setRangeText(inserted, step.start, step.start + removed.length);
      field.focus({ preventScroll: true });
      field.setSelectionRange(...(redo ? step.after : step.before));
      (redo ? editHistory.undo : editHistory.redo).push(step);
      editHistory.typedAt = 0;
      ctx.updateMetrics(editHistory.text, field.value, { start: step.start, removed, added: inserted });
      editHistory.text = field.value;
      beforeSelection = null;
      editorChanged();
    }

    function finishInput(inputType) {
      if (editHistory && isReplay(inputType)) {
        // Some browsers already changed the textarea for a non-cancelable
        // undo. Restore the known text before replaying our own history.
        $('body').value = editHistory.text;
        if (beforeSelection) $('body').setSelectionRange(...beforeSelection);
        replayEdit(inputType === 'historyRedo');
      } else if (editHistory) {
        recordBodyEdit(inputType, beforeSelection);
      }
      beforeSelection = null;
    }

    return {
      bodySelection, openHistory, recordBodyEdit, replayEdit, finishInput,
      get current() { return editHistory; },
      captureSelection() { beforeSelection = bodySelection(); },
      clear() {
        articleHistories.clear();
        editHistory = beforeSelection = null;
      }
    };
  }

  function isReplay(type) {
    return type === 'historyUndo' || type === 'historyRedo';
  }

  function connectTitle(ctx) {
    const { $, ui, editorChanged } = ctx;
    // Inline click-to-edit title synced with #edit-title
    let inlineTitleBefore = '';
    function startInlineTitleEdit() {
      const { article, busy, composing } = ctx.state();
      if (!article || ctx.isSourceOnlyEditor() || busy || composing) return;
      const titleEl = $('article-title');
      const inlineInput = $('article-title-inline');
      if (!titleEl || !inlineInput) return;
      inlineTitleBefore = $('edit-title').value;
      inlineInput.value = inlineTitleBefore;
      titleEl.hidden = true;
      inlineInput.hidden = false;
      inlineInput.focus();
      inlineInput.select();
    }
    function finishInlineTitleEdit(revert = false, focusBody = false) {
      const titleEl = $('article-title');
      const inlineInput = $('article-title-inline');
      if (!titleEl || !inlineInput || inlineInput.hidden) return;
      const nextValue = revert ? inlineTitleBefore : inlineInput.value.trim();
      if ($('edit-title').value !== nextValue) {
        $('edit-title').value = nextValue;
        editorChanged();
      }
      titleEl.textContent = $('edit-title').value || ui("无标题文章");
      inlineInput.hidden = true;
      titleEl.hidden = false;
      if (focusBody) $('body').focus({ preventScroll: true });
    }
    $('article-title')?.addEventListener('click', startInlineTitleEdit);
    $('article-title')?.addEventListener('keydown', event => {
      if (event.key === 'Enter' || event.key === ' ') {
        event.preventDefault();
        startInlineTitleEdit();
      }
    });
    $('article-title-inline')?.addEventListener('input', () => {
      const val = $('article-title-inline').value;
      $('edit-title').value = val;
      $('article-title').textContent = val || ui("无标题文章");
      editorChanged();
    });
    $('article-title-inline')?.addEventListener('keydown', event => {
      if (event.isComposing) return;
      if (event.key === 'Enter') {
        event.preventDefault();
        finishInlineTitleEdit(false, true);
      } else if (event.key === 'Escape') {
        event.preventDefault();
        finishInlineTitleEdit(true, false);
        $('article-title').focus({ preventScroll: true });
      }
    });
    $('article-title-inline')?.addEventListener('blur', () => finishInlineTitleEdit(false, false));
    for (const id of ['edit-title', 'edit-summary', 'edit-tags', 'edit-slug', 'edit-categories', 'metaDate', 'metaAuthors', 'metaCover']) {
      if ($(id)) {
        $(id).addEventListener('input', () => {
          if (id === 'edit-title') {
            $('article-title').textContent = $('edit-title').value || ui("无标题文章");
          }
          editorChanged();
        });
        if ($(id).tagName === 'SELECT') $(id).addEventListener('change', editorChanged);
      }
    }
    return startInlineTitleEdit;
  }

  function connectFind(ctx) {
    const { $, ui, writing, notice, editorChanged } = ctx;
    const { bodySelection, recordBodyEdit } = ctx.edits;
    // Inline Find & Replace bar (⌘F / Ctrl+F)
    let editorFindMatches = [];
    let editorFindIndex = -1;
    let editorFindCase = false;
    let editorFindRegex = false;
    let editorFindTimer, editorFindSource = null;

    function invalidateEditorFindMatches() {
      clearTimeout(editorFindTimer);
      editorFindMatches = [];
      editorFindIndex = -1;
      editorFindSource = null;
      $('editor-find-count').textContent = '';
      if (!ctx.state().composing && $('editor-find-input').value) {
        editorFindTimer = setTimeout(() => computeEditorFindMatches(false), 150);
      }
    }
    function buildEditorFindRegex(term) {
      if (!term) return null;
      const flags = editorFindCase ? 'g' : 'gi';
      const source = editorFindRegex ? term : term.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
      return new RegExp(source, flags);
    }
    function computeEditorFindMatches(jump = false) {
      clearTimeout(editorFindTimer);
      const input = $('editor-find-input');
      const countEl = $('editor-find-count');
      if (!input || !countEl) return;
      const term = input.value;
      editorFindSource = null;
      editorFindMatches = [];
      editorFindIndex = -1;
      if (!term) {
        countEl.textContent = '';
        return;
      }
      let rx;
      try {
        rx = buildEditorFindRegex(term);
      } catch {
        countEl.textContent = ui("正则无效");
        return;
      }
      const text = $('body').value;
      editorFindSource = text;
      let match;
      while ((match = rx.exec(text)) !== null) {
        if (match[0].length === 0) {
          rx.lastIndex += 1;
          continue;
        }
        editorFindMatches.push({ start: match.index, length: match[0].length });
        if (editorFindMatches.length >= 2000) break;
      }
      if (!editorFindMatches.length) {
        countEl.textContent = ui("无匹配");
        return;
      }
      const caret = $('body').selectionStart;
      const nextIdx = editorFindMatches.findIndex(m => m.start >= caret);
      editorFindIndex = nextIdx >= 0 ? nextIdx : 0;
      countEl.textContent = (editorFindIndex + 1) + ' / ' + editorFindMatches.length;
      if (jump) {
        const hit = editorFindMatches[editorFindIndex];
        writing.jumpToHeading(hit.start, hit.length);
        input.focus({ preventScroll: true });
      }
    }
    function stepEditorFind(delta) {
      if (!editorFindMatches.length || editorFindSource !== $('body').value) {
        computeEditorFindMatches(true);
        return;
      }
      editorFindIndex = (editorFindIndex + delta + editorFindMatches.length) % editorFindMatches.length;
      const hit = editorFindMatches[editorFindIndex];
      $('editor-find-count').textContent = (editorFindIndex + 1) + ' / ' + editorFindMatches.length;
      writing.jumpToHeading(hit.start, hit.length);
    }
    function openEditorFindBar(showReplace = false) {
      if (!ctx.state().article) return;
      const bar = $('editor-find-bar');
      const input = $('editor-find-input');
      if (!bar || !input) return;
      bar.hidden = false;
      $('open-find')?.setAttribute('aria-expanded', 'true');
      if (showReplace) {
        $('editor-replace-row').hidden = false;
        $('editor-find-replace-toggle')?.setAttribute('aria-expanded', 'true');
      }
      const field = $('body');
      if (field && field.selectionStart !== field.selectionEnd) {
        const selected = field.value.slice(field.selectionStart, field.selectionEnd);
        if (selected.length <= 120 && !selected.includes('\n')) input.value = selected;
      }
      input.focus();
      input.select();
      computeEditorFindMatches(false);
    }
    function closeEditorFindBar(restoreFocus = true) {
      const bar = $('editor-find-bar');
      if (!bar || bar.hidden) return;
      bar.hidden = true;
      $('open-find')?.setAttribute('aria-expanded', 'false');
      clearTimeout(editorFindTimer);
      editorFindSource = null;
      editorFindMatches = [];
      editorFindIndex = -1;
      if ($('editor-find-count')) $('editor-find-count').textContent = '';
      if (restoreFocus && ctx.state().article) $('body').focus({ preventScroll: true });
    }
    $('editor-find-input')?.addEventListener('input', () => computeEditorFindMatches(true));
    $('editor-find-input')?.addEventListener('keydown', event => {
      if (event.isComposing) return;
      if (event.key === 'Enter') {
        event.preventDefault();
        stepEditorFind(event.shiftKey ? -1 : 1);
        $('editor-find-input').focus({ preventScroll: true });
      } else if (event.key === 'Escape') {
        event.preventDefault();
        closeEditorFindBar(true);
      }
    });
    $('editor-replace-input')?.addEventListener('keydown', event => {
      if (event.isComposing) return;
      if (event.key === 'Escape') {
        event.preventDefault();
        closeEditorFindBar(true);
      }
    });
    $('editor-find-prev')?.addEventListener('click', () => stepEditorFind(-1));
    $('editor-find-next')?.addEventListener('click', () => stepEditorFind(1));
    $('editor-find-close')?.addEventListener('click', () => closeEditorFindBar(true));
    $('editor-find-case')?.addEventListener('click', () => {
      editorFindCase = !editorFindCase;
      $('editor-find-case').setAttribute('aria-pressed', String(editorFindCase));
      $('editor-find-case').classList.toggle('is-active', editorFindCase);
      computeEditorFindMatches(true);
    });
    $('editor-find-regex')?.addEventListener('click', () => {
      editorFindRegex = !editorFindRegex;
      $('editor-find-regex').setAttribute('aria-pressed', String(editorFindRegex));
      $('editor-find-regex').classList.toggle('is-active', editorFindRegex);
      computeEditorFindMatches(true);
    });
    $('editor-find-replace-toggle')?.addEventListener('click', () => {
      const row = $('editor-replace-row');
      if (!row) return;
      row.hidden = !row.hidden;
      $('editor-find-replace-toggle').setAttribute('aria-expanded', String(!row.hidden));
      if (!row.hidden) $('editor-replace-input')?.focus();
    });
    $('editor-replace-one')?.addEventListener('click', () => {
      const { saveBusy, composing } = ctx.state();
      if (!ctx.canEditBody() || saveBusy || composing) return;
      if (!editorFindMatches.length || editorFindSource !== $('body').value) computeEditorFindMatches(false);
      if (!editorFindMatches.length) return notice(ui("本文没有匹配的文字。"));
      const hit = editorFindMatches[Math.max(0, editorFindIndex)];
      const field = $('body');
      const replacement = $('editor-replace-input').value;
      const nextBody = field.value.slice(0, hit.start) + replacement + field.value.slice(hit.start + hit.length);
      if (new TextEncoder().encode(nextBody).length > 1024 * 1024) {
        return notice(ui("替换后的正文超过编辑上限。"));
      }
      const beforeSel = bodySelection();
      field.setRangeText(replacement, hit.start, hit.start + hit.length, 'end');
      recordBodyEdit('replace', beforeSel);
      editorChanged();
      computeEditorFindMatches(true);
    });
    $('editor-replace-all')?.addEventListener('click', () => {
      const { saveBusy, composing } = ctx.state();
      if (!ctx.canEditBody() || saveBusy || composing) return;
      const term = $('editor-find-input').value;
      if (!term) return notice(ui("请输入要查找的文字。"));
      let rx;
      try { rx = buildEditorFindRegex(term); }
      catch { return notice(ui("正则无效")); }
      const field = $('body');
      const replacement = $('editor-replace-input').value;
      let count = 0;
      const limit = 1024 * 1024;
      const nextBody = field.value.replace(rx, match => {
        if (!match.length) return match;
        count += 1;
        // Bound expansion before constructing a potentially huge result.
        return count * replacement.length > limit ? '' : replacement;
      });
      if (!count) return notice(ui("本文没有匹配的文字。"));
      if (count * replacement.length > limit || new TextEncoder().encode(nextBody).length > limit) {
        return notice(ui("替换后的正文超过编辑上限。"));
      }
      const beforeSel = bodySelection();
      field.value = nextBody;
      recordBodyEdit('replace', beforeSel);
      editorChanged();
      computeEditorFindMatches(false);
      notice(ui("已替换 ") + count + ui(" 处匹配。"));
    });
    return {
      invalidateEditorFindMatches, openEditorFindBar, closeEditorFindBar,
      pause() { clearTimeout(editorFindTimer); }
    };
  }

  function connectBody(ctx, find) {
    const { $, document, Core, ui, notice, uploadInlineImage, uploadInlineImages, api,
      edits, workbenchSourceOnly, editorChanged, renderCursor } = ctx;
    const { bodySelection, recordBodyEdit } = edits;
    $('body').addEventListener('beforeinput', event => {
      if (ctx.state().composing || event.isComposing) return;
      edits.captureSelection();
      if (event.cancelable && isReplay(event.inputType)) {
        event.preventDefault();
        edits.replayEdit(event.inputType === 'historyRedo');
      }
    });
    $('body').addEventListener('input', event => {
      if (!ctx.state().composing && !event.isComposing) edits.finishInput(event.inputType);
      editorChanged();
    });
    $('body').addEventListener('compositionstart', () => {
      edits.captureSelection();
      ctx.setComposing(true);
      find.pause();
      ctx.renderControls();
    });
    $('body').addEventListener('compositionend', () => {
      ctx.setComposing(false);
      edits.finishInput('composition');
      editorChanged();
      if (!$('editor-find-bar').hidden) find.invalidateEditorFindMatches();
      ctx.processPairingLink();
    });
    $('body').addEventListener('paste', event => ctx.paste(event, $('body'), {
      Core, ui, notice, uploadInlineImage, bodySelection, recordBodyEdit, editorChanged, api,
      editable() {
        const { article, token, busy, composing } = ctx.state();
        return !workbenchSourceOnly && article && token && !busy && !composing;
      },
      checkpoint() {
        const { editorRevision, article, articleSiteID, token } = ctx.state();
        const paired = ctx.pairing.capture();
        return () => {
          const live = ctx.state();
          return live.editorRevision === editorRevision && live.article === article && live.token === token &&
            live.articleSiteID === articleSiteID && live.currentSiteID === articleSiteID &&
            !live.saveBusy && !live.conflict && paired();
        };
      }
    }));
    $('body').addEventListener('dragover', event => {
      const { article, token, busy } = ctx.state();
      if (!article || !token || busy) return;
      if (!workbenchSourceOnly && event.dataTransfer?.types?.includes('Files')) {
        event.preventDefault();
        $('body').classList.add('dragover');
      }
    });
    $('body').addEventListener('dragleave', () => {
      $('body').classList.remove('dragover');
    });
    $('body').addEventListener('drop', event => {
      $('body').classList.remove('dragover');
      const { article, token, busy } = ctx.state();
      if (!article || !token || busy) return;
      const files = [...(event.dataTransfer?.files || [])];
      if (workbenchSourceOnly && files.length) { event.preventDefault(); return; }
      const imageFiles = files.filter(f => f.type.startsWith('image/') || /\.(png|jpe?g|webp|heic|heif)$/i.test(f.name));
      if (imageFiles.length) {
        event.preventDefault();
        void uploadInlineImages(imageFiles);
      }
    });

    for (const event of ['selectionchange', 'select', 'click', 'keyup']) {
      $('body').addEventListener(event, renderCursor);
    }
    document.addEventListener('selectionchange', () => {
      if (document.activeElement === $('body')) renderCursor();
    });
  }

  function connect(ctx) {
    const startInlineTitleEdit = connectTitle(ctx);
    const find = connectFind(ctx);
    connectBody(ctx, find);
    const { invalidateEditorFindMatches, openEditorFindBar, closeEditorFindBar } = find;
    return { startInlineTitleEdit, invalidateEditorFindMatches, openEditorFindBar, closeEditorFindBar };
  }

  const exported = { createHistory, connect };
  if (typeof module !== 'undefined') module.exports = exported;
  if (typeof window !== 'undefined') window.RepoPressEvents = exported;
})();
