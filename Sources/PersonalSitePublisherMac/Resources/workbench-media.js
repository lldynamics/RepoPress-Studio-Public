'use strict';

window.RepoPressAreas.register('images', async ctx => {
  const {root, api, isCurrent, notice, showDetail, read, save, onLeave, hasEdits, setDirty} = ctx;
  ctx.protectRecovery();
  root.innerHTML = `
    <div class="area-toolbar"><h2>图片</h2>
      <button type="button" data-action="refresh">刷新</button>
      <button type="button" data-action="import" disabled>导入图片…</button>
      <button type="button" data-action="repairs">失效引用</button>
      <button type="button" data-action="attachments">文章图片处理</button>
      <button type="button" data-action="audit"></button>
      <input type="file" multiple data-media="file" accept=".jpg,.jpeg,.png,.webp,.heic,.heif,.svg,image/jpeg,image/png,image/webp,image/heic,image/heif,image/svg+xml" hidden>
    </div>
    <div class="area-columns">
      <section class="area-list" aria-label="仓库图片">
        <div class="area-form"><label>图片目录 <select data-media="folder"></select></label>
          <div class="media-search"><label>搜索图片 <input type="search" data-media="search" placeholder="名称或路径"></label>
            <button type="button" data-action="clear-filters" hidden>清除筛选</button></div>
          <label>引用筛选 <select data-media="usage"><option value="">全部图片</option><option value="used">文章已使用</option><option value="unused">尚未使用</option></select></label></div>
        <p data-media="count" role="status" tabindex="-1"></p>
        <div class="media-grid" data-media="grid"></div>
        <div class="area-actions" data-media="pages" hidden>
          <button type="button" data-action="previous">上一页</button><span data-media="page"></span>
          <button type="button" data-action="next">下一页</button>
        </div>
      </section>
      <section class="area-detail" aria-label="图片详情" data-media="detail"><p class="area-empty" data-select-image>选择一张图片查看。</p></section>
    </div>`;
  localizeWorkbenchShell(root);
  const field = name => root.querySelector('[data-media="' + name + '"]');
  const action = name => root.querySelector('[data-action="' + name + '"]');
  action('audit').textContent = ui("资源与断链检查");
  const pageSize = 24;
  const thumbnails = new Map();
  let catalog;
  const view = read('view') || {};
  const chosen = new Set(view.chosen || []);
  let page = view.page || 0;
  let targetID = read('target') || '';
  field('search').value = view.query || '';
  field('usage').value = view.usage || '';
  onLeave(() => save('view',{page,usage:field('usage').value,query:field('search').value,folder:field('folder').value,
    selected:selected?.path,chosen:[...chosen]}));
  let renderID = 0;
  let detailID = 0;
  let selected = null;
  let galleryEdit = null;

  function node(type, text) {
    const result = document.createElement(type);
    result.textContent = text;
    return result;
  }

  function size(bytes) {
    if (bytes < 1024) return bytes + ' B';
    if (bytes < 1024 * 1024) return Math.round(bytes / 1024) + ' KiB';
    return (bytes / 1024 / 1024).toFixed(1) + ' MiB';
  }

  const allowedPreviewMimeTypes = new Set(['image/jpeg', 'image/png', 'image/webp', 'image/svg+xml']);

  async function imageSource(item, thumbnail) {
    const result = await api('media/preview', {path: item.path, thumbnail, scope: catalog.scope});
    if (!allowedPreviewMimeTypes.has(result.mimeType) || typeof result.image !== 'string' ||
        !result.image.length || !/^[a-zA-Z0-9+/=\s]+$/.test(result.image)) {
      throw new Error(ui("Mac 返回的预览不完整，请刷新后重试。"));
    }
    return 'data:' + result.mimeType + ';base64,' + result.image.replace(/\s+/g, '');
  }

  async function openImage(item, recoveredGallery = null) {
    showDetail();
    closeGallery();
    selected = item;
    const request = ++detailID;
    const detail = field('detail');
    for (const button of field('grid').querySelectorAll('button')) {
      button.setAttribute('aria-pressed', String(button.dataset.path === item.path));
    }
    const status = node('p', item.previewable ? ui("正在读取预览…") : ui("此格式可在 Mac 图片工作区中预览。"));
    status.setAttribute('role', 'status');
    detail.replaceChildren(node('h3', item.name), node('p', item.path), node('p', size(item.bytes)), status);
    const picker = node('select');
    picker.setAttribute('aria-label', ui("目标文章"));
    const actions = node('div'); actions.className = 'area-actions';
    const scope = catalog.scope;
    function renderTargetActions() {
      for (const button of actions.querySelectorAll('button')) button.disabled = !picker.value;
    }
    async function targets() {
      const data = await api('media/targets', {scope});
      if (!isCurrent() || request !== detailID) return;
      picker.replaceChildren(new Option(ui("选择目标文章"), ''), ...data.drafts.map(draft => {
        const option = new Option(draft.title || ui("无标题文章"), draft.id);
        option.dataset.version = draft.version;
        return option;
      }));
      const preferred = recoveredGallery?.id || targetID;
      if (data.drafts.some(d => d.id === preferred)) picker.value = preferred;
      renderTargetActions();
    }
    actions.append(picker);
    const uses = node('div', '');
    uses.className = 'area-actions';
    function showUses(asset) {
      uses.replaceChildren(node('span', asset?.uses?.length ? ui("已用于：") : ui("没有文章登记这张图片。")));
      if (!asset?.articles && asset?.uses?.length) uses.append(asset.uses.join('、'));
      for (const article of asset?.articles || []) {
        const link = node('button', article.title || ui("无标题文章"));
        link.type = 'button';
        link.onclick = () => ctx.openWriting(article.id);
        uses.append(link);
      }
    }
    showUses(item);
    detail.append(uses);
    for (const [label, route] of [[ui("加入文章"), 'attach'], [ui("设为文章封面"), 'cover'], [ui("勾选图片加入文章"),'batch']]) {
      const control = node('button', label);
      control.disabled = true;
      control.onclick = () => run(async () => {
        const opt = picker.selectedOptions[0];
        if (!opt?.value) return;
        if (hasEdits(opt.value)) throw Error(ui("目标文章有浏览器草稿，请先保存。"));
        if (route==='batch' && !chosen.size) throw Error(ui("请勾选要处理的图片。"));
        const result = await api('media/' + (route==='batch'?'attach':route), {scope,id:opt.value,version:opt.dataset.version,
          ...(route==='batch'?{paths:[...chosen]}:{path:item.path})});
        if (route==='batch') chosen.clear();
        const updated=await api('media/list',{}); catalog=updated; render();
        showUses(catalog.images.find(asset => asset.path === item.path));
        await targets();
        notice(result.message);
      }, true);
      actions.append(control);
    }
    const gallery = node('button', ui("整理文章图集"));
    gallery.onclick = () => run(openGallery, true);
    async function openGallery() {
      const option = picker.selectedOptions[0];
      if (!option?.value) return;
      const target = {scope, id:option.value, version:option.dataset.version};
      const result = await api('media/gallery', target);
      if (!isCurrent() || request !== detailID) return;
      const copy = readGallery(scope, target.id);
      const rows = copy ? copy.images : result.images;
      const editor = node('section', '');
      editor.dataset.gallery = '';
      closeGallery();
      const status = node('p', '');
      status.setAttribute('role', 'status');
      galleryEdit = {target:{...target, version:copy?.version || target.version}, rows, itemPath:item.path,
        editor, status, changed:Boolean(copy), stale:Boolean(copy && copy.version !== target.version)};
      const edit = galleryEdit;
      detail.append(editor);
      if (copy) checkpointGallery(edit);
      redraw();

      function redraw() {
        editor.replaceChildren(status);
        if (!rows.length) {
          editor.append(node('p', ui("正文中没有可整理的独立图片。")));
          return;
        }
        rows.forEach((row, index) => {
          const group = node('fieldset', '');
          group.append(node('legend', row.source));
          const label = node('label', ui("图注")), caption = node('input', '');
          caption.value = row.caption;
          caption.oninput = () => { row.caption = caption.value; checkpointGallery(edit); };
          label.append(caption);
          group.append(label);
          function move(from, to) {
            rows.splice(to, 0, rows.splice(from, 1)[0]);
            checkpointGallery(edit);
            redraw();
          }
          for (const [delta,title] of [[-1,ui("上移")], [1,ui("下移")]]) {
            const button = node('button', title);
            button.disabled = !rows[index + delta];
            button.onclick = () => move(index, index + delta);
            group.append(button);
          }
          group.draggable = true;
          group.ondragstart = event => event.dataTransfer.setData('text/plain', String(row.index));
          group.ondragover = event => event.preventDefault();
          group.ondrop = event => {
            event.preventDefault();
            const from = rows.findIndex(row => String(row.index) === event.dataTransfer.getData('text/plain'));
            if (from >= 0 && from !== index) move(from, index);
          };
          editor.append(group);
        });
        const done = edit.submit = node('button', ui("保存图集"));
        done.disabled = edit.stale;
        done.onclick = () => run(async () => { await saveGallery(edit); await targets(); });
        editor.append(done);
      }
    }
    actions.append(gallery);
    picker.onchange = () => {
      const next = picker.value;
      picker.value = targetID;
      run(() => {
        closeGallery();
        picker.value = targetID = next;
        save('target', next);
        renderTargetActions();
      }, true);
    };
    detail.append(actions);
    const loadTargets = async () => {
      await targets();
      if (recoveredGallery && picker.value === recoveredGallery.id) {
        targetID = picker.value;
        await openGallery();
      }
      recoveredGallery = null;
    };
    await loadTargets().catch(error => { if (isCurrent() && request === detailID) notice(error.message); });
    if (!item.previewable || !isCurrent() || request !== detailID) return;
    try {
      const source = await imageSource(item, false);
      if (!isCurrent() || request !== detailID) return;
      const image = document.createElement('img');
      image.alt = item.name;
      image.src = source;
      image.className = 'media-preview';
      status.replaceWith(image);
    } catch (error) {
      if (isCurrent() && request === detailID) status.textContent = error.message;
    }
  }

  const emptyState = node('div', '');
  emptyState.className = 'area-empty';
  const emptyMessage = node('p', '');
  const clearFilters = action('clear-filters');
  clearFilters.addEventListener('pointerdown', event => {
    if (event.pointerType === 'touch' && document.activeElement === field('search')) event.preventDefault();
  });
  clearFilters.onclick = () => {
    field('search').value = '';
    field('usage').value = '';
    page = 0;
    render();
    field('count').focus();
  };
  const importImages = node('button', ui("导入图片…"));
  importImages.type = 'button';
  importImages.onclick = () => action('import').click();
  emptyState.append(emptyMessage, importImages);

  function render() {
    const request = ++renderID;
    const folder = field('folder').value;
    const term = field('search').value.trim().toLocaleLowerCase();
    const images = catalog.images.filter(item => item.path.startsWith(folder + '/') &&
      (!term || item.path.toLocaleLowerCase().includes(term)) &&
      (!field('usage').value || (field('usage').value==='used') === Boolean(item.uses?.length)));
    const totalPages = Math.max(1, Math.ceil(images.length / pageSize));
    page = Math.min(page, totalPages - 1);
    field('count').textContent = images.length + ui(" 张图片") + (catalog.truncated ? ui("（Mac 清单已达扫描上限）") : '');
    field('pages').hidden = totalPages === 1;
    field('page').textContent = (page + 1) + ' / ' + totalPages;
    action('previous').disabled = page === 0;
    action('next').disabled = page === totalPages - 1;
    const grid = field('grid');
    if (images.length) grid.replaceChildren();
    if (selected && !galleryEdit?.changed && !images.some(item => item.path === selected.path)) {
      closeGallery();
      selected = null;
      detailID++;
      const hint = node('p', ui("选择一张图片查看。"));
      hint.className = 'area-empty';
      hint.dataset.selectImage = '';
      field('detail').replaceChildren(hint);
    }

    const hint = field('detail').querySelector('[data-select-image]');
    if (hint) hint.hidden = images.length === 0;
    const filtered = Boolean(term || field('usage').value);
    clearFilters.hidden = !filtered;
    if (!images.length) {
      emptyMessage.textContent = filtered ? ui("没有符合筛选条件的图片。") : ui("当前目录没有图片。");
      importImages.hidden = filtered;
      if (emptyState.parentNode !== grid) grid.replaceChildren(emptyState);
    }
    const pending = [];
    for (const item of images.slice(page * pageSize, (page + 1) * pageSize)) {
      const button = node('button', '');
      button.type = 'button';
      button.dataset.path = item.path;
      button.setAttribute('aria-pressed', String(item.path === selected?.path));
      if (item.previewable) {
        const img = document.createElement('img');
        img.alt = '';
        if (thumbnails.has(item.path)) img.src = thumbnails.get(item.path);
        else pending.push({item, img});
        button.append(img);
      }
      button.append(node('span', item.name));
      button.addEventListener('click', () => run(() => openImage(item), true));
      const tile=node('div',''), label=node('label',''), check=node('input','');
      check.type='checkbox'; check.checked=chosen.has(item.path); check.setAttribute('aria-label',ui("勾选 ")+item.name);
      check.onchange=()=>check.checked?chosen.add(item.path):chosen.delete(item.path);
      label.append(check,document.createTextNode(ui("勾选")));tile.append(button,label);grid.append(tile);
    }
    async function fill() {
      while (isCurrent() && request === renderID && pending.length) {
        const {item, img} = pending.shift();
        try {
          const source = await imageSource(item, true);
          if (!isCurrent() || request !== renderID) return;
          if (thumbnails.size >= 48) thumbnails.delete(thumbnails.keys().next().value);
          thumbnails.set(item.path, source);
          img.src = source;
        } catch { img.remove(); }
      }
    }
    void fill();
    void fill();
  }

  async function refresh(focusPath) {
    const response = await api('media/list', {});
    catalog = response;
    const folder = field('folder');
    const previous = folder.value || view.folder;
    folder.replaceChildren(...catalog.directories.map(path => {
      const option = node('option', path === catalog.root ? ui("全部图片 · ") + path : path);
      option.value = path;
      return option;
    }));
    folder.value = catalog.directories.includes(previous) ? previous : catalog.root;
    thumbnails.clear();
    detailID++;
    selected = null;
    closeGallery();
    const hint = node('p', ui("选择一张图片查看。"));
    hint.className = 'area-empty';
    hint.dataset.selectImage = '';
    field('detail').replaceChildren(hint);
    render();
    const recovered = readGallery(catalog.scope, ctx.readCheckpoint(gallerySelectionKey(catalog.scope)));
    const selectedPath = recovered?.itemPath || focusPath;
    const focus = catalog.images.find(item => item.path === selectedPath) || (recovered && catalog.images[0]);
    if (focus) await openImage(focus, recovered);
  }

  async function run(operation, leavesEdits = false) {
    if (root.inert || !isCurrent()) return;
    root.inert = true;
    root.setAttribute('aria-busy', 'true');
    action('refresh').disabled = action('import').disabled = true;
    try { if (!leavesEdits || await confirmMediaLeave()) await operation(); }
    catch (error) { if (isCurrent()) notice(error.message); }
    finally {
      root.inert = false;
      root.removeAttribute('aria-busy');
      action('refresh').disabled = false;
      action('import').disabled = !catalog;
    }
  }
  const captionKey = (draftID, imageID) => JSON.stringify([draftID, imageID]);
  const pendingCaptions = new Map((read('attachmentEdits') || []).map(edit => [captionKey(edit.draftID, edit.id), edit]));
  const galleryKey = (scope, id) => 'gallery:' + scope + ':' + id;
  const gallerySelectionKey = scope => 'gallery-selection:' + scope;
  function readGallery(scope, id) {
    if (typeof id !== 'string' || !id) return null;
    const copy = ctx.readCheckpoint(galleryKey(scope, id));
    return copy && copy.id === id && typeof copy.version === 'string' &&
      Array.isArray(copy.images) && copy.images.every(row => row && Number.isInteger(row.index) &&
        typeof row.source === 'string' && typeof row.caption === 'string') ? copy : null;
  }
  function syncDirty() { setDirty(Boolean(pendingCaptions.size || galleryEdit?.changed)); }
  function closeGallery(forget = false) {
    if (galleryEdit && forget) {
      const { id, scope } = galleryEdit.target;
      ctx.saveCheckpoint(galleryKey(scope, id), null);
      if (ctx.readCheckpoint(gallerySelectionKey(scope)) === id) ctx.saveCheckpoint(gallerySelectionKey(scope), null);
    }
    galleryEdit?.editor.remove();
    galleryEdit = null;
    syncDirty();
  }
  function checkpointGallery(edit) {
    edit.changed = true;
    const {id, version, scope} = edit.target;
    const durable = ctx.saveCheckpoint(galleryKey(scope, id), {
      id, version, itemPath:edit.itemPath, images:edit.rows.map(row => ({...row}))
    });
    ctx.saveCheckpoint(gallerySelectionKey(scope), id);
    edit.status.textContent = edit.stale ? ui("Mac 上的图集已变化。请核对保留的浏览器副本。") :
      durable ? ui("图集修改已在此标签页暂存。") : ui("浏览器无法暂存图集。请先保存再关闭页面。");
    syncDirty();
  }
  async function saveGallery(edit) {
    if (edit.stale) throw Error(ui("Mac 上的图集已变化。请核对保留的浏览器副本。"));
    if (hasEdits(edit.target.id)) throw Error(ui("目标文章有浏览器草稿，请先保存。"));
    try { await api('media/gallery-save', {...edit.target, images:edit.rows}); }
    catch (error) {
      if (error.status === 409 && isCurrent()) {
        edit.stale = true;
        checkpointGallery(edit);
        if (edit.submit) edit.submit.disabled = true;
      }
      throw error;
    }
    closeGallery(true);
    notice(ui("图集已保存。"));
  }
  function checkpointCaptions() {
    save('attachmentEdits', [...pendingCaptions.values()]);
    syncDirty();
  }
  async function saveCaption(edit) {
    if (hasEdits(edit.draftID)) throw Error(ui("目标文章有浏览器草稿，请先保存。"));
    const {drafts} = await api('media/attachments', {scope:catalog.scope});
    const draft = drafts.find(item => item.id === edit.draftID);
    const image = draft?.images.find(item => item.id === edit.id);
    if (!image || image.alt !== edit.baseAlt || image.caption !== edit.baseCaption) {
      throw Error(ui("Mac 上的图片说明已变化。输入已保留，请核对后再保存。"));
    }
    await api('media/process', {scope:catalog.scope, id:draft.id, version:draft.version, attachments:[edit.id],
      operation:'edit', alt:edit.alt, caption:edit.caption});
    pendingCaptions.delete(captionKey(edit.draftID, edit.id));
    checkpointCaptions();
  }
  async function confirmMediaLeave() {
    if (!galleryEdit?.changed && !pendingCaptions.size) return true;
    return ctx.confirmEdits({
      title: galleryEdit?.changed ? ui("图集修改尚未保存") : ui("图片说明尚未保存"),
      async save() {
        if (galleryEdit?.changed) await saveGallery(galleryEdit);
        for (const edit of pendingCaptions.values()) await saveCaption(edit);
      },
      discard() {
        closeGallery(true);
        pendingCaptions.clear();
        checkpointCaptions();
      }
    });
  }
  ctx.beforeLeave(() => !root.inert && confirmMediaLeave());
  async function showAttachments(preferredID, selectedID) {
    const result = await api('media/attachments', {scope: catalog.scope});
    if (!isCurrent()) return;
    detailID++;
    showDetail();
    closeGallery();
    const detail = field('detail');
    const picker = node('select', '');
    picker.setAttribute('aria-label', ui("选择含图片的文章"));
    picker.replaceChildren(...result.drafts.map(d => new Option(d.title || ui("无标题文章"), d.id)));
    if (result.drafts.some(item => item.id === preferredID)) picker.value = preferredID;
    const form = node('div', '');
    form.className = 'area-form';
    detail.replaceChildren(node('h3', ui("文章图片处理")), picker, form);
    if (!result.drafts.length) {
      detail.replaceChildren(node('p', ui("当前站点没有可处理的文章附件。")));
      return;
    }
    function renderForm() {
      const draft = result.drafts.find(d => d.id === picker.value);
      const selection = new Set();
      form.replaceChildren();
      for (const item of draft.images) {
        const label = node('label', '');
        const check = document.createElement('input');
        check.type = 'checkbox';
        if (item.id === selectedID) { check.checked = true; selection.add(item.id); }
        check.onchange = () => check.checked ? selection.add(item.id) : selection.delete(item.id);
        label.append(check, document.createTextNode(' ' + item.name));
        form.append(label);
      }
      const alt = node('input', '');
      const caption = node('input', '');
      const altLabel = node('label', ui("替代文字"));
      const captionLabel = node('label', ui("图注"));
      altLabel.append(alt);
      captionLabel.append(caption);
      function syncFields() {
        const item = selection.size === 1 && draft.images.find(image => selection.has(image.id));
        const values = item && (pendingCaptions.get(captionKey(draft.id, item.id)) || item);
        alt.value = values?.alt || '';
        caption.value = values?.caption || '';
        alt.disabled = caption.disabled = !item;
        for (const [op, control] of buttons) control.disabled = op === 'edit' ? !item : !selection.size;
      }
      for (const checkbox of form.querySelectorAll('input')) checkbox.addEventListener('change', syncFields);
      const buttons = new Map();
      function rememberFields() {
        const item = draft.images.find(image => selection.has(image.id));
        if (!item || selection.size !== 1) return;
        const prior = pendingCaptions.get(captionKey(draft.id, item.id));
        const baseAlt = prior?.baseAlt ?? item.alt, baseCaption = prior?.baseCaption ?? item.caption;
        if (alt.value === baseAlt && caption.value === baseCaption) pendingCaptions.delete(captionKey(draft.id, item.id));
        else pendingCaptions.set(captionKey(draft.id, item.id), {id:item.id, draftID:draft.id, baseAlt, baseCaption, alt:alt.value, caption:caption.value});
        checkpointCaptions();
      }
      alt.addEventListener('input', rememberFields);
      caption.addEventListener('input', rememberFields);
      form.append(altLabel, captionLabel);
      for (const [operation, title] of [['edit', ui("保存所选图片说明")], ['fill', ui("批量补全缺失说明")], ['jpeg', ui("压缩所选 JPEG")]]) {
        const button = node('button', title);
        button.type = 'button';
        buttons.set(operation, button);
        button.onclick = () => run(async () => {
          if (hasEdits(draft.id)) throw new Error(ui("目标文章有浏览器草稿，请先保存。"));
          if (!selection.size || (operation === 'edit' && selection.size !== 1))
            throw new Error(operation === 'edit' ? ui("请选择一张图片编辑说明。") : ui("请勾选要处理的图片。"));
          if (!window.confirm(title + '（' + selection.size + ui(" 张）？"))) return;
          if (operation !== 'edit' && !await confirmMediaLeave()) return;
          root.inert = true;
          try {
            if (operation === 'edit' && pendingCaptions.has(captionKey(draft.id, [...selection][0]))) {
              await saveCaption(pendingCaptions.get(captionKey(draft.id, [...selection][0])));
              await showAttachments(draft.id, [...selection][0]);
              notice(ui("已保存"));
              return;
            }
            const response = await api('media/process', {scope: catalog.scope, id: draft.id, version: draft.version,
              attachments: [...selection], operation, alt: alt.value, caption: caption.value});
            await showAttachments(draft.id);
            notice(response.message);
          } finally { root.inert = false; }
        });
        form.append(button);
      }
      syncFields();
    }
    picker.addEventListener('change', renderForm);
    renderForm();
  }
  async function showRepairs() {
    const scope = catalog.scope;
    const {items} = await api('media/repair-list',{scope});
    if (!isCurrent()) return;
    closeGallery();
    const detail = field('detail'); showDetail(); detail.replaceChildren(node('h3',ui('失效引用')));
    if (!items.length) detail.append(node('p',ui('没有可修复的失效引用。')));
    for (const item of items) {
      const row = node('section',''), target = node('select',''), preview = node('button',ui('预览替换'));
      target.setAttribute('aria-label',ui('替换为'));
      for (const image of catalog.images) target.append(new Option(image.path,image.path));
      preview.disabled = !target.options.length;
      preview.onclick = () => run(async () => {
        const proposal = await api('media/repair-preview',{scope,reference:item.id,replacement:target.value});
        if (!window.confirm(proposal.from + ' → ' + proposal.to + '？')) return;
        await api('media/repair-confirm',{scope,ticket:proposal.ticket,confirmed:true});
        await showRepairs();
      });
      row.append(node('p',item.path + ' · ' + item.line + ' · ' + item.original),target,preview); detail.append(row);
    }
  }
  async function showAudit() {
    const payload = catalog?.scope ? {scope: catalog.scope} : {};
    const result = await api('media/audit', payload);
    if (!isCurrent()) return;
    detailID++;
    showDetail();
    closeGallery();
    const detail = field('detail');
    const panel = document.createElement('section');
    panel.className = 'media-audit-panel';

    const summary = document.createElement('div');
    summary.className = 'media-audit-summary';
    const totalCount = Number(result?.totalAssetCount ?? 0);
    const totalBytes = Number(result?.totalBytes ?? 0);
    const orphanedCount = Number(result?.orphanedCount ?? 0);
    summary.append(
      node('p', ui("资源总数：") + totalCount),
      node('p', ui("总大小：") + size(totalBytes)),
      node('p', ui("未引用资源：") + orphanedCount)
    );
    panel.append(summary);

    const orphanedPaths = Array.isArray(result?.orphanedPaths) ? result.orphanedPaths : [];
    if (orphanedPaths.length) {
      const details = document.createElement('details');
      details.className = 'media-audit-orphans';
      const summaryEl = node('summary', ui("未引用资源路径") + ' (' + orphanedPaths.length + ')');
      const list = document.createElement('ul');
      for (const path of orphanedPaths) {
        list.append(node('li', String(path)));
      }
      details.append(summaryEl, list);
      panel.append(details);
    } else {
      const emptyOrphans = node('p', ui("没有未引用的孤立资源。"));
      emptyOrphans.className = 'area-empty';
      panel.append(emptyOrphans);
    }

    const brokenHeading = node('h4', ui("断链与失效引用"));
    panel.append(brokenHeading);
    const brokenRefs = Array.isArray(result?.brokenReferences) ? result.brokenReferences : [];
    if (brokenRefs.length) {
      const list = document.createElement('div');
      list.className = 'media-audit-broken-list';
      for (const item of brokenRefs) {
        const card = document.createElement('button');
        card.type = 'button';
        card.className = 'broken-ref-card';
        const title = node('strong', item.draftTitle || item.path || ui("无标题文章"));
        title.className = 'broken-ref-title';
        const lineText = typeof item.line === 'number' && item.line > 0
          ? ' · ' + ui("第 ") + item.line + ui(" 行")
          : '';
        const location = node('small', String(item.rawPath || '') + lineText);
        location.className = 'broken-ref-location';
        const message = node('span', String(item.message || ''));
        message.className = 'broken-ref-message';
        card.append(title, location, message);
        card.disabled = !item.draftID;
        card.addEventListener('click', () => {
          if (item.draftID && typeof ctx.openWriting === 'function') {
            void ctx.openWriting(item.draftID);
          }
        });
        list.append(card);
      }
      panel.append(list);
    } else {
      const emptyBroken = node('p', ui("未发现断链或失效引用。"));
      emptyBroken.className = 'area-empty';
      panel.append(emptyBroken);
    }

    detail.replaceChildren(node('h3', ui("资源与断链检查")), panel);
  }
  action('audit').addEventListener('click', () => { run(showAudit, true); });
  action('repairs').onclick = () => { if (catalog) run(showRepairs, true); };
  action('attachments').addEventListener('click', () => { if (catalog) run(showAttachments, true); });
  action('refresh').addEventListener('click', () => run(() => refresh(), true));
  field('search').addEventListener('input', () => { if (catalog) { page = 0; render(); } });
  field('usage').addEventListener('change',()=>{ if(catalog){ page=0;render(); } });
  field('folder').addEventListener('change', () => { if (catalog) { page = 0; render(); } });
  action('previous').addEventListener('click', () => { page--; render(); });
  action('next').addEventListener('click', () => { page++; render(); });
  action('import').addEventListener('click', () => field('file').click());
  function importFiles(files) {
    if (!files.length || !catalog) return;
    const directory = field('folder').value;
    const scope = catalog.scope;
    run(async () => {
      if (!await confirmMediaLeave()) return;
      const failures = [];
      let lastPath;
      let imported = 0;
      for (const file of files) {
        if (!isCurrent()) break;
        try {
          const name = window.RepoPressAreas.imageUploadName(file, true);
          if (!name) {
            throw new Error(ui("请选择不超过 6 MiB 的 PNG、JPEG、WebP、HEIC 或 SVG 图片。"));
          }
          const data = await new Promise((resolve, reject) => {
            const reader = new FileReader();
            reader.onload = () => resolve(String(reader.result).split(',')[1]);
            reader.onerror = () => reject(new Error(ui("无法读取所选图片。")));
            reader.readAsDataURL(file);
          });
          const result = await api('media/import', {
            directory, scope, name, data, autoRename: true, allowSVG: true
          });
          imported++;
          lastPath = result.path;
        } catch (error) { failures.push(file.name + '：' + error.message); }
      }
      if (!isCurrent()) return;
      notice(ui("已导入 ") + imported + ui(" 张。") + failures.join('；'));
      field('search').value = '';
      field('folder').value = directory;
      await refresh(lastPath);
    });
  }
  field('file').addEventListener('change', event => {
    const files = [...event.target.files];
    event.target.value = '';
    importFiles(files);
  });
  const grid = field('grid');
  const hasDraggedFiles = event => Boolean(event.dataTransfer && [...event.dataTransfer.types].includes('Files'));
  grid.addEventListener('dragenter', event => {
    if (!catalog || !hasDraggedFiles(event)) return;
    event.preventDefault();
    grid.classList.add('media-dropzone', 'dragover');
  });
  grid.addEventListener('dragover', event => {
    if (!catalog || !hasDraggedFiles(event)) return;
    event.preventDefault();
    if (event.dataTransfer) event.dataTransfer.dropEffect = 'copy';
    grid.classList.add('media-dropzone', 'dragover');
  });
  grid.addEventListener('dragleave', event => {
    if (event.relatedTarget && grid.contains(event.relatedTarget)) return;
    grid.classList.remove('media-dropzone', 'dragover');
  });
  grid.addEventListener('drop', event => {
    grid.classList.remove('media-dropzone', 'dragover');
    if (!catalog || !hasDraggedFiles(event)) return;
    event.preventDefault();
    importFiles([...(event.dataTransfer?.files || [])]);
  });
  await run(async () => {
    await refresh(view.selected);
    if (pendingCaptions.size && !galleryEdit?.changed) {
      const edit = pendingCaptions.values().next().value;
      await showAttachments(edit.draftID, edit.id);
    }
  });
});
