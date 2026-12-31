'use strict';

(() => {
  function paste(event, field, ctx) {
    const { Core, ui, notice, uploadInlineImage, bodySelection, recordBodyEdit, editorChanged } = ctx;
    if (event.defaultPrevented || event.isComposing || !ctx.editable()) return;
    const clipboard = event.clipboardData;
    if (!clipboard) return;
    let imageFile = null;
    if (clipboard.items) {
      for (const item of clipboard.items) {
        if (item.kind === 'file' && item.type.startsWith('image/')) {
          imageFile = item.getAsFile();
          if (imageFile) break;
        }
      }
    }
    if (!imageFile && clipboard.files?.length) {
      imageFile = [...clipboard.files].find(f => f.type.startsWith('image/') || /\.(png|jpe?g|webp|heic|heif)$/i.test(f.name)) || null;
    }
    if (imageFile) {
      event.preventDefault();
      void uploadInlineImage(imageFile);
      return;
    }
    const text = clipboard.getData('text/plain');
    if (Core.looksLikeDelimitedTable(text)) {
      event.preventDefault();
      const original = field.value;
      const selection = bodySelection();
      const [start, end] = selection;
      // Pasting is local. Conversion is an optional second, independently undoable edit.
      field.setRangeText(text, start, end, 'end');
      recordBodyEdit('paste', selection);
      editorChanged();
      const raw = field.value, after = bodySelection(), current = ctx.checkpoint();
      const request = { text, bodyMarkdown: original, location: start, length: end - start,
        selectionStart: start, selectionEnd: end };
      void convertTable(field, ctx, request, raw, after, current);
      return;
    }
    const trimmedPaste = (text || '').trim();
    if (/^https?:\/\/\S+$/i.test(trimmedPaste)) {
      let cleanURL = trimmedPaste;
      let cleanedTracking = false;
      try {
        const parsed = new URL(trimmedPaste);
        const stripRe = /^(?:utm_[a-z0-9_]+|fbclid|gclid|mc_cid|mc_eid|spm|igshid|si|ref_src|ref_url|_hsenc|_hsmi)$/i;
        for (const k of [...parsed.searchParams.keys()]) {
          if (stripRe.test(k)) {
            parsed.searchParams.delete(k);
            cleanedTracking = true;
          }
        }
        cleanURL = parsed.toString();
      } catch {}
      const sel = bodySelection();
      const [start, end] = sel;
      const selected = field.value.slice(start, end);
      if (start !== end && !selected.includes('\n') && !/^https?:\/\//i.test(selected.trim())) {
        event.preventDefault();
        field.setRangeText('[' + selected + '](' + cleanURL + ')', start, end, 'end');
        recordBodyEdit('paste', sel);
        editorChanged();
        notice(cleanedTracking ? ui("已包裹为链接并清理追踪参数。") : ui("已包裹选中文字为链接。"));
      } else if (cleanedTracking) {
        event.preventDefault();
        field.setRangeText(cleanURL, start, end, 'end');
        recordBodyEdit('paste', sel);
        editorChanged();
        notice(ui("已清理链接追踪参数。"));
      }
    }
  }

  async function convertTable(field, ctx, request, raw, after, current) {
    let result;
    try { result = await ctx.api('editor/table-paste', request); }
    catch { return; } // Offline and rejected requests leave the user's raw paste intact.
    if (!current() || !ctx.editable() || raw !== field.value ||
        after.some((v,i) => ctx.bodySelection()[i] !== v) ||
        (field.ownerDocument && field.ownerDocument.activeElement !== field) ||
        !result?.converted || typeof result.replacement !== 'string' || !result.replacement.trim()) return;
    const { location, length } = request;
    if (result.range && (result.range.location !== location || result.range.length !== length)) return;
    // Use the browser's actual post-paste range (textarea normalizes CRLF to LF).
    field.setRangeText(result.replacement, location, after[0], 'end');
    const caret = result.selection?.location, selected = result.selection?.length ?? 0;
    if (Number.isSafeInteger(caret) && Number.isSafeInteger(selected) && selected >= 0 &&
        caret >= location && caret + selected <= field.selectionEnd) {
      field.setSelectionRange(caret, caret + selected);
    }
    ctx.recordBodyEdit('tableConversion', after);
    ctx.editorChanged();
    ctx.notice(ctx.ui("已自动转换为 Markdown 表格。"));
  }

  const exported = { paste };
  if (typeof module !== 'undefined') module.exports = exported;
  if (typeof window !== 'undefined') window.RepoPressInput = exported;
})();
