import AppKit
import Darwin
import PublishingCoreSupport
import PublishingDomainContracts
import PublishingMarkdownCore
import SwiftUI
import WebKit

@MainActor
final class MarkdownSplitPreviewController: NSObject, ObservableObject, WKNavigationDelegate {
  static let scrollMessageHandlerName = "repopressSplitPreviewScroll"
  static let lineJumpMessageHandlerName = "repopressSplitPreviewJump"
  static let copyCodeMessageHandlerName = "repopressSplitPreviewCopy"
  private static let contentRuleListIdentifier =
    "com.jinfang.PersonalSitePublisherMac.split-preview-isolation.v2"
  private static let contentRuleListJSON = #"""
    [
      {"trigger":{"url-filter":"^https?://","url-filter-is-case-sensitive":false},"action":{"type":"block"}},
      {"trigger":{"url-filter":"^file://","url-filter-is-case-sensitive":false},"action":{"type":"block"}},
      {"trigger":{"url-filter":"^wss?://","url-filter-is-case-sensitive":false},"action":{"type":"block"}}
    ]
    """#

  var onPreviewScroll: ((MarkdownScrollSyncPosition) -> Void)?
  var onJumpToSourceLine: ((Int) -> Void)?

  private(set) weak var webView: WKWebView?
  private var isShellLoaded = false
  private var loadedLibraries = Set<String>()
  private var renderTask: Task<Void, Never>?
  private var latestInputs: RenderInputs?
  private var pendingScrollUpdate: MarkdownScrollSyncUpdate?
  private var renderGeneration: UInt64 = 0
  private var documentGeneration: UInt64 = 0
  private var attachmentCache = MarkdownSplitPreviewAttachmentResolver.Cache()
  private var pageCopyNonce: String?
  private struct AppliedPreview {
    let version: UInt64
    let theme: MarkdownSplitPreviewTheme
    let snapshot: MarkdownSplitPreviewSnapshot
  }
  private var applied: AppliedPreview?
  private var consecutiveProcessTerminationCount = 0

  struct RenderInputs: Equatable, Sendable {
    let draftID: UUID
    let title: String
    let bodyMarkdown: String
    let theme: MarkdownSplitPreviewTheme
    let attachments: [DraftAttachment]
  }

  struct RenderOutput: Sendable {
    let snapshot: MarkdownSplitPreviewSnapshot
    let attachmentCache: MarkdownSplitPreviewAttachmentResolver.Cache
    var document: MarkdownSplitPreviewDocument { snapshot.document }
  }

  nonisolated static func debounceDelay(utf16Length: Int) -> Int {
    switch utf16Length {
    case ..<8_000: 70
    case ..<24_000: 110
    case ..<60_000: 180
    case ..<100_000: 220
    default: 250
    }
  }

  private func resetPage() {
    renderGeneration &+= 1
    renderTask?.cancel()
    renderTask = nil
    isShellLoaded = false
    loadedLibraries.removeAll()
    pageCopyNonce = nil
    applied = nil
  }

  func attach(_ webView: WKWebView) {
    guard self.webView !== webView else { return }
    resetPage()
    self.webView = webView
    consecutiveProcessTerminationCount = 0
    webView.navigationDelegate = self
    let theme = latestInputs?.theme ?? MarkdownSplitPreviewTheme()
    webView.loadHTMLString(
      MarkdownSplitPreviewDocumentService.shellHTML(theme: theme), baseURL: nil)
  }

  func detach(_ webView: WKWebView) {
    guard self.webView === webView else { return }
    resetPage()
    self.webView = nil
    pendingScrollUpdate = nil
    consecutiveProcessTerminationCount = 0
    attachmentCache = .init()
  }

  func scheduleRender(
    draftID: UUID,
    title: String,
    bodyMarkdown: String,
    theme: MarkdownSplitPreviewTheme,
    attachments: [DraftAttachment],
    debounceMilliseconds: Int? = nil
  ) {
    let next = RenderInputs(
      draftID: draftID,
      title: title,
      bodyMarkdown: bodyMarkdown,
      theme: theme,
      attachments: attachments
    )
    let isImmediateSwitch = latestInputs?.draftID != draftID
    guard latestInputs != next else { return }
    if isImmediateSwitch {
      documentGeneration &+= 1
      applied = nil
      attachmentCache = .init()
      if latestInputs != nil { pendingScrollUpdate = nil }
    }
    let delay =
      isImmediateSwitch
      ? 0
      : (debounceMilliseconds ?? Self.debounceDelay(utf16Length: bodyMarkdown.utf16.count))
    latestInputs = next
    consecutiveProcessTerminationCount = 0
    renderGeneration &+= 1
    let generation = renderGeneration
    renderTask?.cancel()
    guard isShellLoaded else { return }
    renderTask = Task { @MainActor [weak self] in
      if delay > 0 {
        do {
          try await Task.sleep(for: .milliseconds(delay))
        } catch {
          return
        }
      }
      guard !Task.isCancelled, let self, self.renderGeneration == generation else { return }
      await self.performRender(next, generation: generation)
    }
  }

  func applyEditorScroll(_ update: MarkdownScrollSyncUpdate) {
    guard update.source != .preview else { return }
    pendingScrollUpdate = update
    guard isShellLoaded, let applied, let webView else { return }
    // Follow immediately in the current DOM and replay the most recent scroll
    // once, if edits are still waiting for a newer line map.
    if applied.version == renderGeneration { pendingScrollUpdate = nil }
    webView.callAsyncJavaScript(
      Self.applyScrollScript,
      arguments: [
        "progress": update.progress,
        "sourceLine": update.sourceLine ?? 0,
      ],
      in: nil,
      in: .page
    ) { _ in }
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation?) {
    guard webView === self.webView else { return }
    resetPage()
    isShellLoaded = true
    consecutiveProcessTerminationCount = 0
    let nonce = UUID().uuidString
    pageCopyNonce = nonce
    webView.callAsyncJavaScript(
      Self.bridgeBootstrapScript,
      arguments: ["copyNonce": nonce],
      in: nil,
      in: .page
    ) { _ in }
    if let latestInputs {
      let generation = renderGeneration
      renderTask?.cancel()
      renderTask = Task { @MainActor [weak self] in
        guard let self else { return }
        await self.performRender(latestInputs, generation: generation)
      }
    }
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    guard webView === self.webView else { return }
    resetPage()
    guard consecutiveProcessTerminationCount < 3 else { return }
    consecutiveProcessTerminationCount += 1
    let theme = latestInputs?.theme ?? MarkdownSplitPreviewTheme()
    webView.loadHTMLString(
      MarkdownSplitPreviewDocumentService.shellHTML(theme: theme), baseURL: nil)
  }

  func webView(
    _ webView: WKWebView,
    decidePolicyFor navigationAction: WKNavigationAction,
    decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
  ) {
    if navigationAction.navigationType == .other,
      navigationAction.request.url?.absoluteString == "about:blank"
    {
      decisionHandler(.allow)
      return
    }
    decisionHandler(.cancel)
  }

  func handleScriptMessage(name: String, body: Any) {
    guard let payload = body as? [String: Any] else { return }
    if let version = payload["version"] as? String {
      guard let applied, String(applied.version) == version else { return }
    }
    switch name {
    case Self.scrollMessageHandlerName:
      guard let progress = Self.doubleValue(from: payload["progress"]) else { return }
      let line = Self.intValue(from: payload["sourceLine"]).flatMap { $0 > 0 ? $0 : nil }
      pendingScrollUpdate = nil
      onPreviewScroll?(MarkdownScrollSyncPosition(sourceLine: line, progress: progress))
    case Self.lineJumpMessageHandlerName:
      if let line = Self.intValue(from: payload["sourceLine"]), line > 0 {
        onJumpToSourceLine?(line)
      }
    case Self.copyCodeMessageHandlerName:
      guard let expectedNonce = pageCopyNonce,
        !expectedNonce.isEmpty,
        let receivedNonce = payload["nonce"] as? String,
        receivedNonce == expectedNonce,
        let code = payload["code"] as? String
      else { return }
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(code, forType: .string)
    default:
      break
    }
  }

  private static func doubleValue(from raw: Any?) -> Double? {
    if let value = raw as? Double { return value }
    if let value = raw as? Int { return Double(value) }
    if let number = raw as? NSNumber { return number.doubleValue }
    return nil
  }

  private static func intValue(from raw: Any?) -> Int? {
    if let value = raw as? Int { return value }
    if let value = raw as? Double, value.isFinite { return Int(exactly: value.rounded()) }
    if let number = raw as? NSNumber { return Int(exactly: number.doubleValue.rounded()) }
    return nil
  }

  static func installContentRuleListIfAvailable(on controller: WKUserContentController) {
    WKContentRuleListStore.default()?.compileContentRuleList(
      forIdentifier: contentRuleListIdentifier,
      encodedContentRuleList: contentRuleListJSON
    ) { ruleList, _ in
      guard let ruleList else { return }
      Task { @MainActor in
        controller.add(ruleList)
      }
    }
  }

  private func performRender(_ inputs: RenderInputs, generation: UInt64) async {
    guard isShellLoaded, let webView, let nonce = pageCopyNonce else { return }
    let document = documentGeneration
    let previous = applied
    func isCurrent() -> Bool {
      !Task.isCancelled && self.renderGeneration == generation
        && self.webView === webView && self.pageCopyNonce == nonce
    }
    guard
      let output = await Self.renderDocument(
        inputs, attachmentCache: attachmentCache, previous: previous?.snapshot
      ), isCurrent()
    else { return }

    let snapshot = output.snapshot
    if snapshot.blocks.contains(where: { !$0.mathItems.isEmpty }) {
      await ensureBundledLibraryLoaded(named: "katex.min", in: webView, generation: generation)
    }
    guard isCurrent() else { return }
    if snapshot.blocks.contains(where: { !$0.mermaidItems.isEmpty }) {
      await ensureBundledLibraryLoaded(named: "mermaid.min", in: webView, generation: generation)
    }
    guard isCurrent() else { return }

    var accepted = await Self.applySnapshot(
      snapshot, theme: inputs.theme, in: webView, generation: generation, base: previous?.version,
      themeChanged: previous?.theme != inputs.theme)
    if !accepted, previous != nil, isCurrent() {
      // Never apply a delta to a different revision, even after an undo.
      accepted = await Self.applySnapshot(
        snapshot, theme: inputs.theme, in: webView, generation: generation, base: nil)
    }
    guard accepted else {
      if isCurrent() { applied = nil }
      return
    }
    // A new keystroke can cancel the task after WebKit applied the patch.
    // Record the actual DOM base for that next edit, never for a new document.
    guard self.webView === webView, pageCopyNonce == nonce, documentGeneration == document,
      generation > (applied?.version ?? 0)
    else { return }
    attachmentCache = output.attachmentCache
    applied = AppliedPreview(version: generation, theme: inputs.theme, snapshot: snapshot)
    if isCurrent(), let pendingScrollUpdate { applyEditorScroll(pendingScrollUpdate) }
  }

  private func ensureBundledLibraryLoaded(
    named name: String,
    in webView: WKWebView,
    generation: UInt64
  ) async {
    guard !loadedLibraries.contains(name) else { return }
    guard let script = await MarkdownLiveBlockResources.shared.script(named: name) else { return }
    guard !Task.isCancelled, renderGeneration == generation, self.webView === webView else {
      return
    }
    let nonce = pageCopyNonce
    let didLoad: Bool = await withCheckedContinuation { continuation in
      webView.evaluateJavaScript(script + "\n; true;") { _, error in
        continuation.resume(returning: error == nil)
      }
    }
    if didLoad, self.webView === webView, nonce == pageCopyNonce {
      loadedLibraries.insert(name)
    }
  }

  // File I/O, base64 encoding and Markdown parsing must not occupy the UI executor.
  nonisolated static func renderDocument(
    _ inputs: RenderInputs,
    attachmentCache: MarkdownSplitPreviewAttachmentResolver.Cache = .init(),
    previous: MarkdownSplitPreviewSnapshot? = nil
  ) async -> RenderOutput? {
    guard !Task.isCancelled else { return nil }
    let worker = Task.detached(priority: .userInitiated) { () -> RenderOutput? in
      guard !Task.isCancelled else { return nil }
      var resolver = MarkdownSplitPreviewAttachmentResolver(
        attachments: inputs.attachments, previousCache: attachmentCache)
      let snapshot = MarkdownSplitPreviewDocumentService.renderSnapshot(
        title: inputs.title,
        markdown: inputs.bodyMarkdown,
        resolveAttachmentDataURL: inputs.attachments.isEmpty ? nil : { resolver.dataURL(for: $0) },
        copyCodeLabel: String(localized: "复制代码"),
        copiedCodeLabel: String(localized: "已复制"),
        previous: previous, isCancelled: { Task.isCancelled }
      )
      guard !Task.isCancelled else { return nil }
      return RenderOutput(snapshot: snapshot, attachmentCache: resolver.cache)
    }
    return await withTaskCancellationHandler {
      await worker.value
    } onCancel: {
      worker.cancel()
    }
  }
}

struct MarkdownSplitPreviewAttachmentResolver {
  private static let maximumFileBytes = 4 * 1_024 * 1_024
  private static let maximumFiles = 24
  static let encodedByteLimit = 16 * 1_024 * 1_024

  fileprivate struct FileVersion: Hashable, Sendable {
    let path: String
    let byteCount: Int
    let device: dev_t
    let inode: ino_t
    let modificationSeconds: Int
    let modificationNanoseconds: Int
    let changeSeconds: Int
    let changeNanoseconds: Int

    init?(path: String) {
      var info = stat()
      guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
        info.st_size > 0, info.st_size <= MarkdownSplitPreviewAttachmentResolver.maximumFileBytes
      else { return nil }
      self.path = path
      byteCount = Int(info.st_size)
      device = info.st_dev
      inode = info.st_ino
      modificationSeconds = info.st_mtimespec.tv_sec
      modificationNanoseconds = info.st_mtimespec.tv_nsec
      changeSeconds = info.st_ctimespec.tv_sec
      changeNanoseconds = info.st_ctimespec.tv_nsec
    }
  }

  struct Cache: Sendable {
    fileprivate var dataURLs: [FileVersion: String] = [:]
  }

  private let filePaths: [String: String]
  private let previousCache: Cache
  private let readData: (URL, Int) throws -> Data
  private var remainingEncodedBytes: Int
  private(set) var cache = Cache()

  init(
    attachments: [DraftAttachment],
    previousCache: Cache = .init(),
    encodedByteLimit: Int = Self.encodedByteLimit,
    readData: @escaping (URL, Int) throws -> Data = BoundedFileReader.data(at:maximumByteCount:)
  ) {
    self.previousCache = previousCache
    self.readData = readData
    remainingEncodedBytes = encodedByteLimit
    let paths = attachments.flatMap { attachment -> [(String, String)] in
      guard let path = attachment.sourceFilePath?.trimmingCharacters(in: .whitespacesAndNewlines),
        path.hasPrefix("/")
      else { return [] }
      let declaredPaths = [attachment.relativePublishPath, attachment.repositoryPath]
      let references =
        declaredPaths.allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        ? [attachment.originalFilename] : declaredPaths
      return references.map { ($0, path) }
    }
    filePaths = MarkdownSplitPreviewDocumentService.localAttachmentMap(paths)
  }

  mutating func dataURL(for reference: String) -> String? {
    guard !Task.isCancelled, remainingEncodedBytes > 0, let path = filePaths[reference],
      let version = FileVersion(path: path)
    else { return nil }
    let inCurrentRender = cache.dataURLs[version]
    guard inCurrentRender != nil || cache.dataURLs.count < Self.maximumFiles else { return nil }
    let url = URL(fileURLWithPath: path)
    let header = "data:\(Self.mimeType(forExtension: url.pathExtension.lowercased()));base64,"
    let encodedBytes = header.utf8.count + ((version.byteCount + 2) / 3) * 4
    guard encodedBytes <= remainingEncodedBytes else { return nil }
    let dataURL: String
    if let cached = inCurrentRender ?? previousCache.dataURLs[version] {
      dataURL = cached
    } else {
      do {
        let data = try readData(url, version.byteCount)
        guard data.count == version.byteCount, FileVersion(path: path) == version
        else { return nil }
        dataURL = header + data.base64EncodedString()
      } catch {
        return nil
      }
    }
    remainingEncodedBytes -= encodedBytes
    cache.dataURLs[version] = dataURL
    return dataURL
  }

  private static func mimeType(forExtension ext: String) -> String {
    switch ext {
    case "png": return "image/png"
    case "jpg", "jpeg": return "image/jpeg"
    case "gif": return "image/gif"
    case "svg": return "image/svg+xml"
    case "avif": return "image/avif"
    default: return "image/webp"
    }
  }
}

extension MarkdownSplitPreviewController {
  fileprivate static let bridgeBootstrapScript = """
    if (window.__repopressSplitBridgeInstalled) return;
    window.__repopressSplitBridgeInstalled = true;
    const __repopressCopyNonce = typeof copyNonce === 'string' ? copyNonce : '';
    window.__repopressSuppressUntil = 0;
    let rafPending = false;
    window.addEventListener('scroll', () => {
      if ( performance.now() < window.__repopressSuppressUntil || rafPending ) return;
      rafPending = true;
      requestAnimationFrame(() => {
        rafPending = false;
        if (performance.now() < window.__repopressSuppressUntil) return;
        const doc = document.documentElement;
        const maxScroll = Math.max(0, doc.scrollHeight - window.innerHeight);
        const progress = maxScroll > 0 ? Math.min(1, Math.max(0, window.scrollY / maxScroll)) : 0;
        const sourceLine = window.__repopressTopLine();
        window.webkit?.messageHandlers?.repopressSplitPreviewScroll?.postMessage({
          progress, sourceLine, version: window.__repopressPreviewVersion
        });
      });
    }, { passive: true });
    document.addEventListener('click', (event) => {
      const btn = event.target?.closest?.('.preview-code-copy');
      if (!btn) return;
      const card = btn.closest('.preview-code-card');
      const codeEl = card?.querySelector('pre code');
      const code = codeEl?.textContent ?? '';
      window.webkit?.messageHandlers?.repopressSplitPreviewCopy?.postMessage({
        code,
        nonce: __repopressCopyNonce, version: window.__repopressPreviewVersion
      });
      const copiedLabel = btn.getAttribute('data-copied-label') || 'Copied';
      const copyLabel = btn.getAttribute('data-copy-label') || 'Copy';
      btn.textContent = copiedLabel;
      setTimeout(() => { if (btn.isConnected) btn.textContent = copyLabel; }, 1400);
    });
    document.addEventListener('dblclick', (event) => {
      const block = event.target?.closest?.('[data-source-line]');
      if (!block) return;
      const line = parseInt(block.getAttribute('data-source-line') || '0', 10);
      if (Number.isFinite(line) && line > 0) {
        window.webkit?.messageHandlers?.repopressSplitPreviewJump?.postMessage({
          sourceLine: line, version: window.__repopressPreviewVersion
        });
      }
    });
    """ + "\n" + blockBridgeScript

  fileprivate static let applyScrollScript = """
    const doc = document.documentElement;
    const maxScroll = Math.max(0, doc.scrollHeight - window.innerHeight);
    let targetY = Math.min(maxScroll, Math.max(0, progress * maxScroll));
    if (sourceLine > 0 && progress > 0.002 && progress < 0.998) {
      const y = window.__repopressSourceY(sourceLine);
      if (Number.isFinite(y)) targetY = Math.min(maxScroll, Math.max(0, y - 16));
    }
    window.__repopressSuppressUntil = performance.now() + 140;
    window.scrollTo({ top: targetY, behavior: 'instant' });
    return true;
    """
}
