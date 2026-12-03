import AppKit
import PublishingDomainContracts
import PublishingPreviewCore
import WebKit

/// Deliver the actual theme's first screen as pixels. A paired editor never receives
/// credentials or a proxy into the local site server, even when the theme supplies HTML.
@MainActor
final class BrowserWorkbenchSnapshotRenderer: NSObject, WKNavigationDelegate {
  private var page: URL?
  private var continuation: CheckedContinuation<Void, Error>?
  private let failure = BrowserWorkbenchFailure(status: 503, message: "未能生成站点实景，请在 Mac 检查预览。")

  func render(_ url: URL) async throws -> Data {
    guard LocalSitePreviewPageReadinessService.isAllowedLoopbackURL(url), let host = url.host,
      let port = url.port
    else { throw failure }
    let origin = "http://" + host + ":" + String(port)
    let safeOrigin = NSRegularExpression.escapedPattern(for: origin)
    let rules: [[String: Any]] = [
      ["trigger": ["url-filter": ".*"], "action": ["type": "block"]],
      [
        "trigger": [
          "url-filter": "^" + safeOrigin + "/",
          "resource-type": ["document", "image", "style-sheet", "font"],
        ],
        "action": ["type": "ignore-previous-rules"],
      ],
    ]
    let json = try JSONSerialization.data(withJSONObject: rules)
    let encoded = String(decoding: json, as: UTF8.self)
    guard let ruleStore = WKContentRuleListStore.default() else { throw failure }
    let ruleset: WKContentRuleList = try await withCheckedThrowingContinuation { finish in
      ruleStore.compileContentRuleList(
        forIdentifier: "RepoPress.BrowserWorkbenchSnapshot", encodedContentRuleList: encoded
      ) { list, error in
        if let list {
          finish.resume(returning: list)
        } else {
          finish.resume(throwing: error ?? self.failure)
        }
      }
    }
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    configuration.defaultWebpagePreferences.allowsContentJavaScript = false
    configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
    configuration.userContentController.add(ruleset)
    let web = WKWebView(
      frame: CGRect(x: 0, y: 0, width: 1024, height: 1050), configuration: configuration)
    web.navigationDelegate = self
    page = url
    let timeout = Task {
      try await Task.sleep(for: .seconds(15))
      finish(.failure(failure))
      web.stopLoading()
    }
    defer {
      timeout.cancel()
      web.navigationDelegate = nil
      web.stopLoading()
    }
    try await withTaskCancellationHandler {
      try Task.checkCancellation()
      try await withCheckedThrowingContinuation { finish in
        continuation = finish
        web.load(
          URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12))
      }
    } onCancel: {
      Task { @MainActor in self.finish(.failure(CancellationError())) }
    }
    try Task.checkCancellation()
    web.layoutSubtreeIfNeeded()
    let config = WKSnapshotConfiguration()
    config.snapshotWidth = 1024
    let image = try await web.takeSnapshot(configuration: config)
    guard let raw = image.tiffRepresentation,
      let jpeg = NSBitmapImageRep(data: raw)?.representation(
        using: .jpeg, properties: [.compressionFactor: 0.8])
    else { throw failure }
    return jpeg
  }

  func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async
    -> WKNavigationActionPolicy
  {
    guard navigationAction.targetFrame?.isMainFrame == true,
      let target = navigationAction.request.url, let page,
      target == page || (target.absoluteString == page.absoluteString + "/")
    else { return .cancel }
    return .allow
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation?) { finish(.success(())) }
  func webView(_ webView: WKWebView, didFail navigation: WKNavigation?, withError error: Error) {
    finish(.failure(failure))
  }
  func webView(
    _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation?,
    withError error: Error
  ) { finish(.failure(failure)) }
  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { finish(.failure(failure)) }

  private func finish(_ result: Result<Void, Error>) {
    let waiter = continuation
    continuation = nil
    waiter?.resume(with: result)
  }
}
