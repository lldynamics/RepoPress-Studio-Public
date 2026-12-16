'use strict';

window.RepoPressAreas.register('images', async ctx => {
  const {root, api, isCurrent, notice, showDetail, read, save, onLeave, hasEdits, setDirty} = ctx;
  ctx.protectRecovery();
  root.classList.add('media-workspace');
  root.innerHTML = `
    <header class="area-toolbar library-topbar media-topbar">
      <button type="button" class="library-sidebar-toggle" data-action="toggle-sidebar">目录</button>
      <h1>图片</h1>
      <div class="media-search media-topbar-search">
        <input type="search" data-media="search" placeholder="搜索图片名称或路径" aria-label="搜索图片">
        <button type="button" data-action="clear-filters" hidden>清除筛选</button>
      </div>
      <div class="area-actions media-topbar-actions">
        <button type="button" class="primary" data-action="import" disabled>导入图片…</button>
        <button type="button" data-action="attachments">文章图片处理</button>
        <button type="button" data-action="repairs">失效引用</button>
        <button type="button" data-action="audit"></button>
        <button type="button" data-action="refresh">刷新</button>
      </div>
      <input type="file" multiple data-media="file" accept=".jpg,.jpeg,.png,.webp,.heic,.heif,.svg,image/jpeg,image/png,image/webp,image/heic,image/heif,image/svg+xml" hidden>
    </header>
    <div class="area-columns media-body">
      <aside class="library-sidebar media-sidebar" aria-label="图片目录导航">
        <div class="media-sidebar-tree" data-media="sidebar-tree"></div>
        <div class="media-sidebar-selects">
          <label>图片目录 <select data-media="folder"></select></label>
          <label>引用筛选 <select data-media="usage"><option value="">全部图片</option><option value="used">文章已使用</option><option value="unused">尚未使用</option></select></label>
        </div>
      </aside>
      <section class="area-list media-grid-pane" aria-label="仓库图片">
        <nav class="media-breadcrumb" data-media="breadcrumb" aria-label="图片目录路径"></nav>
        <div class="media-grid-header">
          <div class="media-grid-heading">
            <h2 data-media="folder-title">全部图片</h2>
            <p data-media="count" class="library-list-count" role="status" tabindex="-1"></p>
          </div>
          <div class="media-grid-tools">
            <label class="media-subfolders-toggle"><input type="checkbox" data-media="subfolders" checked> <span>含子目录</span></label>
            <label class="media-subfolders-toggle" data-media="auto-webp-wrap" hidden><input type="checkbox" data-media="auto-webp"> <span>上传自动转 WebP</span></label>
            <select data-media="sort" aria-label="排序方式">
              <option value="name">名称 A→Z</option>
              <option value="sizeDesc">大小从大到小</option>
              <option value="usedDesc">引用数优先</option>
              <option value="path">路径 A→Z</option>
            </select>
            <div class="media-layout-switch" role="group" aria-label="显示模式">
              <button type="button" data-action="layout-grid" aria-pressed="true">网格视图</button>
              <button type="button" data-action="layout-list" aria-pressed="false">列表视图</button>
            </div>
            <button type="button" class="text-button" data-action="select-page" hidden>全选本页</button>
            <span class="media-chosen-badge" data-media="chosen-count" hidden></span>
            <button type="button" class="text-button" data-action="copy-chosen-md" hidden>复制所选 Markdown</button>
            <button type="button" class="text-button" data-action="clear-chosen" hidden>取消勾选</button>
          </div>
        </div>
        <div class="library-kind-pills media-usage-pills" data-media="usage-pills"></div>
        <div class="library-file-drop-hint" data-media="drop-hint" hidden>松开鼠标导入图片到当前目录</div>
        <div class="media-grid-scroll">
          <div class="media-grid" data-media="grid"></div>
        </div>
        <div class="area-actions library-pagination" data-media="pages" hidden>
          <button type="button" data-action="previous">上一页</button><span data-media="page"></span>
          <button type="button" data-action="next">下一页</button>
        </div>
        <footer class="media-status-bar" data-media="status-bar"></footer>
      </section>
      <section class="area-detail media-inspector-pane" aria-label="图片详情" data-media="detail"><p class="area-empty" data-select-image>选择一张图片查看。</p></section>
    </div>`;
  localizeWorkbenchShell(root);
  const field = name => root.querySelector('[data-media="' + name + '"]');
  const action = name => root.querySelector('[data-action="' + name + '"]');
  action('audit').textContent = ui("资源与断链检查");
  field('breadcrumb').setAttribute('aria-label', ui("图片目录路径"));
  field('subfolders').parentElement.querySelector('span').textContent = ui("含子目录");
  const autoWebpWrap = field('auto-webp-wrap');
  const autoWebpCheck = field('auto-webp');
  if (autoWebpWrap && autoWebpCheck) {
    autoWebpWrap.querySelector('span').textContent = ui("上传自动转 WebP");
    autoWebpWrap.hidden = document.documentElement.dataset.workbenchHost !== 'linux';
    try { autoWebpCheck.checked = localStorage.getItem('repopress.autoWebP') === '1'; } catch {}
    autoWebpCheck.addEventListener('change', () => {
      try { localStorage.setItem('repopress.autoWebP', autoWebpCheck.checked ? '1' : '0'); } catch {}
    });
  }
  field('sort').setAttribute('aria-label', ui("排序方式"));
  field('sort').replaceChildren(
    new Option(ui("名称 A→Z"), 'name'),
    new Option(ui("大小从大到小"), 'sizeDesc'),
    new Option(ui("引用数优先"), 'usedDesc'),
    new Option(ui("路径 A→Z"), 'path')
  );
  action('layout-grid').parentElement.setAttribute('aria-label', ui("显示模式"));
  action('layout-grid').textContent = ui("网格视图");
  action('layout-list').textContent = ui("列表视图");
  action('copy-chosen-md').textContent = ui("复制所选 Markdown");
  const pageSize = 24;
  const thumbnails = new Map();
  let catalog;
  const view = read('view') || {};
  const chosen = new Set(view.chosen || []);
  let page = view.page || 0;
  let layoutMode = view.layout === 'list' ? 'list' : 'grid';
  let currentFilteredImages = [];
  let currentPageImages = [];
  let targetID = read('target') || '';
  field('search').value = view.query || '';
  field('usage').value = view.usage || '';
  field('subfolders').checked = view.subfolders !== false;
  field('sort').value = ['name', 'sizeDesc', 'usedDesc', 'path'].includes(view.sort) ? view.sort : 'name';

  let activeMenu = null;
  function dismissMenu() {
    if (!activeMenu) return;
    activeMenu.remove();
    activeMenu = null;
  }
  function openMediaMenu(x, y, entries) {
    dismissMenu();
    const menu = document.createElement('div');
    menu.className = 'workbench-context-menu';
    menu.setAttribute('role', 'menu');
    for (const entry of entries) {
      if (entry.separator) {
        const sep = document.createElement('div');
        sep.className = 'workbench-context-sep';
        menu.append(sep);
        continue;
      }
      const btn = node('button', entry.label);
      btn.type = 'button';
      btn.className = 'workbench-context-item' + (entry.checked ? ' is-checked' : '');
      btn.setAttribute('role', 'menuitem');
      btn.addEventListener('click', () => { dismissMenu(); entry.action(); });
      menu.append(btn);
    }
    menu.style.visibility = 'hidden';
    document.body.append(menu);
    const rect = menu.getBoundingClientRect();
    menu.style.left = Math.max(8, Math.min(x, window.innerWidth - rect.width - 8)) + 'px';
    menu.style.top = Math.max(8, Math.min(y, window.innerHeight - rect.height - 8)) + 'px';
    menu.style.visibility = 'visible';
    activeMenu = menu;
  }
  const onMenuOutside = event => { if (activeMenu && !activeMenu.contains(event.target)) dismissMenu(); };
  const onMenuEsc = event => { if (event.key === 'Escape' && activeMenu) dismissMenu(); };
  document.addEventListener('pointerdown', onMenuOutside);
  document.addEventListener('keydown', onMenuEsc);
  const mediaScrim = document.createElement('div');
  mediaScrim.className = 'drawer-scrim';
  mediaScrim.hidden = true;
  mediaScrim.addEventListener('click', () => {
    root.classList.remove('sidebar-open');
    mediaScrim.hidden = true;
  });
  root.querySelector('.media-body')?.append(mediaScrim);
  const syncMediaScrim = () => {
    const open = root.classList.contains('sidebar-open');
    action('toggle-sidebar')?.setAttribute('aria-expanded', String(open));
    mediaScrim.hidden = !(open && window.innerWidth >= 651 && window.innerWidth <= 959);
  };
  syncMediaScrim();
  const mediaScrimObserver = new MutationObserver(syncMediaScrim);
  mediaScrimObserver.observe(root, { attributes: true, attributeFilter: ['class'] });
  window.addEventListener('resize', syncMediaScrim);

  onLeave(() => {
    mediaScrimObserver.disconnect();
    window.removeEventListener('resize', syncMediaScrim);
    dismissMenu();
    document.removeEventListener('pointerdown', onMenuOutside);
    document.removeEventListener('keydown', onMenuEsc);
    save('view', {page, usage: field('usage').value, query: field('search').value, folder: field('folder').value,
      subfolders: field('subfolders').checked, sort: field('sort').value, layout: layoutMode,
      selected: selected?.path, chosen: [...chosen]});
  });

  action('toggle-sidebar').addEventListener('click', () => {
    root.classList.toggle('sidebar-open');
    syncMediaScrim();
  });

  let renderID = 0;
  let detailID = 0;
  let selected = null;
  let galleryEdit = null;

  function node(type, text, className) {
    const result = document.createElement(type);
    if (text) result.textContent = text;
    if (className) result.className = className;
    return result;
  }

  function size(bytes) {
    if (bytes < 1024) return bytes + ' B';
    if (bytes < 1024 * 1024) return Math.round(bytes / 1024) + ' KiB';
    return (bytes / 1024 / 1024).toFixed(1) + ' MiB';
  }

  function markdownImageRef(item) {
    const cleanPath = String(item.path || '').replace(/^static\//, '/');
    const alt = String(item.name || '').replace(/\.[^.]+$/, '');
    return '![' + alt + '](' + cleanPath + ')';
  }

  function copyText(text, okMsg) {
    navigator.clipboard?.writeText(text).then(
      () => notice(okMsg),
      () => notice(ui("无法写入剪贴板。"))
    );
  }

  function openLightbox(item, src) {
    const gallery = currentFilteredImages.filter(entry => entry.previewable);
    let currentIndex = gallery.findIndex(entry => entry.path === item.path);
    let activeItem = item;
    let loadSeq = 0;
    const dialog = node('dialog', '', 'library-dialog media-lightbox-dialog');
    dialog.setAttribute('aria-label', item.name || ui("图片预览"));
    let zoom = 0;
    const header = node('div', '', 'library-dialog-header');
    const titleWrap = node('div', '', 'media-lightbox-title-wrap');
    const title = node('h2', item.name);
    const indexBadge = node('span', '', 'media-lightbox-index muted');
    titleWrap.append(title, indexBadge);
    const controls = node('div', '', 'library-image-controls');
    const zoomLabel = node('span', ui("适应"), 'library-zoom-value');
    const img = document.createElement('img');
    img.src = src;
    img.alt = item.name;
    img.className = 'media-lightbox-img';
    const applyZoom = nextZoom => {
      zoom = nextZoom;
      if (zoom === 0) {
        img.style.width = '';
        img.style.maxWidth = '100%';
        zoomLabel.textContent = ui("适应");
      } else {
        img.style.maxWidth = 'none';
        img.style.width = zoom + '%';
        zoomLabel.textContent = zoom + '%';
      }
    };
    const mkBtn = (label, fn) => {
      const b = node('button', label);
      b.type = 'button';
      b.addEventListener('click', fn);
      return b;
    };
    const prevBtn = mkBtn('‹ ' + ui("上一张"), () => step(-1));
    const nextBtn = mkBtn(ui("下一张") + ' ›', () => step(1));
    const copyBtn = mkBtn(ui("复制 Markdown"), () => copyText(markdownImageRef(activeItem), ui("已复制 Markdown 图片引用。")));
    const syncNav = () => {
      const hasMany = gallery.length > 1 && currentIndex >= 0;
      prevBtn.hidden = nextBtn.hidden = !hasMany;
      indexBadge.hidden = !hasMany;
      if (hasMany) {
        indexBadge.textContent = (currentIndex + 1) + ' / ' + gallery.length;
        prevBtn.disabled = currentIndex <= 0;
        nextBtn.disabled = currentIndex >= gallery.length - 1;
      }
    };
    const step = delta => {
      if (gallery.length <= 1 || currentIndex < 0) return;
      const target = currentIndex + delta;
      if (target < 0 || target >= gallery.length) return;
      currentIndex = target;
      activeItem = gallery[currentIndex];
      title.textContent = activeItem.name;
      dialog.setAttribute('aria-label', activeItem.name || ui("图片预览"));
      img.alt = activeItem.name;
      applyZoom(0);
      syncNav();
      const seq = ++loadSeq;
      void imageSource(activeItem, false).then(nextSrc => {
        if (seq === loadSeq && dialog.open) img.src = nextSrc;
      }).catch(error => {
        if (seq === loadSeq && dialog.open) notice(error.message);
      });
    };
    syncNav();
    const closeBtn = mkBtn('×', () => dialog.close());
    closeBtn.className = 'icon-button';
    closeBtn.setAttribute('aria-label', ui("关闭"));
    controls.append(
      prevBtn,
      nextBtn,
      mkBtn('−', () => applyZoom(Math.max(25, (zoom || 100) - 25))),
      zoomLabel,
      mkBtn('+', () => applyZoom(Math.min(300, (zoom || 100) + 25))),
      mkBtn(ui("适应"), () => applyZoom(0)),
      copyBtn,
      closeBtn
    );
    header.append(titleWrap, controls);
    const stage = node('div', '', 'media-lightbox-stage');
    stage.append(img);
    let swipeX = 0, swipeY = 0;
    stage.addEventListener('touchstart', event => {
      if (event.touches.length !== 1) return;
      swipeX = event.touches[0].clientX;
      swipeY = event.touches[0].clientY;
    }, { passive: true });
    stage.addEventListener('touchend', event => {
      if (!event.changedTouches.length || zoom > 0) return;
      const dx = event.changedTouches[0].clientX - swipeX;
      const dy = event.changedTouches[0].clientY - swipeY;
      if (Math.abs(dx) >= 56 && Math.abs(dx) > Math.abs(dy) * 1.4) {
        step(dx < 0 ? 1 : -1);
      }
    }, { passive: true });
    dialog.append(header, stage);
    const onKey = event => {
      if (!dialog.open) return;
      if (event.key === 'ArrowLeft') { event.preventDefault(); step(-1); }
      else if (event.key === 'ArrowRight') { event.preventDefault(); step(1); }
      else if (event.key === '+' || event.key === '=') { event.preventDefault(); applyZoom(Math.min(300, (zoom || 100) + 25)); }
      else if (event.key === '-') { event.preventDefault(); applyZoom(Math.max(25, (zoom || 100) - 25)); }
      else if (event.key === '0') { event.preventDefault(); applyZoom(0); }
    };
    dialog.addEventListener('keydown', onKey);
    dialog.addEventListener('close', () => {
      dialog.removeEventListener('keydown', onKey);
      dialog.remove();
    });
    dialog.addEventListener('click', event => { if (event.target === dialog) dialog.close(); });
    document.body.append(dialog);
    dialog.showModal();
  }

  function syncChosenBadge() {
    const badge = field('chosen-count');
    const clearBtn = action('clear-chosen');
    const copyMdBtn = action('copy-chosen-md');
    const selectPageBtn = action('select-page');
    if (selectPageBtn) {
      selectPageBtn.hidden = currentPageImages.length === 0;
      const allPageChosen = currentPageImages.length > 0 && currentPageImages.every(item => chosen.has(item.path));
      selectPageBtn.textContent = allPageChosen ? ui("取消本页") : ui("全选本页");
    }
    if (chosen.size > 0) {
      badge.textContent = ui("已勾选 ") + chosen.size + ui(" 张");
      badge.hidden = false;
      clearBtn.hidden = false;
      copyMdBtn.hidden = false;
    } else {
      badge.hidden = true;
      clearBtn.hidden = true;
      copyMdBtn.hidden = true;
    }
    renderStatusBar(currentFilteredImages);
  }
  action('clear-chosen').addEventListener('click', () => {
    chosen.clear();
    syncChosenBadge();
    if (catalog) render();
  });
  action('copy-chosen-md').addEventListener('click', () => {
    if (!catalog || !chosen.size) return;
    const refs = catalog.images
      .filter(item => chosen.has(item.path))
      .map(item => markdownImageRef(item));
    if (!refs.length) return;
    copyText(refs.join('\n'), ui("已复制 ") + refs.length + ui(" 条 Markdown 图片引用。"));
  });
  action('select-page').addEventListener('click', () => {
    if (!currentPageImages.length) return;
    const allChosen = currentPageImages.every(item => chosen.has(item.path));
    for (const item of currentPageImages) {
      if (allChosen) chosen.delete(item.path);
      else chosen.add(item.path);
    }
    render();
  });

  function syncLayoutButtons() {
    const gridBtn = action('layout-grid');
    const listBtn = action('layout-list');
    if (gridBtn) {
      gridBtn.setAttribute('aria-pressed', String(layoutMode === 'grid'));
      gridBtn.classList.toggle('is-active', layoutMode === 'grid');
    }
    if (listBtn) {
      listBtn.setAttribute('aria-pressed', String(layoutMode === 'list'));
      listBtn.classList.toggle('is-active', layoutMode === 'list');
    }
    field('grid').classList.toggle('is-list', layoutMode === 'list');
  }
  action('layout-grid').addEventListener('click', () => {
    if (layoutMode === 'grid') return;
    layoutMode = 'grid';
    syncLayoutButtons();
    if (catalog) render();
  });
  action('layout-list').addEventListener('click', () => {
    if (layoutMode === 'list') return;
    layoutMode = 'list';
    syncLayoutButtons();
    if (catalog) render();
  });

  function renderBreadcrumb(folder) {
    const nav = field('breadcrumb');
    if (!nav || !catalog) return;
    nav.replaceChildren();
    const rootDir = catalog.root || '';
    const mkCrumb = (label, targetDir, isCurrentDir) => {
      const btn = node('button', label, 'media-crumb-btn' + (isCurrentDir ? ' is-current' : ''));
      btn.type = 'button';
      if (isCurrentDir) btn.setAttribute('aria-current', 'location');
      btn.addEventListener('click', () => {
        if (field('folder').value === targetDir) return;
        field('folder').value = targetDir;
        page = 0;
        render();
      });
      return btn;
    };
    nav.append(mkCrumb(ui("全部图片"), rootDir, folder === rootDir));
    if (folder && rootDir && folder !== rootDir && folder.startsWith(rootDir + '/')) {
      const relative = folder.slice(rootDir.length + 1).split('/').filter(Boolean);
      let acc = rootDir;
      relative.forEach((segment, idx) => {
        acc += '/' + segment;
        const target = acc;
        const sep = node('span', '›', 'media-crumb-sep');
        sep.setAttribute('aria-hidden', 'true');
        nav.append(sep, mkCrumb(segment, target, idx === relative.length - 1));
      });
    }
  }

  function renderStatusBar(images) {
    const bar = field('status-bar');
    if (!bar) return;
    const list = Array.isArray(images) ? images : [];
    const totalBytes = list.reduce((sum, item) => sum + (Number(item.bytes) || 0), 0);
    const usedCount = list.filter(item => Boolean(item.uses?.length)).length;
    const unusedCount = list.length - usedCount;
    const parts = [
      list.length + ui(" 张图片"),
      size(totalBytes),
      ui("已用 ") + usedCount + ' · ' + ui("未用 ") + unusedCount
    ];
    if (chosen.size > 0) parts.push(ui("已勾选 ") + chosen.size + ui(" 张"));
    bar.textContent = parts.join('  |  ');
  }

  function renderUsagePills() {
    const bar = field('usage-pills');
    const active = field('usage').value || '';
    bar.replaceChildren();
    for (const [val, label] of [
      ['', ui("全部图片")],
      ['used', ui("文章已使用")],
      ['unused', ui("尚未使用")]
    ]) {
      const pill = node('button', label, 'library-kind-pill' + (active === val ? ' is-active' : ''));
      pill.type = 'button';
      pill.setAttribute('aria-pressed', String(active === val));
      pill.addEventListener('click', () => {
        field('usage').value = val;
        page = 0;
        render();
      });
      bar.append(pill);
    }
  }

  function renderSidebar() {
    const container = field('sidebar-tree');
    if (!catalog || !container) return;
    container.replaceChildren();
    const totalImages = catalog.images.length;
    const usedImages = catalog.images.filter(i => Boolean(i.uses?.length)).length;
    const unusedImages = totalImages - usedImages;

    const viewHead = node('div', '', 'library-sidebar-heading');
    viewHead.append(node('span', ui("快捷视图")));
    container.append(viewHead);
    const viewGroup = node('div', '', 'library-nav-group');
    for (const [val, label, count] of [
      ['', ui("全部图片"), totalImages],
      ['used', ui("文章已使用"), usedImages],
      ['unused', ui("尚未使用"), unusedImages]
    ]) {
      const active = (field('usage').value || '') === val;
      const btn = node('button', '', 'library-nav-item' + (active ? ' is-active' : ''));
      btn.type = 'button';
      if (active) btn.setAttribute('aria-current', 'true');
      btn.append(node('span', label, 'library-nav-label'), node('span', String(count), 'library-nav-count'));
      btn.addEventListener('click', () => {
        field('usage').value = val;
        page = 0;
        root.classList.remove('sidebar-open');
        render();
      });
      viewGroup.append(btn);
    }
    container.append(viewGroup);

    const dirHead = node('div', '', 'library-sidebar-heading');
    dirHead.append(node('span', ui("图片目录")));
    container.append(dirHead);
    const dirGroup = node('div', '', 'library-nav-group');
    const activeFolder = field('folder').value;
    const rootPrefix = catalog.root ? catalog.root.split('/').length : 0;
    for (const dir of catalog.directories) {
      const count = catalog.images.filter(i => i.path.startsWith(dir + '/')).length;
      const isRoot = dir === catalog.root;
      const depth = isRoot ? 0 : Math.max(0, dir.split('/').length - rootPrefix);
      const displayName = isRoot ? ui("全部目录") + ' (' + dir + ')' : dir.split('/').pop();
      const active = activeFolder === dir;
      const btn = node('button', '', 'library-nav-item' + (active ? ' is-active' : ''));
      btn.type = 'button';
      btn.style.paddingInlineStart = (10 + depth * 14) + 'px';
      if (active) btn.setAttribute('aria-current', 'true');
      btn.title = dir;
      btn.append(node('span', displayName, 'library-nav-label'), node('span', String(count), 'library-nav-count'));
      btn.addEventListener('click', () => {
        field('folder').value = dir;
        page = 0;
        root.classList.remove('sidebar-open');
        render();
      });
      dirGroup.append(btn);
    }
    container.append(dirGroup);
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
    const headerCard = node('section', '', 'library-card media-preview-card');
    const previewStage = node('div', '', 'media-preview-stage');
    const status = node('p', item.previewable ? ui("正在读取预览…") : ui("此格式可在 Mac 图片工作区中预览。"), 'muted');
    status.setAttribute('role', 'status');
    previewStage.append(status);
    const metaMeta = node('div', '', 'media-detail-meta');
    const dimText = item.width && item.height ? ' · ' + item.width + '×' + item.height : '';
    metaMeta.append(
      node('h3', item.name),
      node('p', item.path, 'muted media-detail-path'),
      node('p', size(item.bytes) + dimText, 'muted')
    );
    const quickCopyRow = node('div', '', 'area-actions');
    const copyMdBtn = node('button', ui("复制 Markdown"));
    copyMdBtn.type = 'button';
    copyMdBtn.onclick = () => copyText(markdownImageRef(item), ui("已复制 Markdown 图片引用。"));
    const copyPathBtn = node('button', ui("复制路径"));
    copyPathBtn.type = 'button';
    copyPathBtn.onclick = () => copyText(item.path, ui("已复制图片路径。"));
    const lightboxBtn = node('button', ui("放大查看"));
    lightboxBtn.type = 'button';
    lightboxBtn.hidden = true;
    quickCopyRow.append(copyMdBtn, copyPathBtn, lightboxBtn);
    headerCard.append(previewStage, metaMeta, quickCopyRow);

    const picker = node('select', '');
    picker.setAttribute('aria-label', ui("目标文章"));
    const actionsCard = node('section', '', 'library-card');
    actionsCard.append(node('h4', ui("写入文章与封面")));
    const actions = node('div', '', 'area-actions');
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

    const usesCard = node('section', '', 'library-card');
    usesCard.append(node('h4', ui("引用情况")));
    const uses = node('div', '', 'area-actions');
    function showUses(asset) {
      uses.replaceChildren(node('span', asset?.uses?.length ? ui("已用于：") : ui("没有文章登记这张图片。"), 'muted'));
      if (!asset?.articles && asset?.uses?.length) uses.append(asset.uses.join('、'));
      for (const article of asset?.articles || []) {
        const link = node('button', article.title || ui("无标题文章"));
        link.type = 'button';
        link.onclick = () => ctx.openWriting(article.id);
        uses.append(link);
      }
    }
    showUses(item);
    usesCard.append(uses);

    for (const [label, route, isPrimary] of [
      [ui("加入文章"), 'attach', true],
      [ui("设为文章封面"), 'cover', false],
      [ui("勾选图片加入文章"), 'batch', false]
    ]) {
      const control = node('button', label, isPrimary ? 'primary' : '');
      control.type = 'button';
      control.disabled = true;
      control.onclick = () => run(async () => {
        const opt = picker.selectedOptions[0];
        if (!opt?.value) return;
        if (hasEdits(opt.value)) throw Error(ui("目标文章有浏览器草稿，请先保存。"));
        if (route === 'batch' && !chosen.size) throw Error(ui("请勾选要处理的图片。"));
        const result = await api('media/' + (route === 'batch' ? 'attach' : route), {
          scope, id: opt.value, version: opt.dataset.version,
          ...(route === 'batch' ? {paths: [...chosen]} : {path: item.path})
        });
        if (route === 'batch') { chosen.clear(); syncChosenBadge(); }
        const updated = await api('media/list', {}); catalog = updated; render();
        showUses(catalog.images.find(asset => asset.path === item.path));
        await targets();
        notice(result.message);
      }, true);
      actions.append(control);
    }
    const gallery = node('button', ui("整理文章图集"));
    gallery.type = 'button';
    gallery.onclick = () => run(openGallery, true);
    async function openGallery() {
      const option = picker.selectedOptions[0];
      if (!option?.value) return;
      const target = {scope, id: option.value, version: option.dataset.version};
      const result = await api('media/gallery', target);
      if (!isCurrent() || request !== detailID) return;
      const copy = readGallery(scope, target.id);
      const rows = copy ? copy.images : result.images;
      const editor = node('section', '', 'library-card');
      editor.dataset.gallery = '';
      closeGallery();
      const statusEl = node('p', '', 'muted');
      statusEl.setAttribute('role', 'status');
      galleryEdit = {
        target: {...target, version: copy?.version || target.version}, rows, itemPath: item.path,
        editor, status: statusEl, changed: Boolean(copy), stale: Boolean(copy && copy.version !== target.version)
      };
      const edit = galleryEdit;
      detail.append(editor);
      if (copy) checkpointGallery(edit);
      redraw();

      function redraw() {
        editor.replaceChildren(node('h4', ui("文章图集排序与图注")), statusEl);
        if (!rows.length) {
          editor.append(node('p', ui("正文中没有可整理的独立图片。"), 'muted'));
          return;
        }
        rows.forEach((row, index) => {
          const group = node('fieldset', '', 'media-gallery-fieldset');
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
          const btnRow = node('div', '', 'area-actions');
          for (const [delta, title] of [[-1, ui("上移")], [1, ui("下移")]]) {
            const btn = node('button', title);
            btn.type = 'button';
            btn.disabled = !rows[index + delta];
            btn.onclick = () => move(index, index + delta);
            btnRow.append(btn);
          }
          group.append(btnRow);
          group.draggable = true;
          group.ondragstart = event => event.dataTransfer.setData('text/plain', String(row.index));
          group.ondragover = event => event.preventDefault();
          group.ondrop = event => {
            event.preventDefault();
            const from = rows.findIndex(r => String(r.index) === event.dataTransfer.getData('text/plain'));
            if (from >= 0 && from !== index) move(from, index);
          };
          editor.append(group);
        });
        const done = edit.submit = node('button', ui("保存图集"), 'primary');
        done.type = 'button';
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
    actionsCard.append(actions);
    const detailCards = [headerCard, actionsCard];
    if (document.documentElement.dataset.workbenchHost === 'linux') {
      const optCard = node('section', '', 'library-card');
      optCard.append(node('h4', ui("图片处理与隐私")));
      const optRow = node('div', '', 'area-actions');
      const isSVG = /\.svg$/i.test(item.path);
      const isRaster = /\.(png|jpe?g|webp)$/i.test(item.path);
      const runOpt = (op, label, confirmMsg) => {
        const b = node('button', label);
        b.type = 'button';
        b.onclick = () => run(async () => {
          if (confirmMsg && !window.confirm(confirmMsg)) return;
          const res = await api('media/optimize', { scope, path: item.path, operation: op });
          notice(label + ui("完成") + (res.savedBytes ? ' · ' + ui("节省 ") + size(res.savedBytes) : '') +
            (res.rewrittenArticles ? ' · ' + ui("已更新 ") + res.rewrittenArticles + ui(" 篇文章引用") : ''));
          await refresh(res.path || item.path);
        }, true);
        optRow.append(b);
      };
      if (isSVG) {
        runOpt('optimize-svg', ui("优化 SVG"));
      }
      if (isRaster) {
        if (!/\.webp$/i.test(item.path)) {
          runOpt('webp', ui("转为 WebP"), ui("将图片转换为 WebP 并自动更新文章引用？原图将移入图片回收站。"));
        }
        runOpt('resize', ui("缩放到 ≤ 1920px"));
        runOpt('crop16x9', ui("16:9 封面裁剪"), ui("按 16:9 居中裁剪并覆盖当前图片？"));
        runOpt('strip-exif', ui("清除 EXIF / GPS"));
        const exifBtn = node('button', ui("检测 EXIF"));
        exifBtn.type = 'button';
        exifBtn.onclick = () => run(async () => {
          const check = await api('media/exif-check', { scope, path: item.path });
          const info = check?.items?.[0];
          if (!info?.hasExif) notice(ui("未检测到 EXIF 或位置元数据。"));
          else notice((info.hasGPS ? ui("检测到 GPS 位置与 EXIF 元数据：") : ui("检测到 EXIF 元数据：")) + (info.segments || []).join(', '));
        });
        optRow.append(exifBtn);
      }
      if (!item.uses?.length) {
        const trashBtn = node('button', ui("移入回收站"));
        trashBtn.type = 'button';
        trashBtn.onclick = () => run(async () => {
          if (!window.confirm(ui("将未引用的图片移入回收站？"))) return;
          await api('media/recycle', { scope, paths: [item.path], confirmed: true });
          notice(ui("已移入图片回收站。"));
          await refresh();
        }, true);
        optRow.append(trashBtn);
      }
      if (optRow.childElementCount) {
        optCard.append(optRow);
        detailCards.push(optCard);
      }
    }
    detailCards.push(usesCard);
    detail.replaceChildren(...detailCards);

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
    void imageSource(item, false).then(source => {
      if (!isCurrent() || request !== detailID) return;
      const image = document.createElement('img');
      image.alt = item.name;
      image.src = source;
      image.className = 'media-preview';
      image.addEventListener('click', () => openLightbox(item, source));
      status.replaceWith(image);
      lightboxBtn.hidden = false;
      lightboxBtn.onclick = () => openLightbox(item, source);
    }).catch(error => {
      if (isCurrent() && request === detailID) status.textContent = error.message;
    });
  }

  const emptyState = node('div', '', 'area-empty media-empty-state');
  const emptyMessage = node('p', '');
  const clearFilters = action('clear-filters');
  clearFilters.addEventListener('pointerdown', event => {
    if (event.pointerType === 'touch' && document.activeElement === field('search')) event.preventDefault();
  });
  clearFilters.onclick = () => {
    field('search').value = '';
    field('usage').value = '';
    field('subfolders').checked = true;
    page = 0;
    render();
    field('count').focus();
  };
  const importImages = node('button', ui("导入图片…"), 'primary');
  importImages.type = 'button';
  importImages.onclick = () => action('import').click();
  emptyState.append(emptyMessage, importImages);

  function render() {
    const request = ++renderID;
    const folder = field('folder').value;
    const includeSubfolders = field('subfolders').checked;
    const sortMode = field('sort').value || 'name';
    const term = field('search').value.trim().toLocaleLowerCase();
    const images = catalog.images.filter(item => {
      if (!item.path.startsWith(folder + '/')) return false;
      if (!includeSubfolders && item.path.slice(folder.length + 1).includes('/')) return false;
      if (term && !item.path.toLocaleLowerCase().includes(term)) return false;
      if (field('usage').value && (field('usage').value === 'used') !== Boolean(item.uses?.length)) return false;
      return true;
    });
    images.sort((a, b) => {
      if (sortMode === 'sizeDesc') return (b.bytes || 0) - (a.bytes || 0) || a.name.localeCompare(b.name, undefined, { numeric: true, sensitivity: 'base' });
      if (sortMode === 'usedDesc') return (b.uses?.length || 0) - (a.uses?.length || 0) || a.name.localeCompare(b.name, undefined, { numeric: true, sensitivity: 'base' });
      if (sortMode === 'path') return a.path.localeCompare(b.path, undefined, { numeric: true, sensitivity: 'base' });
      return a.name.localeCompare(b.name, undefined, { numeric: true, sensitivity: 'base' });
    });
    currentFilteredImages = images;
    const totalPages = Math.max(1, Math.ceil(images.length / pageSize));
    page = Math.min(page, totalPages - 1);
    currentPageImages = images.slice(page * pageSize, (page + 1) * pageSize);
    field('folder-title').textContent = folder === catalog.root ? ui("全部图片") : folder;
    field('count').textContent = images.length + ui(" 张图片") + (catalog.truncated ? ui("（Mac 清单已达扫描上限）") : '');
    field('pages').hidden = totalPages === 1;
    field('page').textContent = (page + 1) + ' / ' + totalPages;
    action('previous').disabled = page === 0;
    action('next').disabled = page === totalPages - 1;
    syncLayoutButtons();
    renderBreadcrumb(folder);
    renderUsagePills();
    renderSidebar();
    syncChosenBadge();
    const grid = field('grid');
    if (images.length) grid.replaceChildren();
    if (selected && !galleryEdit?.changed && !images.some(item => item.path === selected.path)) {
      closeGallery();
      selected = null;
      detailID++;
      const hint = node('p', ui("选择一张图片查看。"), 'area-empty');
      hint.dataset.selectImage = '';
      field('detail').replaceChildren(hint);
    }

    const hint = field('detail').querySelector('[data-select-image]');
    if (hint) hint.hidden = images.length === 0;
    const filtered = Boolean(term || field('usage').value || !includeSubfolders);
    clearFilters.hidden = !filtered;
    if (!images.length) {
      emptyMessage.textContent = filtered ? ui("没有符合筛选条件的图片。") : ui("当前目录没有图片。");
      importImages.hidden = filtered;
      if (emptyState.parentNode !== grid) grid.replaceChildren(emptyState);
    }
    const pending = [];
    for (const item of currentPageImages) {
      const btn = node('button', '', 'media-tile-btn');
      btn.type = 'button';
      btn.dataset.path = item.path;
      btn.setAttribute('aria-pressed', String(item.path === selected?.path));
      const thumbWrap = node('div', '', 'media-tile-thumb');
      if (item.previewable) {
        const img = document.createElement('img');
        img.alt = '';
        if (thumbnails.has(item.path)) img.src = thumbnails.get(item.path);
        else pending.push({item, img});
        thumbWrap.append(img);
      } else {
        thumbWrap.append(node('span', item.name.split('.').pop()?.toUpperCase() || 'FILE', 'media-tile-ext'));
      }
      const meta = node('div', '', 'media-tile-meta');
      meta.append(node('span', item.name, 'media-tile-name'));
      if (layoutMode === 'list') {
        meta.append(node('span', item.path, 'media-tile-path muted'));
      }
      const sub = node('div', '', 'media-tile-sub');
      sub.append(node('span', size(item.bytes) + (item.width && item.height ? ' · ' + item.width + '×' + item.height : '')));
      const useCount = item.uses?.length || 0;
      const badge = node('span', useCount ? ui("已用 ") + useCount : ui("未用"), 'media-use-pill' + (useCount ? ' is-used' : ''));
      sub.append(badge);
      meta.append(sub);
      btn.append(thumbWrap, meta);
      btn.addEventListener('click', () => run(() => openImage(item), true));
      btn.addEventListener('keydown', event => {
        if (event.key === ' ' && item.previewable) {
          event.preventDefault();
          run(async () => openLightbox(item, await imageSource(item, false)));
        }
      });
      btn.addEventListener('contextmenu', event => {
        event.preventDefault();
        const isChecked = chosen.has(item.path);
        openMediaMenu(event.clientX, event.clientY, [
          { label: ui("查看详情"), action: () => run(() => openImage(item), true) },
          ...(item.previewable ? [{
            label: ui("放大查看"),
            action: () => run(async () => openLightbox(item, await imageSource(item, false)))
          }] : []),
          { separator: true },
          { label: ui("复制 Markdown"), action: () => copyText(markdownImageRef(item), ui("已复制 Markdown 图片引用。")) },
          { label: ui("复制路径"), action: () => copyText(item.path, ui("已复制图片路径。")) },
          { separator: true },
          {
            label: isChecked ? ui("取消勾选") : ui("勾选图片"),
            checked: isChecked,
            action: () => {
              if (isChecked) chosen.delete(item.path);
              else chosen.add(item.path);
              render();
            }
          }
        ]);
      });
      const tile = node('div', '', 'media-tile' + (chosen.has(item.path) ? ' is-chosen' : ''));
      const label = node('label', '', 'media-tile-check');
      const check = node('input', '');
      check.type = 'checkbox';
      check.checked = chosen.has(item.path);
      check.setAttribute('aria-label', ui("勾选 ") + item.name);
      check.onchange = () => {
        if (check.checked) chosen.add(item.path);
        else chosen.delete(item.path);
        tile.classList.toggle('is-chosen', check.checked);
        syncChosenBadge();
      };
      label.append(check, document.createTextNode(ui("勾选")));
      tile.append(btn, label);
      grid.append(tile);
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
    const hint = node('p', ui("选择一张图片查看。"), 'area-empty');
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
      id, version, itemPath: edit.itemPath, images: edit.rows.map(row => ({...row}))
    });
    ctx.saveCheckpoint(gallerySelectionKey(scope), id);
    edit.status.textContent = edit.stale ? ui("Mac 上的图集已变化。请核对保留的浏览器副本。") :
      durable ? ui("图集修改已在此标签页暂存。") : ui("浏览器无法暂存图集。请先保存再关闭页面。");
    syncDirty();
  }
  async function saveGallery(edit) {
    if (edit.stale) throw Error(ui("Mac 上的图集已变化。请核对保留的浏览器副本。"));
    if (hasEdits(edit.target.id)) throw Error(ui("目标文章有浏览器草稿，请先保存。"));
    try { await api('media/gallery-save', {...edit.target, images: edit.rows}); }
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
    const {drafts} = await api('media/attachments', {scope: catalog.scope});
    const draft = drafts.find(item => item.id === edit.draftID);
    const image = draft?.images.find(item => item.id === edit.id);
    if (!image || image.alt !== edit.baseAlt || image.caption !== edit.baseCaption) {
      throw Error(ui("Mac 上的图片说明已变化。输入已保留，请核对后再保存。"));
    }
    await api('media/process', {scope: catalog.scope, id: draft.id, version: draft.version, attachments: [edit.id],
      operation: 'edit', alt: edit.alt, caption: edit.caption});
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
    const card = node('section', '', 'library-card');
    const picker = node('select', '');
    picker.setAttribute('aria-label', ui("选择含图片的文章"));
    picker.replaceChildren(...result.drafts.map(d => new Option(d.title || ui("无标题文章"), d.id)));
    if (result.drafts.some(item => item.id === preferredID)) picker.value = preferredID;
    const form = node('div', '', 'area-form');
    card.append(node('h3', ui("文章图片处理")), picker, form);
    detail.replaceChildren(card);
    if (!result.drafts.length) {
      detail.replaceChildren(node('p', ui("当前站点没有可处理的文章附件。"), 'area-empty'));
      return;
    }
    function renderForm() {
      const draft = result.drafts.find(d => d.id === picker.value);
      const selection = new Set();
      form.replaceChildren();
      for (const item of draft.images) {
        const label = node('label', '', 'library-selection-row');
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
        else pendingCaptions.set(captionKey(draft.id, item.id), {id: item.id, draftID: draft.id, baseAlt, baseCaption, alt: alt.value, caption: caption.value});
        checkpointCaptions();
      }
      alt.addEventListener('input', rememberFields);
      caption.addEventListener('input', rememberFields);
      form.append(altLabel, captionLabel);
      for (const [operation, title] of [['edit', ui("保存所选图片说明")], ['fill', ui("批量补全缺失说明")], ['jpeg', ui("压缩所选 JPEG")]]) {
        const btn = node('button', title, operation === 'edit' ? 'primary' : '');
        btn.type = 'button';
        buttons.set(operation, btn);
        btn.onclick = () => run(async () => {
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
        form.append(btn);
      }
      syncFields();
    }
    picker.addEventListener('change', renderForm);
    renderForm();
  }

  async function showRepairs() {
    const scope = catalog.scope;
    const {items} = await api('media/repair-list', {scope});
    if (!isCurrent()) return;
    closeGallery();
    const detail = field('detail'); showDetail();
    const card = node('section', '', 'library-card');
    card.append(node('h3', ui('失效引用')));
    if (!items.length) card.append(node('p', ui('没有可修复的失效引用。'), 'area-empty'));
    for (const item of items) {
      const row = node('section', '', 'area-form media-repair-row'), target = node('select', ''), preview = node('button', ui('预览替换'), 'primary');
      preview.type = 'button';
      target.setAttribute('aria-label', ui('替换为'));
      for (const image of catalog.images) target.append(new Option(image.path, image.path));
      preview.disabled = !target.options.length;
      preview.onclick = () => run(async () => {
        const proposal = await api('media/repair-preview', {scope, reference: item.id, replacement: target.value});
        if (!window.confirm(proposal.from + ' → ' + proposal.to + '？')) return;
        await api('media/repair-confirm', {scope, ticket: proposal.ticket, confirmed: true});
        await showRepairs();
      });
      row.append(node('p', item.path + ' · ' + item.line + ' · ' + item.original), target, preview);
      card.append(row);
    }
    detail.replaceChildren(card);
  }

  async function showAudit() {
    const payload = catalog?.scope ? {scope: catalog.scope} : {};
    const result = await api('media/audit', payload);
    if (!isCurrent()) return;
    detailID++;
    showDetail();
    closeGallery();
    const detail = field('detail');
    const panel = node('section', '', 'media-audit-panel');

    const totalCount = Number(result?.totalAssetCount ?? 0);
    const totalBytes = Number(result?.totalBytes ?? 0);
    const orphanedCount = Number(result?.orphanedCount ?? 0);
    const brokenRefs = Array.isArray(result?.brokenReferences) ? result.brokenReferences : [];

    const summary = node('div', '', 'media-audit-summary site-kpi-grid');
    const mkKPI = (label, value, tone = '') => {
      const kpi = node('div', '', 'site-kpi-card' + (tone ? ' is-' + tone : ''));
      kpi.append(node('span', label, 'site-kpi-label'), node('strong', value, 'site-kpi-value'));
      return kpi;
    };
    summary.append(
      mkKPI(ui("资源总数："), String(totalCount)),
      mkKPI(ui("总大小："), size(totalBytes)),
      mkKPI(ui("未引用资源："), String(orphanedCount), orphanedCount > 0 ? 'warn' : 'ok'),
      mkKPI(ui("断链与失效引用"), String(brokenRefs.length), brokenRefs.length > 0 ? 'error' : 'ok')
    );
    panel.append(summary);

    const orphanedPaths = Array.isArray(result?.orphanedPaths) ? result.orphanedPaths : [];
    const isLinuxHost = document.documentElement.dataset.workbenchHost === 'linux';
    if (orphanedPaths.length) {
      const details = node('details', '', 'media-audit-orphans');
      const summaryEl = node('summary', ui("未引用资源路径") + ' (' + orphanedPaths.length + ')');
      const list = document.createElement('ul');
      for (const path of orphanedPaths) list.append(node('li', String(path)));
      details.append(summaryEl, list);
      if (isLinuxHost) {
        const cleanBtn = node('button', ui("将全部未引用图片移入回收站"));
        cleanBtn.type = 'button';
        cleanBtn.onclick = () => run(async () => {
          if (!window.confirm(ui("将 ") + orphanedPaths.length + ui(" 张未引用图片移入回收站？"))) return;
          const res = await api('media/recycle', { scope: catalog.scope, paths: orphanedPaths, confirmed: true });
          notice(ui("已移入回收站 ") + (res.recycled || 0) + ui(" 张。"));
          await refresh();
          await showAudit();
        }, true);
        details.append(cleanBtn);
      }
      panel.append(details);
    } else {
      panel.append(node('p', ui("没有未引用的孤立资源。"), 'area-empty'));
    }

    const exifPaths = Array.isArray(result?.exifPaths) ? result.exifPaths : [];
    const dupGroups = Array.isArray(result?.duplicateGroups) ? result.duplicateGroups : [];
    const oversizedPaths = Array.isArray(result?.oversizedPaths) ? result.oversizedPaths : [];
    if (isLinuxHost && (exifPaths.length || dupGroups.length || oversizedPaths.length)) {
      const extraCard = node('section', '', 'library-card');
      extraCard.append(node('h4', ui("体积、重复与隐私元数据检查")));
      if (oversizedPaths.length) {
        extraCard.append(node('p', ui("超过 1 MiB 的大图片：") + oversizedPaths.map(p => p.path + ' (' + size(p.bytes) + ')').join('、'), 'muted'));
      }
      if (dupGroups.length) {
        extraCard.append(node('p', ui("检测到重复文件组：") + dupGroups.map(g => g.join(' = ')).join('；'), 'muted'));
      }
      if (exifPaths.length) {
        const exifWrap = node('div', '', 'area-actions');
        exifWrap.append(node('span', ui("含 EXIF/隐私元数据：") + exifPaths.length + ui(" 张"), 'muted'));
        const stripAll = node('button', ui("一键清除全部 EXIF"));
        stripAll.type = 'button';
        stripAll.onclick = () => run(async () => {
          for (const item of exifPaths) {
            await api('media/optimize', { scope: catalog.scope, path: item.path, operation: 'strip-exif' });
          }
          notice(ui("已清除 ") + exifPaths.length + ui(" 张图片的 EXIF 元数据。"));
          await showAudit();
        }, true);
        exifWrap.append(stripAll);
        extraCard.append(exifWrap);
      }
      panel.append(extraCard);
    }

    if (isLinuxHost) {
      const binRow = node('div', '', 'area-actions');
      const binBtn = node('button', ui("查看图片回收站"));
      binBtn.type = 'button';
      binBtn.onclick = () => run(async () => {
        const bin = await api('media/recycle-list', { scope: catalog.scope });
        const items = bin?.items || [];
        const card = node('section', '', 'library-card');
        card.append(node('h3', ui("图片回收站") + ' (' + items.length + ')'));
        if (!items.length) {
          card.append(node('p', ui("图片回收站为空。"), 'area-empty'));
        } else {
          for (const entry of items) {
            const row = node('div', '', 'area-actions');
            row.append(node('span', entry.path + ' (' + size(entry.bytes) + ')'));
            const restoreBtn = node('button', ui("恢复"));
            restoreBtn.type = 'button';
            restoreBtn.onclick = () => run(async () => {
              await api('media/recycle-restore', { scope: catalog.scope, id: entry.id, confirmed: true });
              notice(ui("已恢复图片 ") + entry.path);
              await refresh(entry.path);
            }, true);
            row.append(restoreBtn);
            card.append(row);
          }
        }
        detail.replaceChildren(card);
      }, true);
      binRow.append(binBtn);
      panel.append(binRow);
    }

    panel.append(node('h4', ui("断链与失效引用")));
    if (brokenRefs.length) {
      const list = node('div', '', 'media-audit-broken-list');
      for (const item of brokenRefs) {
        const card = node('button', '', 'broken-ref-card');
        card.type = 'button';
        card.append(
          node('strong', item.draftTitle || item.path || ui("无标题文章"), 'broken-ref-title'),
          node('small', String(item.rawPath || '') + (typeof item.line === 'number' && item.line > 0 ? ' · ' + ui("第 ") + item.line + ui(" 行") : ''), 'broken-ref-location'),
          node('span', String(item.message || ''), 'broken-ref-message')
        );
        card.disabled = !item.draftID;
        card.addEventListener('click', () => {
          if (item.draftID && typeof ctx.openWriting === 'function') void ctx.openWriting(item.draftID);
        });
        list.append(card);
      }
      panel.append(list);
    } else {
      panel.append(node('p', ui("未发现断链或失效引用。"), 'area-empty'));
    }

    detail.replaceChildren(node('h3', ui("资源与断链检查")), panel);
  }

  action('audit').addEventListener('click', () => { run(showAudit, true); });
  action('repairs').onclick = () => { if (catalog) run(showRepairs, true); };
  action('attachments').addEventListener('click', () => { if (catalog) run(showAttachments, true); });
  action('refresh').addEventListener('click', () => run(() => refresh(), true));
  field('search').addEventListener('input', () => { if (catalog) { page = 0; render(); } });
  field('usage').addEventListener('change', () => { if (catalog) { page = 0; render(); } });
  field('folder').addEventListener('change', () => { if (catalog) { page = 0; render(); } });
  field('subfolders').addEventListener('change', () => { if (catalog) { page = 0; render(); } });
  field('sort').addEventListener('change', () => { if (catalog) { page = 0; render(); } });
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
          const prepared = window.RepoPressAreas.prepareImageUpload
            ? await window.RepoPressAreas.prepareImageUpload(file, { maxBytes: 6 * 1024 * 1024, allowSVG: true })
            : null;
          const name = prepared ? prepared.name : window.RepoPressAreas.imageUploadName(file, true);
          const blob = prepared ? prepared.file : file;
          if (!name) throw new Error(ui("请选择不超过 6 MiB 的 PNG、JPEG、WebP、HEIC 或 SVG 图片。"));
          const data = window.RepoPressAreas.fileToBase64
            ? await window.RepoPressAreas.fileToBase64(blob)
            : await new Promise((resolve, reject) => {
              const reader = new FileReader();
              reader.onload = () => resolve(String(reader.result).split(',')[1]);
              reader.onerror = () => reject(new Error(ui("无法读取所选图片。")));
              reader.readAsDataURL(blob);
            });
          const autoWebP = document.documentElement.dataset.workbenchHost === 'linux' && Boolean(field('auto-webp')?.checked);
          const result = await api('media/import', {
            directory, scope, name, data, autoRename: true, allowSVG: true, autoWebP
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

  const gridPane = root.querySelector('.media-grid-pane');
  const dropHint = field('drop-hint');
  const hasDraggedFiles = event => Boolean(event.dataTransfer && [...event.dataTransfer.types].includes('Files'));
  let mediaDragDepth = 0;
  gridPane.addEventListener('dragenter', event => {
    if (!catalog || !hasDraggedFiles(event)) return;
    event.preventDefault();
    mediaDragDepth++;
    gridPane.classList.add('is-file-drop');
    dropHint.hidden = false;
  });
  gridPane.addEventListener('dragover', event => {
    if (!catalog || !hasDraggedFiles(event)) return;
    event.preventDefault();
    if (event.dataTransfer) event.dataTransfer.dropEffect = 'copy';
  });
  gridPane.addEventListener('dragleave', event => {
    if (!hasDraggedFiles(event)) return;
    mediaDragDepth = Math.max(0, mediaDragDepth - 1);
    if (mediaDragDepth === 0) {
      gridPane.classList.remove('is-file-drop');
      dropHint.hidden = true;
    }
  });
  gridPane.addEventListener('drop', event => {
    mediaDragDepth = 0;
    gridPane.classList.remove('is-file-drop');
    dropHint.hidden = true;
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
