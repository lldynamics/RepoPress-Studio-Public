import AppKit
import Foundation
import PublishingKnowledgeCore
import SwiftUI
import WebKit

struct RSSArticleWebView: NSViewRepresentable {
  @Environment(\.locale) private var locale
  let article: RSSArticle
  let feedTitle: String?
  let readingMinutes: Int
  let allowRemoteImages: Bool
  let highlights: [RSSArticleHighlight]
  let mediaAssets: [RSSMediaAsset]
  let mediaCacheDirectoryURL: URL?
  let fontSize: Double
  let lineSpacing: Double
  let paragraphSpacing: Double
  let fontFamily: ReaderFontFamily
  let textAlignment: ReaderTextAlignment
  let codeHighlightTheme: ReaderCodeHighlightTheme
  let theme: RSSReadingTheme
  let initialReadingProgress: Double
  let renderRevision: String
  let speechHighlight: RSSArticleSpeechHighlight?
  let findQuery: String
  let findStepDirection: Int
  let findStepTrigger: Int
  let scrollToHeadingIndex: Int?
  let scrollToHeadingTrigger: Int
  let scrollToHighlightID: UUID?
  let scrollToHighlightTrigger: Int
  let onSelectionChanged: (String) -> Void
  let onReadingProgress: (Double) -> Void
  let onNavigationError: (String) -> Void
  let onFindMatchChanged: (Int, Int) -> Void
  let onImageTapped: (RSSArticleTappedImage) -> Void

  init(
    article: RSSArticle,
    feedTitle: String? = nil,
    readingMinutes: Int = 1,
    allowRemoteImages: Bool,
    highlights: [RSSArticleHighlight],
    mediaAssets: [RSSMediaAsset] = [],
    mediaCacheDirectoryURL: URL? = nil,
    fontSize: Double = RSSReadingComfortConfiguration.defaultFontSize,
    lineSpacing: Double = RSSReadingComfortConfiguration.defaultLineSpacing,
    paragraphSpacing: Double = ReaderTypographyConfiguration.defaultParagraphSpacing,
    fontFamily: ReaderFontFamily = ReaderTypographyConfiguration.defaultFontFamily,
    textAlignment: ReaderTextAlignment = ReaderTypographyConfiguration.defaultTextAlignment,
    codeHighlightTheme: ReaderCodeHighlightTheme = ReaderTypographyConfiguration
      .defaultCodeHighlightTheme,
    theme: RSSReadingTheme = .system,
    initialReadingProgress: Double = 0,
    renderRevision: String,
    speechHighlight: RSSArticleSpeechHighlight? = nil,
    findQuery: String = "",
    findStepDirection: Int = 0,
    findStepTrigger: Int = 0,
    scrollToHeadingIndex: Int? = nil,
    scrollToHeadingTrigger: Int = 0,
    scrollToHighlightID: UUID? = nil,
    scrollToHighlightTrigger: Int = 0,
    onSelectionChanged: @escaping (String) -> Void,
    onReadingProgress: @escaping (Double) -> Void = { _ in },
    onNavigationError: @escaping (String) -> Void,
    onFindMatchChanged: @escaping (Int, Int) -> Void = { _, _ in },
    onImageTapped: @escaping (RSSArticleTappedImage) -> Void = { _ in }
  ) {
    self.article = article
    self.feedTitle = feedTitle
    self.readingMinutes = readingMinutes
    self.allowRemoteImages = allowRemoteImages
    self.highlights = highlights
    self.mediaAssets = mediaAssets
    self.mediaCacheDirectoryURL = mediaCacheDirectoryURL
    self.fontSize = fontSize
    self.lineSpacing = lineSpacing
    self.paragraphSpacing = paragraphSpacing
    self.fontFamily = fontFamily
    self.textAlignment = textAlignment
    self.codeHighlightTheme = codeHighlightTheme
    self.theme = theme
    self.initialReadingProgress = initialReadingProgress
    self.renderRevision = renderRevision
    self.speechHighlight = speechHighlight
    self.findQuery = findQuery
    self.findStepDirection = findStepDirection
    self.findStepTrigger = findStepTrigger
    self.scrollToHeadingIndex = scrollToHeadingIndex
    self.scrollToHeadingTrigger = scrollToHeadingTrigger
    self.scrollToHighlightID = scrollToHighlightID
    self.scrollToHighlightTrigger = scrollToHighlightTrigger
    self.onSelectionChanged = onSelectionChanged
    self.onReadingProgress = onReadingProgress
    self.onNavigationError = onNavigationError
    self.onFindMatchChanged = onFindMatchChanged
    self.onImageTapped = onImageTapped
  }

  @MainActor
  final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    var lastRenderToken: String?
    private var renderGeneration: UInt64 = 0
    private var renderTask: Task<Void, Never>?
    private var pendingNavigation: WKNavigation?
    private var activeRenderedHTMLURL: URL?
    private var activeReadAccessURL: URL?
    private var consecutiveProcessTerminationCount = 0
    private var callbacksEnabled = false
    var lastAppliedSpeechHighlight: RSSArticleSpeechHighlight?
    var lastAppliedReadingPreferencesToken: String?
    var lastAppliedFindQuery: String = ""
    var lastHandledFindStepTrigger = 0
    var lastHandledHeadingTrigger = 0
    var lastHandledHighlightScrollTrigger = 0
    var pendingHighlights: [RSSArticleHighlight] = []
    var pendingSpeechHighlight: RSSArticleSpeechHighlight?
    var pendingMediaCacheDirectoryURL: URL?
    var pendingFindQuery: String = ""
    var pendingReadingProgress = 0.0
    var pendingFontSize = RSSReadingComfortConfiguration.defaultFontSize
    var pendingLineSpacing = RSSReadingComfortConfiguration.defaultLineSpacing
    var pendingParagraphSpacing = ReaderTypographyConfiguration.defaultParagraphSpacing
    var pendingFontFamily = ReaderTypographyConfiguration.defaultFontFamily
    var pendingTextAlignment = ReaderTypographyConfiguration.defaultTextAlignment
    var pendingCodeHighlightTheme = ReaderTypographyConfiguration.defaultCodeHighlightTheme
    var pendingTheme = RSSReadingTheme.system
    var onSelectionChanged: (String) -> Void
    var onReadingProgress: (Double) -> Void
    var onNavigationError: (String) -> Void
    var onFindMatchChanged: (Int, Int) -> Void
    var onImageTapped: (RSSArticleTappedImage) -> Void

    init(
      onSelectionChanged: @escaping (String) -> Void,
      onReadingProgress: @escaping (Double) -> Void,
      onNavigationError: @escaping (String) -> Void,
      onFindMatchChanged: @escaping (Int, Int) -> Void,
      onImageTapped: @escaping (RSSArticleTappedImage) -> Void
    ) {
      self.onSelectionChanged = onSelectionChanged
      self.onReadingProgress = onReadingProgress
      self.onNavigationError = onNavigationError
      self.onFindMatchChanged = onFindMatchChanged
      self.onImageTapped = onImageTapped
      super.init()
    }
    deinit {
      renderTask?.cancel()
      guard let renderedURL = activeRenderedHTMLURL else { return }
      do {
        try FileManager.default.removeItem(at: renderedURL)
      } catch {}
    }

    func tearDown() {
      callbacksEnabled = false
      renderTask?.cancel()
      renderTask = nil
      pendingNavigation = nil
      activeReadAccessURL = nil
      consecutiveProcessTerminationCount = 0
      if let renderedURL = activeRenderedHTMLURL {
        activeRenderedHTMLURL = nil
        do {
          try FileManager.default.removeItem(at: renderedURL)
        } catch {}
      }
    }

    func updateCallbacks(
      onSelectionChanged: @escaping (String) -> Void,
      onReadingProgress: @escaping (Double) -> Void,
      onNavigationError: @escaping (String) -> Void,
      onFindMatchChanged: @escaping (Int, Int) -> Void,
      onImageTapped: @escaping (RSSArticleTappedImage) -> Void
    ) {
      self.onSelectionChanged = onSelectionChanged
      self.onReadingProgress = onReadingProgress
      self.onNavigationError = onNavigationError
      self.onFindMatchChanged = onFindMatchChanged
      self.onImageTapped = onImageTapped
    }

    func scheduleRender(
      article: RSSArticle,
      feedTitle: String?,
      readingMinutes: Int,
      allowRemoteImages: Bool,
      mediaAssets: [RSSMediaAsset],
      mediaCacheDirectoryURL: URL?,
      fontSize: Double,
      lineSpacing: Double,
      paragraphSpacing: Double,
      fontFamily: ReaderFontFamily,
      textAlignment: ReaderTextAlignment,
      codeHighlightTheme: ReaderCodeHighlightTheme,
      theme: RSSReadingTheme,
      initialReadingProgress: Double,
      locale: Locale,
      token: String,
      in webView: WKWebView
    ) {
      renderGeneration &+= 1
      let generation = renderGeneration
      renderTask?.cancel()
      callbacksEnabled = false
      pendingNavigation = nil
      consecutiveProcessTerminationCount = 0
      pendingMediaCacheDirectoryURL = mediaCacheDirectoryURL

      let detachedTask = Task.detached(priority: .userInitiated) {
        let html = RSSArticleHTMLRenderer.render(
          article: article,
          feedTitle: feedTitle,
          readingMinutes: readingMinutes,
          allowRemoteImages: allowRemoteImages,
          mediaAssets: mediaAssets,
          mediaCacheDirectoryURL: mediaCacheDirectoryURL,
          fontSize: fontSize,
          lineSpacing: lineSpacing,
          paragraphSpacing: paragraphSpacing,
          fontFamily: fontFamily,
          textAlignment: textAlignment,
          codeHighlightTheme: codeHighlightTheme,
          theme: theme,
          initialReadingProgress: initialReadingProgress,
          locale: locale
        )
        let staged = try RSSArticleWebViewRenderSupport.stageHTMLDocument(
          html,
          mediaCacheDirectoryURL: mediaCacheDirectoryURL
        )
        return (html, staged)
      }

      renderTask = Task { @MainActor [weak self, weak webView] in
        do {
          let (_, staged) = try await withTaskCancellationHandler(
            operation: { try await detachedTask.value },
            onCancel: { detachedTask.cancel() })
          guard !Task.isCancelled, let self, let webView,
            self.renderGeneration == generation, self.lastRenderToken == token
          else {
            try? FileManager.default.removeItem(at: staged.htmlURL)
            return
          }
          self.renderTask = nil
          if let previousURL = self.activeRenderedHTMLURL, previousURL != staged.htmlURL {
            try? FileManager.default.removeItem(at: previousURL)
          }
          self.activeRenderedHTMLURL = staged.htmlURL
          self.activeReadAccessURL = staged.readAccessURL
          self.pendingNavigation = webView.loadFileURL(
            staged.htmlURL, allowingReadAccessTo: staged.readAccessURL)
        } catch is CancellationError {
          return
        } catch {
          if !Task.isCancelled {
            self?.onNavigationError(error.localizedDescription)
          }
        }
      }
    }

    func userContentController(
      _ userContentController: WKUserContentController,
      didReceive message: WKScriptMessage
    ) {
      guard callbacksEnabled,
        message.frameInfo.isMainFrame,
        message.world == RSSArticleWebViewScripts.contentWorld,
        let activeRenderedHTMLURL,
        message.frameInfo.request.url?.standardizedFileURL
          == activeRenderedHTMLURL.standardizedFileURL
      else { return }
      if message.name == "rssSelection", let value = message.body as? String {
        onSelectionChanged(value.trimmingCharacters(in: .whitespacesAndNewlines))
      } else if message.name == "rssProgress", let value = message.body as? NSNumber {
        onReadingProgress(min(max(value.doubleValue, 0), 1))
      } else if message.name == "rssFind",
        let status = RSSArticleWebViewRenderSupport.parsedFindStatus(from: message.body)
      {
        onFindMatchChanged(status.total, status.current)
      } else if message.name == "rssImageTap",
        let tapped = RSSArticleWebViewRenderSupport.parsedTappedImage(
          from: message.body,
          mediaCacheDirectoryURL: pendingMediaCacheDirectoryURL
        )
      {
        onImageTapped(tapped)
      }
    }

    func webView(
      _ webView: WKWebView,
      decidePolicyFor navigationAction: WKNavigationAction,
      decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
      guard let destination = navigationAction.request.url else {
        decisionHandler(.cancel)
        return
      }
      if destination.scheme == "about"
        || RSSArticleWebViewRenderSupport.isPermittedNavigationFileURL(
          destination,
          navigationType: navigationAction.navigationType,
          activeHTMLURL: activeRenderedHTMLURL
        )
      {
        decisionHandler(.allow)
        return
      }
      guard navigationAction.navigationType == .linkActivated else {
        decisionHandler(.cancel)
        return
      }
      if destination.scheme?.lowercased() == "mailto" {
        if !NSWorkspace.shared.open(destination) {
          onNavigationError("无法打开邮件链接。")
        }
      } else {
        _ = ExternalURLOpener.open(destination, report: onNavigationError)
      }
      decisionHandler(.cancel)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
      guard let pendingNavigation, navigation === pendingNavigation else { return }
      callbacksEnabled = true
      consecutiveProcessTerminationCount = 0
      hideHorizontalScrollers(in: webView)
      applyReadingPreferences(to: webView)
      applyHighlights(to: webView)
      let progress = min(max(pendingReadingProgress, 0), 1)
      evaluateReaderJavaScript(
        in: webView,
        "window.rssApplyReadingProgress && window.rssApplyReadingProgress(\(progress));")
      applySpeechHighlight(to: webView)
      applyFindQuery(pendingFindQuery, to: webView, force: true)
    }

    func hideHorizontalScrollers(in webView: WKWebView, allowDeferredRetry: Bool = true) {
      RSSArticleWebViewRenderSupport.hideHorizontalScrollers(
        in: webView, allowDeferredRetry: allowDeferredRetry)
    }

    func webView(
      _ webView: WKWebView,
      didFailProvisionalNavigation navigation: WKNavigation!,
      withError error: Error
    ) {
      guard let pendingNavigation, navigation === pendingNavigation else { return }
      onNavigationError(error.localizedDescription)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
      callbacksEnabled = false
      pendingNavigation = nil
      lastAppliedReadingPreferencesToken = nil
      lastAppliedSpeechHighlight = nil
      lastAppliedFindQuery = ""
      if let renderedURL = activeRenderedHTMLURL,
        FileManager.default.fileExists(atPath: renderedURL.path),
        consecutiveProcessTerminationCount < 2
      {
        consecutiveProcessTerminationCount += 1
        let accessURL = activeReadAccessURL ?? renderedURL.deletingLastPathComponent()
        pendingNavigation = webView.loadFileURL(renderedURL, allowingReadAccessTo: accessURL)
      } else {
        onNavigationError(WKError(.webContentProcessTerminated).localizedDescription)
      }
    }

    func applyReadingPreferences(to webView: WKWebView) {
      guard callbacksEnabled else { return }
      let fontSize = ReaderTypographyConfiguration.normalizedFontSize(pendingFontSize)
      let lineSpacing = ReaderTypographyConfiguration.normalizedLineSpacing(pendingLineSpacing)
      let paragraphSpacing = ReaderTypographyConfiguration.normalizedParagraphSpacing(
        pendingParagraphSpacing
      )
      let token =
        "\(fontSize)|\(lineSpacing)|\(paragraphSpacing)|\(pendingFontFamily.rawValue)|\(pendingTextAlignment.rawValue)|\(pendingCodeHighlightTheme.rawValue)|\(pendingTheme.rawValue)"
      guard lastAppliedReadingPreferencesToken != token else { return }
      let script = """
        window.rssApplyReadingPreferences && window.rssApplyReadingPreferences(
          \(fontSize),
          \(lineSpacing),
          \(paragraphSpacing),
          \(json(pendingFontFamily.cssFontFamily)),
          \(json(pendingTextAlignment.cssTextAlign)),
          \(json(pendingCodeHighlightTheme.rawValue)),
          \(json(pendingTheme.rawValue)),
          \(json(pendingTheme.cssBackground)),
          \(json(pendingTheme.cssForeground)),
          \(json(pendingTheme.cssSecondaryForeground)),
          \(json(pendingTheme.cssLink)),
          \(json(pendingTheme.cssColorScheme))
        );
        """
      evaluateReaderJavaScript(in: webView, script)
      lastAppliedReadingPreferencesToken = token
    }

    func applyHighlights(to webView: WKWebView) {
      for highlight in pendingHighlights.sorted(by: Self.highlightRestoreOrder) {
        let text = json(highlight.text)
        let id = json(highlight.id.uuidString)
        let color = json(highlight.color.rawValue)
        evaluateReaderJavaScript(in: webView, "window.rssApplyHighlight(\(text), \(id), \(color));")
      }
    }

    func scrollToHighlight(id: UUID, to webView: WKWebView) {
      guard callbacksEnabled else { return }
      let match = pendingHighlights.first { $0.id == id }
      let idJSON = json(id.uuidString)
      let textJSON = json(match?.text ?? "")
      let colorJSON = json((match?.color ?? .amber).rawValue)
      evaluateReaderJavaScript(
        in: webView,
        "window.rssScrollToHighlight && window.rssScrollToHighlight(\(idJSON), \(textJSON), \(colorJSON));"
      )
    }

    func applySpeechHighlight(to webView: WKWebView) {
      let text = json(pendingSpeechHighlight?.text ?? "")
      evaluateReaderJavaScript(
        in: webView,
        "window.rssApplySpeechHighlight && window.rssApplySpeechHighlight(\(text));"
      )
      lastAppliedSpeechHighlight = pendingSpeechHighlight
    }

    func applyFindQuery(_ query: String, to webView: WKWebView, force: Bool = false) {
      guard callbacksEnabled else { return }
      let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
      guard force || lastAppliedFindQuery != trimmed else { return }
      lastAppliedFindQuery = trimmed
      if trimmed.isEmpty {
        evaluateReaderJavaScript(
          in: webView, "window.rssClearFindMatches && window.rssClearFindMatches();")
      } else {
        evaluateReaderJavaScript(
          in: webView, "window.rssFindInPage && window.rssFindInPage(\(json(trimmed)));")
      }
    }

    func stepFind(direction: Int, to webView: WKWebView) {
      guard callbacksEnabled, direction != 0 else { return }
      evaluateReaderJavaScript(
        in: webView, "window.rssStepFindMatch && window.rssStepFindMatch(\(direction));")
    }

    func scrollToHeading(index: Int, to webView: WKWebView) {
      guard callbacksEnabled else { return }
      evaluateReaderJavaScript(
        in: webView, "window.rssScrollToHeading && window.rssScrollToHeading(\(index));")
    }

    private func evaluateReaderJavaScript(in webView: WKWebView, _ script: String) {
      webView.evaluateJavaScript(script, in: nil, in: RSSArticleWebViewScripts.contentWorld)
    }

    private static func highlightRestoreOrder(
      _ lhs: RSSArticleHighlight,
      _ rhs: RSSArticleHighlight
    ) -> Bool {
      if lhs.createdAt != rhs.createdAt {
        return lhs.createdAt < rhs.createdAt
      }
      return lhs.id.uuidString < rhs.id.uuidString
    }

    private func json(_ value: String) -> String {
      guard
        let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed]),
        let string = String(data: data, encoding: .utf8)
      else { return "\"\"" }
      return string
    }
  }

  func makeCoordinator() -> Coordinator {
    Coordinator(
      onSelectionChanged: onSelectionChanged,
      onReadingProgress: onReadingProgress,
      onNavigationError: onNavigationError,
      onFindMatchChanged: onFindMatchChanged,
      onImageTapped: onImageTapped
    )
  }

  static func makeConfiguration(
    messageHandler: any WKScriptMessageHandler
  ) -> WKWebViewConfiguration {
    RSSArticleWebViewScripts.makeConfiguration(messageHandler: messageHandler)
  }

  func makeNSView(context: Context) -> WKWebView {
    let webView = WKWebView(
      frame: .zero, configuration: Self.makeConfiguration(messageHandler: context.coordinator))
    webView.navigationDelegate = context.coordinator
    webView.allowsMagnification = true
    context.coordinator.hideHorizontalScrollers(in: webView)
    webView.setValue(true, forKey: "drawsBackground")
    return webView
  }

  static func dismantleNSView(_ nsView: WKWebView, coordinator: Coordinator) {
    nsView.stopLoading()
    nsView.navigationDelegate = nil
    for channel in RSSArticleWebViewScripts.scriptMessageChannels {
      nsView.configuration.userContentController.removeScriptMessageHandler(
        forName: channel, contentWorld: RSSArticleWebViewScripts.contentWorld)
    }
    coordinator.tearDown()
  }

  func updateNSView(_ nsView: WKWebView, context: Context) {
    let highlightsToken = highlights.map {
      "\($0.id.uuidString):\($0.color.rawValue):\($0.updatedAt.timeIntervalSince1970)"
    }.joined(separator: ",")
    let mediaToken = mediaAssets.map(\.id).joined(separator: ",")
    context.coordinator.updateCallbacks(
      onSelectionChanged: onSelectionChanged,
      onReadingProgress: onReadingProgress,
      onNavigationError: onNavigationError,
      onFindMatchChanged: onFindMatchChanged,
      onImageTapped: onImageTapped
    )
    context.coordinator.pendingHighlights = highlights
    let speechHighlightChanged = context.coordinator.lastAppliedSpeechHighlight != speechHighlight
    context.coordinator.pendingSpeechHighlight = speechHighlight
    context.coordinator.pendingMediaCacheDirectoryURL = mediaCacheDirectoryURL
    context.coordinator.pendingFindQuery = findQuery
    context.coordinator.pendingReadingProgress = initialReadingProgress
    context.coordinator.pendingFontSize = fontSize
    context.coordinator.pendingLineSpacing = lineSpacing
    context.coordinator.pendingParagraphSpacing = paragraphSpacing
    context.coordinator.pendingFontFamily = fontFamily
    context.coordinator.pendingTextAlignment = textAlignment
    context.coordinator.pendingCodeHighlightTheme = codeHighlightTheme
    context.coordinator.pendingTheme = theme
    let token =
      "\(article.id)|\(renderRevision)|\(allowRemoteImages)|\(highlightsToken)|\(mediaToken)|\(locale.identifier)"
    guard context.coordinator.lastRenderToken != token else {
      context.coordinator.applyReadingPreferences(to: nsView)
      if speechHighlightChanged {
        context.coordinator.applySpeechHighlight(to: nsView)
      }
      context.coordinator.applyFindQuery(findQuery, to: nsView)
      if context.coordinator.lastHandledFindStepTrigger != findStepTrigger {
        context.coordinator.lastHandledFindStepTrigger = findStepTrigger
        context.coordinator.stepFind(direction: findStepDirection, to: nsView)
      }
      if context.coordinator.lastHandledHeadingTrigger != scrollToHeadingTrigger {
        context.coordinator.lastHandledHeadingTrigger = scrollToHeadingTrigger
        if let scrollToHeadingIndex {
          context.coordinator.scrollToHeading(index: scrollToHeadingIndex, to: nsView)
        }
      }
      if context.coordinator.lastHandledHighlightScrollTrigger != scrollToHighlightTrigger {
        context.coordinator.lastHandledHighlightScrollTrigger = scrollToHighlightTrigger
        if let scrollToHighlightID {
          context.coordinator.scrollToHighlight(id: scrollToHighlightID, to: nsView)
        }
      }
      return
    }
    context.coordinator.lastRenderToken = token
    context.coordinator.lastAppliedReadingPreferencesToken = nil
    context.coordinator.lastAppliedSpeechHighlight = nil
    context.coordinator.lastAppliedFindQuery = ""
    context.coordinator.scheduleRender(
      article: article,
      feedTitle: feedTitle,
      readingMinutes: readingMinutes,
      allowRemoteImages: allowRemoteImages,
      mediaAssets: mediaAssets,
      mediaCacheDirectoryURL: mediaCacheDirectoryURL,
      fontSize: fontSize,
      lineSpacing: lineSpacing,
      paragraphSpacing: paragraphSpacing,
      fontFamily: fontFamily,
      textAlignment: textAlignment,
      codeHighlightTheme: codeHighlightTheme,
      theme: theme,
      initialReadingProgress: initialReadingProgress,
      locale: locale,
      token: token,
      in: nsView
    )
  }
}
