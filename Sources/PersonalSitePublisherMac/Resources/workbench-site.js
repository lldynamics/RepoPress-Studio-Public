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
  let dirty = false;
  let busy = false;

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
  const toolbar = element('header', '', 'area-toolbar');
  const siteSwitcherLabel = element('label', ui("切换站点"), 'site-switcher-label');
  const siteSwitcher = element('select', '', 'site-switcher');
  siteSwitcher.setAttribute('aria-label', ui("切换站点"));
  siteSwitcherLabel.hidden = true;
  siteSwitcherLabel.append(siteSwitcher);
  const columns = element('div', '', 'area-columns');
  const listing = element('section', '', 'area-list');
  const detail = element('section', '', 'area-detail');
  listing.setAttribute('aria-label', ui("站点页面"));
  detail.setAttribute('aria-label', ui("站点信息与页面编辑"));
  columns.append(listing, detail);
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
      if (row.dataset.page === id) row.setAttribute('aria-current', 'page');
      else row.removeAttribute('aria-current');
    }
  }

  function renderSiteSwitcher() {
    const sites = Array.isArray(overview?.sites) ? overview.sites : [];
    if (!sites.length) {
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
    if (!target || target.id === activeSite?.id) return;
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
    const info = element('dl', '', 'area-facts');
    function fact(name, value) { info.append(element('dt', name), element('dd', value)); }
    const activeSite = Array.isArray(overview.sites) ? overview.sites.find(site => site.isActive) : null;
    if (activeSite?.url) fact(ui("站点地址"), activeSite.url);
    fact(ui("站点类型"), overview.kind);
    fact(ui("发布分支"), overview.branch || ui("未设置"));
    fact(ui("可管理页面"), String(overview.pages.length));
    const scan = overview.scan;
    if (scan) {
      fact(ui("Mac 最近检查"), new Date(scan.at).toLocaleString(document.documentElement.lang));
      fact(ui("Git 仓库"), scan.git ? ui("已识别") : ui("未识别"));
      fact(ui("内容目录"), scan.content ? ui("已找到") : ui("未找到"));
      fact(ui("资源目录"), scan.assets ? ui("已找到") : ui("未找到"));
      fact(ui("检查结果"), ui(scan.status));
      fact(ui("同步状态"), ui(scan.sync));
      fact(ui("本地变更文件"), String(scan.changes));
      for (const file of scan.files || []) info.append(button((file.side==='remote'?ui('远端'):ui('本地'))+' · '+file.status+' · '+file.path,()=>ctx.openWriting(file.id)));

    } else {
      fact(ui("项目检查"), ui("Mac 尚无此项目的检查记录"));
    }
    detail.replaceChildren(element('h3', overview.name));
    if (scan && (scan.errors || scan.warnings)) {
      const alert = element('div', '', 'site-check-notice');
      alert.append(element('strong', ui("检查提醒")), element('span', scan.errors + ui(" 项错误，") +
        scan.warnings + ui(" 项警告，共 ") + scan.issues + ui(" 项")), button(ui("查看这 {count} 项").replace('{count}', String(scan.issues)), () => openHealth('repository')),
        button(ui("全部体检"), () => openHealth('all')));
      detail.append(alert);
    }
    detail.append(info);
  }

  function openHealth(source) {
    if (!canLeave()) return;
    healthSource = source;
    healthSeverity = 'all';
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
    const scoreRow = element('div', '', 'health-score-row');
    const score = element('strong', String(report.score ?? 0), 'health-score');
    const scoreLabel = element('span', ui("健康评分"), 'health-score-label');
    scoreRow.append(scoreLabel, score);
    if (report.title) scoreRow.append(element('span', report.title, 'health-status'));
    summary.append(scoreRow);
    if (report.message) summary.append(element('p', report.message));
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
    function renderIssues() {
      const issues = (report.issues || []).filter(issue =>
        (healthSource === 'all' || healthSource === (issue.draftID ? 'article' : 'repository')) &&
        (healthSeverity === 'all' || issue.severity === healthSeverity));
      const groups = new Map();
      for (const issue of issues) {
        const key = issue.category || 'site';
        if (!groups.has(key)) groups.set(key, []);
        groups.get(key).push(issue);
      }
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
      const body = [heading];
      if (healthSource === 'all' && healthSeverity === 'all') body.push(summary);
      const filters = element('div', '', 'area-actions');
      function selector(label, options, selected, update) {
        const select = element('select');
        select.setAttribute('aria-label', label);
        for (const [value, title] of options) select.add(new Option(title, value));
        select.value = selected;
        select.onchange = () => {
          update(select.value);
          renderIssues();
          detail.querySelector('select[aria-label="' + label + '"]').focus();
        };
        filters.append(select);
      }
      selector(ui("问题来源"), [['all',ui("全部来源")],['repository',ui("仓库")],['article',ui("文章")]], healthSource,
        value => { healthSource = value; });
      selector(ui("严重程度"), [['all',ui("全部级别")], ...Object.entries(severityNames)], healthSeverity,
        value => { healthSeverity = value; });
      if (healthSource !== 'all' || healthSeverity !== 'all') {
        filters.append(button(ui("全部体检"), () => { healthSource = healthSeverity = 'all'; renderIssues(); heading.focus(); }));
      }
      body.push(filters, element('p', ui("共 {count} 项").replace('{count}', String(issues.length))));

      if (!issues.length) {
        body.push(element('p', healthSource === 'all' && healthSeverity === 'all' ? ui("当前站点未发现健康问题。") : ui("没有符合筛选条件的问题。"), 'area-empty'));
      } else {
        for (const [category, items] of groups) {
          const section = element('section', '', 'health-category');
          section.append(element('h4', categoryNames[category] || ui("其他问题")));
          const list = element('ul', '', 'health-list');
          for (const issue of items) {
            const row = element('li', '', 'health-issue');
            row.dataset.severity = issue.severity || 'info';
            const rowHeader = element('div', '', 'health-issue-header');
            rowHeader.append(
              element('span', severityNames[issue.severity] || ui("提示"), 'health-severity'),
              element('strong', issue.title || ui("检查项"))
            );
            row.append(rowHeader);
            if (issue.detail) row.append(element('p', issue.detail));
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
            list.append(row);
          }
          section.append(list);
          body.push(section);
        }
      }
      const actions = element('div', '', 'area-actions');
      actions.append(button(ui("重新体检"), () => { if (canLeave()) run(showHealth); }));
      body.push(actions);
      detail.replaceChildren(...body);
    }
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
    const records = element('ol', '', 'site-history');
    for (const record of result.activities || result.records) {
      const item = element('li');
      if (record.id) item.dataset.releaseId = record.id;
      const date = element('time', new Date(record.at).toLocaleString(document.documentElement.lang));
      date.dateTime = record.at;
      item.append(element('strong', record.title), element('p', record.kind + ' · ' + record.status), date);
      if (record.commit) item.append(element('code', record.commit));
      if (!recordID && record.id) item.append(button(ui("查看这次发布记录"), () => run(() => showHistory(true, record.id))));
      if (record.canCheck) item.append(button(ui('重新检查部署'),()=>run(async()=>{
        await api('site/deployment-check',{id:record.id}); await showHistory(true, recordID);
      })));
      if (record.needsAttention && record.draftID) item.append(button(ui('打开文章并重新核对发布'),()=>ctx.openWriting(record.draftID,null,true)));
      for (const log of record.diagnostics || []) item.append(button(log.level + ' · ' + log.path + ':' + log.line,()=>ctx.openWriting(log.draftID,log.bodyLine)));
      records.append(item);
    }
    const empty = recordID ? ui("暂无可查看的这次发布记录。") : ui("暂无可查看的文章发布记录。");
    detail.replaceChildren(heading, records.childElementCount ? records : element('p', empty, 'area-empty'));
    if (recordID) {
      detail.append(button(ui("返回近期发布"), () => run(showHistory)));
    } else {
      const tasks = element('section'); tasks.append(element('h3',ui('待处理任务')));
      for (const task of result.tasks || []) tasks.append(button(task.title + ' · ' + ui('重新核对发布'),()=>ctx.openWriting(task.id,null,true)));
      if (!result.tasks?.length) tasks.append(element('p',ui('没有待处理的文章发布任务。')));
      detail.append(tasks);
    }
    if (navigate) ctx.showDetail();
  }

  function showMigration() {
    activeSection = 'migration';
    current = null; selectRow(null); markDirty(false);
    const file = element('input'); file.type = 'file'; file.accept = '.xml,.wxr,.rss,.atom,.json,.md,.mdx,.markdown';
    const label = element('label',ui("博客导出文件（最多 6 MiB）")); label.append(file);
    const review = element('section');
    detail.replaceChildren(element('h2',ui("内容迁移")),label,review); ctx.showDetail();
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
      review.replaceChildren(element('h3',plan.source),element('p',ui("图片映射 ") + plan.images + ui(" 条，重定向候选 ") + plan.redirects + ui(" 条。")),table,confirm);
    });
  }

  async function showConflicts() {
    const list = await api('site/conflicts');
    activeSection = 'conflicts';
    current=null; selectRow(null); markDirty(false);
    detail.replaceChildren(element('h2',ui("Git 三方合并冲突")));
    if (!list.paths.length) detail.append(element('p',ui("当前没有可在浏览器解决的公开文章文本冲突。")));
    for (const path of list.paths) detail.append(button(path,() => run(async () => {
      const conflict = await api('site/conflict-open',{path});
      const body = element('textarea'); body.rows=12; body.value=conflict.final ?? '';
      body.oninput=()=>markDirty(true);
      const finalLabel=element('label',ui("最终文本")); finalLabel.append(body);
      const versions=element('div','','conflict-versions');
      for (const [key,title] of [['base',ui("共同基线")],['ours',ui("本地版本")],['theirs',ui("对方版本")]]) {
        const box=element('details'); box.append(element('summary',title),element('pre',conflict[key] ?? ui("该版本没有这个文件。"),'area-reading-text'));
        if (conflict[key] != null) box.append(button(ui("采用")+title,()=>{body.value=conflict[key]; markDirty(true);}));
        versions.append(box);
      }
      if (conflict.fields && conflict.blocks) {
        const section = element('section');
        const rows = [...conflict.fields.map(item=>({...item,kind:'fields'})),...conflict.blocks.map(item=>({...item,kind:'blocks'}))];
        section.append(element('h3',ui("逐项合并 · ")+rows.length));
        const choices = {fields:Object.create(null), blocks:Object.create(null)};
        const compose = button(ui("生成合并结果"),()=>run(async()=>{
          const result = await api('site/conflict-compose',{path,version:conflict.version,...choices});
          body.value = result.text; markDirty(true);
        }));
        for (const item of rows) {
          const group=element('fieldset'), picker=element('select');
          group.append(element('legend',(item.kind==='fields'?ui("字段 "):ui("正文行 "))+item.label));
          for (const [id,label] of [['base',ui("共同基线")],['local',ui("本地版本")],['remote',ui("对方版本")]])
            group.append(element('strong',label),element('pre',item[id],'area-reading-text'));
          picker.append(new Option(ui("选择版本"),''),new Option(ui("本地版本"),'local'),new Option(ui("对方版本"),'remote'));
          if (item.kind==='blocks') picker.append(new Option(ui("两段都保留"),'both'));
          picker.setAttribute('aria-label',item.label);
          picker.onchange=()=>{choices[item.kind][item.id]=picker.value;compose.disabled=rows.some(r=>!choices[r.kind][r.id]);};
          group.append(picker);section.append(group);
        }
        compose.disabled=rows.length>0; section.append(compose);versions.append(section);
      }
      const resolve = deleting => run(async () => {
        if (!window.confirm((deleting ? ui("删除并暂存 ") : ui("写入并暂存 ")) + path + ui("？请在 Mac 确认。"))) return;
        await api('site/conflict-resolve',{path,version:conflict.version,...(deleting ? {delete:true} : {text:body.value})});
        await showConflicts(); notice(ui("已解决并暂存 ") + path);
      });
      detail.replaceChildren(element('h2',path),versions,finalLabel,button(ui("暂存解决结果"),()=>resolve(false)));
      if (conflict.canDelete) detail.append(button(ui("删除文件并暂存"),()=>resolve(true)));
      detail.append(button(ui("返回冲突列表"),()=>{if(canLeave()) run(showConflicts);}));
    })));
    ctx.showDetail();
  }

  function renderListing() {
    function group(title) {
      const box = element('fieldset', '', 'site-actions');
      box.append(element('legend', title));
      return box;
    }
    const pages = group(ui("站点页面")), checks = group(ui("检查")), publish = group(ui("发布"));
    pages.append(button(ui("站点概览"), () => {
      if (canLeave()) { showOverview(); ctx.showDetail(); }
    }));
    checks.append(button(ui("站点体检"), () => {
      openHealth('all');
    }));
    if (overview.canScan) checks.append(button(ui("运行项目检查"), () => {
      if (canLeave()) run(async () => {
        overview = await api('site/scan');
        renderListing();
        showOverview();
        ctx.showDetail();
      });
    }));
    if (overview.canScan) checks.append(button(ui("运行发布前检查"), () => {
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
    pages.append(button(ui("内容迁移"), () => { if (canLeave()) showMigration(); }));
    if (overview.canScan) checks.append(button(ui("Git 冲突"), () => { if (canLeave()) run(showConflicts); }));
    publish.append(button(ui("发布设置"), () => { if (canLeave()) showSettings(); }));
    if (overview.canScan) publish.append(button(ui("发布全部…"), () => {
      if (!canLeave() || !window.confirm(ui("准备发布「") + overview.name + ui("」全部变更？请在 Mac 核对文件清单并确认推送。"))) return;
      run(async () => {
        notice(ui("请在 Mac 确认准备操作并核对完整发布清单。"));
        await api('site/publish-all');
        await showHistory();
        notice(ui("Mac 已确认推送成功。"));
      });
    }));
    publish.append(button(ui("近期发布"), () => { if (canLeave()) run(showHistory); }));
    if (overview.canCreate) pages.append(button(ui("新建页面"), () => { if (canLeave()) showCreation(); }));
    const rows = overview.pages.map(page => {
      const item = button('', () => {
        if (page.id === current?.id) ctx.showDetail();
        else if (canLeave()) run(() => open(page.id));
      });
      item.className = 'area-row';
      item.dataset.page = page.id;
      item.append(element('strong', page.title), element('small', page.route + (page.draft ? ui(" · 草稿") : '')));
      return item;
    });
    listing.replaceChildren(pages, checks, publish, ...rows);
    if (!rows.length) listing.append(element('p', overview.canCreate
      ? ui("当前没有独立站点页面。") : ui("在 Mac 上选择含内容目录的站点项目后，这里会显示站点页面。"), 'area-empty'));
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
    } else if (activeSection === 'health') {
      await showHealth(false);
    } else if (activeSection === 'history') {
      await showHistory(false, activeHistoryID);
    }
  }

  function showSettings() {
    showOverview();
    activeSection = 'settings';
    const settingsVersion = overview.settingsVersion;
    ctx.showDetail();
    const form = element('div', '', 'area-form');
    function field(label, input) {
      const wrapper = element('label', label);
      wrapper.append(input);
      form.append(wrapper);
      return input;
    }
    const branch = field(ui("Git 发布分支"), element('input'));
    branch.value = overview.branch || '';
    const strategy = field(ui("发布策略"), element('select'));
    strategy.append(new Option(ui("直接提交"), 'direct'), new Option(ui("分支 + PR/MR"), 'reviewRequest'));
    strategy.value = overview.strategy;
    form.append(element('p', ui("部署服务 · ") + ui(overview.provider)));
    const polling = field(ui("自动检查部署状态"), element('input'));
    polling.type = 'checkbox';
    polling.checked = overview.polling;
    const interval = field(ui("检查间隔（分钟）"), element('input'));
    interval.type = 'number';
    interval.min = 5;
    interval.max = 60;
    interval.value = overview.interval;
    form.addEventListener('input', () => markDirty(true));
    form.append(button(ui("保存发布设置"), () => run(async () => {
      if (!branch.value.trim() || !interval.value || !interval.checkValidity()) throw new Error(ui("请填写发布分支和 5–60 分钟的间隔。"));
      notice(ui("请在 Mac 确认保存站点设置。"));
      await api('site/settings', {version: settingsVersion, branch: branch.value.trim(), strategy: strategy.value,
        polling: polling.checked, interval: Number(interval.value)});
      await refresh();
      notice(ui("发布设置已保存。"));
    })));
    const name = field(ui("切换到其他站点（输入 Mac 上的完整名称）"), element('input'));
    form.append(button(ui("请求切换站点"), () => run(async () => {
      if (!name.value.trim()) throw new Error(ui("请输入要切换到的站点名称。"));
      if (!window.confirm(ui("切换后，本连接结束。其他站点需要重新配对。继续？"))) return;
      notice(ui("请在 Mac 上确认切换站点。"));
      await api('site/switch', {name: name.value.trim()});
      markDirty(false);
      location.reload();
    })));
    detail.replaceChildren(element('h3', ui("发布设置")), form);
  }

  function showCreation() {
    activeSection = 'creation';
    current = null;
    selectRow(null);
    markDirty(false);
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
    detail.replaceChildren(element('h3', ui("新建独立页面")), form);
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
    const label = element('label', ui("页面源文（含 Front Matter）"));
    label.append(field);
    const controls = element('div', '', 'area-actions');
    const status = element('span', ui("已读取项目文件"));
    status.setAttribute('role', 'status');
    const save = button(ui("保存页面"), () => run(async () => {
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
    }));
    save.className = 'primary';
    save.disabled = true;
    field.addEventListener('input', () => {
      markDirty(field.value !== initialText);
      save.disabled = !dirty;
      status.textContent = dirty ? ui("有未保存修改") : ui("已读取项目文件");
    });
    const reload = button(ui("重新读取"), () => { if (canLeave()) run(() => open(id)); });
    controls.append(save, reload, status);
    const body = element('div', '', 'area-form');
    body.append(label, controls);
    detail.replaceChildren(element('h3', page.title),
      element('p', (kindNames[page.kind] || ui("页面")) + ' · ' + page.route), body);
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

  toolbar.append(element('h2', ui("站点")), siteSwitcherLabel, button(ui("刷新站点"), () => {
    if (canLeave()) run(refresh);
  }));
  await run(async () => {
    await refresh();
    if (ctx.section === 'health' && isCurrent()) {
      await showHealth();
    } else if (ctx.section === 'history' && ctx.documentID && isCurrent()) {
      await showHistory(true, ctx.documentID);
    }
  });
  if (ctx.section === 'history' && activeSection === 'history' && isCurrent()) {
    detail.querySelector('h3')?.focus({preventScroll:true});
  }
  if (ctx.section === 'health' && activeSection === 'health' && isCurrent()) {
    detail.querySelector('h3')?.focus({preventScroll:true});
  }
});
