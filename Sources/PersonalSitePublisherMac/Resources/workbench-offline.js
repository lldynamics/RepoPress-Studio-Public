'use strict';

(() => {
  const shelf = 'repopress.studio.offline.';
  const captures = 'repopress.offlineCaptureQueue.';
  const active = () => globalThis.window?.RepoPressPairingFence?.active() !== false;

  function readShelf(key) {
    if (!active()) return null;
    try {
      const raw = localStorage.getItem(key);
      if (raw === null) return {};
      const all = JSON.parse(raw);
      if (!all || typeof all !== 'object' || Array.isArray(all)) return null;
      return Object.entries(all).every(([id, item]) => id && item?.id === id &&
        typeof item.version === 'string' && typeof item.text === 'string' &&
        (item.title === undefined || typeof item.title === 'string') &&
        (item.dirty === undefined || typeof item.dirty === 'boolean')) ? all : null;
    } catch { return null; }
  }

  // Never infer ownership from the site or origin alone. Both hosts supply a
  // stable workspace fingerprint and a separate, replaceable pairing ID.
  function identity(raw) {
    try {
      const tuple = JSON.parse(raw);
      if (!Array.isArray(tuple) || tuple.length !== 3) return null;
      const [site, workspace, device] = tuple;
      if (typeof site !== 'string' || !site.trim() ||
          typeof workspace !== 'string' || !/^[a-f0-9]{64}$/.test(workspace) ||
          typeof device !== 'string' || !/^[0-9A-F]{8}$/.test(device)) return null;
      return { site, workspace, device };
    } catch { return null; }
  }

  function owner(ctx) {
    if (!ctx.session() || !active()) return null;
    const current = identity(ctx.scope());
    return current && current.site === ctx.state().site && current.workspace === ctx.recoveryScope()
      ? current : null;
  }

  function source(ctx, key) {
    const here = owner(ctx);
    if (!here || typeof key !== 'string') return null;
    const type = key.startsWith(shelf) ? 'article' : ctx.nas && key.startsWith(captures) ? 'note' : null;
    if (!type) return null;
    const old = identity(key.slice(type === 'article' ? shelf.length : captures.length));
    return old && old.site === here.site && old.workspace === here.workspace && old.device !== here.device
      ? { key, type, device: old.device } : null;
  }

  function entries(ctx, key) {
    const previous = source(ctx, key);
    if (!previous) return [];
    try {
      const items = previous.type === 'article'
        ? Object.values(readShelf(key) || {}) : JSON.parse(localStorage.getItem(key));
      if (!Array.isArray(items)) return [];
      return items.filter(row => previous.type === 'article' || (row && typeof row === 'object' &&
        !Array.isArray(row) && [row.body, row.title, row.url].every(value =>
          value === undefined || typeof value === 'string') && (row.body || row.title || row.url)))
        .map(row => ({ ...previous, row }));
    } catch { return []; }
  }

  function earlier(ctx, includeNotes) {
    if (!owner(ctx)) return [];
    try {
      return Object.keys(localStorage)
        .filter(key => key.startsWith(shelf) || (includeNotes && key.startsWith(captures)))
        .flatMap(key => entries(ctx, key));
    } catch { return []; }
  }

  function same(a, b) {
    return JSON.stringify(a) === JSON.stringify(b);
  }

  function stillPresent(ctx, item) {
    return entries(ctx, item.key).some(entry =>
      entry.type === item.type && entry.device === item.device && same(entry.row, item.row));
  }

  function recover(ctx, item, capture, write) {
    if (!stillPresent(ctx, item)) return 'changed';
    if (item.type === 'note') {
      return capture?.recover(item.key, item.row) ? 'moved' : 'blocked';
    }
    const { key, row } = item;
    const current = shelf + ctx.scope();
    const target = readShelf(current);
    if (!target) return 'blocked';
    // A failure to remove the old copy can leave two identical entries. A
    // subsequent explicit retry can complete the move without overwriting.
    if (Object.hasOwn(target, row.id)) {
      if (!same(target[row.id], row)) return 'conflict';
    } else if (!write(current, { ...target, [row.id]:row })) return 'blocked';
    if (current !== shelf + ctx.scope() || !source(ctx, key) ||
        !same(readShelf(current)?.[row.id], row)) return 'blocked';
    const old = readShelf(key);
    if (!old || !same(old[row.id], row)) return 'changed';
    delete old[row.id];
    return write(key, Object.keys(old).length ? old : null) ? 'moved' : 'copied';
  }

  function edited(original, text) {
    const { id, title, version } = original;
    const dirty = text !== original.text ? true : original.automatic ? false : original.dirty;
    return { id, title, version, text, ...(dirty === undefined ? {} : { dirty }) };
  }

  // Pre-marker shelves remain unknown until the original version or an
  // exact body match can be verified.
  function reviewed(copy, current) {
    if (!copy || copy.id !== current?.id || !current.version || copy.automatic ||
        copy.dirty === false || current.isPrivate !== false || current.isLocalDraft !== false ||
        current.filePending || typeof current.body !== 'string') return copy;
    const equal = current.body === copy.text;
    if (!equal && (copy.dirty || copy.version !== current.version)) return copy;
    return { ...copy, dirty: !equal, version: current.version };
  }

  // Only a clean server response can acknowledge a local edit. Loading a
  // copy into the editor is not a save.
  function reconcile(ctx, reason, write) {
    if (!['open','save'].includes(reason) || !ctx.session() || !ctx.scope() || !active()) return;
    const { current, online, dirty, conflict } = ctx.state();
    if (!online || dirty || conflict || !current?.id) return;
    const key = shelf + ctx.scope(), all = readShelf(key), copy = all?.[current.id];
    const next = reviewed(copy, current);
    if (next === copy) return;
    all[current.id] = next;
    return write(key, all);
  }

  function pending(ctx, copies) {
    const all = ctx.session() && ctx.scope() && active() ? readShelf(shelf + ctx.scope()) : {};
    const edits = Object.values(all || {}).filter(item => item.dirty === true);
    const ids = new Set([...copies, ...edits].map(item => item.id));
    return { count:ids.size, edits:edits.length, unreadable:all === null };
  }

  function exportCopy(item) {
    const article = item.type === 'article';
    const text = article ? item.row.text : JSON.stringify(item.row, null, 2);
    const file = new Blob([text], { type:article ? 'text/markdown;charset=utf-8' : 'application/json;charset=utf-8' });
    const link = document.createElement('a');
    link.download = article ? 'repopress-offline.md' : 'repopress-capture.json';
    link.href = URL.createObjectURL(file);
    link.click();
    setTimeout(() => URL.revokeObjectURL(link.href), 1000);
  }

  function addRecovery(ctx, host, capture, refresh) {
    const items = earlier(ctx, !!capture);
    if (!items.length) return;
    const { ui, modal } = ctx;
    const { node, button, field, write } = window.RepoPressFlow;
    const scope = ctx.scope(), session = ctx.session();
    const current = window.RepoPressPairingFence?.capture() ?? (() => true);
    const valid = () => current() && scope === ctx.scope() && session === ctx.session() && !!owner(ctx);
    host.append(button(ui('核对旧配对副本') + ' · ' + items.length, () => {
      if (!valid()) return;
      const dlg = modal('offline-recovery', ui('核对旧配对副本'));
      const body = node('div'), status = node('p');
      status.setAttribute('role', 'status');
      const open = () => {
        if (dlg.open && valid()) return true;
        if (dlg.open) dlg.close();
        return false;
      };
      const check = item => {
        if (!open()) return false;
        if (stillPresent(ctx, item)) return true;
        status.textContent = ui('副本已在其他窗口更改，请重新打开列表。');
        list();
        return false;
      };
      function list() {
        body.replaceChildren();
        const available = earlier(ctx, !!capture);
        if (!available.length) body.append(node('p', ui('暂无离线副本。')));
        for (const item of available) {
          const kind = item.type === 'article' ? ui('文章') : ui('离线收集');
          const title = item.row.title || item.row.url || ui('未命名');
          body.append(button([kind, title, item.device].join(' · '), () => inspect(item)));
        }
      }
      function inspect(item) {
        if (!check(item)) return;
        const article = item.type === 'article';
        const text = node('textarea');
        text.rows = 12;
        text.readOnly = true;
        text.value = article ? item.row.text : JSON.stringify(item.row, null, 2);
        status.textContent = '';
        const move = button(ui('移到当前配对'), () => {
          if (!check(item) || !window.confirm(article
              ? ui('将此副本移到当前离线书架？保存到服务端前仍需核对。')
              : ui('将这条收集移到当前队列？下次同步时将提交到资料库。')) || !check(item)) return;
          const result = recover(ctx, item, capture, write);
          if (!open()) return;
          if (result === 'moved' || result === 'copied') {
            status.textContent = result === 'moved' ? ui('已移到当前配对。') : ui('当前配对已保留副本，旧副本未能移除。');
            list();
            refresh();
          } else {
            status.textContent = result === 'conflict' ? ui('当前配对已有不同副本，请先导出或核对。') :
              result === 'changed' ? ui('副本已在其他窗口更改，请重新打开列表。') :
              ui('未能迁移，请检查本机存储空间或队列容量。');
          }
        }, 'primary');
        body.replaceChildren(
          button(ui('返回列表'), () => { if (open()) list(); }),
          field(item.row.title || item.row.url || ui('未命名'), text),
          button(article ? ui('导出 Markdown') : ui('导出 JSON'), () => { if (check(item)) exportCopy(item); }),
          move);
      }
      dlg.append(node('p', ui('仅列出同一工作区、同一站点的旧配对数据。逐条查看后可导出或迁移，不会自动合并。')), status, body);
      const close = () => { if (!valid() && dlg.open) dlg.close(); };
      window.addEventListener('workbench:draft-opened', close);
      dlg.addEventListener('close', () => window.removeEventListener('workbench:draft-opened', close), { once:true });
      list();
      dlg.showModal();
    }));
  }

  const exported = { readShelf, source, earlier, recover, edited, reviewed, reconcile, pending, addRecovery };
  if (typeof window !== 'undefined') window.RepoPressOffline = exported;
  if (typeof module !== 'undefined') module.exports = exported;
})();
