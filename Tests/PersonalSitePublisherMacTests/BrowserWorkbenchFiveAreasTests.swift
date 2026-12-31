import AppKit
import CoreGraphics
import Foundation
import ImageIO
import PublishingDomainContracts
import PublishingKnowledgeCore
import UniformTypeIdentifiers
import WebKit
import XCTest

@testable import PersonalSitePublisherMac

extension BrowserWorkbenchDraftsTests {
  func testBrowserNoteRecoversAfterReloadAndNeverOverwritesChangedMacRevision() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try projectFixture(at: root, project: root)
    let created = await store.knowledge.createNote(
      KnowledgeNote(title: "Field note", markdown: "Mac original"))
    var note = try XCTUnwrap(created)
    let session = store.makeBrowserWorkbenchSession()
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
      frame: CGRect(x: 0, y: 0, width: 1250, height: 850), configuration: configuration)
    let window = NSWindow(
      contentRect: page.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = page
    window.setFrameOrigin(NSPoint(x: -1800, y: 0))
    window.orderFront(nil)
    defer { window.orderOut(nil) }
    page.load(URLRequest(url: try server.localPairingURL()))
    func act(_ script: String) async throws {
      _ = try await page.evaluateJavaScript(script + "; true")
    }
    func wait(_ condition: String, line: UInt = #line) async throws {
      do {
        try await page.waitForWorkbench("Boolean(" + condition + ")")
      } catch {
        let state = try? await page.evaluateJavaScript(
          "document.body.dataset.area + ' · ' + document.body.innerText.slice(-650)")
        XCTFail("Expected " + condition + " · " + (state as? String ?? ""), line: line)
        throw error
      }
    }
    let helpers = #"""
      const q = selector => document.querySelector(selector);
      const button = (text, scope = document) => [...scope.querySelectorAll('button')].find(element => element.textContent === text);
      const body = () => q('#area-panel form textarea');
      const edit = value => { body().value = value; body().dispatchEvent(new Event('input', {bubbles:true})); };
      """#
    try await wait("!!document.querySelector('#drafts button')")
    try await act(helpers + "q('#library-nav').click()")
    try await wait("q('[data-document]') && !q('.area-content').inert")
    try await act("q('[data-document]').click()")
    try await wait("body()?.value === 'Mac original' && !q('.area-content').inert")
    try await act("edit('browser unsaved note'); q('#writing-nav').click()")
    try await wait("q('dialog[open]')?.getAttribute('aria-label') === '笔记修改尚未保存'")
    try await act("button('继续编辑', q('dialog[open]')).click()")
    try await wait(
      "!q('dialog[open]') && !q('.area-content').inert && body()?.value === 'browser unsaved note'")
    try await wait(
      "Object.keys(sessionStorage).some(key => key.startsWith('repopress.area-recovery.'))")
    // Accept the browser's leave warning in the fixture; do not call any note recovery code.
    try await act(
      """
      window.notePageBeforeReload = true;
      window.addEventListener('beforeunload', event => event.stopImmediatePropagation(), {capture:true, once:true});
      """)
    page.reload()
    try await wait(
      "!window.notePageBeforeReload && !!document.querySelector('#area-panel form textarea[readonly]')"
    )
    try await act(helpers + "button('恢复浏览器副本').click()")
    try await wait("body()?.value === 'browser unsaved note' && !body().readOnly")
    note.markdown = "newer Mac revision"
    let updated = await store.knowledge.updateNote(note)
    XCTAssertNotNil(updated)
    try await act("button('保存笔记').click()")
    try await wait("!button('重新读取 Mac 版本').parentElement.hidden && !q('.area-content').inert")
    try await act("button('重新读取 Mac 版本').click()")
    try await wait(
      "body()?.value === 'newer Mac revision' && body().readOnly && q('#area-panel .review-panel details textarea')?.value === 'browser unsaved note' && !q('.area-content').inert"
    )
    try await act("button('另存为新笔记', q('#area-panel .review-panel')).click()")
    try await wait(
      "body()?.value === 'browser unsaved note' && !body().readOnly && !q('.area-content').inert")
    let original = try await session.handle(
      path: "/api/library/open", payload: ["id": note.id.uuidString])
    XCTAssertEqual(original["body"] as? String, "newer Mac revision")
    // WKWebView declines JavaScript confirmations without a UIDelegate. Accept
    // only this explicit sign-out warning and verify that the app presented it.
    try await act(
      """
      window.confirm = message => {
        window.confirmedLogout = message.includes('退出配对') && message.includes('未同步修改');
        return window.confirmedLogout;
      };
      edit('next local edit'); q('#close-session').click()
      """)
    try await wait("q('dialog[open]')?.getAttribute('aria-label') === '笔记修改尚未保存'")
    try await act("button('放弃修改', q('dialog[open]')).click()")
    try await wait(
      "window.confirmedLogout === true && q('#area-recovery').hidden && Object.keys(sessionStorage).every(key => !key.startsWith('repopress.area-recovery.')) && document.body.dataset.area === 'writing'"
    )
  }

  func testSharedPreviewFiltersKeepWritingFeaturesAndLazyMathIsolated() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try projectFixture(at: root, project: root)
    let session = store.makeBrowserWorkbenchSession()
    let server = BrowserWorkbenchServer()
    try await server.start(remoteOrigin: nil) { try await session.handle(path: $0, payload: $1) }
    defer { server.stop() }
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    let page = WKWebView(
      frame: CGRect(x: 0, y: 0, width: 1200, height: 800), configuration: configuration)
    defer { page.stopLoading() }
    page.load(URLRequest(url: try server.localPairingURL()))
    try await page.waitForWorkbench("!!document.querySelector('#drafts button')")
    let checks = try await page.evaluateJavaScript(
      #"""
      (() => {
        const markup = '<section><p data-source-line="7" style="color:red" class="safe">Paragraph</p>' +
          '<script type="text/plain">ignored</script><iframe></iframe>' +
          '<details open><summary>More</summary></details>' +
          '<ol start="4"><li id="fn-1"><input type="checkbox" checked disabled>Done</li></ol>' +
          '<input type="checkbox"><math title="example"><mi>x</mi></math>' +
          '<code class="language-mermaid">graph LR</code></section>';
        const basic = RepoPressCore.fallbackSafePreview(markup);
        const writing = RepoPressWriting.safePreview(markup, null, null, true, false);
        const diagram = RepoPressWriting.safePreview(markup);
        const frame = diagram.querySelector('iframe');
        const filtered = fragment => !fragment.querySelector('script,iframe,[style]') &&
          !fragment.textContent.includes('ignored') && fragment.querySelector('p.safe') !== null;
        const checks = [
          filtered(basic), filtered(writing),
          !basic.querySelector('section,[data-source-line],input,[open],[start],[id],[title]'),
          basic.querySelector('math mi')?.textContent === 'x',
          writing.querySelector('section p')?.dataset.sourceLine === '7',
          writing.querySelector('details')?.open, writing.querySelector('ol')?.start === 4,
          writing.querySelectorAll('input').length === 1,
          !!writing.querySelector('li#fn-1 input:checked:disabled'),
          writing.querySelector('math')?.getAttribute('title') === 'example',
          frame?.getAttribute('sandbox') === 'allow-scripts',
          frame?.getAttribute('src') === '/diagram.html#graph%20LR',
          !diagram.querySelector('[data-source-line]'), typeof window.katex === 'undefined'
        ];
        window.previewMathFixture = document.createElement('div');
        for (const formula of ['$x$', '$y$']) {
          previewMathFixture.append(RepoPressWriting.safePreview('<p>' + formula + '</p>'));
        }
        return checks;
      })()
      """#)
    XCTAssertEqual(checks as? [Bool], Array(repeating: true, count: 14))
    try await page.waitForWorkbench("previewMathFixture.querySelectorAll('math').length === 2")
    let text = try await page.evaluateJavaScript(
      "[...previewMathFixture.querySelectorAll('mi')].map(item => item.textContent)")
    XCTAssertEqual(text as? [String], ["x", "y"])
  }

  func testWritingPreviewOutlineAndBlockFormatsUseUnsubmittedText() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try projectFixture(at: root, project: root)
    let draftID = try XCTUnwrap(store.drafts.first?.id)
    let session = store.makeBrowserWorkbenchSession()
    let server = BrowserWorkbenchServer()
    try await server.start(remoteOrigin: nil) { try await session.handle(path: $0, payload: $1) }
    defer { server.stop() }
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    configuration.userContentController.addUserScript(
      WKUserScript(
        source: """
          Object.defineProperty(navigator,'language',{value:'zh-CN'});
          // Make any accidental automatic binding run before the paired workbench can take ownership.
          const scheduleTimeout = window.setTimeout.bind(window);
          window.setTimeout = (callback, delay, ...args) => {
            if (document.currentScript?.getAttribute('src') === '/workbench-writing.js' && delay === 0) {
              callback(...args);
              window.earlyWritingTimerRan = true;
              return 0;
            }
            return scheduleTimeout(callback, delay, ...args);
          };
          """,
        injectionTime: .atDocumentStart, forMainFrameOnly: true))
    let page = WKWebView(
      frame: CGRect(x: 0, y: 0, width: 1440, height: 800), configuration: configuration)
    page.load(URLRequest(url: try server.localPairingURL()))
    func act(_ script: String) async throws {
      _ = try await page.evaluateJavaScript(script + "; true")
    }
    func wait(_ condition: String, line: UInt = #line) async throws {
      do { try await page.waitForWorkbench(condition) } catch {
        let state = try? await page.evaluateJavaScript(
          """
          JSON.stringify({text:document.body.innerText.slice(-500), focus:document.activeElement.id,
            scroll:document.getElementById('body').scrollTop,
            fieldHeight:document.getElementById('body').clientHeight,
            fieldScrollHeight:document.getElementById('body').scrollHeight})
          """)
        XCTFail("Expected " + condition + " · " + (state as? String ?? ""), line: line)
        throw error
      }
    }
    try await wait("!!document.querySelector('#drafts button')")
    let usesPairedOwner = try await page.evaluateJavaScript(
      "document.body.dataset.writingConnect === 'manual' && !window.earlyWritingTimerRan")
    XCTAssertEqual(usesPairedOwner as? Bool, true)
    try await act(
      """
      const q = selector => document.querySelector(selector);
      const body = q('#body');
      q('#autosave-mac').checked = false;
      const edit = text => { body.value = text; body.dispatchEvent(new Event('input')); };
      const format = (label, value) => {
        const menu = q('select[aria-label="' + label + '"]');
        menu.value = value; menu.dispatchEvent(new Event('change', {bubbles:true}));
      };
      q('#drafts button').click()
      """)
    try await wait("body.value === 'Original' && !q('#preview').disabled")
    try await act(
      #"""
      if (q('#autosave-mac').checked) q('#autosave-mac').click();
      const source = '散步 🪶\n\n```md\n# 示例\n```\n' + '沿着河岸继续前行。\n'.repeat(80) + '## 旧车站';
      edit(source);
      body.setSelectionRange(0, 5);
      format('标题层级', 'h2');
      q('#preview').click()
      """#)
    try await wait(
      "q('#preview-content h2')?.textContent === '散步 🪶' && !q('#save').disabled")
    try await wait(
      "q('#preview-panel').getBoundingClientRect().left >= body.getBoundingClientRect().right - 1")
    try await act(#"edit('10. Tenth\n\n- [x] Done')"#)
    try await wait(
      "q('#preview-content ol')?.start === 10 && !!q('#preview-content li input:checked:disabled')")
    try await act(#"edit('序言 🪶\n\n## 小结\n- 同一项\n\n## 小结\n- 同一项')"#)
    try await wait("q('#preview-content h2:last-of-type')?.dataset.sourceLine === '6'")
    try await act(
      """
      window.workbenchBridge.renderPreview();
      q('#preview-content h2:last-of-type').dispatchEvent(new MouseEvent('dblclick',{bubbles:true}))
      """
    )
    try await wait("body.selectionStart === body.value.lastIndexOf('## 小结')")
    try await act(
      "q('#preview-content ul:last-of-type li').dispatchEvent(new MouseEvent('dblclick',{bubbles:true}))"
    )
    try await wait("body.selectionStart === body.value.lastIndexOf('- 同一项')")
    try await act(
      #"""
      edit('新序言\n' + body.value);
      body.setSelectionRange(0,0);
      q('#preview-content h2:last-of-type').dispatchEvent(new MouseEvent('dblclick',{bubbles:true}))
      """#)
    try await wait("body.selectionStart === 0")
    try await act("edit('## ' + source)")
    try await wait("q('#preview-content h2')?.textContent === '散步 🪶'")
    try await act("q('#show-outline').click()")
    try await wait(
      "q('#outline-dialog').open && document.querySelectorAll('.outline-heading').length === 2")
    try await act("q('#outline-list li:last-child button').click()")
    try await wait(
      """
      !q('#outline-dialog').open && document.activeElement === body &&
      body.value.slice(body.selectionStart, body.selectionEnd) === '## 旧车站' && body.scrollTop > 0
      """)
    try await act(
      #"""
      const tasks = '第一站\n第二站';
      edit(tasks);
      body.setSelectionRange(0, body.value.length);
      format('列表格式', 'task')
      """#)
    try await wait(
      #"body.value === '- [ ] 第一站\n- [ ] 第二站' && !!q('#preview-content li input[type=checkbox]:disabled')"#
    )
    try await act("q('[data-format=undo]').click()")
    try await wait(
      "body.value === tasks && !q('#preview-content li') && q('#preview-content').textContent.includes('第二站')"
    )
    XCTAssertEqual(store.draft(for: draftID)?.bodyMarkdown, "Original")
    try await act("q('#close-preview').click()")
    try await wait("q('#preview-panel').hidden && document.activeElement === body")
  }

  func testTablePasteKeepsRawInputWhenPairedConversionArrivesAfterTyping() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    addTeardownBlock {
      if FileManager.default.fileExists(atPath: root.path) {
        try FileManager.default.removeItem(at: root)
      }
    }
    let store = try projectFixture(at: root, project: root)
    let session = store.makeBrowserWorkbenchSession()
    let server = BrowserWorkbenchServer()
    try await server.start(remoteOrigin: nil) { try await session.handle(path: $0, payload: $1) }
    defer { server.stop() }
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    let page = WKWebView(
      frame: CGRect(x: 0, y: 0, width: 1280, height: 840), configuration: configuration)
    page.load(URLRequest(url: try server.localPairingURL()))
    try await page.waitForWorkbench("!!document.querySelector('#drafts button')")
    _ = try await page.evaluateJavaScript("document.querySelector('#drafts button').click()")
    try await page.waitForWorkbench("document.getElementById('body').value === 'Original'")
    let immediate = try await page.evaluateJavaScript(
      #"""
      const field = document.getElementById('body'), payload = 'A\tB\nC\tD';
      document.getElementById('autosave-mac').checked = false;
      const originalFetch = window.fetch.bind(window);
      window.fetch = async (...args) => {
        const response = await originalFetch(...args);
        if (!String(args[0]).endsWith('/editor/table-paste')) return response;
        window.pasteResponse = await response.clone().json();
        await new Promise(resolve => { window.finishPaste = resolve; });
        const parsed = response.json.bind(response);
        response.json = async () => {
          const result = await parsed();
          setTimeout(() => { window.pasteFinished = true; }, 0);
          return result;
        };
        return response;
      };
      field.focus();
      field.setSelectionRange(3, 5);
      const event = new Event('paste', { bubbles:true, cancelable:true });
      Object.defineProperty(event, 'clipboardData', {value:{ getData:() => payload }});
      field.dispatchEvent(event);
      const inserted = event.defaultPrevented && field.value === 'Ori' + payload + 'nal';
      field.setRangeText('!', field.selectionStart, field.selectionEnd, 'end');
      field.dispatchEvent(new InputEvent('input', {inputType:'insertText',data:'!'}));
      inserted
      """#)
    XCTAssertEqual(immediate as? Bool, true)
    try await page.waitForWorkbench("!!window.finishPaste && window.pasteResponse.converted")
    _ = try await page.evaluateJavaScript("window.finishPaste(); true")
    try await page.waitForWorkbench("window.pasteFinished === true")
    let retained = try await page.evaluateJavaScript("field.value === 'Ori' + payload + '!nal'")
    XCTAssertEqual(retained as? Bool, true)
  }

  func testHEICSelectionPasteAndDropInsertJPEGAtTheCaret() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try projectFixture(at: root, project: root)
    let id = try XCTUnwrap(store.drafts.first?.id)
    let session = store.makeBrowserWorkbenchSession()
    let server = BrowserWorkbenchServer()
    try await server.start(remoteOrigin: nil) { try await session.handle(path: $0, payload: $1) }
    defer { server.stop() }
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    let page = WKWebView(
      frame: CGRect(x: 0, y: 0, width: 402, height: 844), configuration: configuration)
    page.load(URLRequest(url: try server.localPairingURL()))
    try await page.waitForWorkbench("!!document.querySelector('#drafts button')")
    _ = try await page.evaluateJavaScript("document.querySelector('#drafts button').click()")
    try await page.waitForWorkbench("document.getElementById('body').value === 'Original'")
    let context = try XCTUnwrap(
      CGContext(
        data: nil, width: 16, height: 16, bitsPerComponent: 8,
        bytesPerRow: 64, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
    let bytes = NSMutableData()
    let encoder = try XCTUnwrap(
      CGImageDestinationCreateWithData(bytes, UTType.heic.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(encoder, try XCTUnwrap(context.makeImage()), nil)
    XCTAssertTrue(CGImageDestinationFinalize(encoder))
    _ = try await page.evaluateJavaScript(
      """
      const q = selector => document.querySelector(selector), body = q('#body');
      const photo = Uint8Array.from(atob('\((bytes as Data).base64EncodedString())'), c => c.charCodeAt(0));
      q('#edit-summary').value = 'Keep this edit';
      q('#edit-summary').dispatchEvent(new Event('input'));
      true
      """)
    for (index, action) in ["change", "paste", "drop"].enumerated() {
      _ = try await page.evaluateJavaScript(
        """
        (() => {
          body.setSelectionRange(3,3);
          const data = new DataTransfer();
          data.items.add(new File([photo], 'river-\(index).\(index == 1 ? "HEIF" : "HEIC")', {type:'image/heic'}));
          if ('\(action)' === 'change') {
            q('#image-file').files = data.files;
            q('#image-file').dispatchEvent(new Event('change'));
          } else {
            const event = new Event('\(action)',{bubbles:true,cancelable:true});
            Object.defineProperty(event, '\(action == "paste" ? "clipboardData" : "dataTransfer")', {value:data});
            body.dispatchEvent(event);
          }
          return true;
        })()
        """)
      try await page.waitForWorkbench(
        """
        body.value.includes('river-\(index).jpg') && body.value.startsWith('Ori') &&
        body.value.slice(3, body.selectionStart).includes('river-\(index).jpg') &&
        q('#edit-summary').value === 'Keep this edit' && !q('#upload').disabled
        """)
      XCTAssertEqual(store.draft(for: id)?.attachments.count, index + 1)
    }
  }

  func testLibraryTrashAndRSSFiltersOverPairedWebKit() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try projectFixture(at: root, project: root)
    var ids = Set<UUID>()
    for title in ["Travel notes", "Field guide"] {
      let note = await store.knowledge.createNote(KnowledgeNote(title: title, markdown: "Original"))
      ids.insert(try XCTUnwrap(note?.id))
    }

    let feed = RSSFeed(
      title: "Journal", url: try XCTUnwrap(URL(string: "https://example.invalid/rss")),
      folder: "Research")
    let now = Date()
    let calendar = Calendar.current
    func daysAgo(_ days: Int) throws -> Date {
      try XCTUnwrap(calendar.date(byAdding: .day, value: -days, to: calendar.startOfDay(for: now)))
    }
    var articles = (1...80).map {
      RSSArticle(
        id: "other-\($0)", feedID: feed.id, title: "Other entry", author: "Pat",
        publishedAt: now, tags: ["News"])
    }
    for (id, age, author, tag) in [
      ("today", 0, "Alex", "Travel"), ("week", 6, "alex", "TRAVEL"),
      ("month", 29, "Alex", "Travel"), ("old", 31, "Alex", "Travel"),
      ("other-tag", 4, "Alex", "Music"), ("other-author", 4, "Sam", "Travel"),
    ] {
      // The week entry has no publication date and must use its fetch date.
      articles.append(
        RSSArticle(
          id: id, feedID: feed.id, title: "Journal " + id, author: author,
          publishedAt: id == "week" ? nil : try daysAgo(age), fetchedAt: try daysAgo(age),
          tags: [tag]))
    }
    let url = root.appendingPathComponent("reader.json")
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    try encoder.encode(RSSReaderSnapshot(feeds: [feed], articles: articles)).write(to: url)
    let suite = "BrowserTrashFilters." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let reader = RSSReaderStore(fileURL: url, userDefaults: defaults)
    let session = store.makeBrowserWorkbenchSession(rssStore: reader)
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
      frame: CGRect(x: 0, y: 0, width: 1024, height: 768), configuration: configuration)
    page.load(URLRequest(url: try server.localPairingURL()))
    func act(_ script: String) async throws {
      _ = try await page.evaluateJavaScript(script + "; true")
    }
    func wait(_ condition: String) async throws {
      try await page.waitForWorkbench("Boolean(ready() && (" + condition + "))")
    }
    try await page.waitForWorkbench("!!document.querySelector('#drafts button')")
    try await act(
      """
      const q = selector => document.querySelector(selector);
      const all = selector => [...document.querySelectorAll(selector)];
      const ready = () => q('.area-content') && !q('.area-content').inert;
      const btn = text => all('#area-panel button').find(b => b.textContent === text);
      const checks = () => all('.library-trash input:checked');
      const trash = () => all('.library-trash input[type=checkbox]');
      const rows = () => all('.area-row').map(b => b.dataset.document);
      const control = label => q('select[aria-label="' + label + '"]');
      const choose = (label, value) => {
        const select = control(label); select.value = value; select.dispatchEvent(new Event('change'));
      };
      let confirmDelete = false, confirmations = 0;
      window.confirm = message => {
        if (message.includes('永久删除所选资料？')) { confirmations++; return confirmDelete; }
        return message.includes('将所选资料移到回收站？');
      };
      q('#library-nav').click()
      """)
    try await wait("rows().length === 2")
    try await act(
      "btn('选择').click(); all('.area-list input[type=checkbox]').forEach(c => c.click()); btn('将所选资料移到回收站').click()"
    )
    try await wait("rows().length === 0")
    try await act("btn('资料回收站').click()")
    try await wait("trash().length === 2 && btn('恢复所选').disabled")
    try await act("trash().forEach(c => c.click()); btn('恢复所选').click()")
    try await wait("rows().length === 2 && trash().length === 0")
    XCTAssertTrue(store.knowledge.documents.filter { ids.contains($0.id) }.count == 2)

    try await act("q('.area-row').click()")
    try await wait("!!btn('移到回收站') && !!q('.area-detail textarea')")
    try await act("btn('移到回收站').click()")
    try await wait("trash().length === 1 && rows().length === 1")
    try await act("trash()[0].click(); btn('永久删除…').click()")
    try await wait("confirmations === 1 && checks().length === 1")
    let recycled = try await store.knowledge.recycledDocumentInventory()
    let id = try XCTUnwrap(recycled.first?.id)
    let restored = await store.knowledge.restoreFromRecycleBin([id])
    XCTAssertTrue(restored)
    try await act("confirmDelete = true; btn('永久删除…').click()")
    try await wait("confirmations === 2 && rows().length === 2 && trash().length === 0")
    let note = await store.knowledge.note(documentID: id)
    XCTAssertEqual(note?.markdown, "Original")
    let moved = await store.knowledge.moveToRecycleBin(ids)
    XCTAssertTrue(moved)
    try await act("btn('资料回收站').click()")
    try await wait("trash().length === 2")
    // A restored and re-trashed note now has a different deletion record.
    let restoredAgain = await store.knowledge.restoreFromRecycleBin([id])
    let recycledAgain = await store.knowledge.moveToRecycleBin([id])
    XCTAssertTrue(restoredAgain && recycledAgain)
    try await act("trash().forEach(c => c.click()); btn('永久删除…').click()")
    try await wait(
      "trash().length === 1 && trash()[0].value === '\(id.uuidString)' && checks().length === 0")
    try await act("trash()[0].click(); btn('永久删除…').click()")
    try await wait(
      "trash().length === 0 && !!q('.library-trash .area-empty') && rows().length === 0")
    let remaining = try await store.knowledge.recycledDocumentInventory()
    XCTAssertTrue(remaining.isEmpty)
    for id in ids {
      let snapshot = try await store.knowledge.referenceDocumentSnapshot(documentID: id)
      XCTAssertNil(snapshot)
    }

    try await act("q('#reading-nav').click()")
    try await wait("rows().length === 80 && !rows().includes('week')")
    try await act("choose('订阅与阅读筛选', 'folder:Research')")
    try await wait("control('订阅与阅读筛选').value === 'folder:Research'")
    try await act("choose('作者','Alex')")
    try await wait("rows().length === 5 && rows().includes('week')")
    try await act("choose('标签','Travel')")
    try await wait("rows().length === 4 && !rows().includes('other-tag')")
    try await act("choose('日期','today')")
    try await wait("rows().join() === 'today'")
    try await act("choose('日期','lastSevenDays')")
    try await wait("rows().join() === 'today,week'")
    try await act("choose('日期','lastThirtyDays')")
    try await wait("rows().join() === 'today,week,month'")
    try await act(
      "q('.area-toolbar input[type=search]').value='week'; q('.area-toolbar form').requestSubmit()")
    try await wait("rows().join() === 'week' && control('标签').value === 'Travel'")
    try await act("q('#library-nav').click()")
    try await wait("!!btn('资料回收站')")
    try await act("q('#reading-nav').click()")
    try await wait(
      "rows().join() === 'week' && control('作者').value === 'Alex' && control('日期').value === 'lastThirtyDays'"
    )
    try await act("btn('清除筛选').click()")
    try await wait(
      "rows().length === 80 && !btn('下一页').disabled && control('订阅与阅读筛选').value === 'folder:Research'"
    )
  }

  func testFiveAreasOverPairedWebKitPreserveSelectionAndRespectModuleSettings() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let project = root.appendingPathComponent("site")
    let files = FileManager.default
    defer { try? files.removeItem(at: root) }
    for folder in ["content", "static"] {
      try files.createDirectory(
        at: project.appendingPathComponent(folder), withIntermediateDirectories: true)
    }
    try Data("+++\ntitle = \"About\"\n+++\nSite fixture".utf8).write(
      to: project.appendingPathComponent("content/about.md"))
    let png = try XCTUnwrap(
      Data(
        base64Encoded:
          "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGMoaJgAAALkAYHgYVwLAAAAAElFTkSuQmCC"
      ))
    try png.write(to: project.appendingPathComponent("static/photo.png"))
    let store = try projectFixture(at: root, project: project)
    let draftID = try XCTUnwrap(store.drafts.first?.id)
    let note = await store.knowledge.createNote(
      KnowledgeNote(title: "Field note", markdown: "Mac note"))
    let noteID = try XCTUnwrap(note?.id)
    await store.knowledge.createFolder(name: "Fieldwork")
    let folder = try XCTUnwrap(store.knowledge.folders.first { $0.name == "Fieldwork" })
    await store.knowledge.moveDocument(noteID, to: folder.id)
    let feed = RSSFeed(
      title: "Journal", url: try XCTUnwrap(URL(string: "https://example.invalid/feed")),
      folder: "Research")
    let article = RSSArticle(
      id: "item", feedID: feed.id, title: "News",
      link: URL(string: "https://example.invalid/posts/story"), publishedAt: Date(),
      contentHTML: "<p>Saved feed story.</p>")
    let archive = RSSFeed(
      title: "Archive", url: try XCTUnwrap(URL(string: "https://example.invalid/archive")))
    let olderItems = (1...80).map { index in
      RSSArticle(
        id: "archived-\(index)", feedID: archive.id, title: "Archived \(index)",
        publishedAt: Date(timeIntervalSince1970: Double(index)))
    }
    let rssURL = root.appendingPathComponent("reader.json")
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    try encoder.encode(RSSReaderSnapshot(feeds: [feed, archive], articles: [article] + olderItems))
      .write(to: rssURL)
    let suite = "FiveAreasTests." + UUID().uuidString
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
      frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: configuration)
    page.load(URLRequest(url: try server.localPairingURL()))
    func act(_ script: String) async throws {
      _ = try await page.evaluateJavaScript(script + "; true")
    }
    func visibleState(_ condition: String) async throws {
      do {
        try await page.waitForWorkbench("Boolean(" + condition + ")")
      } catch {
        let screen = try? await page.evaluateJavaScript("document.body.innerText.slice(0, 1200)")
        XCTFail("Expected " + condition + "\n" + (screen as? String ?? error.localizedDescription))
        throw error
      }
    }
    try await visibleState("document.querySelector('#drafts button') !== null")
    try await act(
      """
      const q = selector => document.querySelector(selector);
      const visible = selector => Boolean(q(selector)?.getClientRects().length);
      const action = text => [...q('#area-panel').querySelectorAll('button')].find(b => b.textContent === text);
      const choose = (select, value) => { select.value = value; select.dispatchEvent(new Event('change')); };
      """)
    for name in ["writing", "library", "reading", "images", "site"] {
      try await visibleState("visible('#" + name + "-nav')")
    }
    try await visibleState(
      "visible('#studio-home') && visible('#back-to-list') && !visible('#editor')")
    try await act("q('#back-to-list').click()")
    try await visibleState(
      "visible('#search') && !q('#compact-article-filters').open && !q('#compact-list-tools').open")
    try await act(
      "q('#compact-article-filters summary').click(); choose(q('#listGroupBy'),'folder')")
    try await visibleState("q('#compact-article-filters summary').textContent.includes('(1)')")
    try await act("choose(q('#listGroupBy'),'none'); q('#compact-article-filters summary').click()")
    try await act("q('#drafts button').click()")
    try await visibleState("q('#body').value === 'Original' && !q('#refresh').disabled")
    try await act("q('#focus-writing').click()")
    try await visibleState("visible('#exit-focus') && q('#body').clientWidth >= innerWidth - 4")
    try await act("q('#exit-focus').click()")
    try await visibleState(
      "!visible('#exit-focus') && q('#focus-writing').getAttribute('aria-pressed') === 'false'")
    let editorTop =
      try await page.evaluateJavaScript("q('#body').getBoundingClientRect().top") as? Double
    XCTAssertLessThan(try XCTUnwrap(editorTop), 300)

    try await act(
      """
      q('#edit-summary').value = 'New summary'; q('#edit-summary').dispatchEvent(new Event('input'));
      q('#save').click()
      """)
    try await visibleState(
      "q('#save').disabled && q('#detail-summary').textContent === 'New summary'")
    XCTAssertEqual(store.draft(for: draftID)?.summary, "New summary")
    try await visibleState(
      "!visible('#split-preview') && q('#compact-items').contains(q('#show-outline'))")
    page.setFrameSize(CGSize(width: 874, height: 290))
    try await visibleState(
      """
      innerWidth === 874 && visible('#back-to-list') &&
      q('#back-to-list').getBoundingClientRect().right <= q('#article-title').getBoundingClientRect().left &&
      q('#body').getBoundingClientRect().top <= innerHeight - 80
      """)
    page.setFrameSize(CGSize(width: 768, height: 844))
    try await visibleState(
      "visible('#split-preview') && q('#split-preview').textContent === '上下对照'")
    try await act("q('#body').setSelectionRange(2,5); q('#split-preview').click()")
    try await visibleState(
      """
      visible('#body') && visible('#preview-panel') && q('#body').clientHeight > 60 &&
      q('#body').getBoundingClientRect().bottom <= q('#preview-panel').getBoundingClientRect().top
      """)
    page.setFrameSize(CGSize(width: 1133, height: 744))
    try await visibleState(
      """
      q('#split-preview').textContent === '并排预览' &&
      q('#body').getBoundingClientRect().right <= q('#preview-panel').getBoundingClientRect().left &&
      q('#body').selectionStart === 2 && q('#body').selectionEnd === 5
      """)
    try await act("q('#split-preview').click()")
    for width in [320, 520, 521, 650, 768, 390] {
      page.setFrameSize(CGSize(width: width, height: 844))
      try await visibleState(
        "innerWidth === \(width) && document.documentElement.scrollWidth <= innerWidth"
      )
      if width <= 650 {
        try await visibleState("!visible('#split-preview') && visible('#prepare span')")
      }
    }
    try await act("q('#preview').focus()")
    try await act("q('#preview').click()")
    try await visibleState("visible('#preview-panel') && !visible('#body')")
    try await act("q('#close-preview').click()")
    try await visibleState("visible('#body') && document.activeElement !== q('#body')")
    try await visibleState(
      "q('#compact-article').contains(q('#show-outline')) && q('#compact-device').contains(q('#workbench-language'))"
    )
    // Keep the draft explicitly unsaved across the tour, even if WebKit
    // takes longer than the autosave delay to render the other four areas.
    try await visibleState("q('#autosave-mac').checked && !q('#autosave-mac').disabled")
    try await act("q('#autosave-mac').click()")
    try await visibleState("!q('#autosave-mac').checked")
    try await act(
      """
      const instant = q('#metaDate').value, local = q('#date-local');
      if (instant && Math.abs(new Date(local.value).getTime() - new Date(instant).getTime()) >= 1000) throw Error('date shifted');
      const tagsBox = q('[data-taxonomy=tags]');
      tagsBox.querySelector('input').value = 'Touch tag'; tagsBox.querySelector('.taxonomy-entry button').click()
      """)
    try await visibleState(
      "q('#edit-tags').value.includes('Touch tag') && q('.taxonomy-values button') != null")
    try await act("tagsBox.querySelector('.taxonomy-values button:last-child').click()")

    try await act(
      "q('#body').value = 'unsubmitted'; q('#body').dispatchEvent(new Event('input')); q('#library-nav').click()"
    )
    try await visibleState(
      "q('#area-panel .area-row')?.textContent.includes('Field note')")
    try await visibleState("!q('.library-filters').open && visible('.library-filters summary')")
    try await act("q('.library-filters summary').click()")
    try await act(#"const folder = q('select[aria-label="资料文件夹"]'); choose(folder, 'unfiled')"#)
    try await visibleState("!q('.area-content').inert && !q('[data-document]')")
    try await act("choose(folder, '\(folder.id.uuidString)')")
    try await visibleState("!q('.area-content').inert && !!q('[data-document]')")
    try await act("q('#area-panel .area-row').click()")
    try await visibleState(
      "visible('#area-panel textarea') && q('#area-panel textarea').value === 'Mac note'")
    try await act(
      """
      const input = q('#area-panel textarea');
      input.value = 'Saved from phone'; input.dispatchEvent(new Event('input', {bubbles:true}));
      q('#area-panel form.area-form').requestSubmit()
      """)
    try await visibleState("q('#notice').textContent.includes('已保存')")
    let persisted = await store.knowledge.note(documentID: noteID)
    XCTAssertEqual(persisted?.markdown, "Saved from phone")
    let savedDocument = try await store.knowledge.referenceDocumentSnapshot(documentID: noteID)
    XCTAssertEqual(savedDocument?.document.folderID, folder.id)
    try await visibleState("!q('.area-content').inert")
    try await act("q('.area-back').click()")

    try await act(
      """
      const mode = q('select[aria-label="搜索方式"]'); mode.value = 'related';
      q('.area-toolbar input[type=search]').value = 'phone'; mode.dispatchEvent(new Event('change'))
      """)
    try await visibleState(
      "!q('.area-content').inert && q('.area-row')?.textContent.includes('Field note')")
    try await act("q('#reading-nav').click()")
    try await visibleState("q('#area-panel .area-row')?.textContent.includes('News')")
    try await act("action('下一页').click()")
    try await visibleState("action('下一页').disabled && !q('[data-document=item]')")
    try await act("q('#library-nav').click()")
    try await visibleState("document.body.dataset.area === 'library' && !q('.area-content').inert")
    try await act("q('#reading-nav').click()")
    try await visibleState("action('下一页')?.disabled && !q('.area-content').inert")
    try await act("action('上一页').click()")
    try await visibleState("!!q('[data-document=item]') && !q('.area-content').inert")
    try await act(#"const feeds = q('select[aria-label="订阅与阅读筛选"]')"#)
    try await act("choose(feeds, 'smart:\(RSSSmartView.annotatedID.uuidString)')")
    try await visibleState("!q('.area-content').inert && !q('[data-document]')")
    try await act("choose(feeds, 'folder:Research')")
    try await visibleState(
      "!q('.area-content').inert && !!q('[data-document=item]') && !q('[data-document^=archived]')")
    try await act("q('#area-panel .area-row').click()")
    try await visibleState(
      "visible('.area-reading-text') && q('.area-reading-text').textContent.includes('Saved feed story')"
    )
    try await visibleState(
      "q('.reader-domain')?.textContent === 'example.invalid' && q('.reader-meta time') && q('.area-detail a[href*=story]')?.textContent === '打开原文'"
    )
    try await act("action('收藏').click()")
    try await visibleState("Boolean(action('取消收藏'))")
    XCTAssertEqual(reader.articleHeader(id: article.id)?.isStarred, true)

    try await act(
      """
      window.confirm = message => message.includes('News') && message.includes('确认导入');
      action('存入资料库').click()
      """)
    try await visibleState("q('#notice').textContent.includes('已新增 1 条')")
    try await act("action('存入资料库').click()")
    try await visibleState("q('#notice').textContent.includes('重复 1')")

    try await act("q('#images-nav').click()")
    try await visibleState("q('.media-grid button')?.textContent.includes('photo.png')")
    try await act(
      "const searchImage = q('[data-media=search]'); searchImage.value = 'missing'; searchImage.dispatchEvent(new Event('input'))"
    )
    try await visibleState(
      "q('.media-grid').textContent.includes('没有符合筛选条件的图片') && !visible('[data-select-image]')")
    // WebKit can commit marked text between touch-down and click. The original target must still work.
    try await act(
      "const clearImageFilters = q('[data-action=clear-filters]'); searchImage.dispatchEvent(new Event('input')); clearImageFilters.click()"
    )
    try await visibleState(
      "document.activeElement === q('[data-media=count]') && !searchImage.value && q('.media-grid button').textContent.includes('photo.png')"
    )
    try await act("q('.media-grid button').click()")
    try await visibleState(
      "visible('.media-preview') && q('.media-preview').naturalWidth === 1")
    try await act("action('文章图片处理').click()")
    try await visibleState("q('[data-media=detail]').textContent.includes('没有可处理')")
    try await act(
      "q('#global-search').click(); q('#global-query').value='>站点体检'; q('#global-query').dispatchEvent(new Event('input')); q('#global-results button').click()"
    )
    try await visibleState(
      "!!q('.health-summary') && document.activeElement === q('.area-detail h3')")
    try await visibleState("q('[data-page]')?.textContent.includes('About')")
    try await act("action('运行项目检查').click()")
    try await visibleState(
      "!q('.area-content').inert && q('.area-facts').textContent.includes('Mac 最近检查')")
    try await act("action('发布设置').click()")
    try await visibleState("q('.area-detail').textContent.includes('Git 发布分支')")
    try await act("q('[data-page]').click()")
    try await visibleState(
      "visible('#area-panel textarea') && q('#area-panel textarea').value.includes('Site fixture')")
    try await act(
      """
      const source = q('.area-detail textarea'), row = q('[data-page]');
      window.dispatchEvent(new CustomEvent('workbench:sse', {detail: {event: 'site-changed'}}))
      """)
    try await visibleState(
      "!row.isConnected && !q('.area-content').inert && source === q('.area-detail textarea')")
    try await act("q('#writing-nav').click()")
    try await visibleState("visible('#body') && q('#body').value === 'unsubmitted'")
    XCTAssertEqual(store.draft(for: draftID)?.bodyMarkdown, "Original")

    // Re-enable the real timer and verify that it commits the preserved text.
    try await visibleState("!q('#autosave-mac').checked && !q('#save').disabled")
    try await act("q('#autosave-mac').click()")
    try await visibleState(
      "q('#autosave-mac').checked && q('#save').disabled && !q('#refresh').disabled")
    XCTAssertEqual(store.draft(for: draftID)?.bodyMarkdown, "unsubmitted")

    try await visibleState("!q('#library-nav').disabled")
    defaults.set(false, forKey: WorkspaceModuleVisibility.libraryEnabledKey)
    try await act("q('#library-nav').click()")
    try await visibleState("!visible('#library-nav')")
    do {
      _ = try await session.handle(path: "/api/library/open", payload: ["id": noteID.uuidString])
      XCTFail("The disabled workspace was still readable")
    } catch let error as BrowserWorkbenchFailure { XCTAssertEqual(error.status, 403) }
  }
}

extension BrowserWorkbenchDraftsTests {
  func testPairedWritingHandoffOpensNativeCaretAndReturnsSavedPosition() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try projectFixture(at: root, project: root)
    let suite = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let session = store.makeBrowserWorkbenchSession(collectionDefaults: defaults)
    let draft = try XCTUnwrap(store.drafts.first)
    session.recordNativeHandoff(draftID: draft.id, body: draft.bodyMarkdown, caret: 3)
    let server = BrowserWorkbenchServer()
    try await server.start(remoteOrigin: nil) { path, payload in
      try await session.handle(
        path: path, payload: payload, publicationOwner: nil,
        savingDevice: BrowserWorkbenchRequestContext.current.savingDevice)
    }
    defer { server.stop() }
    func pairedPage() async throws -> WKWebView {
      let configuration = WKWebViewConfiguration()
      configuration.websiteDataStore = .nonPersistent()
      let page = WKWebView(
        frame: CGRect(x: 0, y: 0, width: 414, height: 850), configuration: configuration)
      page.load(URLRequest(url: try server.localPairingURL()))
      try await page.waitForWorkbench(
        "document.querySelector('#resume-writing:not([hidden]):enabled') != null")
      _ = try await page.evaluateJavaScript(
        "const el = id => document.getElementById(id); el('resume-writing').click()")
      try await page.waitForWorkbench(
        "workbenchBridge.getCurrentDraftId() === '\(draft.id.uuidString)' && !el('refresh').disabled"
      )
      return page
    }

    let first = try await pairedPage()
    try await first.waitForWorkbench(
      "el('body').selectionStart === 3 && el('body').value === 'Original'")
    _ = try await first.evaluateJavaScript(
      """
      el('body').value = '中文🍎 position';
      el('body').setSelectionRange(4, 4);
      el('body').dispatchEvent(new Event('input',{bubbles:true}));
      el('save').click();
      """)
    try await first.waitForWorkbench(
      "el('resume-writing').hidden && el('save').disabled && !el('refresh').disabled")
    let saved = try XCTUnwrap(session.writingHandoff())
    XCTAssertTrue(saved.fromBrowser)
    XCTAssertEqual(saved.caret, 4)
    let device = try await first.evaluateJavaScript("el('device-profile').textContent")
    XCTAssertEqual(saved.deviceID, device as? String)
    let second = try await pairedPage()
    try await second.waitForWorkbench(
      "el('body').selectionStart === 4 && el('body').value === '中文🍎 position'")
    _ = try await second.evaluateJavaScript(
      """
      el('body').value += ' unsaved';
      el('body').dispatchEvent(new Event('input',{bubbles:true}));
      """)
    try await second.waitForWorkbench("el('resume-writing').disabled")
  }
}
