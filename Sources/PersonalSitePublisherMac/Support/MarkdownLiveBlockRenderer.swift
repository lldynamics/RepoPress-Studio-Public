import AppKit
import PublishingMarkdownCore
import WebKit

/// Bundled, immutable code is read once on an actor away from viewport drawing.
actor MarkdownLiveBlockResources {
  static let shared = MarkdownLiveBlockResources()
  private var scripts: [String: String] = [:]
  private(set) var readCount = 0

  func script(named name: String) -> String? {
    if let script = scripts[name] { return script }
    guard let url = Self.resourceURL(forScriptNamed: name),
      let script = try? String(contentsOf: url, encoding: .utf8)
    else { return nil }
    readCount += 1
    scripts[name] = script
    return script
  }

  private static func resourceURL(forScriptNamed name: String) -> URL? {
    if let resourceRoot = Bundle.main.resourceURL {
      let packagedBundleURL = resourceRoot.appendingPathComponent(
        "PersonalSitePublisherMac_PersonalSitePublisherMac.bundle",
        isDirectory: true
      )
      if let packagedBundle = Bundle(url: packagedBundleURL),
        let url =
          packagedBundle.url(forResource: name, withExtension: "js", subdirectory: "BlockPreview")
          ?? packagedBundle.url(forResource: name, withExtension: "js")
      {
        return url
      }
      let directURL = resourceRoot.appendingPathComponent("BlockPreview/\(name).js")
      if FileManager.default.isReadableFile(atPath: directURL.path) {
        return directURL
      }
    }
    guard Bundle.main.bundleURL.pathExtension != "app" else {
      return nil
    }
    return Bundle.module.url(forResource: name, withExtension: "js", subdirectory: "BlockPreview")
      ?? Bundle.module.url(forResource: name, withExtension: "js")
  }
}

/// One offline WebView per session, reused only after a completed snapshot.
/// Cancellation/failure discards its JavaScript realm before another job starts.
/// Document source is passed as data, never interpolated into executable code.
@MainActor
final class MarkdownLiveBlockRenderer: NSObject, WKNavigationDelegate {
  private(set) var webView: WKWebView?
  private var pageReady = false
  private var loadedLibraries = Set<String>()
  private var pendingLibrary: (name: String, source: String)?
  private var activeJob: UUID?
  private var continuation: CheckedContinuation<NSImage?, Never>?
  private var deadline: Task<Void, Never>?
  private var pollTask: Task<Void, Never>?
  private var block: MarkdownLiveBlock?
  private var fontSize: CGFloat = 16
  private var dark = false
  private(set) var webViewCreationCount = 0
  private(set) var libraryInstallationCount = 0
  var hasWebView: Bool { webView != nil }

  static let contentSecurityPolicy =
    "default-src 'none'; script-src 'unsafe-inline'; "
    + "style-src 'unsafe-inline'; img-src 'none'; font-src 'none'; connect-src 'none'; "
    + "frame-src 'none'; object-src 'none'; base-uri 'none'; form-action 'none'"

  func render(_ block: MarkdownLiveBlock, width: CGFloat, fontSize: CGFloat, dark: Bool) async
    -> NSImage?
  {
    guard activeJob == nil, !Task.isCancelled, block.source.utf16.count <= 16_000,
      width.isFinite, fontSize.isFinite
    else { return nil }
    let job = UUID()
    activeJob = job
    self.block = block
    self.fontSize = fontSize
    self.dark = dark
    return await withTaskCancellationHandler {
      let name: String?
      switch block.kind {
      case .mermaid: name = "mermaid.min"
      case .math: name = "katex.min"
      case .table, .shortcode: name = nil
      }
      if let name, !loadedLibraries.contains(name) {
        let script = await MarkdownLiveBlockResources.shared.script(named: name)
        guard activeJob == job, !Task.isCancelled else {
          finish(nil, job: job)
          return nil
        }
        guard let script else {
          finish(nil, job: job)
          return nil
        }
        pendingLibrary = (name, script)
      }
      guard activeJob == job, !Task.isCancelled else {
        finish(nil, job: job)
        return nil
      }
      return await withCheckedContinuation { continuation in
        self.continuation = continuation
        deadline = Task { @MainActor [weak self] in
          do { try await Task.sleep(for: .seconds(6)) } catch { return }
          self?.finish(nil, job: job)
        }
        let view = preparedWebView(width: width)
        if pageReady {
          installLibraryAndRender(in: view, job: job)
        } else {
          view.loadHTMLString(Self.page, baseURL: nil)
        }
      }
    } onCancel: {
      Task { @MainActor [weak self] in self?.finish(nil, job: job) }
    }
  }

  func cancel() {
    if let activeJob { finish(nil, job: activeJob) }
  }

  func reset() {
    cancel()
    discardWebView()
  }

  private func preparedWebView(width: CGFloat) -> WKWebView {
    if let webView {
      webView.setFrameSize(NSSize(width: min(1200, max(200, width)), height: 900))
      return webView
    }
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
    let view = WKWebView(
      frame: NSRect(x: 0, y: 0, width: min(1200, max(200, width)), height: 900),
      configuration: configuration)
    view.navigationDelegate = self
    view.setValue(false, forKey: "drawsBackground")
    webView = view
    webViewCreationCount += 1
    return view
  }

  private static var page: String {
    """
    <!doctype html><html><head><meta charset="utf-8">
    <meta http-equiv="Content-Security-Policy" content="\(contentSecurityPolicy)">
    <style>
    *{box-sizing:border-box}html,body{margin:0;background:transparent}
    body{font-family:system-ui;padding:12px}#content{width:100%;overflow:hidden}
    table{border-collapse:collapse;width:100%;table-layout:fixed}
    th,td{border:1px solid #8888;padding:7px;overflow-wrap:anywhere}th{background:#8882}
    p{margin:4px 0}pre{white-space:pre-wrap;overflow-wrap:anywhere;font:inherit}
    svg{max-width:100%;height:auto}math{display:block;overflow-wrap:anywhere}
    .note{font-size:0.85em;opacity:.7;margin-bottom:8px}
    </style></head><body><div id="content"></div></body></html>
    """
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation?) {
    guard webView === self.webView, let job = activeJob else { return }
    pageReady = true
    installLibraryAndRender(in: webView, job: job)
  }

  private func installLibraryAndRender(in view: WKWebView, job: UUID) {
    guard activeJob == job else { return }
    guard let library = pendingLibrary else {
      renderContent(in: view, job: job)
      return
    }
    pendingLibrary = nil
    // Only app-bundled library code enters this API; source stays an argument
    // to callAsyncJavaScript below. The appended expression has no user input.
    view.evaluateJavaScript(library.source + "\n; void 0;") { [weak self] _, error in
      guard let self, self.activeJob == job, view === self.webView else { return }
      guard error == nil else {
        self.finish(nil, job: job)
        return
      }
      self.loadedLibraries.insert(library.name)
      self.libraryInstallationCount += 1
      self.renderContent(in: view, job: job)
    }
  }

  private func renderContent(in webView: WKWebView, job: UUID) {
    guard activeJob == job, let block else { return }
    let html = block.kind == .table ? MarkdownHTMLRenderingService.renderBody(block.source) : ""
    let note = String(localized: "短代码摘要；最终效果请查看站点预览。")
    webView.callAsyncJavaScript(
      """
      window.previewGeneration = job;
      window.previewStatus = 'pending';
      document.body.style.color = dark ? '#e5e5e5' : '#202020';
      document.body.style.fontSize = fontSize + 'px';
      const target = document.getElementById('content');
      target.replaceChildren();
      (async () => {
        try {
          if (kind === 'mermaid') {
            const engine = globalThis.mermaid || globalThis.__esbuild_esm_mermaid_nm?.mermaid?.default;
            if (!engine) throw new Error('missing renderer');
            engine.initialize({startOnLoad:false, securityLevel:'strict',
              theme:dark?'dark':'default', maxTextSize:16000, maxEdges:200,
              suppressErrorRendering:true, flowchart:{htmlLabels:false},
              secure:['secure','securityLevel','startOnLoad','maxTextSize','maxEdges','suppressErrorRendering','theme']});
            const result = await engine.render('previewDiagram', source);
            if (window.previewGeneration !== job) return;
            target.innerHTML = result.svg;
          } else if (kind === 'math') {
            target.innerHTML = katex.renderToString(source, {displayMode:true,
              output:'mathml', throwOnError:true, trust:false, maxExpand:500, maxSize:20});
          } else if (kind === 'table') {
            target.innerHTML = html;
          } else {
            const label = document.createElement('div'); label.className='note'; label.textContent=note;
            const code = document.createElement('pre'); code.textContent=source;
            target.replaceChildren(label,code);
          }
          if (window.previewGeneration === job) window.previewStatus = 'ready';
        } catch (_) {
          if (window.previewGeneration === job) window.previewStatus = 'failed';
        }
      })();
      return true;
      """,
      arguments: [
        "kind": block.kind.rawValue, "source": block.source, "html": html, "job": job.uuidString,
        "note": note, "fontSize": fontSize, "dark": dark,
      ],
      in: nil, in: .page
    ) { [weak self] result in
      guard let self, self.activeJob == job else { return }
      switch result {
      case .success: self.poll(job: job)
      case .failure: self.finish(nil, job: job)
      }
    }
  }

  private func poll(job: UUID) {
    guard let webView, activeJob == job else { return }
    webView.evaluateJavaScript(
      "({job:window.previewGeneration,status:window.previewStatus,height:document.getElementById('content').getBoundingClientRect().height+24,"
        + "width:document.getElementById('content').scrollWidth,available:document.getElementById('content').clientWidth})"
    ) { [weak self] result, error in
      guard let self, self.activeJob == job else { return }
      guard error == nil, let value = result as? [String: Any],
        value["job"] as? String == job.uuidString, let status = value["status"] as? String
      else {
        self.finish(nil, job: job)
        return
      }
      if status == "failed" {
        self.finish(nil, job: job)
        return
      }
      if status == "ready" {
        guard let height = value["height"] as? Double, height.isFinite, height > 0, height <= 900,
          let width = value["width"] as? Double, let available = value["available"] as? Double,
          width <= available + 1
        else {
          self.finish(nil, job: job)
          return
        }
        let snapshot = WKSnapshotConfiguration()
        snapshot.rect = NSRect(x: 0, y: 0, width: webView.bounds.width, height: ceil(height))
        webView.takeSnapshot(with: snapshot) { [weak self] image, _ in
          self?.finish(image, job: job)
        }
      } else {
        self.pollTask = Task { @MainActor [weak self] in
          do { try await Task.sleep(for: .milliseconds(40)) } catch { return }
          self?.poll(job: job)
        }
      }
    }
  }

  private func finish(_ image: NSImage?, job: UUID) {
    guard activeJob == job else { return }
    activeJob = nil
    let continuation = self.continuation
    self.continuation = nil
    deadline?.cancel()
    deadline = nil
    pollTask?.cancel()
    pollTask = nil
    block = nil
    pendingLibrary = nil
    if image == nil { discardWebView() }
    continuation?.resume(returning: image)
  }

  private func discardWebView() {
    webView?.stopLoading()
    webView?.navigationDelegate = nil
    webView = nil
    pageReady = false
    loadedLibraries.removeAll()
  }

  func webView(
    _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
    decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
  ) {
    decisionHandler(
      navigationAction.request.url?.absoluteString == "about:blank" ? .allow : .cancel)
  }

  func webView(_ webView: WKWebView, didFail navigation: WKNavigation?, withError error: Error) {
    guard webView === self.webView, let job = activeJob else { return }
    finish(nil, job: job)
  }
  func webView(
    _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation?,
    withError error: Error
  ) { self.webView(webView, didFail: navigation, withError: error) }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    guard webView === self.webView else { return }
    if let job = activeJob { finish(nil, job: job) } else { discardWebView() }
  }
}
