import AppKit
import Foundation
import PublishingDomainContracts
import PublishingKnowledgeCore
import WebKit
import XCTest

@testable import PersonalSitePublisherMac

extension BrowserWorkbenchDraftsTests {
  func testReadingLibraryImagesAndSiteHaveZeroTextOverlapAcrossViewports() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let project = root.appendingPathComponent("site")
    let files = FileManager.default
    defer { try? files.removeItem(at: root) }
    for folder in ["content", "static", "static/blog"] {
      try files.createDirectory(
        at: project.appendingPathComponent(folder), withIntermediateDirectories: true)
    }
    for index in 1...6 {
      try Data("+++\ntitle = \"Page \(index)\"\n+++\nBody content for page \(index).".utf8).write(
        to: project.appendingPathComponent("content/page-\(index).md"))
    }
    let png = try XCTUnwrap(
      Data(
        base64Encoded:
          "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGMoaJgAAALkAYHgYVwLAAAAAElFTkSuQmCC"
      ))
    for index in 1...8 {
      try png.write(to: project.appendingPathComponent("static/blog/photo-\(index).png"))
    }
    let store = try projectFixture(at: root, project: project)
    await store.knowledge.createFolder(name: "Architecture")
    let folder = try XCTUnwrap(store.knowledge.folders.first { $0.name == "Architecture" })
    for index in 1...18 {
      let created = await store.knowledge.createNote(
        KnowledgeNote(
          title: "资料条目标题 \(index)：这是一段较长的多行标题用来验证卡片列表和摘要不会互相重叠",
          markdown:
            "第 \(index) 篇资料正文。这里包含多行摘要和长段落文字，用于验证 Knowledge Library 列表卡片、两行截断、侧边栏目录树、正文页内查找栏和右侧检查器卡片都不会产生文字重叠。"
        ))
      if let noteID = created?.id, index.isMultiple(of: 2) {
        await store.knowledge.moveDocument(noteID, to: folder.id)
      }
    }

    var feeds: [RSSFeed] = []
    for folderIndex in 1...3 {
      for feedIndex in 1...6 {
        feeds.append(
          RSSFeed(
            title: "技术周刊订阅源 \(folderIndex)-\(feedIndex)（长名称测试）",
            url: try XCTUnwrap(
              URL(string: "https://example.invalid/feed-\(folderIndex)-\(feedIndex).xml")),
            folder: "分组 \(folderIndex)"
          ))
      }
    }
    let longSummary =
      "这是一段非常长的 RSS 文章摘要内容，包含多个句子与中英文混排 Swift WebKit Flexbox Layout 测试，用于在真实浏览器引擎中确认卡片高度不会被压缩到 30px，且多行摘要能够正确按两行截断而不会溢出覆盖到下一篇文章的标题与元信息上。"
    var articles: [RSSArticle] = []
    for index in 1...30 {
      let feed = feeds[(index - 1) % feeds.count]
      articles.append(
        RSSArticle(
          id: "rss-item-\(index)",
          feedID: feed.id,
          title: "RSS 订阅文章标题 \(index)：深入分析浏览器工作台多栏布局与 Flex 收缩重叠问题",
          link: URL(string: "https://example.invalid/posts/\(index)"),
          author: "作者 \(index)",
          publishedAt: Date(timeIntervalSinceNow: Double(-index * 3600)),
          summaryHTML: "<p>\(longSummary)</p>",
          contentHTML:
            "<h1>文章正文标题 \(index)</h1><p>\(longSummary)</p><p>第二段正文用于测试滚动与页内查找栏定位。</p><blockquote><p>引用段落测试。</p></blockquote>",
          readAt: index > 18 ? Date() : nil,
          isStarred: index.isMultiple(of: 4)
        ))
    }
    let rssURL = root.appendingPathComponent("reader.json")
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    try encoder.encode(RSSReaderSnapshot(feeds: feeds, articles: articles)).write(to: rssURL)
    let suite = "LayoutOverlapTests." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let reader = RSSReaderStore(fileURL: rssURL, userDefaults: defaults)
    let session = store.makeBrowserWorkbenchSession(
      rssStore: reader,
      visibleAreas: { WorkspaceModuleVisibility.load(defaults: defaults).browserAreas })
    let server = BrowserWorkbenchServer()
    try await server.start(remoteOrigin: nil) { try await session.handle(path: $0, payload: $1) }
    defer { server.stop() }

    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    configuration.userContentController.addUserScript(
      WKUserScript(
        source: "Object.defineProperty(navigator,'language',{value:'zh-CN'})",
        injectionTime: .atDocumentStart, forMainFrameOnly: true))
    let page = WKWebView(
      frame: CGRect(x: 0, y: 0, width: 1440, height: 850), configuration: configuration)
    let window = NSWindow(
      contentRect: page.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = page
    window.setFrameOrigin(NSPoint(x: -2000, y: 0))
    window.orderFront(nil)
    defer { window.orderOut(nil) }
    page.load(URLRequest(url: try server.localPairingURL()))

    func act(_ script: String) async throws {
      _ = try await page.evaluateJavaScript("(() => { " + script + " })(); true")
    }
    func wait(_ condition: String, line: UInt = #line) async throws {
      do {
        try await page.waitForWorkbench("Boolean(" + condition + ")")
      } catch {
        let state = try? await page.evaluateJavaScript(
          "document.body.dataset.area + ' · ' + document.body.innerText.slice(0, 500)")
        XCTFail("Expected " + condition + " · " + (state as? String ?? ""), line: line)
        throw error
      }
    }
    func assertZeroOverlaps(context label: String, line: UInt = #line) async throws {
      let report =
        try await page.evaluateJavaScript(
          """
          (() => {
            const issues = [];
            const visible = el => {
              if (!el || el.hidden) return false;
              const style = getComputedStyle(el);
              if (style.display === 'none' || style.visibility === 'hidden') return false;
              const rect = el.getBoundingClientRect();
              return rect.width > 0 && rect.height > 0;
            };
            const checkStack = (containerSelector) => {
              const container = document.querySelector(containerSelector);
              if (!visible(container)) return;
              const children = [...container.children].filter(el => {
                if (!visible(el)) return false;
                const pos = getComputedStyle(el).position;
                return pos !== 'fixed' && pos !== 'absolute';
              });
              for (let i = 0; i + 1 < children.length; i++) {
                const a = children[i].getBoundingClientRect();
                const b = children[i + 1].getBoundingClientRect();
                if (a.bottom > b.top + 1) {
                  issues.push(`${containerSelector}[${i}->${i+1}] overlap: a.bottom=${a.bottom.toFixed(1)} > b.top=${b.top.toFixed(1)} (${children[i].className} vs ${children[i+1].className})`);
                }
              }
            };

            if (document.documentElement.scrollWidth > window.innerWidth + 1) {
              issues.push(`horizontal overflow: scrollWidth=${document.documentElement.scrollWidth} > innerWidth=${window.innerWidth}`);
            }

            for (const sel of ['#drafts', '.library', '.library-rows', '.library-sidebar', '.library-inspector', '.media-inspector-pane', '.site-main-pane']) {
              checkStack(sel);
            }
            const sidebarEl = document.querySelector('.library-sidebar');
            if (visible(sidebarEl) && sidebarEl.scrollWidth > sidebarEl.clientWidth + 2) {
              issues.push(`sidebar horizontal overflow: scrollWidth=${sidebarEl.scrollWidth} > clientWidth=${sidebarEl.clientWidth}`);
            }

            // Check every card button does not shrink below its content and inner blocks don't overlap.
            for (const card of document.querySelectorAll('.library-card-row')) {
              if (!visible(card)) continue;
              if (card.scrollHeight > card.clientHeight + 2) {
                issues.push(`card overflow: scrollHeight=${card.scrollHeight} > clientHeight=${card.clientHeight}`);
              }
              const blocks = [...card.children].filter(visible);
              for (let i = 0; i + 1 < blocks.length; i++) {
                const a = blocks[i].getBoundingClientRect();
                const b = blocks[i + 1].getBoundingClientRect();
                if (a.bottom > b.top + 1) {
                  issues.push(`card child overlap: ${blocks[i].className}(${a.bottom.toFixed(1)}) > ${blocks[i+1].className}(${b.top.toFixed(1)})`);
                }
              }
              const snippet = card.querySelector('.library-row-snippet');
              if (visible(snippet)) {
                const disp = getComputedStyle(snippet).display;
                if (disp !== '-webkit-box') {
                  issues.push(`snippet display=${disp} (expected -webkit-box for 2-line clamp)`);
                }
              }
            }

            // Check sticky header + find bar + reading canvas do not overlap.
            const stickyTop = document.querySelector('.library-reader-sticky-top');
            const docHeader = document.querySelector('.library-doc-header');
            const findBar = document.querySelector('.library-find-bar');
            const canvas = document.querySelector('.library-reading-canvas');
            if (visible(docHeader) && visible(findBar)) {
              const hr = docHeader.getBoundingClientRect();
              const fr = findBar.getBoundingClientRect();
              if (hr.bottom > fr.top + 1) {
                issues.push(`docHeader overlaps findBar: ${hr.bottom.toFixed(1)} > ${fr.top.toFixed(1)}`);
              }
            }
            if (visible(stickyTop) && visible(canvas)) {
              const sr = stickyTop.getBoundingClientRect();
              const cr = canvas.getBoundingClientRect();
              if (sr.bottom > cr.top + 1) {
                issues.push(`stickyTop overlaps canvas: ${sr.bottom.toFixed(1)} > ${cr.top.toFixed(1)}`);
              }
            }

            // Check fieldsets in Site sidebar do not overlap legend with first button.
            for (const fs of document.querySelectorAll('.site-sidebar fieldset.site-actions')) {
              if (!visible(fs)) continue;
              const legend = fs.querySelector('legend');
              const firstBtn = fs.querySelector('button');
              if (visible(legend) && visible(firstBtn)) {
                const lr = legend.getBoundingClientRect();
                const br = firstBtn.getBoundingClientRect();
                if (lr.bottom > br.top + 1) {
                  issues.push(`fieldset legend overlaps button: ${lr.bottom.toFixed(1)} > ${br.top.toFixed(1)}`);
                }
              }
            }

            // Check flex/wrapped bar children do not intersect in 2D.
            for (const barSel of ['.library-topbar', '.library-list-header', '.library-kind-pills', '.writing-filter-pills', '.editor-find-row', '.library-doc-header .area-actions', '.library-find-bar', '.media-grid-header', '.media-grid-tools', '.media-breadcrumb', '.site-hero-head', '.health-filter-row']) {
              const bar = document.querySelector(barSel);
              if (!visible(bar)) continue;
              const items = [...bar.querySelectorAll(':scope > button, :scope > a, :scope > input, :scope > select, :scope > h1, :scope > span, :scope > form, :scope > div')]
                .filter(el => visible(el) && getComputedStyle(el).display !== 'contents');
              for (let i = 0; i < items.length; i++) {
                const a = items[i].getBoundingClientRect();
                for (let j = i + 1; j < items.length; j++) {
                  const b = items[j].getBoundingClientRect();
                  const overlapX = Math.min(a.right, b.right) - Math.max(a.left, b.left);
                  const overlapY = Math.min(a.bottom, b.bottom) - Math.max(a.top, b.top);
                  if (overlapX > 1 && overlapY > 1) {
                    issues.push(`${barSel} children[${i},${j}] 2D overlap (${overlapX.toFixed(1)}x${overlapY.toFixed(1)})`);
                  }
                }
              }
            }

            return issues.slice(0, 10).join(' | ');
          })()
          """) as? String ?? ""
      XCTAssertEqual(report, "", "Layout overlap in \(label): \(report)", line: line)
    }

    try await wait("!!document.querySelector('#drafts button')")

    // 0. Writing Studio workspace (rich article cards, inline title edit, inline ⌘F find/replace, Markdown shortcuts, reading time)
    try await act("document.querySelector('#drafts button').click()")
    try await wait("document.getElementById('body').value === 'Original'")
    try await assertZeroOverlaps(context: "writing open 1440x850")
    try await act(
      """
      const body = document.getElementById('body');
      body.value = 'Alpha beta Alpha gamma\\nSecond line for testing reading time and find bar.';
      body.dispatchEvent(new Event('input', { bubbles: true }));
      body.focus();
      body.setSelectionRange(0, 5);
      document.dispatchEvent(new KeyboardEvent('keydown', { key: 'b', metaKey: true, bubbles: true, cancelable: true }));
      """)
    try await wait(
      "document.getElementById('body').value.startsWith('**Alpha**') && document.getElementById('reading-time').textContent.includes('分钟')"
    )
    try await act(
      """
      document.getElementById('open-find').click();
      const findIn = document.getElementById('editor-find-input');
      findIn.value = 'Alpha';
      findIn.dispatchEvent(new Event('input', { bubbles: true }));
      document.getElementById('editor-find-replace-toggle').click();
      document.getElementById('editor-replace-input').value = 'Omega';
      """)
    try await wait(
      "!document.getElementById('editor-find-bar').hidden && document.getElementById('editor-find-count').textContent === '1 / 2'"
    )
    try await assertZeroOverlaps(context: "writing inline find/replace bar 1440x850")
    try await act("document.getElementById('editor-replace-all').click()")
    try await wait("document.getElementById('body').value.startsWith('**Omega** beta Omega')")
    try await act("document.getElementById('editor-find-close').click()")
    try await act(
      """
      document.getElementById('article-title').click();
      const inlineTitle = document.getElementById('article-title-inline');
      inlineTitle.value = 'Renamed Inline Title';
      inlineTitle.dispatchEvent(new Event('input', { bubbles: true }));
      inlineTitle.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true, cancelable: true }));
      """)
    try await wait(
      "document.getElementById('article-title').textContent === 'Renamed Inline Title' && document.getElementById('edit-title').value === 'Renamed Inline Title' && document.getElementById('article-title-inline').hidden"
    )
    // Editing commands stay in the body. The two global commands use their own modifiers.
    try await act(
      """
      const body = document.getElementById('body');
      body.focus();
      body.setSelectionRange(0, 5);
      body.dispatchEvent(new KeyboardEvent('keydown', { key: 'k', metaKey: true, bubbles: true, cancelable: true }));
      """)
    try await wait(
      "!document.getElementById('global-dialog').open && document.getElementById('body').value.startsWith('[**Ome](https://)')"
    )
    try await act(
      """
      const body = document.getElementById('body');
      const original = body.value;
      const toggle = () => body.dispatchEvent(new KeyboardEvent('keydown', { key: '/', metaKey: true, bubbles: true, cancelable: true }));
      toggle();
      if (!body.value.includes('<!-- https:// -->') || document.querySelector('dialog[open]')) throw Error('comment selection');
      toggle();
      if (body.value !== original) throw Error('uncomment selection');
      document.dispatchEvent(new KeyboardEvent('keydown', { key: '÷', code: 'Slash', metaKey: true, altKey: true, bubbles: true, cancelable: true }));
      """)
    try await wait(
      """
      document.getElementById('shortcuts-dialog')?.open &&
      document.querySelectorAll('#shortcuts-dialog .shortcuts-card').length >= 3 &&
      ['⌘K','⇧⌘K','⌘/','⌥⌘/'].every(key =>
        [...document.querySelectorAll('#shortcuts-dialog kbd')].some(el => el.textContent === key)) &&
      document.querySelector('#global-search kbd')?.textContent === '⇧⌘K'
      """
    )
    try await act("document.getElementById('shortcuts-dialog')?.close()")

    // Verify Command Palette alias matching (>shortcuts), shortcut kbd badge, and removable saved query chips
    try await act(
      """
      document.getElementById('global-search').click();
      document.getElementById('search-scope').value = 'workspace';
      document.getElementById('search-scope').dispatchEvent(new Event('change'));
      const gq = document.getElementById('global-query');
      gq.value = '>shortcuts';
      gq.dispatchEvent(new Event('input'));
      """)
    try await wait(
      "document.querySelector('#global-results .cmd-palette-item .cmd-shortcut')?.textContent === '⌥⌘/'"
    )
    try await act(
      """
      document.getElementById('save-query').click();
      """)
    try await wait("document.querySelectorAll('#saved-queries .saved-query-chip').length === 1")
    try await act(
      """
      document.querySelector('#saved-queries .saved-query-remove').click();
      document.getElementById('global-close').click();
      """)
    try await wait("!document.getElementById('global-dialog').open")

    // Verify AI Assistant selective proposal diff (color-coded diff + selective field checkboxes) & selection banner
    try await act(
      """
      window.workbenchBridge.openInspectorTab('ai');
      const body = document.getElementById('body');
      body.focus();
      body.setSelectionRange(0, 6);
      body.dispatchEvent(new Event('select'));
      window.workbenchAI.renderProposal({
        proposedTitle: 'Ignored AI Title',
        proposedSummary: 'Applied AI Summary',
        proposedBodyMarkdown: 'Line 1 changed\\nLine 2 added'
      }, window.workbenchAI.readDraftContext());
      """)
    try await wait(
      "!document.getElementById('aiSelectionBanner').hidden && document.querySelectorAll('#aiProposal .ai-diff-line.is-add').length >= 1 && document.querySelectorAll('#aiProposal input[data-proposal-field]').length === 3"
    )
    try await act(
      """
      const titleCb = document.querySelector('#aiProposal input[data-proposal-field="title"]');
      const bodyCb = document.querySelector('#aiProposal input[data-proposal-field="body"]');
      titleCb.checked = false; titleCb.dispatchEvent(new Event('change'));
      bodyCb.checked = false; bodyCb.dispatchEvent(new Event('change'));
      [...document.querySelectorAll('#aiProposal button')].find(b => b.textContent === '应用建议').click();
      """)
    try await wait(
      "document.getElementById('edit-summary').value === 'Applied AI Summary' && document.getElementById('edit-title').value === 'Renamed Inline Title' && document.getElementById('aiProposal').hidden"
    )

    // Revert unsaved writing edits before leaving writing workspace cleanly
    try await act(
      """
      const body = document.getElementById('body');
      body.value = 'Original';
      body.dispatchEvent(new Event('input', { bubbles: true }));
      const editTitle = document.getElementById('edit-title');
      editTitle.value = 'Mac article';
      editTitle.dispatchEvent(new Event('input', { bubbles: true }));
      const editSummary = document.getElementById('edit-summary');
      editSummary.value = '';
      editSummary.dispatchEvent(new Event('input', { bubbles: true }));
      """)
    try await assertZeroOverlaps(context: "writing reverted 1440x850")

    // 1. RSS Reading workspace (30 dense articles + 18 feeds + article open + find bar + formatted mode)
    try await act("document.querySelector('#reading-nav').click()")
    try await wait(
      "document.querySelectorAll('.reading-card-row').length >= 20 && !document.querySelector('.area-content').inert"
    )
    try await assertZeroOverlaps(context: "reading list 1440x850")
    try await act("document.querySelector('.reading-card-row').click()")
    try await wait(
      "document.querySelector('.area-reading-text')?.textContent.includes('这是一段非常长的 RSS 文章摘要内容')"
    )
    try await act(
      "[...document.querySelectorAll('.library-doc-header button')].find(b => b.textContent === '页内查找')?.click()"
    )
    try await wait(
      "document.querySelector('.library-find-bar') && !document.querySelector('.library-find-bar').hidden"
    )
    try await act(
      "[...document.querySelectorAll('.library-inspector details summary')].forEach(s => s.click())"
    )
    try await assertZeroOverlaps(context: "reading article + find bar + open inspector 1440x850")
    // Verify Reader Typography popover (theme, size, alignment, width, reset) & TOC navigation
    try await act(
      """
      document.querySelector('.reader-typo-btn')?.click();
      const warmBtn = document.querySelector('.reader-typo-popover [data-value="warmPaper"]');
      warmBtn?.click();
      const sizeSlider = document.querySelector('.reader-typo-popover input[aria-label="正文字号"]');
      if (sizeSlider) { sizeSlider.value = '20'; sizeSlider.dispatchEvent(new Event('input', { bubbles: true })); }
      document.querySelector('.reader-typo-popover [data-value="wide"]')?.click();
      """)
    try await wait(
      "document.querySelector('.library-reader-pane')?.dataset.readerTheme === 'warmPaper' && document.querySelector('.library-reader-pane')?.style.getPropertyValue('--reader-font-size') === '20px'"
    )
    try await act(
      """
      [...document.querySelectorAll('.reader-typo-popover button')].find(b => b.textContent === '恢复默认')?.click();
      document.querySelector('.reader-toc-btn')?.click();
      document.querySelector('.reader-toc-item')?.click();
      """)
    try await wait(
      "document.querySelector('.library-reader-pane')?.dataset.readerTheme === 'system' && document.querySelector('.library-prose') && !document.querySelector('.library-prose').hidden && !!document.querySelector('.reader-progress-track')"
    )
    try await assertZeroOverlaps(context: "reading formatted prose + TOC + progress 1440x850")

    for size in [
      CGSize(width: 1280, height: 800), CGSize(width: 1024, height: 768),
      CGSize(width: 820, height: 1180), CGSize(width: 768, height: 1024),
      CGSize(width: 744, height: 940), CGSize(width: 430, height: 932),
      CGSize(width: 390, height: 844), CGSize(width: 360, height: 800),
    ] {
      page.setFrameSize(size)
      try await wait("window.innerWidth === \(Int(size.width))")
      try await assertZeroOverlaps(context: "reading \(Int(size.width))x\(Int(size.height))")
    }
    page.setFrameSize(CGSize(width: 1440, height: 850))
    try await wait("window.innerWidth === 1440")

    // 2. Knowledge Library workspace (18 dense notes + folder tree + reader + inspector)
    try await act("document.querySelector('#library-nav').click()")
    try await wait(
      "document.querySelectorAll('.library-card-row').length >= 15 && !document.querySelector('.area-content').inert"
    )
    try await assertZeroOverlaps(context: "library list 1440x850")
    try await act("document.querySelector('.library-card-row').click()")
    try await wait("!!document.querySelector('.library-note-body-input')")
    try await assertZeroOverlaps(context: "library note editor 1440x850")

    // 3. Images workspace (8 images + sidebar + breadcrumb + subfolder toggle + sort + list/grid view + batch select + lightbox nav + status bar)
    try await act("document.querySelector('#images-nav').click()")
    try await wait(
      "document.querySelectorAll('.media-tile').length >= 8 && !document.querySelector('.area-content').inert && document.querySelector('[data-media=status-bar]')?.textContent.includes('8 张图片')"
    )
    try await assertZeroOverlaps(context: "images grid 1440x850")
    // Subfolder toggle off on root hides nested static/blog images; turning back on restores them
    try await act(
      """
      const sub = document.querySelector('[data-media=subfolders]');
      sub.checked = false;
      sub.dispatchEvent(new Event('change', { bubbles: true }));
      """)
    try await wait("document.querySelectorAll('.media-tile').length === 0")
    try await act(
      """
      const sub = document.querySelector('[data-media=subfolders]');
      sub.checked = true;
      sub.dispatchEvent(new Event('change', { bubbles: true }));
      """)
    try await wait("document.querySelectorAll('.media-tile').length === 8")
    // Switch to List View, select page, verify chosen count + copy button, then deselect page
    try await act(
      """
      document.querySelector('[data-action=layout-list]').click();
      document.querySelector('[data-action=select-page]').click();
      """)
    try await wait(
      "document.querySelector('.media-grid.is-list') && document.querySelector('[data-media=chosen-count]')?.textContent.includes('8') && !document.querySelector('[data-action=copy-chosen-md]').hidden"
    )
    try await assertZeroOverlaps(context: "images list view 1440x850")
    try await act(
      """
      document.querySelector('[data-action=select-page]').click();
      document.querySelector('[data-action=layout-grid]').click();
      """)
    try await wait(
      "!document.querySelector('.media-grid').classList.contains('is-list') && document.querySelector('[data-media=chosen-count]').hidden"
    )
    // Open image inspector & lightbox with ArrowRight gallery navigation
    try await act("document.querySelector('.media-tile-btn').click()")
    try await wait(
      "!!document.querySelector('.media-preview-card') && !!document.querySelector('.media-preview')"
    )
    try await assertZeroOverlaps(context: "images inspector 1440x850")
    try await act(
      """
      [...document.querySelectorAll('.media-preview-card button')].find(b => b.textContent === '放大查看')?.click();
      """)
    try await wait(
      "document.querySelector('dialog.media-lightbox-dialog[open]') && document.querySelector('.media-lightbox-index')?.textContent === '1 / 8'"
    )
    try await act(
      """
      const dlg = document.querySelector('dialog.media-lightbox-dialog[open]');
      dlg.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowRight', bubbles: true, cancelable: true }));
      """)
    try await wait("document.querySelector('.media-lightbox-index')?.textContent === '2 / 8'")
    try await act("document.querySelector('dialog.media-lightbox-dialog[open]')?.close()")

    // 4. Site workspace (6 pages + hero quick actions + health search/meter + history cards + split Markdown page editor)
    try await act("document.querySelector('#site-nav').click()")
    try await wait(
      "document.querySelectorAll('[data-page]').length >= 6 && !document.querySelector('.area-content').inert && !!document.querySelector('.site-hero-actions')"
    )
    try await assertZeroOverlaps(context: "site overview 1440x850")
    // Health view with meter bar, keyword search & severity pills
    try await act(
      "[...document.querySelectorAll('.site-hero-actions button')].find(b => b.textContent === '站点体检')?.click()"
    )
    try await wait(
      "!!document.querySelector('.health-score-meter') && !!document.querySelector('.health-search-input') && !document.querySelector('.area-content').inert"
    )
    try await assertZeroOverlaps(context: "site health 1440x850")
    // History view
    try await act(
      "[...document.querySelectorAll('.site-sidebar button')].find(b => b.textContent === '近期发布')?.click()"
    )
    try await wait(
      "!!document.querySelector('.site-pending-tasks') && !document.querySelector('.area-content').inert"
    )
    try await assertZeroOverlaps(context: "site history 1440x850")
    // Standalone page editor with Edit / Split / Preview modes + TOML Front Matter box
    try await act("document.querySelector('[data-page]').click()")
    try await wait(
      "!!document.querySelector('.site-page-editor textarea') && document.querySelector('.site-page-metrics')?.textContent.includes('行')"
    )
    try await assertZeroOverlaps(context: "site page editor edit 1440x850")
    try await act("document.querySelector('[data-site-editor-mode=split]')?.click()")
    try await wait(
      "document.querySelector('.site-page-surface')?.dataset.mode === 'split' && document.querySelector('.site-preview-fm summary')?.textContent.includes('TOML') && document.querySelector('.site-page-preview-prose')?.textContent.includes('Body content for page')"
    )
    try await assertZeroOverlaps(context: "site page editor split preview 1440x850")
    try await act("document.querySelector('[data-site-editor-mode=preview]')?.click()")
    try await wait(
      "document.querySelector('.site-page-surface')?.dataset.mode === 'preview' && !document.querySelector('.site-page-preview-pane').hidden"
    )
    try await assertZeroOverlaps(context: "site page editor preview 1440x850")
    try await act("document.querySelector('[data-site-editor-mode=edit]')?.click()")
    try await wait("document.querySelector('.site-page-surface')?.dataset.mode === 'edit'")
  }

  func testMobileInsertBlockAndAccessibilityAcrossPhoneAndTabletViewports() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let project = root.appendingPathComponent("site")
    let files = FileManager.default
    defer { try? files.removeItem(at: root) }
    try files.createDirectory(
      at: project.appendingPathComponent("content"), withIntermediateDirectories: true)
    try Data("---\ntitle: Mobile Draft\n---\n\nInitial mobile paragraph.\n".utf8).write(
      to: project.appendingPathComponent("content/mobile-draft.md"))

    let store = try projectFixture(at: root, project: project)
    let rssURL = root.appendingPathComponent("reader.json")
    let suite = "MobileA11yTests." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let reader = RSSReaderStore(fileURL: rssURL, userDefaults: defaults)
    let session = store.makeBrowserWorkbenchSession(
      rssStore: reader,
      visibleAreas: { WorkspaceModuleVisibility.load(defaults: defaults).browserAreas })
    let server = BrowserWorkbenchServer()
    try await server.start(remoteOrigin: nil) { try await session.handle(path: $0, payload: $1) }
    defer { server.stop() }

    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    configuration.userContentController.addUserScript(
      WKUserScript(
        source: """
          Object.defineProperty(navigator,'language',{value:'zh-CN'});
          window.scriptErrors = [];
          addEventListener('error', e => scriptErrors.push([e.message, e.filename, e.lineno]));
          addEventListener('unhandledrejection', e => scriptErrors.push(String(e.reason)));
          """,
        injectionTime: .atDocumentStart, forMainFrameOnly: true))
    let page = WKWebView(
      frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: configuration)
    let window = NSWindow(
      contentRect: page.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = page
    window.setFrameOrigin(NSPoint(x: -2000, y: 0))
    window.orderFront(nil)
    defer { window.orderOut(nil) }
    page.load(URLRequest(url: try server.localPairingURL()))

    func wait(_ condition: String, line: UInt = #line) async throws {
      do {
        try await page.waitForWorkbench("Boolean(" + condition + ")")
      } catch {
        let state = try? await page.evaluateJavaScript(
          """
          (() => {
            const editor = document.querySelector('#body');
            return JSON.stringify({
              errors: window.scriptErrors, area: document.body.dataset.area,
              drafts: document.querySelectorAll('#drafts button').length,
              searchFocus: document.querySelector('.search-field')?.matches(':focus-within'),
              pageFocus: document.hasFocus(),
              prefixes: [...document.querySelectorAll('#article-query-tokens button')].map(button =>
                [button.dataset.prefix,button.hidden,button.offsetHeight,button.getBoundingClientRect().right]),
              body: editor?.value?.slice(0,80), dlg: !!document.querySelector('#insert-block-dialog[open]'),
              focused: document.activeElement?.id, caret: editor?.selectionStart,
              expanded: editor?.getAttribute('aria-expanded'),
              options: document.querySelectorAll('#completionPopover [role=option]').length,
              popover: document.querySelector('#completionPopover')?.getBoundingClientRect(),
              editor: editor?.getBoundingClientRect(), viewport: innerWidth,
              siteToggle: document.querySelector('.site-workspace .library-sidebar-toggle')?.getAttribute('aria-expanded'),
              siteClass: document.querySelector('.site-workspace')?.className,
              scrimHidden: document.querySelector('.site-workspace .drawer-scrim')?.hidden
            });
          })()
          """
        )
        XCTFail("Expected " + condition + " · " + (state as? String ?? ""), line: line)
        throw error
      }
    }

    // Pair into an inline home. The list remains reachable and the home opens the same draft.
    try await wait("document.querySelectorAll('#drafts button').length >= 1")
    try await wait(
      """
      document.querySelector('#empty-editor').getClientRects().length === 1 &&
      document.querySelectorAll('#studio-home .studio-grid [data-group]').length === 4 &&
      document.querySelector('#studio-home [data-group=recent] button') &&
      !document.querySelector('dialog[open]') && document.querySelector('#editor').hidden &&
      !document.querySelector('#empty-new').disabled &&
      document.querySelector('#empty-editor').scrollWidth <= innerWidth
      """)
    _ = try await page.evaluateJavaScript("document.querySelector('#back-to-list').click(); true")
    try await wait("document.querySelector('#drafts button').getClientRects().length === 1")
    _ = try await page.evaluateJavaScript(
      """
      const articleSearch = document.querySelector('#search');
      const prefixes = document.querySelector('#article-query-tokens');
      if (prefixes.getClientRects().length) throw Error('Search hints should start collapsed');
      articleSearch.focus();
      // Offscreen WKWebViews change activeElement but suppress window focus events.
      if (!document.hasFocus()) articleSearch.dispatchEvent(new FocusEvent('focusin', {bubbles:true}));
      true
      """)
    try await wait(
      """
      prefixes.querySelectorAll('button:not([hidden])').length === 4 &&
      [...prefixes.children].every(el => el.getBoundingClientRect().height >= 44) &&
      prefixes.getBoundingClientRect().right <= innerWidth
      """)
    _ = try await page.evaluateJavaScript(
      """
      for (const chip of prefixes.children) {
        if (!chip.dispatchEvent(new PointerEvent('pointerdown', {bubbles:true, cancelable:true, pointerType:'touch'})))
          throw Error('Cancelling a touch pointerdown prevents WebKit from sending the click');
        chip.click();
        if (document.activeElement !== articleSearch || articleSearch.value !== chip.dataset.prefix ||
            articleSearch.selectionStart !== articleSearch.value.length) throw Error('Unexpected prefix or caret');
      }
      articleSearch.setRangeText('"Original"', articleSearch.value.length, articleSearch.value.length, 'end');
      prefixes.querySelector('[data-prefix="-tag:"]').click();
      articleSearch.setRangeText('Archived', articleSearch.value.length, articleSearch.value.length, 'end');
      articleSearch.dispatchEvent(new Event('input', {bubbles:true}));
      true
      """)
    try await wait(
      """
      articleSearch.value === 'body:"Original" -tag:Archived' &&
      document.querySelector('#drafts button')?.textContent.includes('Original')
      """)
    _ = try await page.evaluateJavaScript(
      """
      const firstResult = document.querySelector('#drafts button');
      const resultTop = firstResult.getBoundingClientRect().top;
      firstResult.dispatchEvent(new MouseEvent('mousedown', {bubbles:true}));
      articleSearch.blur();
      if (!document.hasFocus()) articleSearch.dispatchEvent(new FocusEvent('focusout', {bubbles:true}));
      if (firstResult.getBoundingClientRect().top !== resultTop)
        throw Error('A result moved before the click finished');
      firstResult.dispatchEvent(new MouseEvent('mouseup', {bubbles:true}));
      true
      """)
    try await wait("!prefixes.getClientRects().length")
    _ = try await page.evaluateJavaScript(
      """
      articleSearch.value = '';
      articleSearch.dispatchEvent(new Event('input', {bubbles:true}));
      document.querySelector('#studio-home-button').click();
      true
      """)
    try await wait("document.querySelector('#studio-title') === document.activeElement")
    _ = try await page.evaluateJavaScript(
      "document.querySelector('#studio-home [data-group=recent] button').click(); true")
    try await wait(
      "document.querySelector('#body')?.value.includes('Original') && !document.querySelector('#insert-block-btn')?.disabled"
    )
    for width in [360, 390, 430, 768, 820, 1024, 1280, 1440] {
      page.appearance = NSAppearance(named: width.isMultiple(of: 3) ? .darkAqua : .aqua)
      window.setContentSize(NSSize(width: CGFloat(width), height: 844))
      page.setFrameSize(NSSize(width: CGFloat(width), height: 844))
      try await wait(
        """
        window.innerWidth === \(width) && (() => {
          const bar = document.querySelector('#format-toolbar');
          const more = document.querySelector('#format-more');
          const visible = [...bar.querySelectorAll('button')].filter(b => b.getClientRects().length);
          return more.offsetWidth >= 40 && bar.scrollWidth <= bar.clientWidth + 1 &&
            visible.every(b => Math.abs(b.getBoundingClientRect().top - more.getBoundingClientRect().top) < 9);
        })()
        """)
    }
    window.setContentSize(NSSize(width: 390, height: 844))
    page.setFrameSize(NSSize(width: 390, height: 844))
    try await wait(
      """
      window.innerWidth === 390 && (() => {
        const input = document.getElementById('body');
        if (!input.getClientRects().length || input.disabled || input.readOnly) return false;
        input.focus({preventScroll:true});
        return document.activeElement === input;
      })()
      """)
    _ = try await page.evaluateJavaScript(
      """
      (() => {
        const input = document.getElementById('body');
        if (document.activeElement !== input) throw Error('lost focus before typing');
        input.setSelectionRange(0,0);
        const key = new KeyboardEvent('keydown', {key:'/', bubbles:true, cancelable:true});
        if (!input.dispatchEvent(key)) throw Error('slash intercepted before text input');
        input.setRangeText('/', 0, 0, 'end');
        input.dispatchEvent(new InputEvent('input', {inputType:'insertText', data:'/', bubbles:true}));
        if (document.activeElement !== input) throw Error('lost focus on input');
        return true;
      })()
      """)
    try await wait(
      """
      document.activeElement === document.getElementById('body') && !document.querySelector('dialog[open]') &&
      document.querySelectorAll('#completionPopover [role=option]').length >= 6 &&
      document.querySelector('#body').getAttribute('aria-expanded') === 'true' &&
      document.querySelector('#completionPopover').getBoundingClientRect().right <= innerWidth
      """)
    _ = try await page.evaluateJavaScript(
      """
      (() => {
        const input = document.getElementById('body');
        input.dispatchEvent(new KeyboardEvent('keydown',{key:'Escape',bubbles:true,cancelable:true}));
        if (!input.value.startsWith('/') || input.getAttribute('aria-expanded') !== 'false')
          throw Error('cancel must keep a literal slash');
        input.setRangeText('', 0, 1, 'start');
        input.dispatchEvent(new InputEvent('input', {inputType:'deleteContentBackward', bubbles:true}));
        document.getElementById('format-more').click();
        return true;
      })()
      """)
    try await wait("document.querySelectorAll('#format-menu[open] .tool-picks button').length >= 6")
    _ = try await page.evaluateJavaScript(
      """
      document.getElementById('format-menu').close();
      document.getElementById('autosave-mac').checked = false;
      const articleText = document.getElementById('body');
      const beforeHome = articleText.value;
      articleText.value = '';
      articleText.dispatchEvent(new Event('input',{bubbles:true}));
      true
      """)
    try await wait(
      """
      articleText.matches(':placeholder-shown') && articleText.placeholder.includes('/') &&
      articleText.placeholder.includes('[[') && articleText.placeholder.includes('粘贴图片') &&
      (document.querySelector('#library-nav').hidden || articleText.placeholder.includes('@')) &&
      getComputedStyle(articleText,'::placeholder').color !== 'rgba(0, 0, 0, 0)'
      """)
    _ = try await page.evaluateJavaScript(
      """
      articleText.value = beforeHome;
      articleText.setRangeText('!',0,0,'end');
      articleText.dispatchEvent(new Event('input',{bubbles:true}));
      articleText.setSelectionRange(2,5);
      document.getElementById('studio-home-button').click();
      true
      """)
    try await wait(
      """
      document.querySelector('#studio-resume') && document.querySelector('#editor').hidden &&
      document.querySelectorAll('#studio-content [data-group=review] button').length === 1 &&
      !document.querySelector('dialog[open]') && document.querySelector('#inspector').hidden
      """)
    _ = try await page.evaluateJavaScript("document.getElementById('studio-resume').click(); true")
    try await wait(
      """
      document.getElementById('empty-editor').hidden && !document.getElementById('editor').hidden &&
      articleText.value === '!' + beforeHome && articleText.selectionStart === 2 && articleText.selectionEnd === 5 &&
      document.activeElement === articleText
      """)
    _ = try await page.evaluateJavaScript(
      """
      articleText.setRangeText('',0,1,'start');
      articleText.dispatchEvent(new Event('input',{bubbles:true}));
      document.getElementById('autosave-mac').checked = true;
      document.getElementById('offline-shelf').click();
      document.querySelector('#studio-offline section .primary')?.click();
      document.querySelector('#studio-offline .button-row button')?.click();
      true
      """)
    try await wait("document.querySelector('#studio-offline textarea')?.value.includes('Original')")
    _ = try await page.evaluateJavaScript(
      """
      window.dispatchEvent(new Event('offline'));
      const local = document.querySelector('#studio-offline textarea');
      local.value += 'Offline review';
      local.dispatchEvent(new Event('input'));
      document.getElementById('studio-offline').close();
      window.dispatchEvent(new Event('online'));
      document.getElementById('offline-shelf').click();
      document.querySelector('#studio-offline .button-row button').click();
      true
      """)
    try await wait(
      """
      document.querySelector('#studio-offline textarea').value.includes('Offline review') &&
      !document.getElementById('body').value.includes('Offline review')
      """)
    _ = try await page.evaluateJavaScript(
      """
      document.getElementById('studio-offline').close();
      articleText.setSelectionRange(1, 4, 'backward');
      const beforeBlock = articleText.value;
      document.querySelector('#insert-block-btn').click();
      true
      """
    )
    try await wait("!!document.querySelector('#insert-block-dialog[open]')")

    let rawDialogCheck = try await page.evaluateJavaScript(
      """
      (() => {
        const dlg = document.querySelector('#insert-block-dialog[open]');
        const labelId = dlg.getAttribute('aria-labelledby');
        const titleEl = labelId ? document.getElementById(labelId) : null;
        const tabs = dlg.querySelectorAll('[role=tab]');
        const rect = dlg.getBoundingClientRect();
        return {
          hasTitle: Boolean(titleEl && titleEl.textContent.trim().length > 0),
          tabCount: tabs.length,
          fitsViewport: rect.width <= window.innerWidth + 1,
          noHorizontalOverflow: document.documentElement.scrollWidth <= window.innerWidth + 1
        };
      })()
      """)
    let dialogCheck = try XCTUnwrap(rawDialogCheck as? [String: Any])
    XCTAssertEqual(dialogCheck["hasTitle"] as? Bool, true)
    XCTAssertEqual(dialogCheck["tabCount"] as? Int, 5)
    XCTAssertEqual(dialogCheck["fitsViewport"] as? Bool, true)
    XCTAssertEqual(dialogCheck["noHorizontalOverflow"] as? Bool, true)

    // Click primary insert button and verify Markdown table was inserted cleanly
    _ = try await page.evaluateJavaScript(
      "document.querySelector('#insert-block-dialog button.primary').click(); true")
    try await wait(
      "!document.querySelector('#insert-block-dialog') && document.querySelector('#body').value.includes('| 列 1 | 列 2 | 列 3 |')"
    )
    _ = try await page.evaluateJavaScript(
      """
      articleText.dispatchEvent(new InputEvent('beforeinput', {
        bubbles:true, cancelable:true, inputType:'historyUndo'
      }));
      true
      """)
    try await wait(
      """
      articleText.value === beforeBlock && articleText.selectionStart === 1 &&
      articleText.selectionEnd === 4 && articleText.selectionDirection === 'backward'
      """)

    // 2. iPad portrait viewport (744x940): verify the site drawer, its scrim and horizontal fit.
    window.setContentSize(NSSize(width: 744, height: 940))
    page.frame = NSRect(x: 0, y: 0, width: 744, height: 940)
    // Save/reset dirty state so switching area doesn't prompt
    _ = try await page.evaluateJavaScript(
      "window.confirm = () => true; document.querySelector('#site-nav').click(); true")
    // The toolbar mounts before the first overview finishes loading and resets the drawer.
    try await wait(
      """
      window.innerWidth === 744 && document.body.dataset.area === 'site' &&
      !!document.querySelector('.site-workspace .library-sidebar-toggle') &&
      !!document.querySelector('.site-workspace .site-hero-actions') &&
      !document.querySelector('.site-workspace').inert
      """
    )
    let siteAriaInitial =
      try await page.evaluateJavaScript(
        "document.querySelector('.site-workspace .library-sidebar-toggle').getAttribute('aria-expanded')"
      ) as? String
    XCTAssertEqual(siteAriaInitial, "false")
    let drawerVisible =
      "document.querySelector('.site-workspace .site-sidebar').getClientRects().length > 0"
    let scrimVisible =
      "document.querySelector('.site-workspace .drawer-scrim').getClientRects().length > 0"
    try await wait("!(\(drawerVisible)) && !(\(scrimVisible))")
    _ = try await page.evaluateJavaScript(
      "document.querySelector('.site-workspace .library-sidebar-toggle').click(); true")
    try await wait(
      "document.querySelector('.site-workspace .library-sidebar-toggle').getAttribute('aria-expanded') === 'true'"
    )
    try await wait("\(drawerVisible) && \(scrimVisible)")
    _ = try await page.evaluateJavaScript(
      "document.querySelector('.site-workspace .drawer-scrim').click(); true")
    try await wait(
      "document.querySelector('.site-workspace .library-sidebar-toggle').getAttribute('aria-expanded') === 'false'"
    )
    try await wait("!(\(drawerVisible)) && !(\(scrimVisible))")
    let siteOverflow =
      try await page.evaluateJavaScript(
        "document.documentElement.scrollWidth <= window.innerWidth + 1"
      ) as? Bool
    XCTAssertEqual(siteOverflow, true)
  }
}
