import AppKit
import Foundation
import WebKit

enum RSSArticleWebViewRenderSupport {
  struct StagedHTMLDocument: Equatable {
    let htmlURL: URL
    let readAccessURL: URL
  }

  static func stageHTMLDocument(
    _ html: String,
    mediaCacheDirectoryURL: URL?,
    temporaryDirectory: URL = FileManager.default.temporaryDirectory,
    fileManager: FileManager = .default
  ) throws -> StagedHTMLDocument {
    let readAccessRoot: URL
    let stagingDirectory: URL
    if let mediaCacheDirectoryURL {
      readAccessRoot = mediaCacheDirectoryURL.standardizedFileURL
      stagingDirectory = readAccessRoot.appendingPathComponent(".rendered", isDirectory: true)
    } else {
      let tempRoot =
        temporaryDirectory
        .appendingPathComponent("RepoPressRSSRendered", isDirectory: true)
        .standardizedFileURL
      readAccessRoot = tempRoot
      stagingDirectory = tempRoot
    }

    try fileManager.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
    removeStaleFiles(in: stagingDirectory, fileManager: fileManager)

    let targetURL =
      stagingDirectory
      .appendingPathComponent("\(UUID().uuidString).html", isDirectory: false)
      .standardizedFileURL
    let data = Data(html.utf8)
    try data.write(to: targetURL, options: .atomic)
    return StagedHTMLDocument(htmlURL: targetURL, readAccessURL: readAccessRoot)
  }

  static func isPermittedNavigationFileURL(
    _ destination: URL,
    navigationType: WKNavigationType,
    activeHTMLURL: URL?
  ) -> Bool {
    guard navigationType != .linkActivated,
      let activeHTMLURL,
      destination.isFileURL,
      activeHTMLURL.isFileURL
    else {
      return false
    }
    return destination.standardizedFileURL == activeHTMLURL.standardizedFileURL
  }

  static func parsedTappedImage(
    from body: Any,
    mediaCacheDirectoryURL: URL?
  ) -> RSSArticleTappedImage? {
    guard let mediaCacheDirectoryURL,
      let payload = body as? [String: Any],
      let rawSrc = payload["src"] as? String,
      let url = URL(string: rawSrc),
      url.isFileURL
    else { return nil }
    let root = mediaCacheDirectoryURL.standardizedFileURL.resolvingSymlinksInPath()
    let candidate = url.standardizedFileURL.resolvingSymlinksInPath()
    guard candidate.path == root.path || candidate.path.hasPrefix(root.path + "/") else {
      return nil
    }
    let alt = (payload["alt"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    return RSSArticleTappedImage(src: url.absoluteString, alt: alt)
  }

  static func parsedFindStatus(from body: Any) -> (total: Int, current: Int)? {
    guard let payload = body as? [String: Any],
      let total = payload["total"] as? NSNumber,
      let current = payload["current"] as? NSNumber
    else {
      return nil
    }
    return (max(0, total.intValue), max(0, current.intValue))
  }

  @MainActor
  static func hideHorizontalScrollers(in webView: WKWebView, allowDeferredRetry: Bool = true) {
    for scrollView in descendantScrollViews(in: webView) {
      scrollView.hasHorizontalScroller = false
      scrollView.horizontalScrollElasticity = .none
    }
    guard allowDeferredRetry else { return }
    for delay in [0.0, 0.08, 0.25] {
      DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak webView] in
        guard let webView else { return }
        hideHorizontalScrollers(in: webView, allowDeferredRetry: false)
      }
    }
  }

  @MainActor
  private static func descendantScrollViews(in view: NSView) -> [NSScrollView] {
    var scrollViews: [NSScrollView] = []
    if let scrollView = view as? NSScrollView {
      scrollViews.append(scrollView)
    }
    for subview in view.subviews {
      scrollViews.append(contentsOf: descendantScrollViews(in: subview))
    }
    return scrollViews
  }

  private static func removeStaleFiles(in directory: URL, fileManager: FileManager) {
    let expirationCutoff = Date().addingTimeInterval(-3600)
    guard
      let urls = try? fileManager.contentsOfDirectory(
        at: directory,
        includingPropertiesForKeys: [.contentModificationDateKey],
        options: [.skipsHiddenFiles]
      )
    else { return }
    for url in urls where url.pathExtension.lowercased() == "html" {
      let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
      if let modifiedAt = values?.contentModificationDate, modifiedAt < expirationCutoff {
        try? fileManager.removeItem(at: url)
      }
    }
  }
}

@MainActor
final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
  weak var target: WKScriptMessageHandler?

  init(target: WKScriptMessageHandler) {
    self.target = target
  }

  func userContentController(
    _ userContentController: WKUserContentController,
    didReceive message: WKScriptMessage
  ) {
    target?.userContentController(userContentController, didReceive: message)
  }
}
