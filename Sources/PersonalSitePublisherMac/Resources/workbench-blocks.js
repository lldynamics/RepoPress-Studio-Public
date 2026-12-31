'use strict';

(() => {
  function openInsertBlockDialog(ctx, triggerEl = null) {
    const { field, Core, ui, notice, recordBodyEdit, editorChanged, renderCursor, current } = ctx;
    if (!field || field.disabled || field.readOnly || !current()) return;
    const document = field.ownerDocument;
    const { Option } = document.defaultView;
    const opener = (triggerEl && typeof triggerEl.focus === 'function' && triggerEl.isConnected)
      ? triggerEl
      : document.activeElement;
    const selStart = field.selectionStart;
    const selEnd = field.selectionEnd;
    const beforeSel = [selStart, selEnd, field.selectionDirection];
    const source = field.value;
    const selectedText = source.slice(selStart, selEnd);

    document.getElementById('insert-block-dialog')?.close();
    const dlg = document.createElement('dialog');
    dlg.id = 'insert-block-dialog';
    dlg.className = 'writing-tool-dialog insert-block-dialog';
    dlg.setAttribute('aria-labelledby', 'insert-block-title');

    const hdr = document.createElement('div');
    hdr.className = 'section-heading';
    const h2 = document.createElement('h2');
    h2.id = 'insert-block-title';
    h2.textContent = ui("可视化插入 Markdown 块");
    const closeBtn = document.createElement('button');
    closeBtn.type = 'button';
    closeBtn.textContent = ui("关闭");
    closeBtn.onclick = () => dlg.close();
    hdr.append(h2, closeBtn);

    const tabs = document.createElement('div');
    tabs.className = 'insert-block-tabs';
    tabs.setAttribute('role', 'tablist');
    tabs.setAttribute('aria-label', ui("插入块类型"));

    const formArea = document.createElement('div');
    formArea.className = 'writing-tool-form';
    const previewLabel = document.createElement('p');
    previewLabel.className = 'muted';
    previewLabel.textContent = ui("Markdown 预览");
    const previewPre = document.createElement('pre');
    previewPre.className = 'insert-block-preview';

    const insertBtn = document.createElement('button');
    insertBtn.type = 'button';
    insertBtn.className = 'primary';
    insertBtn.textContent = ui("插入到光标处");

    let activeTab = 'table';
    let currentBuilder = () => '';
    const tabDefs = [
      ['table', ui("表格")],
      ['code', ui("代码块")],
      ['callout', ui("提示框")],
      ['footnote', ui("脚注")],
      ['extra', ui("折叠 / 链接")]
    ];
    const tabBtns = new Map();

    const updatePreview = () => {
      previewPre.textContent = currentBuilder();
    };

    function renderTab(kind) {
      activeTab = kind;
      for (const [k, btn] of tabBtns) {
        btn.tabIndex = k === kind ? 0 : -1;
        btn.setAttribute('aria-selected', String(k === kind));
        btn.classList.toggle('is-active', k === kind);
      }
      formArea.replaceChildren();

      if (kind === 'table') {
        const rowControls = document.createElement('div');
        rowControls.className = 'area-actions';
        const colsSel = document.createElement('select');
        colsSel.setAttribute('aria-label', ui("列数"));
        for (let c = 2; c <= 6; c += 1) colsSel.append(new Option(c + ui(" 列"), String(c)));
        colsSel.value = '3';
        const rowsSel = document.createElement('select');
        rowsSel.setAttribute('aria-label', ui("行数"));
        for (let r = 1; r <= 8; r += 1) rowsSel.append(new Option(r + ui(" 行"), String(r)));
        rowsSel.value = '2';
        const alignSel = document.createElement('select');
        alignSel.setAttribute('aria-label', ui("对齐方式"));
        for (const [v, lbl] of [['left', ui("左对齐")], ['center', ui("居中对齐")], ['right', ui("右对齐")]]) {
          alignSel.append(new Option(lbl, v));
        }
        rowControls.append(colsSel, rowsSel, alignSel);
        const headersIn = document.createElement('input');
        headersIn.type = 'text';
        headersIn.placeholder = ui("可选自定义表头（逗号分隔，如：功能, NAS 版, 桌面版）");
        formArea.append(rowControls, headersIn);
        currentBuilder = () => Core.buildMarkdownTable({
          cols: Number(colsSel.value),
          rows: Number(rowsSel.value),
          align: alignSel.value,
          headers: headersIn.value.split(/[,，]/u).map(s => s.trim()).filter(Boolean)
        });
        for (const c of [colsSel, rowsSel, alignSel, headersIn]) c.addEventListener('input', updatePreview);
      } else if (kind === 'code') {
        const chips = document.createElement('div');
        chips.className = 'area-actions insert-block-chips';
        const langIn = document.createElement('input');
        langIn.type = 'text';
        langIn.placeholder = ui("语言标识（如 bash、swift、python、mermaid）");
        langIn.value = 'bash';
        for (const lang of ['bash', 'swift', 'javascript', 'python', 'yaml', 'json', 'sql', 'mermaid']) {
          const chip = document.createElement('button');
          chip.type = 'button';
          chip.textContent = lang;
          chip.onclick = () => { langIn.value = lang; updatePreview(); };
          chips.append(chip);
        }
        const codeIn = document.createElement('textarea');
        codeIn.rows = 4;
        codeIn.placeholder = ui("输入或粘贴代码…");
        codeIn.value = selectedText || '';
        formArea.append(chips, langIn, codeIn);
        currentBuilder = () => Core.buildCodeBlock({ language: langIn.value, code: codeIn.value });
        langIn.addEventListener('input', updatePreview);
        codeIn.addEventListener('input', updatePreview);
      } else if (kind === 'callout') {
        const kindSel = document.createElement('select');
        kindSel.setAttribute('aria-label', ui("提示框类型"));
        for (const [k, lbl] of [
          ['NOTE', 'NOTE · ' + ui("说明")],
          ['TIP', 'TIP · ' + ui("技巧")],
          ['IMPORTANT', 'IMPORTANT · ' + ui("重要")],
          ['WARNING', 'WARNING · ' + ui("警告")],
          ['CAUTION', 'CAUTION · ' + ui("注意")],
          ['LETTER', 'LETTER · ' + ui("信笺")]
        ]) kindSel.append(new Option(lbl, k));
        const titleIn = document.createElement('input');
        titleIn.type = 'text';
        titleIn.placeholder = ui("可选标题");
        const bodyIn = document.createElement('textarea');
        bodyIn.rows = 3;
        bodyIn.placeholder = ui("提示内容…");
        bodyIn.value = selectedText || '';
        formArea.append(kindSel, titleIn, bodyIn);
        currentBuilder = () => Core.buildCalloutBlock({ kind: kindSel.value, title: titleIn.value, body: bodyIn.value });
        for (const c of [kindSel, titleIn, bodyIn]) c.addEventListener('input', updatePreview);
      } else if (kind === 'footnote') {
        const nextNum = Core.nextFootnoteIndex(field.value);
        const info = document.createElement('p');
        info.className = 'muted';
        info.textContent = ui("将在光标处插入引用 ") + '[^' + nextNum + ']' + ui("，并在文末自动追加脚注定义。");
        const noteIn = document.createElement('textarea');
        noteIn.rows = 3;
        noteIn.placeholder = ui("输入脚注说明内容…");
        formArea.append(info, noteIn);
        currentBuilder = () => {
          const fn = Core.buildFootnoteInsertion({ bodyText: field.value, noteText: noteIn.value });
          return fn.reference + '\n\n...\n\n' + fn.definition;
        };
        noteIn.addEventListener('input', updatePreview);
        formArea._noteInput = noteIn;
      } else {
        const modeSel = document.createElement('select');
        modeSel.setAttribute('aria-label', ui("附加块类型"));
        modeSel.append(new Option(ui("折叠详情 (<details>)"), 'details'), new Option(ui("标准链接 ([文字](URL))"), 'link'));
        const firstIn = document.createElement('input');
        firstIn.type = 'text';
        const secondIn = document.createElement('textarea');
        secondIn.rows = 3;
        const syncLabels = () => {
          if (modeSel.value === 'details') {
            firstIn.placeholder = ui("折叠摘要标题（如：查看完整配置）");
            secondIn.placeholder = ui("折叠内部正文…");
            if (!secondIn.value && selectedText) secondIn.value = selectedText;
          } else {
            firstIn.placeholder = ui("链接显示文字");
            if (!firstIn.value && selectedText) firstIn.value = selectedText;
            secondIn.placeholder = ui("链接地址（https://… 或站内路径）");
          }
          updatePreview();
        };
        formArea.append(modeSel, firstIn, secondIn);
        currentBuilder = () => {
          if (modeSel.value === 'details') {
            return Core.buildDetailsBlock({ summary: firstIn.value, body: secondIn.value });
          }
          const label = firstIn.value.trim() || ui("链接文字");
          const href = secondIn.value.trim() || 'https://';
          return '[' + label.replace(/[\r\n]+/g, ' ') + '](' + href.replace(/\s+/g, '') + ')';
        };
        modeSel.onchange = syncLabels;
        firstIn.addEventListener('input', updatePreview);
        secondIn.addEventListener('input', updatePreview);
        syncLabels();
      }
      updatePreview();
    }

    for (const [k, lbl] of tabDefs) {
      const btn = document.createElement('button');
      btn.type = 'button';
      btn.setAttribute('role', 'tab');
      btn.textContent = lbl;
      btn.onclick = () => renderTab(k);
      tabBtns.set(k, btn);
      tabs.append(btn);
    }

    tabs.addEventListener('keydown', event => {
      const keys = [...tabBtns.keys()];
      const index = keys.indexOf(activeTab);
      const next = { ArrowRight: index + 1, ArrowLeft: index - 1, Home: 0, End: keys.length - 1 }[event.key];
      if (!Number.isInteger(next)) return;
      event.preventDefault();
      const target = keys[(next + keys.length) % keys.length];
      if (target !== activeTab) renderTab(target);
      tabBtns.get(target).focus();
    });

    let inserted = false;
    insertBtn.onclick = () => {
      if (!dlg.open || field.disabled || field.readOnly || !current() || field.value !== source) {
        dlg.close();
        notice(ui("原文已变化，请重新选择。"));
        return;
      }
      if (activeTab === 'footnote') {
        const fn = Core.buildFootnoteInsertion({ bodyText: field.value, noteText: formArea._noteInput?.value || '' });
        const before = field.value.slice(0, selEnd);
        const after = field.value.slice(selEnd);
        const tailSep = (before + fn.reference + after).endsWith('\n') ? '\n' : '\n\n';
        field.value = before + fn.reference + after + tailSep + fn.definition + '\n';
        const caretPos = selEnd + fn.reference.length;
        field.setSelectionRange(caretPos, caretPos);
      } else {
        const snippet = currentBuilder();
        const needsLeadingNL = selStart > 0 && field.value[selStart - 1] !== '\n' && activeTab !== 'extra';
        const needsTrailingNL = selEnd < field.value.length && field.value[selEnd] !== '\n' && activeTab !== 'extra';
        const wrapped = (needsLeadingNL ? '\n\n' : '') + snippet + (needsTrailingNL ? '\n\n' : '');
        field.setRangeText(wrapped, selStart, selEnd, 'end');
      }
      inserted = true;
      dlg.close();
      field.focus({ preventScroll: true });
      recordBodyEdit('format', beforeSel);
      editorChanged();
      renderCursor();
      notice(ui("已插入 Markdown 块。"));
    };

    dlg.addEventListener('click', e => { if (e.target === dlg) dlg.close(); });
    const disconnect = () => dlg.close();
    document.defaultView.addEventListener('workbench-disconnect', disconnect);
    dlg.addEventListener('close', () => {
      document.defaultView.removeEventListener('workbench-disconnect', disconnect);
      dlg.remove();
      if (!inserted && current() && opener && typeof opener.focus === 'function' && opener.isConnected) {
        opener.focus({ preventScroll: true });
      }
    });

    renderTab('table');
    dlg.append(hdr, tabs, formArea, previewLabel, previewPre, insertBtn);
    document.body.append(dlg);
    dlg.showModal();
    return dlg;
  }

  const blocks = { open: openInsertBlockDialog };
  if (typeof window !== 'undefined') window.RepoPressBlocks = blocks;
  if (typeof module !== 'undefined') module.exports = blocks;
})();
