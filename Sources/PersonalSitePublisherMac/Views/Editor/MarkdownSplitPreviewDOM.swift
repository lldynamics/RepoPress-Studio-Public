import PublishingMarkdownCore
import WebKit

extension MarkdownSplitPreviewController {
  /// A patch refers to one acknowledged WebKit revision. The manifest is
  /// lightweight even when unchanged blocks contain large local images.
  static func applySnapshot(
    _ snapshot: MarkdownSplitPreviewSnapshot, theme: MarkdownSplitPreviewTheme,
    in webView: WKWebView, generation: UInt64, base: UInt64?, themeChanged: Bool = true
  ) async -> Bool {
    let changes: [[String: Any]] = snapshot.blocks.compactMap { block in
      guard base == nil || block.id >= snapshot.firstNewID else { return nil }
      let math: [[String: Any]] = block.mathItems.map {
        ["id": $0.id, "source": $0.source, "displayMode": $0.displayMode]
      }
      let diagrams = block.mermaidItems.map { ["id": $0.id, "source": $0.source] }
      return ["id": block.id, "html": block.html, "math": math, "diagrams": diagrams]
    }
    let arguments: [String: Any] = [
      "generation": String(generation), "base": base.map { String($0) } ?? "",
      "css": themeChanged ? MarkdownSplitPreviewDocumentService.stylesheet(for: theme) : "",
      "isDark": theme.isDark,
      "order": snapshot.blocks.map(\.id), "lines": snapshot.blocks.map(\.sourceLine),
      "changes": changes,
    ]
    return await withCheckedContinuation { continuation in
      webView.callAsyncJavaScript(
        "return window.__repopressApplyBlocks(generation, base, css, isDark, order, lines, changes);",
        arguments: arguments, in: nil, in: .page
      ) { result in
        if case .success(let accepted) = result, accepted as? Bool == true {
          continuation.resume(returning: true)
        } else {
          continuation.resume(returning: false)
        }
      }
    }
  }

  /// Install once per isolated shell. Only the application-generated, escaped
  /// markup of changed blocks is parsed. The returned acknowledgement covers
  /// synchronous DOM reconciliation, never the latency of Mermaid.
  static let blockBridgeScript = #"""
    (() => {
      const root = document.getElementById('preview-root');
      const style = document.getElementById('repopress-preview-style');
      let version = '', rows = [], byID = new Map();
      let hasMath = false, diagramEngine = null, dark = null;
      const pending = new Map();
      let rendering = false, engineTheme = null, serial = 0;

      // Top-level blocks are ordered by both source line and vertical offset.
      function lowerBound(before) {
        let lo = 0, hi = rows.length;
        while (lo < hi) {
          const mid = (lo + hi) >>> 1;
          if (before(rows[mid])) lo = mid + 1;
          else hi = mid;
        }
        return lo;
      }
      window.__repopressTopLine = () => {
        const i = lowerBound(row => row.node.getBoundingClientRect().top <= 28);
        return rows[Math.max(0, i - 1)]?.line || 0;
      };
      window.__repopressSourceY = line => {
        if (!rows.length) return null;
        const i = lowerBound(row => row.line < line);
        const next = rows[Math.min(i, rows.length - 1)];
        const prev = next.line === line ? next : rows[Math.max(0, i - 1)];
        const y = prev.node.getBoundingClientRect().top + window.scrollY;
        if (next.line <= prev.line) return y;
        const ratio = (line - prev.line) / (next.line - prev.line);
        return y + (next.node.getBoundingClientRect().top + window.scrollY - y) * ratio;
      };

      // Keep the first surviving visible block at the same viewport offset.
      // Read layout before mutations, then once after the batch.
      function captureAnchor(survives) {
        if (window.scrollY <= 0 || !rows.length) return null;
        const first = lowerBound(row => row.node.getBoundingClientRect().bottom <= 0);
        for (let i = first; i < rows.length; ++i) {
          const row = rows[i], top = row.node.getBoundingClientRect().top;
          if (top >= window.innerHeight) break;
          if (!survives || survives.has(row.id)) return { node: row.node, top };
        }
        return null;
      }

      function restoreAnchor(anchor) {
        if (!anchor || !anchor.node.isConnected) return;
        const offset = anchor.node.getBoundingClientRect().top - anchor.top;
        if (Math.abs(offset) < 0.5) return;
        window.__repopressSuppressUntil = performance.now() + 100;
        window.scrollBy({ top: offset, behavior: 'instant' });
      }

      function slot(row, id) {
        return row.node.id === id ? row.node : row.node.querySelector('#' + id);
      }

      function mathKey(item, node) {
        return node.tagName + (item.displayMode ? ':display:' : ':inline:') + item.source;
      }

      function renderMath(row, pool) {
        for (const item of row.math) {
          let el = slot(row, item.id);
          if (!el) continue;
          const cached = pool.get(mathKey(item, el))?.pop();
          if (cached && el !== row.node) {
            cached.id = item.id;
            el.replaceWith(cached);
            item.rendered = cached;
            continue;
          }
          try {
            el.innerHTML = globalThis.katex.renderToString(item.source, {
              displayMode: Boolean(item.displayMode), output: 'mathml',
              throwOnError: false, trust: false, maxExpand: 500, maxSize: 20
            });
            item.rendered = el;
          } catch (_) { /* Keep the local fallback. */ }
        }
      }

      // A surviving diagram can finish across several text edits. A replaced
      // block, a different document or a theme change invalidates its ticket.
      function current(row, ticket) {
        return byID.get(row.id) === row && row.ticket === ticket && row.node.isConnected;
      }

      async function drainDiagrams() {
        if (rendering) return;
        rendering = true;
        try {
          while (pending.size) {
            const [row, ticket] = pending.entries().next().value;
            pending.delete(row);
            if (!current(row, ticket)) continue;
            try {
              const theme = dark ? 'dark' : 'default';
              if (engineTheme !== theme) {
                diagramEngine.initialize({
                  startOnLoad: false, securityLevel: 'strict', theme,
                  maxTextSize: 16000, maxEdges: 200, suppressErrorRendering: true,
                  flowchart: { htmlLabels: false },
                  secure: ['secure','securityLevel','startOnLoad','maxTextSize','maxEdges','suppressErrorRendering','theme']
                });
                engineTheme = theme;
              }
              for (const item of row.diagrams) {
                const el = slot(row, item.id);
                if (!el || !current(row, ticket)) break;
                const result = await diagramEngine.render('repopressSplitMermaid_' + (++serial), item.source);
                if (!current(row, ticket) || !row.node.contains(el)) break;
                const anchor = captureAnchor();
                el.innerHTML = result.svg;
                restoreAnchor(anchor);
              }
            } catch (_) { /* Invalid diagrams retain their escaped source. */ }
          }
        } finally {
          rendering = false;
        }
      }

      window.__repopressApplyBlocks = (generation, base, css, isDark, order, lines, changes) => {
        const reset = base === '';
        if (version === generation) return true;
        if (!root || (!reset && version !== base) || Number(generation) < Number(version)) return false;
        if (lines.length !== order.length || (!reset && root.childElementCount !== rows.length)) return false;
        const inserted = new Map();
        if (changes.length) {
          const template = document.createElement('template');
          template.innerHTML = changes.map(change => change.html).join('');
          const nodes = Array.from(template.content.children);
          if (nodes.length !== changes.length) return false;
          changes.forEach(({id, math, diagrams}, i) => {
            inserted.set(id, { id, node: nodes[i], math, diagrams });
          });
        }

        const next = [], nextByID = new Map();
        for (const id of order) {
          const row = inserted.get(id) || (!reset && byID.get(id));
          if (!row || nextByID.has(id) || (!inserted.has(id) && row.node.parentNode !== root)) return false;
          next.push(row);
          nextByID.set(id, row);
        }

        const anchor = reset ? null : captureAnchor(nextByID);
        window.__repopressSuppressUntil = performance.now() + 100;
        if (css && style && style.textContent !== css) style.textContent = css;
        const pool = new Map();
        if (reset) {
          pending.clear();
        } else {
          for (const old of rows) {
            if (nextByID.get(old.id) === old) continue;
            pending.delete(old);
            // Even inside a replaced paragraph, unchanged inline formulas
            // can transfer their existing MathML subtree one occurrence at a time.
            for (const item of old.math) {
              const el = item.rendered;
              if (!el || el === old.node || !old.node.contains(el)) continue;
              const key = mathKey(item, el);
              if (!pool.has(key)) pool.set(key, []);
              pool.get(key).push(el);
            }
            old.node.remove();
          }
        }

        const mathReady = Boolean(globalThis.katex);
        const engine = globalThis.mermaid || globalThis.__esbuild_esm_mermaid_nm?.mermaid?.default;
        const redrawDiagrams = engine !== diagramEngine || isDark !== dark;
        if (engine !== diagramEngine) engineTheme = null;
        diagramEngine = engine;
        dark = isDark;
        const fragment = reset ? document.createDocumentFragment() : null;
        let cursor = root.firstElementChild;
        for (let i = 0; i < next.length; ++i) {
          const row = next[i], added = inserted.has(row.id);
          if (added || row.line !== lines[i]) {
            row.line = lines[i];
            row.node.setAttribute('data-source-line', String(row.line));
          }
          if (mathReady && row.math.length && (added || !hasMath)) renderMath(row, pool);
          if (engine && row.diagrams.length && (added || redrawDiagrams)) {
            row.ticket = generation;
            pending.set(row, generation);
          }
          if (reset) fragment.appendChild(row.node);
          else if (cursor === row.node) cursor = cursor.nextElementSibling;
          else root.insertBefore(row.node, cursor);
        }
        if (reset) root.replaceChildren(fragment);
        rows = next;
        byID = nextByID;
        version = generation;
        window.__repopressPreviewVersion = generation;
        hasMath = mathReady;
        restoreAnchor(anchor);
        if (pending.size && !rendering) setTimeout(drainDiagrams, 0);
        return true;
      };
    })();
    """#
}
