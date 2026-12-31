'use strict';

window.RepoPressAreas.register('site', async ctx => {
  const { root, api, notice, isCurrent, setDirty } = ctx;
  const kindNames = { home: ui("首页"), standalone: ui("独立页面"), section: ui("栏目首页"), year: ui("年份归档") };
  let overview;
  let current = null;
  let activeSection = 'overview';
  let activeHistoryID = null;
  let healthSource = 'all';
  let healthSeverity = 'all';
  let healthQuery = '';
  let historyFilter = 'all';
  let pageEditorMode = 'edit';
  let dirty = false;
  let busy = false;

  function splitFrontMatter(source) {
    const text = String(source || '');
    const yamlMatch = text.match(/^---[ \t]*\r?\n([\s\S]*?)\r?\n---[ \t]*(?:\r?\n|$)/);
    if (yamlMatch) {
      return { format: 'YAML', frontMatter: yamlMatch[1], body: text.slice(yamlMatch[0].length) };
    }
    const tomlMatch = text.match(/^\+\+\+[ \t]*\r?\n([\s\S]*?)\r?\n\+\+\+[ \t]*(?:\r?\n|$)/);
    if (tomlMatch) {
      return { format: 'TOML', frontMatter: tomlMatch[1], body: text.slice(tomlMatch[0].length) };
    }
    return { format: '', frontMatter: '', body: text };
  }

  function renderPageMarkdownPreview(source, container) {
    const { format, frontMatter, body } = splitFrontMatter(source);
    const nodes = [];
    if (format && frontMatter.trim()) {
      const details = element('details', '', 'site-preview-fm');
      details.append(
        element('summary', 'Front Matter · ' + format),
        element('pre', frontMatter.trim(), 'site-preview-fm-code')
      );
      nodes.push(details);
    }
    const prose = element('div', '', 'prose library-prose site-page-preview-prose');
    const trimmedBody = body.trim();
    if (!trimmedBody) {
      prose.append(element('p', ui("暂无正文内容可预览。"), 'muted'));
    } else if (typeof window.workbenchBridge?.renderMarkdown === 'function' &&
               typeof window.workbenchBridge?.safePreview === 'function') {
      prose.replaceChildren(window.workbenchBridge.safePreview(window.workbenchBridge.renderMarkdown(body)));
    } else if (window.RepoPressWriting?.safePreview && typeof window.workbenchBridge?.renderMarkdown === 'function') {
      prose.replaceChildren(window.RepoPressWriting.safePreview(window.workbenchBridge.renderMarkdown(body)));
    } else {
      prose.append(element('pre', body, 'area-reading-text'));
    }
    nodes.push(prose);
    container.replaceChildren(...nodes);
  }

  function copyCommit(hash) {
    navigator.clipboard?.writeText(hash).then(
      () => notice(ui("已复制提交哈希。")),
      () => notice(ui("无法写入剪贴板。"))
    );
  }

  function runProjectScan() {
    if (!canLeave()) return;
    run(async () => {
      overview = await api('site/scan');
      renderListing();
      showOverview();
      ctx.showDetail();
    });
  }

  function runPublishAll() {
    if (!canLeave()) return;
    if (document.documentElement.dataset.workbenchHost === 'linux') {
      run(async () => {
        const review = await api('site/publish-all');
        if (!isCurrent()) return;
        const card = element('section', '', 'site-card');
        card.append(element('h3', review.siteName), element('p',
          (review.localOnly ? ui("仅保存在本地仓库") : 'origin') + ' · ' + review.branch));
        const files=element('ul'),commits=element('ul');
        window.RepoPressPublish.renderManifest(files,review,ui);
        for(const c of review.outgoingCommits) commits.append(element('li',c.commitSHA));
        card.append(element('h4',ui('全站变更')+' · '+review.files.length),files,
          element('h4',ui('待推送提交')+' · '+review.outgoingCommits.length),commits);
        for (const warning of review.warnings) card.append(element('p', warning));
        card.append(button(ui("确认执行这份发布清单？"), () => run(async () => {
          const result = await api('site/publish-all', {plan: review.plan, acknowledgeWarnings: true});
          await showHistory();
          notice(result.phase === 'committedLocally' ? ui("仅保存在本地仓库") : ui("Git 推送已确认"));
        })), button(ui("取消"), showOverview));
        markDirty(false);
        activeSection = 'publish-review';
        detail.replaceChildren(card);
        ctx.showDetail();
      });
      return;
    }
    if (!window.confirm(ui("准备发布「") + overview.name + ui("」全部变更？请在 Mac 核对文件清单并确认推送。"))) return;
    run(async () => {
      notice(ui("请在 Mac 确认准备操作并核对完整发布清单。"));
      await api('site/publish-all');
      await showHistory();
      notice(ui("Mac 已确认推送成功。"));
    });
  }

  function element(tag, text, className) {
    const node = document.createElement(tag);
    if (text) node.textContent = text;
    if (className) node.className = className;
    return node;
  }
  function button(text, callback) {
    const node = element('button', text);
    node.type = 'button';
    node.addEventListener('click', callback);
    return node;
  }
  root.classList.add('site-workspace');
  const toolbar = element('header', '', 'area-toolbar library-topbar site-topbar');
  const sidebarToggle = button(ui("导航"), () => root.classList.toggle('sidebar-open'));
  sidebarToggle.className = 'library-sidebar-toggle';
  const siteSwitcherLabel = element('label', ui("切换站点"), 'site-switcher-label');
  const siteSwitcher = element('select', '', 'site-switcher');
  siteSwitcher.setAttribute('aria-label', ui("切换站点"));
  siteSwitcherLabel.hidden = true;
  siteSwitcherLabel.append(siteSwitcher);
  const columns = element('div', '', 'area-columns site-body');
  const listing = element('section', '', 'area-list library-sidebar site-sidebar');
  const detail = element('section', '', 'area-detail site-main-pane');
  const drawerScrim = element('div', '', 'drawer-scrim');
  drawerScrim.hidden = true;
  drawerScrim.addEventListener('click', () => {
    root.classList.remove('sidebar-open');
    drawerScrim.hidden = true;
  });
  const syncSiteScrim = () => {
    const open = root.classList.contains('sidebar-open');
    sidebarToggle.setAttribute('aria-expanded', String(open));
    drawerScrim.hidden = !(open && window.innerWidth >= 651 && window.innerWidth <= 959);
  };
  syncSiteScrim();
  const siteScrimObserver = new MutationObserver(syncSiteScrim);
  siteScrimObserver.observe(root, { attributes: true, attributeFilter: ['class'] });
  window.addEventListener('resize', syncSiteScrim);
  ctx.onLeave?.(() => {
    siteScrimObserver.disconnect();
    window.removeEventListener('resize', syncSiteScrim);
  });
  listing.setAttribute('aria-label', ui("站点页面"));
  detail.setAttribute('aria-label', ui("站点信息与页面编辑"));
  columns.append(listing, detail, drawerScrim);
  root.append(toolbar, columns);

  function markDirty(value) { dirty = value; setDirty(value); }
  function canLeave() { return !dirty || window.confirm(ui("放弃此页面尚未保存的修改？")); }

  async function run(work) {
    if (busy || !isCurrent()) return;
    busy = true;
    notice('');
    root.inert = true;
    root.setAttribute('aria-busy', 'true');
    try { await work(); }
    catch (error) { if (isCurrent()) notice(error.message); }
    finally {
      busy = false;
      root.inert = false;
      root.removeAttribute('aria-busy');
    }
  }

  function selectRow(id) {
    for (const row of listing.querySelectorAll('button[data-page]')) {
      const active = row.dataset.page === id;
      if (active) row.setAttribute('aria-current', 'page');
      else row.removeAttribute('aria-current');
      row.classList.toggle('is-active', active);
    }
    for (const navBtn of listing.querySelectorAll('button[data-section]')) {
      const active = !id && navBtn.dataset.section === activeSection;
      navBtn.classList.toggle('is-active', active);
      if (active) navBtn.setAttribute('aria-current', 'page');
      else navBtn.removeAttribute('aria-current');
    }
  }

  function renderSiteSwitcher() {
    const sites = Array.isArray(overview?.sites) ? overview.sites : [];
    if (!sites.length || overview?.capabilities?.siteSwitch === false) {
      siteSwitcherLabel.hidden = true;
      siteSwitcher.replaceChildren();
      return;
    }
    siteSwitcher.replaceChildren(...sites.map(site => {
      const label = site.url ? `${site.name} (${site.url})` : site.name;
      const option = new Option(label, site.id);
      option.selected = Boolean(site.isActive);
      return option;
    }));
    const activeSite = sites.find(site => site.isActive) || sites[0];
    if (activeSite) siteSwitcher.value = activeSite.id;
    siteSwitcher.disabled = sites.length < 2;
    siteSwitcherLabel.hidden = false;
  }

  siteSwitcher.addEventListener('change', () => {
    const sites = Array.isArray(overview?.sites) ? overview.sites : [];
    const activeSite = sites.find(site => site.isActive);
    const target = sites.find(site => site.id === siteSwitcher.value);
    if (!target || overview?.capabilities?.siteSwitch === false || target.id === activeSite?.id) return;
    if (!canLeave()) {
      siteSwitcher.value = activeSite?.id || '';
      return;
    }
    run(async () => {
      notice(ui("正在切换站点…"));
      try {
        const result = await api('site/switch', { id: target.id, siteID: target.id, name: target.name });
        if (!isCurrent()) return;
        if (result?.switched) {
          markDirty(false);
          try {
            if (window.workbenchAreas?.refreshAreas) await window.workbenchAreas.refreshAreas();
            await refresh();
            const siteName = document.getElementById('site-name');
            if (siteName && overview?.name) siteName.textContent = overview.name;
            notice(ui("已切换到新站点。"));
          } catch (error) {
            if (error?.status === 401) {
              notice(ui("Mac 已切换站点，请重新配对。"));
              return;
            }
            throw error;
          }
        } else {
          siteSwitcher.value = activeSite?.id || '';
          notice(ui("Mac 未确认切换站点，请检查主窗口或重新配对。"));
        }
      } catch (error) {
        siteSwitcher.value = activeSite?.id || '';
        throw error;
      }
    });
  });

  function showOverview() {
    activeSection = 'overview';
    current = null;
    markDirty(false);
    selectRow(null);
    root.classList.remove('sidebar-open');
    const activeSite = Array.isArray(overview.sites) ? overview.sites.find(site => site.isActive) : null;
    const scan = overview.scan;

    const hero = element('section', '', 'library-card site-hero-card');
    const heroHead = element('div', '', 'site-hero-head');
    const heroTitleWrap = element('div', '', 'site-hero-title');
    heroTitleWrap.append(element('h3', overview.name));
    const badges = element('div', '', 'site-hero-badges');
    if (overview.kind) badges.append(element('span', overview.kind, 'library-kind-chip'));
    badges.append(element('span', (overview.branch || ui("未设置")), 'library-folder-chip'));
    if (activeSite?.url && /^https?:\/\//i.test(activeSite.url)) {
      const siteLink = element('a', activeSite.url, 'site-hero-url');
      siteLink.href = activeSite.url;
      siteLink.target = '_blank';
      siteLink.rel = 'noopener noreferrer';
      badges.append(siteLink);
    }
    heroTitleWrap.append(badges);
    const heroActions = element('div', '', 'site-hero-actions area-actions');
    const caps = overview.capabilities || null;
    heroActions.append(button(ui("站点体检"), () => openHealth('all')));
    if (overview.canScan) heroActions.append(button(ui("运行项目检查"), runProjectScan));
    heroActions.append(button(ui("近期发布"), () => { if (canLeave()) run(showHistory); }));
    if (overview.canCreate) heroActions.append(button(ui("新建页面"), () => { if (canLeave()) showCreation(); }));
    if (overview.canScan && (!caps || caps.publishAll !== false)) {
      const pubAllQuick = button(ui("发布全部…"), runPublishAll);
      pubAllQuick.className = 'primary';
      heroActions.append(pubAllQuick);
    }
    heroHead.append(heroTitleWrap, heroActions);
    hero.append(heroHead);

    const kpiGrid = element('div', '', 'site-kpi-grid');
    const mkKPI = (label, value, tone = '') => {
      const card = element('div', '', 'site-kpi-card' + (tone ? ' is-' + tone : ''));
      card.append(element('span', label, 'site-kpi-label'), element('strong', value, 'site-kpi-value'));
      return card;
    };
    const issueTotal = scan ? Number(scan.issues || 0) : 0;
    const errorTotal = scan ? Number(scan.errors || 0) : 0;
    kpiGrid.append(
      mkKPI(ui("同步状态"), scan ? ui(scan.sync) : ui("未检查"), scan ? (errorTotal ? 'error' : 'ok') : ''),
      mkKPI(ui("本地变更文件"), scan ? String(scan.changes) : '—', scan && scan.changes > 0 ? 'warn' : ''),
      mkKPI(ui("检查结果"), scan ? ui(scan.status) : ui("未检查"), scan ? (errorTotal ? 'error' : (issueTotal ? 'warn' : 'ok')) : ''),
      mkKPI(ui("可管理页面"), String(overview.pages.length))
    );

    const infoCard = element('section', '', 'library-card');
    infoCard.append(element('h4', ui("仓库与项目状态")));
    const info = element('dl', '', 'area-facts');
    function fact(name, value) { info.append(element('dt', name), element('dd', value)); }
    if (activeSite?.url) fact(ui("站点地址"), activeSite.url);
    fact(ui("站点类型"), overview.kind);
    fact(ui("发布分支"), overview.branch || ui("未设置"));
    fact(ui("可管理页面"), String(overview.pages.length));
    if (scan) {
      fact(ui("Mac 最近检查"), new Date(scan.at).toLocaleString(document.documentElement.lang));
      fact(ui("Git 仓库"), scan.git ? ui("已识别") : ui("未识别"));
      fact(ui("内容目录"), scan.content ? ui("已找到") : ui("未找到"));
      fact(ui("资源目录"), scan.assets ? ui("已找到") : ui("未找到"));
      fact(ui("检查结果"), ui(scan.status));
      fact(ui("同步状态"), ui(scan.sync));
      fact(ui("本地变更文件"), String(scan.changes));
      for (const file of scan.files || []) {
        const labelText = (file.side === 'remote' ? ui('远端') : ui('本地')) + ' · ' + file.status + ' · ' + file.path;
        if (file.id) {
          const fileBtn = button(labelText, () => ctx.openWriting(file.id));
          fileBtn.className = 'site-changed-file-btn';
          info.append(fileBtn);
        } else {
          info.append(element('span', labelText, 'area-file-entry'));
        }
      }
    } else {
      fact(ui("项目检查"), ui("Mac 尚无此项目的检查记录"));
    }
    infoCard.append(info);

    const nodes = [hero, kpiGrid];
    if (scan && (scan.errors || scan.warnings)) {
      const alert = element('div', '', 'site-check-notice');
      alert.append(element('strong', ui("检查提醒")), element('span', scan.errors + ui(" 项错误，") +
        scan.warnings + ui(" 项警告，共 ") + scan.issues + ui(" 项")), button(ui("查看这 {count} 项").replace('{count}', String(scan.issues)), () => openHealth('repository')),
        button(ui("全部体检"), () => openHealth('all')));
      nodes.push(alert);
    }
    nodes.push(infoCard);
    detail.replaceChildren(...nodes);
  }

  function formatBytes(bytes) {
    const n = Number(bytes || 0);
    if (n < 1024) return n + ' B';
    if (n < 1024 * 1024) return (n / 1024).toFixed(1) + ' KiB';
    if (n < 1024 * 1024 * 1024) return (n / 1024 / 1024).toFixed(1) + ' MiB';
    return (n / 1024 / 1024 / 1024).toFixed(2) + ' GiB';
  }

  async function showBranches() {
    const info = await api('site/branches', {});
    if (!isCurrent()) return;
    activeSection = 'branches';
    current = null;
    markDirty(false);
    selectRow(null);
    const caps = overview.capabilities || {};
    const canWriteGit = Boolean(caps.singlePublish || caps.publishAll);
    const card = element('section', '', 'library-card');
    card.append(
      element('h4', ui("当前分支：") + (info.current || '—') + (info.detached ? ' (detached HEAD)' : '')),
      element('p', ui("领先远端 ") + (info.ahead || 0) + ui(" · 落后远端 ") + (info.behind || 0), 'muted')
    );
    if (info.operation?.activeOperation) {
      const opBar = element('div', '', 'area-actions');
      opBar.append(element('strong', ui("进行中的 Git 操作：") + info.operation.activeOperation +
        (info.operation.unmergedCount ? '（' + info.operation.unmergedCount + ui(" 个未解决冲突）") : '')));
      if (caps.conflictResolve !== false) {
        if (info.operation.canContinue) {
          opBar.append(button(ui("继续操作"), () => run(async () => {
            const res = await api('site/git-continue', {});
            notice(res.ok ? ui("Git 操作已继续完成。") : (res.message || ui("仍有待处理步骤。")));
            await showBranches();
          })));
        }
        opBar.append(button(ui("中止操作"), () => run(async () => {
          if (!window.confirm(ui("中止当前 Git 操作并回到操作前状态？"))) return;
          await api('site/git-abort', {});
          notice(ui("已中止 Git 操作。"));
          await showBranches();
        })));
      }
      card.append(opBar);
    }

    if (canWriteGit) {
      const syncCard = element('section', '', 'library-card');
      syncCard.append(element('h4', ui("安全拉取远端更新")));
      const autoStashLabel = element('label', '', 'inline-check');
      const autoStashCheck = element('input');
      autoStashCheck.type = 'checkbox';
      autoStashLabel.append(autoStashCheck, document.createTextNode(' ' + ui("自动暂存并恢复未提交修改 (Auto-stash)")));
      const pullRow = element('div', '', 'area-actions');
      pullRow.append(
        button(ui("快进拉取 (FF-only)"), () => run(async () => {
          const res = await api('site/pull', { mode: 'ff-only', autoStash: autoStashCheck.checked });
          notice(res.message || (res.ok ? ui("拉取完成。") : ui("无法快进拉取。")));
          await refresh(true);
          await showBranches();
        })),
        button(ui("变基拉取 (Rebase)"), () => run(async () => {
          const res = await api('site/pull', { mode: 'rebase', autoStash: autoStashCheck.checked });
          notice(res.message || (res.ok ? ui("变基同步完成。") : ui("变基遇到冲突。")));
          await refresh(true);
          await showBranches();
        }))
      );
      syncCard.append(autoStashLabel, pullRow);

      const switchCard = element('section', '', 'library-card');
      switchCard.append(element('h4', ui("切换或新建分支")));
      const branchSel = element('select');
      for (const b of info.local || []) {
        const opt = new Option(b.name + ' (' + b.sha + ')' + (b.current ? ' ✓' : ''), b.name);
        if (b.current) opt.selected = true;
        branchSel.append(opt);
      }
      const switchBtn = button(ui("切换分支"), () => run(async () => {
        if (!branchSel.value || branchSel.value === info.current) return;
        await api('site/branch-switch', { branch: branchSel.value, create: false });
        notice(ui("已切换到分支 ") + branchSel.value);
        await refresh(true);
        await showBranches();
      }));
      const newInput = element('input');
      newInput.placeholder = ui("新分支名（如 draft/new-feature）");
      const createBtn = button(ui("新建并切换"), () => run(async () => {
        const name = newInput.value.trim();
        if (!name) return notice(ui("请输入新分支名称。"));
        await api('site/branch-switch', { branch: name, create: true });
        notice(ui("已创建并切换到分支 ") + name);
        await refresh(true);
        await showBranches();
      }));
      const row1 = element('div', '', 'area-actions'); row1.append(branchSel, switchBtn);
      const row2 = element('div', '', 'area-actions'); row2.append(newInput, createBtn);
      switchCard.append(row1, row2);
      detail.replaceChildren(element('h3', ui("Git 分支与同步")), card, syncCard, switchCard);
    } else {
      card.append(element('p', ui("当前为只读模式（或通过明文局域网 HTTP 访问），已禁用分支切换与拉取操作。"), 'muted'));
      detail.replaceChildren(element('h3', ui("Git 分支与同步")), card);
    }
    ctx.showDetail();
  }

  async function showGitLog() {
    const data = await api('site/git-log', { limit: 40 });
    if (!isCurrent()) return;
    activeSection = 'gitlog';
    current = null;
    markDirty(false);
    selectRow(null);
    const diffHost = element('pre', ui("点击任意提交或「查看工作区差异」以加载 Diff。"), 'area-reading-text');
    const topRow = element('div', '', 'area-actions');
    topRow.append(button(ui("查看工作区未提交差异"), () => run(async () => {
      const res = await api('site/git-diff', {});
      diffHost.textContent = res.diff || ui("工作区与 HEAD 无差异。");
    })));
    const listCard = element('section', '', 'library-card');
    const ul = element('ul', '', 'writing-tool-list');
    for (const c of data.commits || []) {
      const li = element('li');
      const btn = button(c.shortSha + ' · ' + c.subject + ' (' + c.author + ', ' + new Date(c.date).toLocaleDateString() + ')', () => run(async () => {
        const res = await api('site/git-diff', { ref: c.sha });
        diffHost.textContent = res.diff || ui("该提交无文本差异。");
      }));
      btn.className = 'writing-tool-link';
      li.append(btn);
      ul.append(li);
    }
    listCard.append(ul.childElementCount ? ul : element('p', ui("暂无提交历史。"), 'muted'));
    const diffCard = element('section', '', 'library-card');
    diffCard.append(element('h4', ui("差异详情 (Diff)")), diffHost);
    detail.replaceChildren(element('h3', ui("提交日志与 Diff")), topRow, listCard, diffCard);
    ctx.showDetail();
  }

  async function showDevices() {
    const data = await api('devices', {});
    if (!isCurrent()) return;
    activeSection = 'devices';
    current = null;
    markDirty(false);
    selectRow(null);
    const card = element('section', '', 'library-card');
    const devices = Array.isArray(data.devices) ? data.devices : [];
    const headerRow = element('div', '', 'area-actions');
    const refreshBtn = button(ui("刷新列表"), () => run(showDevices));
    headerRow.append(refreshBtn);
    if (data.canRevoke && devices.some(d => !d.isCurrent)) {
      const revokeOthersBtn = button(ui("断开其他所有设备"), () => run(async () => {
        if (!window.confirm(ui("断开除当前设备以外的所有会话与已记住设备？"))) return;
        const res = await api('device-revoke', { allOthers: true, confirmed: true });
        await showDevices();
        notice(ui("已断开 ") + (res.revoked || 0) + ui(" 个其他设备会话。"));
      }));
      headerRow.append(revokeOthersBtn);
    }
    card.append(headerRow);
    if (!data.canRevoke) {
      card.append(element('p', ui("当前为明文局域网 HTTP 连接，仅可查看设备；吊销其他设备需使用 HTTPS 或本机回环连接。"), 'muted'));
    }
    if (!devices.length) {
      card.append(element('p', ui("暂无活动会话或已记住设备。"), 'area-empty'));
    } else {
      const ul = element('ul', '', 'writing-tool-list');
      for (const dev of devices) {
        const li = element('li', '', 'writing-tool-row');
        const info = element('div', '');
        const title = element('strong', (dev.name || ui("未命名设备")) + ' (' + dev.id + ')');
        const badges = [
          dev.isCurrent ? ui("当前设备") : '',
          dev.online ? ui("在线") : ui("离线"),
          dev.remembered ? ui("已记住") : ui("临时会话"),
          dev.plainHTTP ? 'HTTP' : 'HTTPS'
        ].filter(Boolean).join(' · ');
        const meta = element('small', badges + ' · ' + ui("最近活跃 ") + new Date(dev.lastSeenAt).toLocaleString(), 'muted');
        info.append(title, document.createElement('br'), meta);
        li.append(info);
        if (data.canRevoke && !dev.isCurrent) {
          const revokeBtn = button(ui("吊销"), () => run(async () => {
            if (!window.confirm(ui("吊销设备「") + (dev.name || dev.id) + ui("」的访问授权？"))) return;
            await api('device-revoke', { id: dev.id, confirmed: true });
            await showDevices();
            notice(ui("已吊销该设备授权。"));
          }));
          li.append(revokeBtn);
        }
        ul.append(li);
      }
      card.append(ul);
    }
    detail.replaceChildren(element('h3', ui("设备与会话")), card);
    ctx.showDetail();
  }

  async function showStorageAndBackup() {
    const [data, backupsData] = await Promise.all([
      api('site/storage', {}),
      api('site/backups', {}).catch(() => null)
    ]);
    if (!isCurrent()) return;
    activeSection = 'storage';
    current = null;
    markDirty(false);
    selectRow(null);
    const card = element('section', '', 'library-card');
    card.append(element('h4', ui("工作台存储占用明细（总计 ") + formatBytes(data.totalManagedBytes) + '）'));
    const dl = element('dl', '', 'area-facts');
    for (const row of data.breakdown || []) {
      dl.append(element('dt', ui(row.label)), element('dd', formatBytes(row.bytes) + ' (' + row.files + ui(" 个文件") + ')'));
    }
    card.append(dl);
    const sections = [element('h3', ui("存储占用与备份")), card];
    if ((data.volumes || []).length) {
      const volCard = element('section', '', 'library-card');
      volCard.append(element('h4', ui("磁盘卷可用空间")));
      for (const vol of data.volumes) {
        const usedPct = vol.totalBytes ? Math.min(100, Math.round((vol.usedBytes / vol.totalBytes) * 100)) : 0;
        const meter = element('div', '', 'health-score-meter');
        const fill = element('div', '', 'health-score-meter-fill' + (usedPct > 85 ? ' is-error' : (usedPct > 70 ? ' is-warn' : '')));
        fill.style.width = usedPct + '%';
        meter.append(fill);
        volCard.append(
          element('p', ui(vol.label) + ' · ' + ui("可用 ") + formatBytes(vol.availableBytes) + ' / ' + formatBytes(vol.totalBytes) + ' (' + usedPct + '%)'),
          meter
        );
      }
      sections.push(volCard);
    }
    if (overview?.capabilities?.workspaceBackup) {
      const backupCard = element('section', '', 'library-card');
      backupCard.append(
        element('h4', ui("在线数据库备份")),
        element('p', ui("上限 512 MiB。站点文章、图片、回收文件和配置需要另做完整冷备。"), 'muted'),
        element('p', ui("导出包含 SQLite 在线一致性快照（资料库、RSS、高亮、草稿、模板、写作风格、操作日志）及 SHA-256 校验清单的 ZIP 包，不包含 API 密钥与设备凭据。"), 'muted'),
        button(ui("导出在线数据库备份 (.zip)"), () => run(async () => {
          if (!window.confirm(ui('导出包含所有站点的工作台数据库？'))) return;
          const blob = await api('site/backup-export', { confirmed: true, download: true });
          const a = document.createElement('a');
          a.href = URL.createObjectURL(blob);
          a.download = 'repopress-backup-' + new Date().toISOString().slice(0, 10) + '.zip';
          a.click();
          setTimeout(() => URL.revokeObjectURL(a.href), 20000);
          notice(ui("已导出备份：") + a.download + ' (' + formatBytes(blob.size) + ')');
        }))
      );
      sections.push(backupCard);
    }
    if (backupsData) {
      const schedCard = element('section', '', 'library-card');
      schedCard.append(element('h4', ui("定时自动备份与本地快照")));
      const sched = backupsData.schedule || {};
      const statusText = sched.enabled
        ? (ui("已启用定时备份：每 ") + sched.intervalHours + ui(" 小时自动快照，最多保留 ") + sched.maxRetained + ui(" 份。"))
        : ui("未开启定时自动备份（可在宿主机 workbench.json 中设置 backupSchedule 启用）。");
      schedCard.append(element('p', statusText, 'muted'));
      if (backupsData.lastRun?.exportedAt) {
        schedCard.append(element('p', ui("最近一次快照：") + new Date(backupsData.lastRun.exportedAt).toLocaleString() + ' · ' + backupsData.lastRun.filename, 'muted'));
      }
      if (backupsData.canRunBackup) {
        schedCard.append(button(ui("立即创建本地快照"), () => run(async () => {
          if (!window.confirm(ui("立即在 NAS 数据目录创建一份本地 SQLite 备份快照？"))) return;
          const created = await api('site/backup-run', { confirmed: true });
          await showStorageAndBackup();
          notice(ui("已创建本地快照：") + created.filename);
        })));
      } else if (sched.enabled) {
        schedCard.append(element('p', ui("在 workbench.json 启用 allowWorkspaceBackup 后可在浏览器手动创建或下载快照。"), 'muted'));
      }
      const items = Array.isArray(backupsData.items) ? backupsData.items : [];
      if (items.length) {
        const ul = element('ul', '', 'writing-tool-list');
        for (const item of items) {
          const li = element('li', '', 'writing-tool-row');
          li.append(element('span', item.filename + ' · ' + formatBytes(item.size)));
          if (backupsData.canRunBackup) {
            li.append(button(ui("下载"), () => run(async () => {
              const blob = await api('site/backup-download', { filename: item.filename, confirmed: true, download: true });
              const a = document.createElement('a');
              a.href = URL.createObjectURL(blob);
              a.download = item.filename;
              a.click();
              setTimeout(() => URL.revokeObjectURL(a.href), 20000);
            })));
          }
          ul.append(li);
        }
        schedCard.append(ul);
      }
      sections.push(schedCard);
    }
    detail.replaceChildren(...sections);
    ctx.showDetail();
  }

  async function showOperations() {
    const data = await api('site/operations', { limit: 100 });
    if (!isCurrent()) return;
    activeSection = 'operations';
    current = null;
    markDirty(false);
    selectRow(null);
    const card = element('section', '', 'library-card');
    const items = data.items || [];
    if (!items.length) {
      card.append(element('p', ui("暂无持久化操作日志。"), 'area-empty'));
    } else {
      const ul = element('ul', '', 'writing-tool-list');
      for (const item of items) {
        const li = element('li', '', 'writing-tool-row');
        li.append(
          element('span', '[' + item.category + '/' + item.action + '] ' + item.summary),
          element('small', new Date(item.createdAt).toLocaleString(), 'muted')
        );
        ul.append(li);
      }
      card.append(ul);
    }
    detail.replaceChildren(element('h3', ui("操作日志")), card);
    ctx.showDetail();
  }

  function openHealth(source) {
    if (!canLeave()) return;
    healthSource = source;
    healthSeverity = 'all';
    healthQuery = '';
    run(showHealth);
  }
  async function showHealth(navigate = true) {
    const report = await api('site/health', {});
    if (!isCurrent()) return;
    activeSection = 'health';
    current = null;
    markDirty(false);
    selectRow(null);
    const heading = element('h3', ui("站点体检"));
    const summary = element('section', '', 'health-summary');
    const scoreVal = Math.max(0, Math.min(100, Number(report.score ?? 0)));
    const scoreTone = scoreVal >= 80 ? 'ok' : (scoreVal >= 50 ? 'warn' : 'error');
    const scoreRow = element('div', '', 'health-score-row');
    const score = element('strong', String(report.score ?? 0), 'health-score is-' + scoreTone);
    const scoreLabel = element('span', ui("健康评分"), 'health-score-label');
    scoreRow.append(scoreLabel, score);
    if (report.title) scoreRow.append(element('span', report.title, 'health-status'));
    const meterTrack = element('div', '', 'health-score-meter');
    const meterFill = element('div', '', 'health-score-meter-fill is-' + scoreTone);
    meterFill.style.width = scoreVal + '%';
    meterTrack.append(meterFill);
    summary.append(scoreRow, meterTrack);
    if (report.message) summary.append(element('p', report.message));
    window.RepoPressFlow.showGitState(summary, report.gitPublishing, ui);
    const counts = element('dl', '', 'area-facts health-counts');
    function addCount(label, value) { counts.append(element('dt', label), element('dd', String(value ?? 0))); }
    addCount(ui("文章数"), report.counts?.drafts ?? 0);
    addCount(ui("错误"), report.errorCount ?? report.counts?.errors ?? 0);
    addCount(ui("警告"), report.warningCount ?? report.counts?.warnings ?? 0);
    addCount(ui("公开风险"), report.counts?.publicRisks ?? 0);
    addCount(ui("待更新文章"), report.counts?.staleArticles ?? 0);
    if (report.repository?.status) addCount(ui("仓库状态"), ui(report.repository.status));
    summary.append(counts);

    heading.tabIndex = -1;
    const allIssues = Array.isArray(report.issues) ? report.issues : [];
    const categoryNames = {
      repository: ui("仓库"), date: ui("日期"), title: ui("标题"), body: ui("正文"), summary: ui("摘要"),
      tags: ui("标签"), draft: ui("草稿"), cover: ui("封面"), attachments: ui("附件"),
      publicRisk: ui("公开风险"), missingMediaAlt: ui("图片说明"), brokenInternalLink: ui("站内链接"),
      unreachableExternalLink: ui("外部链接"), slugRedirectCandidate: ui("重定向"),
      site: ui("站点与仓库"),
      content: ui("内容规范"),
      metadata: ui("文章元数据"),
      links: ui("链接检查"),
      media: ui("图片与媒体"),
      seo: ui("SEO 检查"),
      privacy: ui("隐私与安全")
    };
    const severityNames = {
      error: ui("错误"),
      warning: ui("警告"),
      info: ui("提示")
    };

    const filterCard = element('section', '', 'library-card health-filter-card');
    const filters = element('div', '', 'area-actions health-filter-row');
    const searchInput = element('input', '', 'health-search-input');
    searchInput.type = 'search';
    searchInput.placeholder = ui("搜索问题标题、文章或说明…");
    searchInput.setAttribute('aria-label', ui("搜索体检问题"));
    searchInput.value = healthQuery;
    function selector(label, options, selected, update) {
      const select = element('select');
      select.setAttribute('aria-label', label);
      for (const [value, title] of options) select.add(new Option(title, value));
      select.value = selected;
      select.onchange = () => {
        update(select.value);
        renderIssues();
      };
      filters.append(select);
      return select;
    }
    const sourceSelect = selector(ui("问题来源"), [['all', ui("全部来源")], ['repository', ui("仓库")], ['article', ui("文章")]], healthSource,
      value => { healthSource = value; });
    const severitySelect = selector(ui("严重程度"), [['all', ui("全部级别")], ...Object.entries(severityNames)], healthSeverity,
      value => { healthSeverity = value; });
    filters.append(searchInput);
    const resetBtn = button(ui("全部体检"), () => {
      healthSource = 'all';
      healthSeverity = 'all';
      healthQuery = '';
      sourceSelect.value = 'all';
      severitySelect.value = 'all';
      searchInput.value = '';
      renderIssues();
      heading.focus();
    });
    filters.append(resetBtn);

    const sevPills = element('div', '', 'library-kind-pills health-sev-pills');
    const countText = element('p', '', 'muted health-result-count');
    filterCard.append(filters, sevPills, countText);

    const isLinuxHost = document.documentElement.dataset.workbenchHost === 'linux';
    const issuesHost = element('div', '', 'health-issues-host');
    const linkAuditHost = element('div', '', 'health-link-audit-host');
    const footerActions = element('div', '', 'area-actions');
    footerActions.append(button(ui("重新体检"), () => { if (canLeave()) run(showHealth); }));
    if (isLinuxHost) {
      footerActions.append(button(ui("外链死链巡检"), () => run(async () => {
        if (!window.confirm(ui("向文章中的外部 HTTPS/HTTP 链接发送探测请求检查死链（最多检查前 40 条外链）？"))) return;
        notice(ui("正在探测文章外链状态…"));
        const audit = await api('site/link-audit', { checkExternal: true, confirmed: true, maxExternal: 40 });
        if (!isCurrent()) return;
        const auditCard = element('section', '', 'library-card');
        auditCard.append(
          element('h4', ui("外链死链巡检结果")),
          element('p', ui("共发现 ") + audit.externalTotal + ui(" 条外部链接，已探测 ") + audit.externalChecked + ui(" 条，异常 ") + audit.brokenExternal.length + ui(" 条。"), 'muted')
        );
        if (!audit.brokenExternal.length) {
          auditCard.append(element('p', ui("已探测的外链均可正常访问。"), 'muted'));
        } else {
          const ul = element('ul', '', 'writing-tool-list');
          for (const item of audit.brokenExternal) {
            const li = element('li', '', 'writing-tool-row');
            const info = element('div', '');
            const statusText = item.status ? ('HTTP ' + item.status) : (item.error || ui("无法访问"));
            info.append(element('strong', item.url), document.createElement('br'), element('small', statusText + ' · ' + (item.articles || []).map(a => a.title + ' (L' + a.line + ')').join('、'), 'muted'));
            li.append(info);
            if (item.articles?.[0]?.id) {
              li.append(button(ui("打开文章"), () => ctx.openWriting(item.articles[0].id)));
            }
            ul.append(li);
          }
          auditCard.append(ul);
        }
        linkAuditHost.replaceChildren(auditCard);
        notice('');
      })));
    }

    function renderIssues() {
      const q = healthQuery.trim().toLocaleLowerCase();
      const sourceMatched = allIssues.filter(issue =>
        healthSource === 'all' || healthSource === (issue.draftID ? 'article' : 'repository')
      );
      const sevCounts = {
        all: sourceMatched.length,
        error: sourceMatched.filter(i => i.severity === 'error').length,
        warning: sourceMatched.filter(i => i.severity === 'warning').length,
        info: sourceMatched.filter(i => i.severity !== 'error' && i.severity !== 'warning').length
      };
      sevPills.replaceChildren();
      for (const [val, label] of [
        ['all', ui("全部级别") + ' (' + sevCounts.all + ')'],
        ['error', ui("错误") + ' (' + sevCounts.error + ')'],
        ['warning', ui("警告") + ' (' + sevCounts.warning + ')'],
        ['info', ui("提示") + ' (' + sevCounts.info + ')']
      ]) {
        const pill = element('button', label, 'library-kind-pill' + (healthSeverity === val ? ' is-active' : ''));
        pill.type = 'button';
        pill.setAttribute('aria-pressed', String(healthSeverity === val));
        pill.addEventListener('click', () => {
          healthSeverity = val;
          severitySelect.value = val;
          renderIssues();
        });
        sevPills.append(pill);
      }

      const issues = sourceMatched.filter(issue => {
        if (healthSeverity !== 'all' && issue.severity !== healthSeverity) return false;
        if (!q) return true;
        const haystack = [issue.title, issue.detail, issue.draftTitle, issue.category].filter(Boolean).join(' ').toLocaleLowerCase();
        return haystack.includes(q);
      });
      const isFiltered = healthSource !== 'all' || healthSeverity !== 'all' || Boolean(q);
      summary.hidden = isFiltered;
      resetBtn.hidden = !isFiltered;
      countText.textContent = ui("共 {count} 项").replace('{count}', String(issues.length));

      const groups = new Map();
      for (const issue of issues) {
        const key = issue.category || 'site';
        if (!groups.has(key)) groups.set(key, []);
        groups.get(key).push(issue);
      }

      const rendered = [];
      if (!issues.length) {
        rendered.push(element('p', !isFiltered ? ui("当前站点未发现健康问题。") : ui("没有符合筛选条件的问题。"), 'area-empty'));
      } else {
        for (const [category, items] of groups) {
          const section = element('section', '', 'health-category');
          section.append(element('h4', (categoryNames[category] || ui("其他问题")) + ' (' + items.length + ')'));
          const list = element('ul', '', 'health-list');
          for (const issue of items) {
            const row = element('li', '', 'health-issue');
            row.dataset.severity = issue.severity || 'info';
            const rowHeader = element('div', '', 'health-issue-header');
            rowHeader.append(
              element('span', severityNames[issue.severity] || ui("提示"), 'health-severity'),
              element('strong', issue.title ? ui(issue.title) : ui("检查项"))
            );
            row.append(rowHeader);
            if (issue.detail) row.append(element('p', ui(issue.detail)));
            if (issue.draftID) {
              row.classList.add('health-issue-clickable');
              row.addEventListener('click', event => {
                if (!event.target.closest('button')) ctx.openWriting(issue.draftID);
              });
              const jumpLabel = issue.draftTitle ? ui("打开文章") + ' · ' + issue.draftTitle : ui("打开文章");
              const jump = button(jumpLabel, () => ctx.openWriting(issue.draftID));
              jump.className = 'health-jump';
              row.append(jump);
            }
            if (isLinuxHost && issue.suppressible && issue.fingerprint) {
              const muteBtn = button(ui("忽略此项"), () => run(async () => {
                await api('site/health-suppress', { action: 'suppress', category: issue.category, fingerprint: issue.fingerprint });
                await showHealth(false);
                notice(ui("已忽略该体检项（正文修改后将自动重新检查）。"));
              }));
              muteBtn.className = 'text-button';
              row.append(muteBtn);
            }
            list.append(row);
          }
          section.append(list);
          rendered.push(section);
        }
      }
      issuesHost.replaceChildren(...rendered);
    }

    searchInput.addEventListener('input', () => {
      healthQuery = searchInput.value;
      renderIssues();
    });
    const suppressedList = Array.isArray(report.suppressedIssues) ? report.suppressedIssues : [];
    const suppressedNodes = [];
    if (isLinuxHost && suppressedList.length) {
      const supDetails = element('details', '', 'library-card');
      supDetails.append(element('summary', ui("已忽略的体检项") + ' (' + suppressedList.length + ')'));
      const supUl = element('ul', '', 'writing-tool-list');
      for (const item of suppressedList) {
        const li = element('li', '', 'writing-tool-row');
        li.append(
          element('span', (item.draftTitle ? item.draftTitle + ' · ' : '') + (item.title ? ui(item.title) : ui("检查项"))),
          button(ui("恢复显示"), () => run(async () => {
            await api('site/health-suppress', { action: 'restore', fingerprint: item.fingerprint });
            await showHealth(false);
          }))
        );
        supUl.append(li);
      }
      supDetails.append(supUl, button(ui("全部恢复"), () => run(async () => {
        await api('site/health-suppress', { action: 'clear' });
        await showHealth(false);
        notice(ui("已恢复全部已忽略的体检项。"));
      })));
      suppressedNodes.push(supDetails);
    }
    detail.replaceChildren(heading, summary, filterCard, issuesHost, linkAuditHost, ...suppressedNodes, footerActions);
    renderIssues();
    if (navigate) ctx.showDetail();
  }

  async function showHistory(navigate = true, recordID = null) {
    const result = await api('site/history', recordID ? {id: recordID} : {});
    if (!isCurrent()) return;
    activeSection = 'history';
    activeHistoryID = recordID;
    current = null;
    markDirty(false);
    selectRow(null);
    const heading = element('h3', recordID ? ui("本次发布记录") : ui("近期发布"));
    heading.tabIndex = -1;
    const allRecords = result.activities || result.records || [];
    const filterBar = element('div', '', 'library-kind-pills');
    const recordsHost = element('div', '', 'site-history-host');

    function statusTone(record) {
      if (record.needsAttention) return 'error';
      const s = String(record.status || '').toLowerCase();
      if (s.includes('失败') || s.includes('error') || s.includes('fail')) return 'error';
      if (s.includes('待') || s.includes('等待') || s.includes('检查') || s.includes('warn') || s.includes('pending')) return 'warn';
      if (s.includes('成功') || s.includes('完成') || s.includes('已上线') || s.includes('ok') || s.includes('push')) return 'ok';
      return '';
    }

    function renderRecords() {
      const attentionCount = allRecords.filter(r => r.needsAttention).length;
      if (!recordID && allRecords.length > 0) {
        filterBar.hidden = false;
        filterBar.replaceChildren();
        for (const [val, label] of [
          ['all', ui("全部记录") + ' (' + allRecords.length + ')'],
          ['attention', ui("需关注") + ' (' + attentionCount + ')']
        ]) {
          const pill = element('button', label, 'library-kind-pill' + (historyFilter === val ? ' is-active' : ''));
          pill.type = 'button';
          pill.setAttribute('aria-pressed', String(historyFilter === val));
          pill.addEventListener('click', () => {
            historyFilter = val;
            renderRecords();
          });
          filterBar.append(pill);
        }
      } else {
        filterBar.hidden = true;
      }

      const visibleRecords = (!recordID && historyFilter === 'attention')
        ? allRecords.filter(r => r.needsAttention)
        : allRecords;

      const records = element('ol', '', 'site-history');
      for (const record of visibleRecords) {
        const item = element('li', '', 'site-history-card');
        if (record.id) item.dataset.releaseId = record.id;
        const headRow = element('div', '', 'site-history-card-head');
        const titleBlock = element('div', '', 'site-history-card-title');
        titleBlock.append(element('strong', record.title));
        const tone = statusTone(record);
        const statusChip = element('span', record.kind + ' · ' + record.status, 'site-history-status' + (tone ? ' is-' + tone : ''));
        titleBlock.append(statusChip);
        const date = element('time', new Date(record.at).toLocaleString(document.documentElement.lang), 'muted site-history-time');
        date.dateTime = record.at;
        headRow.append(titleBlock, date);
        item.append(headRow);

        if (record.commit) {
          const commitRow = element('div', '', 'site-history-commit-row');
          commitRow.append(element('code', record.commit));
          const copyBtn = button(ui("复制"), () => copyCommit(record.commit));
          copyBtn.className = 'text-button';
          commitRow.append(copyBtn);
          item.append(commitRow);
        }

        const actionRow = element('div', '', 'area-actions site-history-actions');
        if (!recordID && record.id) actionRow.append(button(ui("查看这次发布记录"), () => run(() => showHistory(true, record.id))));
        if (record.canCheck) actionRow.append(button(ui('重新检查部署'), () => run(async () => {
          await api('site/deployment-check', {id: record.id});
          await showHistory(true, recordID);
        })));
        if (record.checkedAt) item.append(element('p', (record.deploymentMatches ? ui('线上版本与此提交一致') : ui('线上版本与此提交不同')) + ' · ' + new Date(record.checkedAt).toLocaleString()));
        if (record.rollbackCommit) item.append(element('p', ui('本地回滚提交') + ' · ' + record.rollbackCommit));
        if (record.canRollback && overview.capabilities?.publishAll) actionRow.append(button(ui('创建本地回滚提交'), () => run(async () => {
          if (!window.confirm(ui('撤销此次发布的修改并在本地创建新提交？'))) return;
          await api('site/rollback', { id: record.id, confirmed: true });
          await showHistory(true, recordID);
        })));
        if (record.needsAttention && record.draftID) {
          const fixBtn = button(ui('打开文章并重新核对发布'), () => ctx.openWriting(record.draftID, null, true));
          fixBtn.className = 'primary';
          actionRow.append(fixBtn);
        }
        if (actionRow.childElementCount) item.append(actionRow);

        if ((record.diagnostics || []).length) {
          const diagRow = element('div', '', 'site-history-diagnostics');
          for (const log of record.diagnostics) {
            diagRow.append(button(log.level + ' · ' + log.path + ':' + log.line, () => ctx.openWriting(log.draftID, log.bodyLine)));
          }
          item.append(diagRow);
        }
        records.append(item);
      }
      const empty = recordID ? ui("暂无可查看的这次发布记录。") : (historyFilter === 'attention' ? ui("当前没有需要关注的发布记录。") : ui("暂无可查看的文章发布记录。"));
      recordsHost.replaceChildren(records.childElementCount ? records : element('p', empty, 'area-empty'));
    }

    const parts = [heading, filterBar, recordsHost];
    if (recordID) {
      parts.push(button(ui("返回近期发布"), () => run(showHistory)));
    } else {
      const tasks = element('section', '', 'library-card site-pending-tasks');
      tasks.append(element('h4', ui('待处理任务')));
      if ((result.tasks || []).length) {
        const taskActions = element('div', '', 'area-actions');
        for (const task of result.tasks) {
          taskActions.append(button(task.title + ' · ' + ui('重新核对发布'), () => ctx.openWriting(task.id, null, true)));
        }
        tasks.append(taskActions);
      } else {
        tasks.append(element('p', ui('没有待处理的文章发布任务。'), 'muted'));
      }
      parts.push(tasks);
    }
    detail.replaceChildren(...parts);
    renderRecords();
    if (navigate) ctx.showDetail();
  }

  function showMigration() {
    activeSection = 'migration';
    current = null; selectRow(null); markDirty(false);
    const card = element('section', '', 'library-card site-migration-card');
    const file = element('input'); file.type = 'file'; file.accept = '.xml,.wxr,.rss,.atom,.json,.html,.htm,.md,.mdx,.markdown,.zip';
    const label = element('label', ui("博客导出文件（最多 6 MiB）"), 'site-migration-upload'); label.append(file);
    const review = element('section', '', 'site-migration-review');
    card.append(element('p', ui("支持 WordPress WXR、RSS/Atom、JSON、HTML、Markdown 与 Markdown ZIP 压缩包，导入前可逐篇核对与筛选。"), 'muted'), label, review);
    detail.replaceChildren(element('h2', ui("内容迁移")), card); ctx.showDetail();
    file.onchange = () => run(async () => {
      const source = file.files[0]; review.replaceChildren();
      if (!source) return;
      if (source.size > 6*1024*1024) throw new Error(ui("请将文件拆分到每份 6 MiB 以内。"));
      const data = await new Promise((resolve,reject) => {
        const reader = new FileReader(); reader.onerror = () => reject(new Error(ui("无法读取导出文件。")));
        reader.onload = () => resolve(reader.result.split(',')[1]); reader.readAsDataURL(source);
      });
      const plan = await api('site/migration-preview',{name:source.name,data});
      const table = element('fieldset'); table.append(element('legend',ui("选择要导入的文章")));
      const states = {insert:ui("新增"),update:ui("更新"),unchanged:ui("相同"),conflict:ui("有冲突")};
      for (const row of plan.items) {
        const item = element('div'); const pick = element('input'); pick.type='checkbox'; pick.value=row.id;
        pick.disabled=!row.selectable; pick.checked=row.selectable;
        const label=element('label'); label.append(pick,document.createTextNode(states[row.state] + ' · ' + row.title));
        const excerpt=element('details'); excerpt.append(element('summary',row.path || ui("查看正文")),element('pre',row.excerpt,'area-reading-text'));
        item.append(label,excerpt); table.append(item);
      }
      const confirm = button(ui("导入所选文章"),() => run(async () => {
        const ids = [...table.querySelectorAll('input:checked')].map(input=>input.value);
        if (!ids.length) return notice(ui("请先选择要导入的文章。"));
        const saved = await api('site/migration-confirm',{ticket:plan.ticket,ids});
        review.replaceChildren(element('p',ui("已新增 ") + saved.inserted + ui(" 篇，更新 ") + saved.updated + ui(" 篇。")));
      }));
      confirm.disabled = !plan.items.some(row=>row.selectable);
      const summaryRow = element('div', '', 'area-actions');
      summaryRow.append(element('p',ui("图片映射 ") + plan.images + ui(" 条，重定向候选 ") + plan.redirects + ui(" 条。")));
      if (plan.redirectTableCSV) {
        summaryRow.append(button(ui("下载重定向表 CSV"), () => {
          const blob = new Blob([plan.redirectTableCSV], { type: 'text/csv;charset=utf-8' });
          const a = document.createElement('a');
          a.href = URL.createObjectURL(blob);
          a.download = 'redirects.csv';
          a.click();
          setTimeout(() => URL.revokeObjectURL(a.href), 15000);
        }));
      }
      review.replaceChildren(element('h3',plan.source),summaryRow,table,confirm);
    });
  }

  function showWorkspaceExchange() {
    activeSection = 'exchange';
    current = null;
    selectRow(null);
    markDirty(false);

    const exportCard = element('section', '', 'library-card area-form');
    exportCard.append(
      element('h4', ui("导出 .rpworkspaceexchange（兼容 Mac / iOS）")),
      element('p', ui("导出当前站点的文章、本地草稿与内嵌图片为标准 v2 交换包（含 SHA-256 完整性摘要，不含密码与凭据）。"), 'muted')
    );
    const incSite = element('input'); incSite.type = 'checkbox'; incSite.checked = true;
    const incLocal = element('input'); incLocal.type = 'checkbox'; incLocal.checked = true;
    const incAtt = element('input'); incAtt.type = 'checkbox'; incAtt.checked = true;
    const makeCheck = (cb, text) => {
      const lb = element('label', '', 'inline-check');
      lb.append(cb, document.createTextNode(' ' + text));
      return lb;
    };
    exportCard.append(
      makeCheck(incSite, ui("包含站点文章")),
      makeCheck(incLocal, ui("包含仅本地草稿")),
      makeCheck(incAtt, ui("内嵌可读取的图片附件"))
    );
    const exportBtn = button(ui("导出跨设备交换包"), () => run(async () => {
      if (!incSite.checked && !incLocal.checked) {
        notice(ui("请至少勾选站点文章或本地草稿。"));
        return;
      }
      notice(ui("正在生成跨设备交换包…"));
      const res = await api('site/exchange-export', {
        includeSite: incSite.checked,
        includeLocal: incLocal.checked,
        includeAttachments: incAtt.checked
      });
      const blob = new Blob([res.content], { type: 'application/json;charset=utf-8' });
      const a = document.createElement('a');
      a.href = URL.createObjectURL(blob);
      a.download = res.filename || 'workspace.rpworkspaceexchange';
      a.click();
      setTimeout(() => URL.revokeObjectURL(a.href), 15000);
      notice(ui("已导出交换包：") + res.filename + '（' + res.manifest.itemCounts.drafts + ui(" 篇）"));
    }));
    exportBtn.className = 'primary';
    exportCard.append(exportBtn);

    const importCard = element('section', '', 'library-card area-form');
    importCard.append(
      element('h4', ui("导入并对比 .rpworkspaceexchange")),
      element('p', ui("选择 Mac 或 iOS 导出的交换包，先校验 SHA-256 与现有文章差异，再按勾选非破坏性追加导入。"), 'muted')
    );
    const fileInput = element('input');
    fileInput.type = 'file';
    fileInput.accept = '.rpworkspaceexchange,.json,application/json';
    const destSel = element('select');
    destSel.append(
      new Option(ui("导入为仅本地草稿（推荐，不改动站点文件）"), 'localDraft'),
      new Option(ui("导入为站点未发布草稿（含图片附件）"), 'siteDraft')
    );
    const destLabel = element('label', ui("导入目标"));
    destLabel.append(destSel);
    const review = element('div', '', 'area-form');
    fileInput.addEventListener('change', () => review.replaceChildren());

    const statusLabels = {
      new: ui("新增"),
      identical: ui("内容相同"),
      modified: ui("有差异"),
      'slug-conflict': ui("路径冲突")
    };
    const fieldLabels = {
      title: ui("标题"),
      summary: ui("摘要"),
      slug: ui("网址别名"),
      tags: ui("标签"),
      categories: ui("分类"),
      authors: ui("作者"),
      visibility: ui("私密状态"),
      bodyMarkdown: ui("正文")
    };

    const previewBtn = button(ui("校验并对比交换包"), () => run(async () => {
      const f = fileInput.files?.[0];
      if (!f) { notice(ui("请先选择一个 .rpworkspaceexchange 文件。")); return; }
      if (f.size > 8 * 1024 * 1024) { notice(ui("交换包不能超过 8 MiB。")); return; }
      review.replaceChildren();
      const cachedText = new TextDecoder('utf-8', { fatal: true }).decode(await f.arrayBuffer());
      notice(ui("正在校验摘要与对比现有文章…"));
      const plan = await api('site/exchange-preview', { data: cachedText });
      if (fileInput.files?.[0] !== f) return;
      const s = plan.summary || {};
      review.append(element('p',
        ui("校验通过（v") + plan.manifest.version + ui("）· 共 ") + s.total + ui(" 篇：新增 ") + s.newCount
        + ui(" · 差异 ") + s.modifiedCount + ui(" · 冲突 ") + s.conflictCount + ui(" · 相同 ") + s.identicalCount
        + (s.attachmentCount ? ' · ' + s.attachmentCount + ui(" 个附件") : '')
      ));

      const rowsBox = element('div', '', 'writing-tool-list');
      const controls = [];
      for (const item of (plan.items || [])) {
        const row = element('div', '', 'writing-tool-row');
        row.style.flexDirection = 'column';
        row.style.alignItems = 'stretch';
        row.style.gap = '4px';
        const head = element('label', '', 'inline-check');
        const cb = element('input');
        cb.type = 'checkbox';
        cb.checked = Boolean(item.recommendedImport);
        const badge = '[' + (statusLabels[item.status] || item.status) + '] ';
        head.append(cb, document.createTextNode(' ' + badge + item.title + (item.visibility === 'private' ? ' · ' + ui("私密") : '')));
        row.append(head);

        const metaParts = [];
        if (item.sourceProfileName) metaParts.push(ui("来源：") + item.sourceProfileName);
        if (item.attachmentCount) metaParts.push(item.attachmentCount + ui(" 个附件"));
        if (item.targetWordCount) metaParts.push(ui("目标字数：") + item.targetWordCount + ui(" 字"));
        if (item.privateMasked) metaParts.push(ui("私密文章不展示正文差异"));
        else if (item.changedFields?.length) {
          metaParts.push(ui("差异字段：") + item.changedFields.map(k => fieldLabels[k] || k).join('、'));
        }
        if (item.matchedLocalTitle) metaParts.push(ui("本机对应：") + item.matchedLocalTitle);
        if (metaParts.length) row.append(element('div', metaParts.join(' · '), 'muted'));

        let slugInput = null;
        if (item.status === 'slug-conflict' || item.slug) {
          const slugRow = element('label', ui("目标 Slug "), 'inline-check');
          slugInput = element('input');
          slugInput.type = 'text';
          slugInput.value = item.status === 'slug-conflict' ? (item.slug + '-import') : item.slug;
          slugRow.append(slugInput);
          row.append(slugRow);
        }
        controls.push({ cb, item, slugInput });
        rowsBox.append(row);
      }

      const confirmBtn = button(ui("确认导入所选草稿"), () => run(async () => {
        const chosen = controls.filter(c => c.cb.checked);
        if (!chosen.length) { notice(ui("请先勾选要导入的草稿。")); return; }
        const selectedDraftIDs = chosen.map(c => c.item.id);
        const slugOverrides = {};
        for (const c of chosen) {
          if (c.slugInput && c.slugInput.value.trim()) slugOverrides[c.item.id] = c.slugInput.value.trim();
        }
        const imported = await api('site/exchange-import', {
          data: cachedText, previewSHA256: plan.previewSHA256, selectedDraftIDs,
          destination: destSel.value,
          slugOverrides,
          confirmed: true
        });
        review.replaceChildren(element('p',
          ui("导入完成：已追加 ") + (imported.imported || []).length + ui(" 篇草稿")
          + (imported.attachmentsWritten ? ui("，写入 ") + imported.attachmentsWritten + ui(" 个图片附件") : '') + '。'
        ));
        notice(ui("跨设备交换包导入完成。"));
      }));
      confirmBtn.className = 'primary';
      review.append(rowsBox, confirmBtn);
      notice('');
    }));

    importCard.append(fileInput, destLabel, previewBtn, review);
    detail.replaceChildren(element('h2', ui("跨设备工作区交换（.rpworkspaceexchange）")), exportCard, importCard);
    ctx.showDetail();
  }

  async function showConflicts() {
    const list = await api('site/conflicts');
    activeSection = 'conflicts';
    current=null; selectRow(null); markDirty(false);
    const listCard = element('section', '', 'library-card site-conflicts-card');
    if (!list.paths.length) {
      listCard.append(element('p', ui("当前没有可在浏览器解决的公开文章文本冲突。"), 'area-empty'));
    } else {
      const pathActions = element('div', '', 'area-actions site-conflict-paths');
      for (const path of list.paths) pathActions.append(button(path, () => run(async () => {
        const conflict = await api('site/conflict-open', {path});
        const body = element('textarea'); body.rows=12; body.value=conflict.final ?? '';
        const markerHint = element('p', ui('请先处理剩余的 Git 冲突标记。'));
        const refreshResolution = (edited = true) => {
          let text = body.value;
          for (const example of conflict.examples ?? []) text = text.replace(example.replace(/\r\n?/gu, '\n'), '\n');
          stageBtn.disabled = /^(?:<{7,}|>{7,}|\|{7,})(?:[ \t]|\r?$)/mu.test(text);
          markerHint.hidden = !stageBtn.disabled;
          if (edited) markDirty(true);
        };
        body.oninput = () => refreshResolution();
        const finalLabel=element('label', ui("最终文本")); finalLabel.append(body);
        const versions=element('div', '', 'conflict-versions');
        for (const [key,title] of [['base', ui("共同基线")], ['ours', ui("本地版本")], ['theirs', ui("对方版本")]]) {
          const box=element('details', '', 'library-card');
          box.append(element('summary', title), element('pre', conflict[key] ?? ui("该版本没有这个文件。"), 'area-reading-text'));
          if (conflict[key] != null) box.append(button(ui("采用")+title, () => {body.value=conflict[key]; refreshResolution();}));
          versions.append(box);
        }
        if (conflict.fields && conflict.blocks) {
          const section = element('section', '', 'library-card');
          const rows = [...conflict.fields.map(item=>({...item, kind:'fields'})), ...conflict.blocks.map(item=>({...item, kind:'blocks'}))];
          section.append(element('h3', ui("逐项合并 · ")+rows.length));
          const choices = {fields:Object.create(null), blocks:Object.create(null)};
          const compose = button(ui("生成合并结果"), () => run(async () => {
            const result = await api('site/conflict-compose', {path, version:conflict.version, ...choices});
            body.value = result.text; refreshResolution();
          }));
          for (const item of rows) {
            const group=element('fieldset'), picker=element('select');
            group.append(element('legend', (item.kind==='fields' ? ui("字段 ") : ui("正文行 "))+item.label));
            for (const [id,label] of [['base', ui("共同基线")], ['local', ui("本地版本")], ['remote', ui("对方版本")]])
              group.append(element('strong', label), element('pre', item[id], 'area-reading-text'));
            picker.append(new Option(ui("选择版本"), ''), new Option(ui("本地版本"), 'local'), new Option(ui("对方版本"), 'remote'));
            if (item.kind==='blocks' && !item.metadata) picker.append(new Option(ui("两段都保留"), 'both'));
            picker.setAttribute('aria-label', item.label);
            picker.onchange=() => {choices[item.kind][item.id]=picker.value; compose.disabled=rows.some(r=>!choices[r.kind][r.id]);};
            group.append(picker); section.append(group);
          }
          compose.disabled=rows.length>0; section.append(compose); versions.append(section);
        }
        const resolve = deleting => run(async () => {
          if (!window.confirm((deleting ? ui("删除并暂存 ") : ui("写入并暂存 ")) + path + ui("？请在 Mac 确认。"))) return;
          await api('site/conflict-resolve', {path, version:conflict.version, ...(deleting ? {delete:true} : {text:body.value})});
          await showConflicts(); notice(ui("已解决并暂存 ") + path);
        });
        const finalCard = element('section', '', 'library-card area-form');
        finalCard.append(finalLabel);
        const resolveActions = element('div', '', 'area-actions');
        const stageBtn = button(ui("暂存解决结果"), () => resolve(false));
        refreshResolution(false);
        finalCard.append(markerHint);
        stageBtn.className = 'primary';
        resolveActions.append(stageBtn);
        if (conflict.canDelete) resolveActions.append(button(ui("删除文件并暂存"), () => resolve(true)));
        resolveActions.append(button(ui("返回冲突列表"), () => { if (canLeave()) run(showConflicts); }));
        finalCard.append(resolveActions);
        detail.replaceChildren(element('h2', path), versions, finalCard);
      })));
      listCard.append(pathActions);
    }
    detail.replaceChildren(element('h2', ui("Git 三方合并冲突")), listCard);
    ctx.showDetail();
  }

  function renderListing() {
    function group(title) {
      const box = element('fieldset', '', 'site-actions');
      box.append(element('legend', title));
      return box;
    }
    function navBtn(label, sectionKey, action) {
      const b = button(label, () => {
        root.classList.remove('sidebar-open');
        action();
      });
      b.className = 'library-nav-item';
      if (sectionKey) b.dataset.section = sectionKey;
      return b;
    }
    const isLinuxHost = document.documentElement.dataset.workbenchHost === 'linux';
    const views = group(ui("站点管理")), checks = group(ui("检查与诊断")), publish = group(ui("发布与部署")), pagesGroup = group(ui("站点页面"));
    views.append(navBtn(ui("站点概览"), 'overview', () => {
      if (canLeave()) { showOverview(); ctx.showDetail(); }
    }));
    views.append(navBtn(ui("内容迁移"), 'migration', () => { if (canLeave()) showMigration(); }));
    if (isLinuxHost) {
      views.append(navBtn(ui("跨设备交换包"), 'exchange', () => { if (canLeave()) showWorkspaceExchange(); }));
      views.append(navBtn(ui("设备与会话"), 'devices', () => { if (canLeave()) run(showDevices); }));
      views.append(navBtn(ui("存储占用与备份"), 'storage', () => { if (canLeave()) run(showStorageAndBackup); }));
      views.append(navBtn(ui("操作日志"), 'operations', () => { if (canLeave()) run(showOperations); }));
    }
    if (overview.canCreate) {
      const createBtn = navBtn(ui("新建页面"), 'creation', () => { if (canLeave()) showCreation(); });
      pagesGroup.append(createBtn);
    }

    checks.append(navBtn(ui("站点体检"), 'health', () => openHealth('all')));
    if (overview.canScan) checks.append(navBtn(ui("运行项目检查"), '', runProjectScan));
    const caps = overview.capabilities || null;
    if (caps ? caps.buildCheck : overview.canScan) checks.append(navBtn(ui("运行发布前检查"), '', () => {
      if (!canLeave()) return;
      run(async () => {
        notice(ui("正在检查站点。需要运行项目构建时，请在 Mac 确认。"));
        const result = await api('site/preflight');
        showOverview();
        detail.append(element('h3', ui("发布前检查 · ") + ui(result.status)), element('p', result.message));
        ctx.showDetail();
        notice('');
      });
    }));
    if (overview.canScan && (!caps || caps.conflictResolve !== false)) checks.append(navBtn(ui("Git 冲突"), 'conflicts', () => { if (canLeave()) run(showConflicts); }));

    publish.append(navBtn(ui("近期发布"), 'history', () => { if (canLeave()) run(showHistory); }));
    if (isLinuxHost && overview.canScan) {
      publish.append(navBtn(ui("Git 分支与同步"), 'branches', () => { if (canLeave()) run(showBranches); }));
      publish.append(navBtn(ui("提交日志与 Diff"), 'gitlog', () => { if (canLeave()) run(showGitLog); }));
    }
    publish.append(navBtn(ui("发布设置"), 'settings', () => { if (canLeave()) showSettings(); }));
    if (overview.canScan && (!caps || caps.publishAll !== false)) {
      const pubAllBtn = navBtn(ui("发布全部…"), '', runPublishAll);
      publish.append(pubAllBtn);
    }

    const rows = overview.pages.map(page => {
      const item = button('', () => {
        root.classList.remove('sidebar-open');
        if (page.id === current?.id) ctx.showDetail();
        else if (canLeave()) run(() => open(page.id));
      });
      item.className = 'area-row library-nav-item site-page-row';
      item.dataset.page = page.id;
      item.append(element('strong', page.title), element('small', page.route + (page.draft ? ui(" · 草稿") : '')));
      return item;
    });
    if (rows.length) pagesGroup.append(...rows);
    else pagesGroup.append(element('p', overview.canCreate
      ? ui("当前没有独立站点页面。") : ui("在 Mac 上选择含内容目录的站点项目后，这里会显示站点页面。"), 'library-sidebar-empty'));
    listing.replaceChildren(views, checks, publish, pagesGroup);
    selectRow(current?.id);
  }

  async function refresh(background = false) {
    const result = await api('site/overview');
    if (!isCurrent()) return;
    const sameSite = overview?.sites.find(site => site.isActive)?.id === result.sites.find(site => site.isActive)?.id;
    overview = result;
    renderSiteSwitcher();
    renderListing();
    if (!background || !sameSite || activeSection === 'overview' ||
        (activeSection === 'page' && !overview.pages.some(page => page.id === current?.id))) {
      showOverview();
      if (!background && window.innerWidth <= 650) ctx.showDetail();
    } else if (activeSection === 'health') {
      await showHealth(false);
    } else if (activeSection === 'history') {
      await showHistory(false, activeHistoryID);
    }
  }

  function showSettings() {
    showOverview();
    activeSection = 'settings';
    selectRow(null);
    const settingsVersion = overview.settingsVersion;
    ctx.showDetail();
    const publishCard = element('section', '', 'library-card');
    publishCard.append(element('h4', ui("发布与部署配置")));
    const form = element('div', '', 'area-form');
    function field(label, input, targetForm = form) {
      const wrapper = element('label', label);
      wrapper.append(input);
      targetForm.append(wrapper);
      return input;
    }
    const readOnlySettings = overview.settingsVersion === 'server-config-readonly';
    const branch = field(ui("Git 发布分支"), element('input'));
    branch.value = overview.branch || '';
    branch.disabled = readOnlySettings;
    const strategy = field(ui("发布策略"), element('select'));
    strategy.append(new Option(ui("直接提交"), 'direct'), new Option(ui("分支 + PR/MR"), 'reviewRequest'));
    strategy.value = overview.strategy;
    strategy.disabled = readOnlySettings;
    form.append(element('p', ui("部署服务 · ") + ui(overview.provider), 'muted'));
    const polling = field(ui("自动检查部署状态"), element('input'));
    polling.type = 'checkbox';
    polling.checked = overview.polling;
    polling.disabled = readOnlySettings;
    const interval = field(ui("检查间隔（分钟）"), element('input'));
    interval.type = 'number';
    interval.min = 5;
    interval.max = 60;
    interval.value = overview.interval;
    interval.disabled = readOnlySettings;
    form.addEventListener('input', () => markDirty(true));
    if (!readOnlySettings) {
      const saveBtn = button(ui("保存发布设置"), () => run(async () => {
        if (!branch.value.trim() || !interval.value || !interval.checkValidity()) throw new Error(ui("请填写发布分支和 5–60 分钟的间隔。"));
        notice(ui("请在 Mac 确认保存站点设置。"));
        await api('site/settings', {version: settingsVersion, branch: branch.value.trim(), strategy: strategy.value,
          polling: polling.checked, interval: Number(interval.value)});
        await refresh();
        notice(ui("发布设置已保存。"));
      }));
      saveBtn.className = 'primary';
      form.append(saveBtn);
    }
    publishCard.append(form);

    const caps = overview.capabilities || null;
    const nodes = [element('h3', ui("发布设置")), publishCard];
    if (document.documentElement.dataset.workbenchHost !== 'linux' && (!caps || caps.siteSwitch !== false)) {
      const switchCard = element('section', '', 'library-card');
      switchCard.append(element('h4', ui("手动切换站点")));
      const switchForm = element('div', '', 'area-form');
      const name = field(ui("切换到其他站点（输入 Mac 上的完整名称）"), element('input'), switchForm);
      switchForm.append(button(ui("请求切换站点"), () => run(async () => {
        if (!name.value.trim()) throw new Error(ui("请输入要切换到的站点名称。"));
        if (!window.confirm(ui("切换后，本连接结束。其他站点需要重新配对。继续？"))) return;
        notice(ui("请在 Mac 上确认切换站点。"));
        await api('site/switch', {name: name.value.trim()});
        markDirty(false);
        location.reload();
      })));
      switchCard.append(switchForm);
      nodes.push(switchCard);
    }
    detail.replaceChildren(...nodes);
  }

  function showCreation() {
    activeSection = 'creation';
    current = null;
    selectRow(null);
    markDirty(false);
    const card = element('section', '', 'library-card');
    const form = element('form', '', 'area-form');
    const title = element('input');
    title.required = true;
    title.maxLength = 240;
    const filename = element('input');
    filename.required = true;
    filename.maxLength = 255;
    filename.placeholder = 'about.md';
    filename.spellcheck = false;
    const titleLabel = element('label', ui("页面标题"));
    const filenameLabel = element('label', ui("Markdown 文件名"));
    titleLabel.append(title);
    filenameLabel.append(filename);
    const controls = element('div', '', 'area-actions');
    const submit = element('button', ui("创建草稿"), 'primary');
    submit.type = 'submit';
    controls.append(submit, button(ui("取消"), () => { if (canLeave()) showOverview(); }));
    form.append(titleLabel, filenameLabel, controls);
    form.addEventListener('input', () => markDirty(Boolean(title.value || filename.value)));
    form.addEventListener('submit', event => {
      event.preventDefault();
      run(async () => {
        const page = await api('site/create', { title: title.value, filename: filename.value, scope: overview.scope });
        if (!isCurrent()) return;
        markDirty(false);
        overview.pages.push(page);
        renderListing();
        notice(ui("页面草稿已创建。"));
        await open(page.id);
      });
    });
    card.append(form);
    detail.replaceChildren(element('h3', ui("新建独立页面")), card);
    ctx.showDetail();
    title.focus();
  }

  async function open(id) {
    const page = await api('site/open', { id });
    if (!isCurrent()) return;
    activeSection = 'page';
    current = page;
    selectRow(id);
    markDirty(false);
    const field = element('textarea');
    field.rows = 15;
    field.spellcheck = false;
    field.value = page.source;
    const initialText = field.value;
    const usesCRLF = page.source.includes('\r\n') && !/(^|[^\r])\n|\r(?!\n)/.test(page.source);
    const label = element('label', ui("页面源文（含 Front Matter）"), 'site-page-source-label');
    label.append(field);
    const previewPane = element('div', '', 'site-page-preview-pane');
    const editorSurface = element('div', '', 'site-page-surface');
    editorSurface.append(label, previewPane);

    const modeSwitch = element('div', '', 'site-page-mode-switch');
    modeSwitch.setAttribute('role', 'group');
    modeSwitch.setAttribute('aria-label', ui("页面视图模式"));
    const modeButtons = new Map();
    const applyEditorMode = nextMode => {
      pageEditorMode = nextMode;
      editorSurface.dataset.mode = pageEditorMode;
      label.hidden = pageEditorMode === 'preview';
      previewPane.hidden = pageEditorMode === 'edit';
      for (const [m, b] of modeButtons) {
        b.setAttribute('aria-pressed', String(m === pageEditorMode));
        b.classList.toggle('is-active', m === pageEditorMode);
      }
      if (pageEditorMode !== 'edit') renderPageMarkdownPreview(field.value, previewPane);
    };
    for (const [m, text] of [['edit', ui("编辑")], ['split', ui("分栏")], ['preview', ui("预览")]]) {
      const btn = button(text, () => applyEditorMode(m));
      btn.dataset.siteEditorMode = m;
      modeButtons.set(m, btn);
      modeSwitch.append(btn);
    }

    const controls = element('div', '', 'area-actions');
    const metrics = element('span', '', 'muted site-page-metrics');
    const updateMetrics = () => {
      const chars = field.value.length;
      const lines = field.value ? field.value.split('\n').length : 0;
      metrics.textContent = chars + ui(" 字 · ") + lines + ui(" 行");
    };
    updateMetrics();
    const status = element('span', ui("已读取项目文件"));
    status.setAttribute('role', 'status');
    const performSave = () => run(async () => {
      if (!dirty) return;
      const source = usesCRLF ? field.value.replace(/\n/g, '\r\n') : field.value;
      await api('site/save', { id, version: page.version, source });
      if (!isCurrent()) return;
      markDirty(false);
      save.disabled = true;
      status.textContent = ui("已保存到项目");
      notice(ui("页面已保存到 Mac 项目。"));
      // Re-discover titles and visibility using the same rules as the native page editor.
      const next = await api('site/overview');
      if (!isCurrent()) return;
      overview = next;
      renderListing();
      if (next.pages.some(row => row.id === id)) await open(id);
      else showOverview();
    });
    const save = button(ui("保存页面"), performSave);
    save.className = 'primary';
    save.disabled = true;
    let previewTimer = 0;
    field.addEventListener('input', () => {
      markDirty(field.value !== initialText);
      save.disabled = !dirty;
      status.textContent = dirty ? ui("有未保存修改") : ui("已读取项目文件");
      updateMetrics();
      if (pageEditorMode !== 'edit') {
        clearTimeout(previewTimer);
        previewTimer = setTimeout(() => renderPageMarkdownPreview(field.value, previewPane), 120);
      }
    });
    field.addEventListener('keydown', event => {
      if ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === 's') {
        event.preventDefault();
        if (dirty) performSave();
      }
    });
    const reload = button(ui("重新读取"), () => { if (canLeave()) run(() => open(id)); });
    controls.append(modeSwitch, save, reload, metrics, status);
    const pageHeader = element('header', '', 'library-doc-header site-page-header');
    const titleWrap = element('div', '', 'library-doc-title-row');
    titleWrap.append(element('h3', page.title), element('p', (kindNames[page.kind] || ui("页面")) + ' · ' + page.route, 'muted'));
    pageHeader.append(titleWrap, controls);
    const body = element('div', '', 'area-form site-page-editor');
    body.append(editorSurface);
    detail.replaceChildren(pageHeader, body);
    applyEditorMode(pageEditorMode);
    ctx.showDetail();
  }

  function handleSSE(event) {
    if (!isCurrent()) {
      window.removeEventListener('workbench:sse', handleSSE);
      return;
    }
    const name = event?.detail?.event ?? event?.detail?.type;
    if (name !== 'site-changed' && name !== 'health-changed') return;
    if (busy) return;
    if (dirty) {
      notice(ui("Mac 站点状态已更新，保存或放弃当前修改后可刷新查看。"));
      return;
    }
    if (name === 'health-changed') {
      if (activeSection === 'health') run(() => showHealth(false));
      return;
    }
    run(() => refresh(true));
  }
  window.addEventListener('workbench:sse', handleSSE);
  ctx.onLeave(() => window.removeEventListener('workbench:sse', handleSSE));

  const refreshSiteBtn = button(ui("刷新站点"), () => {
    if (canLeave()) run(refresh);
  });
  toolbar.append(sidebarToggle, element('h1', ui("站点")), siteSwitcherLabel, refreshSiteBtn);
  await run(async () => {
    await refresh();
    if (ctx.section === 'health' && isCurrent()) {
      await showHealth();
    } else if (ctx.section === 'history' && isCurrent()) {
      await showHistory(true, ctx.documentID || null);
    } else if (ctx.section === 'settings' && isCurrent()) {
      showSettings();
    } else if (ctx.section === 'migration' && isCurrent()) {
      showMigration();
    }
  });
  if (ctx.section === 'history' && activeSection === 'history' && isCurrent()) {
    detail.querySelector('h3')?.focus({preventScroll:true});
  }
  if (ctx.section === 'health' && activeSection === 'health' && isCurrent()) {
    detail.querySelector('h3')?.focus({preventScroll:true});
  }
});
