import AppKit
import PublishingAICore
import PublishingCoreSupport
import PublishingKnowledgeCore
import SwiftUI

struct RSSArticleReader: View {
  @WorkspaceModuleVisibilityStorage var moduleVisibility
  let articleHeader: RSSArticleHeader?
  let article: RSSArticle?
  let isLoading: Bool
  let loadError: String?
  let feedTitle: String?
  let feedIconURL: URL?
  let highlights: [RSSArticleHighlight]
  let hasRenderableBody: Bool
  let readingMinutes: Int
  @Binding var allowRemoteImages: Bool
  @Binding var selectedText: String
  @Binding var readingFontSize: Double
  @Binding var readingLineSpacing: Double
  @Binding var readingParagraphSpacing: Double
  @Binding var readingFontFamily: ReaderFontFamily
  @Binding var readingTextAlignment: ReaderTextAlignment
  @Binding var readingCodeHighlightTheme: ReaderCodeHighlightTheme
  @Binding var readingTheme: RSSReadingTheme
  let readingProgress: Double
  let onReadingProgress: (Double) -> Void
  let onBack: (() -> Void)?
  let onRetryLoad: () -> Void
  let onOpenOriginal: () -> Void
  let onToggleStarred: () -> Void
  let onToggleRead: () -> Void
  let onNavigationError: (String) -> Void
  let onBeginHighlight: () -> Void
  let onBeginNote: () -> Void
  let onEditTags: () -> Void
  let onDeleteHighlight: (UUID) -> Void
  let onSaveToKnowledge: (RSSArticle) -> Void
  let onAddExcerptNote: (RSSArticle) -> Void
  let onInsertReference: (RSSArticle) -> Void
  let onCreateInspirationDraft: (RSSArticle) -> Void
  let translation: RSSArticleTranslationResult?
  @Binding var translationBackend: RSSArticleTranslationBackend
  @Binding var translationTargetCode: String
  @Binding var translationCustomLanguage: String
  @Binding var automaticTranslation: Bool
  let isAppleTranslationAvailable: Bool
  let translationIsRunning: Bool
  let translationError: String?
  let dataSharingConsent: AIDataSharingConsentPresentation
  let onTranslate: (RSSArticleTranslationBackend) -> Void
  let onClearTranslation: () -> Void
  let onOpenAISettings: () -> Void
  let workflowIsBusy: Bool
  let isTruncatedCandidate: Bool
  let isShowingFullText: Bool
  let isFetchingFullText: Bool
  let fullTextError: RSSFullTextFailurePresentation?
  let isOutsideFilteredResults: Bool
  let onReturnToResults: () -> Void
  let automaticFullTextExtraction: Binding<Bool>?
  let onToggleFullText: () -> Void
  let onRefreshFullText: () -> Void
  var onOpenRSSNetworkSettings: () -> Void = {}
  var allowsPrivateNetworkAccess: Bool = false
  var mediaAssets: [RSSMediaAsset] = []
  var mediaCacheDirectoryURL: URL? = nil
  var aiSummary: RSSArticleAISummary? = nil
  var isGeneratingAISummary: Bool = false
  var aiSummaryError: String? = nil
  var findBarToggleTrigger: Int = 0
  var onGenerateAISummary: (RSSArticle) -> Void = { _ in }
  var onApplySuggestedTags: (RSSArticle, [String]) -> Void = { _, _ in }
  var onSaveCachedImageToKnowledge: ((RSSArticle, URL, String) async -> Void)? = nil
  var onUpdateHighlightColor: (UUID, RSSHighlightColor) -> Void = { _, _ in }
  var onOpenHighlightCompilation: (() -> Void)? = nil
  var onInsertPodcastTimestamp: (() -> Void)? = nil
  @Environment(\.aiChatWorkspaceCommandAction) private var aiChatWorkspaceCommandAction
  @State var showsTranslatedArticle = false
  @State var showsAnnotationSummary = false
  @State private var showsFindBar = false
  @State private var findQuery = ""
  @State private var findTotalMatches = 0
  @State private var findCurrentMatch = 0
  @State private var findStepDirection = 0
  @State private var findStepTrigger = 0
  @State private var scrollToHeadingIndex: Int?
  @State private var scrollToHeadingTrigger = 0
  @State var scrollToHighlightID: UUID?
  @State var scrollToHighlightTrigger = 0
  @State private var showsAISummaryCard = false
  @State private var lightboxImage: RSSArticleTappedImage?
  @StateObject private var speechController = RSSArticleSpeechController()

  var body: some View {
    Group {
      if let article {
        loadedArticleView(article)
      } else if let articleHeader {
        ScrollView {
          VStack(alignment: .leading, spacing: 18) {
            if let onBack {
              Button("返回文章列表", systemImage: "chevron.left", action: onBack)
                .buttonStyle(.borderless)
            }
            filteredResultExclusionBanner
            Text(articleHeader.title)
              .font(.workbenchPageTitle)
              .fixedSize(horizontal: false, vertical: true)
              .accessibilityIdentifier("rss-reader-detail")
            HStack(spacing: 8) {
              feedIcon
              Label(feedTitle ?? "RSS", systemImage: "dot.radiowaves.left.and.right")
              if let date = articleHeader.publishedAt {
                Label(date.formatted(date: .abbreviated, time: .shortened), systemImage: "calendar")
              }
            }
            .font(.workbenchBody)
            .foregroundStyle(.workbenchSecondary)
            readingProgressLabel
            Divider()
            if isLoading {
              ProgressView("正在读取本机正文…")
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
              Text(loadError ?? "暂时无法读取这篇文章的本机正文。")
                .foregroundStyle(WorkbenchTheme.risk)
              HStack(spacing: 8) {
                Button("重试读取", systemImage: "arrow.clockwise", action: onRetryLoad)
                  .workbenchProminentActionStyle()
                if articleHeader.link != nil {
                  Button("打开原文", systemImage: "safari", action: onOpenOriginal)
                    .buttonStyle(.bordered)
                }
              }
            }
          }
          .padding(WorkbenchSpacing.spacious)
          .frame(maxWidth: 900, alignment: .leading)
          .frame(maxWidth: .infinity, alignment: .center)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("RSS 文章正文正在读取")
      } else {
        RSSReaderEmptyState(
          title: "选择一篇文章",
          message: "从左侧文章列表选择内容，正文会在这里完整显示。",
          systemImage: "text.book.closed"
        )
        .accessibilityIdentifier("rss-reader-detail")
      }
    }
    .accessibilityElement(children: .contain)
    .onAppear {
      showsTranslatedArticle = translation != nil
    }
    .onChange(of: article?.id) { _, _ in
      showsTranslatedArticle = false
      showsAnnotationSummary = false
      showsFindBar = false
      findQuery = ""
      findTotalMatches = 0
      findCurrentMatch = 0
      showsAISummaryCard = false
      lightboxImage = nil
      selectedText = ""
      speechController.stop()
    }
    .onChange(of: findBarToggleTrigger) { _, _ in
      guard article != nil else { return }
      showsFindBar = true
    }
    .onChange(of: showsTranslatedArticle) { _, _ in
      speechController.stop()
    }
    .onChange(of: translation?.id) { _, newValue in
      showsTranslatedArticle = newValue != nil
      speechController.stop()
    }
    .onDisappear {
      speechController.stop()
    }
  }

  private func loadedArticleView(_ article: RSSArticle) -> some View {
    let displayedArticle = articleForDisplay(article)
    return ZStack {
      if !hasRenderableBody {
        VStack(alignment: .leading) {
          filteredResultExclusionBanner
          Text("这篇文章没有可显示的正文，建议打开原文阅读。")
            .foregroundStyle(.workbenchSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("rss-reader-detail")
          Spacer(minLength: 0)
        }
        .padding(WorkbenchSpacing.spacious)
        .frame(maxWidth: 900, maxHeight: .infinity, alignment: .topLeading)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
      } else {
        VStack(spacing: 0) {
          readerTopChrome(for: article, speechArticle: displayedArticle)

          RSSArticleWebView(
            article: displayedArticle,
            feedTitle: feedTitle,
            readingMinutes: readingMinutes,
            allowRemoteImages: allowRemoteImages,
            highlights: highlights,
            mediaAssets: mediaAssets,
            mediaCacheDirectoryURL: mediaCacheDirectoryURL,
            fontSize: readingFontSize,
            lineSpacing: readingLineSpacing,
            paragraphSpacing: readingParagraphSpacing,
            fontFamily: readingFontFamily,
            textAlignment: readingTextAlignment,
            codeHighlightTheme: readingCodeHighlightTheme,
            theme: readingTheme,
            initialReadingProgress: readingProgress,
            renderRevision: showsTranslatedArticle
              ? translation?.id ?? "translated"
              : "source-\(article.fetchedAt.timeIntervalSinceReferenceDate)",
            speechHighlight: speechController.currentArticleID == displayedArticle.id
              ? speechController.currentSpeechHighlight
              : nil,
            findQuery: showsFindBar ? findQuery : "",
            findStepDirection: findStepDirection,
            findStepTrigger: findStepTrigger,
            scrollToHeadingIndex: scrollToHeadingIndex,
            scrollToHeadingTrigger: scrollToHeadingTrigger,
            scrollToHighlightID: scrollToHighlightID,
            scrollToHighlightTrigger: scrollToHighlightTrigger,
            onSelectionChanged: { value in
              guard articleHeader?.id == article.id else { return }
              selectedText = value
            },
            onReadingProgress: onReadingProgress,
            onNavigationError: { message in
              guard articleHeader?.id == article.id else { return }
              selectedText = ""
              onNavigationError(message)
            },
            onFindMatchChanged: { total, current in
              findTotalMatches = total
              findCurrentMatch = current
            },
            onImageTapped: { tapped in
              lightboxImage = tapped
            }
          )
          .sheet(item: $lightboxImage) { tapped in
            RSSReaderEnhancementStrip.lightboxSheet(
              for: tapped,
              article: article,
              onSaveCachedImageToKnowledge: onSaveCachedImageToKnowledge
            )
          }
          .frame(minHeight: 240, maxHeight: .infinity)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
          .layoutPriority(1)
          .accessibilityIdentifier("rss-reader-detail")
          .overlay(alignment: .top) {
            if hasSelectedText {
              ReaderContextualSelectionBar(
                selectedText: selectedText,
                onExplain: { text in
                  let result = RSSArticleReaderExplainPolicy.execute(
                    selectedText: text, articleTitle: article.title,
                    commandAction: aiChatWorkspaceCommandAction
                  )
                  EditorAccessibilityAnnouncementCenter.announce(result.announcement)
                  return result.outcome
                },
                onTranslate: { _ in
                  onTranslate(translationBackend)
                  return .success(String(localized: "正在翻译…"))
                },
                onHighlight: { _ in
                  onBeginHighlight()
                  return .silent
                },
                onQuoteToDraft: { _ in
                  RSSArticleReaderExplainPolicy.quoteToDraft(workflowIsBusy: workflowIsBusy) {
                    onCreateInspirationDraft(article)
                  }
                },
                onSpeak: { _ in speechController.toggle(article: article) }
              )
              .padding(.top, WorkbenchSpacing.card)
              .zIndex(3)
            }
          }
          .accessibilityLabel("保留标题、列表、引用、代码块和链接的文章正文")
        }
      }
      if isStaleOrLoading(article) {
        readerLoadingOverlay(for: article)
          .zIndex(10)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("RSS 文章阅读区域")
  }

  private func readerTopChrome(
    for article: RSSArticle,
    speechArticle: RSSArticle
  ) -> some View {
    VStack(spacing: 4) {
      readingProgressBar
      readerToolbar(for: article, speechArticle: speechArticle)
      RSSReaderEnhancementStrip(
        article: speechArticle,
        feedTitle: feedTitle,
        headings: RSSHTMLHeadingImageSupport.extractHeadings(from: speechArticle),
        showsFindBar: $showsFindBar,
        findQuery: $findQuery,
        findTotalMatches: findTotalMatches,
        findCurrentMatch: findCurrentMatch,
        showsAISummaryCard: $showsAISummaryCard,
        aiSummary: aiSummary,
        isGeneratingAISummary: isGeneratingAISummary,
        aiSummaryError: aiSummaryError,
        onSelectHeading: {
          scrollToHeadingIndex = $0.id
          scrollToHeadingTrigger &+= 1
        },
        onStepFind: {
          findStepDirection = $0
          findStepTrigger &+= 1
        },
        onCloseFind: {
          showsFindBar = false
          findQuery = ""
          findTotalMatches = 0
          findCurrentMatch = 0
        },
        onGenerateAISummary: { onGenerateAISummary(article) },
        onApplySuggestedTags: { tags in onApplySuggestedTags(article, tags) },
        onInsertPodcastTimestamp: onInsertPodcastTimestamp,
        allowsPrivateNetworkAccess: allowsPrivateNetworkAccess,
        mediaCacheDirectoryURL: mediaCacheDirectoryURL,
        enforcesManagedLocalDirectory: true
      )
      filteredResultExclusionBanner
      fullTextStatusBanner(for: article)
      translationStatusView
    }
    .background(.thinMaterial)
    .frame(maxWidth: 900)
    .frame(maxWidth: .infinity)
    .padding(.horizontal, WorkbenchSpacing.control)
    .padding(.top, WorkbenchSpacing.icon)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("rss-reader-top-chrome")
  }

  @ViewBuilder
  private var filteredResultExclusionBanner: some View {
    if isOutsideFilteredResults {
      HStack(spacing: 8) {
        Label("当前文章不在筛选结果中", systemImage: "line.3.horizontal.decrease.circle")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
        Spacer(minLength: 8)
        Button("返回结果", action: onReturnToResults)
          .buttonStyle(.bordered)
          .controlSize(.small)
          .accessibilityIdentifier("rss-outside-results-return")
      }
      .padding(.horizontal, WorkbenchSpacing.control)
      .padding(.vertical, WorkbenchSpacing.tight)
      .background(
        WorkbenchTheme.info.opacity(0.08),
        in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
      )
      .frame(maxWidth: .infinity, alignment: .leading)
      .accessibilityElement(children: .contain)
      .accessibilityLabel("当前文章不在筛选结果中")
    }
  }

  private func isStaleOrLoading(_ article: RSSArticle) -> Bool {
    isLoading || loadError != nil || articleHeader?.id != article.id
  }

  @ViewBuilder
  private func readerLoadingOverlay(for article: RSSArticle) -> some View {
    let showsLoading = loadError == nil && (isLoading || articleHeader?.id != article.id)
    ZStack {
      Color(nsColor: .windowBackgroundColor)
        .ignoresSafeArea()
      VStack(alignment: .leading, spacing: 12) {
        if showsLoading {
          ProgressView()
            .controlSize(.small)
          Text("正在读取本机正文…")
            .font(.workbenchHeadline)
        } else {
          Label("无法读取这篇文章的本机正文。", systemImage: "exclamationmark.triangle")
            .font(.workbenchHeadline)
            .foregroundStyle(WorkbenchTheme.risk)
          if let loadError, !loadError.isEmpty {
            Text(loadError)
              .font(.workbenchBody)
              .foregroundStyle(.workbenchSecondary)
              .textSelection(.enabled)
          }
          HStack(spacing: 8) {
            Button("重试读取", systemImage: "arrow.clockwise", action: onRetryLoad)
              .workbenchProminentActionStyle()
            if articleHeader?.link != nil {
              Button("打开原文", systemImage: "safari", action: onOpenOriginal)
                .buttonStyle(.bordered)
            }
          }
        }
      }
      .padding(WorkbenchSpacing.spacious)
      .frame(maxWidth: 560, alignment: .leading)
    }
    .contentShape(Rectangle())
    .allowsHitTesting(true)
    .accessibilityElement(children: .contain)
    .accessibilityLabel(showsLoading ? "正在读取当前 RSS 文章正文" : "RSS 文章正文读取失败")
  }

  private var readingProgressBar: some View {
    GeometryReader { geometry in
      ZStack(alignment: .leading) {
        Capsule()
          .fill(Color.primary.opacity(0.12))
        LinearGradient(
          colors: [WorkbenchTheme.progress.opacity(0.85), WorkbenchTheme.progress],
          startPoint: .leading,
          endPoint: .trailing
        )
        .clipShape(Capsule())
        .frame(width: geometry.size.width * normalizedReadingProgress)
        .shadow(color: WorkbenchTheme.progress.opacity(0.4), radius: 2, x: 0, y: 1)
      }
    }
    .frame(height: 3)
    .allowsHitTesting(false)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("阅读进度")
    .accessibilityValue("已读 \(readingProgressPercentage)%")
    .accessibilityIdentifier("rss-reading-progress-bar")
  }

  private func articleForDisplay(_ article: RSSArticle) -> RSSArticle {
    guard showsTranslatedArticle, let translation else { return article }
    return translation.applying(to: article)
  }

  private var readingProgressLabel: some View {
    Text("已读 \(readingProgressPercentage)%")
      .font(.workbenchMetadata.weight(.medium))
      .foregroundStyle(WorkbenchTheme.progress)
      .help("阅读进度：已读 \(readingProgressPercentage)%")
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("阅读进度")
      .accessibilityValue("已读 \(readingProgressPercentage)%")
  }

  private var normalizedReadingProgress: Double {
    min(max(readingProgress, 0), 1)
  }

  private var readingProgressPercentage: Int {
    Int((normalizedReadingProgress * 100).rounded())
  }

  @ViewBuilder
  private func fullTextStatusBanner(for article: RSSArticle) -> some View {
    if isFetchingFullText {
      HStack(spacing: 6) {
        ProgressView().controlSize(.small)
        Text(String(localized: "正在从原站提取全文…"))
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      }
      .padding(.horizontal, WorkbenchSpacing.control)
      .padding(.vertical, WorkbenchSpacing.tight)
      .frame(maxWidth: .infinity, alignment: .leading)
    } else if let error = fullTextError {
      RSSFullTextFailureBanner(
        failure: error,
        onRetry: onToggleFullText,
        onOpenOriginal: article.link == nil ? nil : onOpenOriginal,
        onOpenNetworkSettings: onOpenRSSNetworkSettings
      )
    } else if isTruncatedCandidate && !isShowingFullText {
      HStack(spacing: 8) {
        Label(String(localized: "当前为截断摘要，可提取原站全文阅读"), systemImage: "doc.text.magnifyingglass")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
        Spacer()
        Button {
          onToggleFullText()
        } label: {
          Label(String(localized: "提取全文"), systemImage: "sparkles")
            .font(.workbenchMetadata.weight(.medium))
        }
        .workbenchProminentActionStyle()
        .controlSize(.small)
      }
      .padding(.horizontal, WorkbenchSpacing.control)
      .padding(.vertical, WorkbenchSpacing.tight)
      .background(
        WorkbenchTheme.info.opacity(0.08),
        in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
      )
      .frame(maxWidth: .infinity, alignment: .leading)
    } else if isShowingFullText {
      HStack(spacing: 6) {
        Image(systemName: "checkmark.seal.fill")
          .foregroundStyle(WorkbenchTheme.progress)
        Text(String(localized: "已加载原站全文"))
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
        Spacer()
        Button(String(localized: "重新提取"), action: onRefreshFullText)
          .buttonStyle(.borderless)
          .font(.workbenchMetadata)
        Button(String(localized: "恢复原始摘要"), action: onToggleFullText)
          .buttonStyle(.borderless)
          .font(.workbenchMetadata)
      }
      .padding(.horizontal, WorkbenchSpacing.control)
      .padding(.vertical, WorkbenchSpacing.tight)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  @ViewBuilder
  private var translationStatusView: some View {
    if translationIsRunning || translationError != nil || translation != nil {
      VStack(alignment: .leading, spacing: 5) {
        if translationIsRunning {
          HStack(spacing: 7) {
            ProgressView()
              .controlSize(.small)
            Text("正在翻译标题和正文…")
          }
          .font(.workbenchMetadata)
          .accessibilityElement(children: .combine)
          .accessibilityLabel("正在翻译当前 RSS 文章的标题和正文")
        }
        if let translationError {
          Label(translationError, systemImage: "exclamationmark.triangle")
            .font(.workbenchMetadata)
            .foregroundStyle(WorkbenchTheme.risk)
            .lineLimit(3)
            .help(translationError)
            .textSelection(.enabled)
        }
        if let translation {
          HStack(alignment: .firstTextBaseline, spacing: 6) {
            Label(
              "已生成 \(localizedTranslationTargetName(translation.target)) 译文 · \(translation.providerName)",
              systemImage: showsTranslatedArticle ? "character.book.closed" : "doc.plaintext"
            )
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
            if translation.wasInputTruncated {
              Text("（源文过长，已按安全上限截取）")
                .font(.workbenchMetadata)
                .foregroundStyle(.workbenchSecondary)
            }
          }
          .lineLimit(2)
        }
      }
      .accessibilityElement(children: .contain)
      .accessibilityLabel("RSS 翻译状态")
    }
  }

  private func localizedTranslationTargetName(
    _ target: RSSArticleTranslationTarget
  ) -> String {
    switch target.languageCode {
    case RSSArticleTranslationTarget.simplifiedChinese.languageCode:
      return String(localized: "简体中文")
    case RSSArticleTranslationTarget.traditionalChinese.languageCode:
      return String(localized: "繁体中文")
    case RSSArticleTranslationTarget.english.languageCode:
      return String(localized: "English")
    case RSSArticleTranslationTarget.japanese.languageCode:
      return String(localized: "日语")
    case RSSArticleTranslationTarget.korean.languageCode:
      return String(localized: "韩语")
    case RSSArticleTranslationTarget.spanish.languageCode:
      return String(localized: "西班牙语")
    case RSSArticleTranslationTarget.french.languageCode:
      return String(localized: "法语")
    case RSSArticleTranslationTarget.german.languageCode:
      return String(localized: "德语")
    default:
      let prefix = "custom:"
      guard target.languageCode.hasPrefix(prefix) else { return target.languageCode }
      return String(target.languageCode.dropFirst(prefix.count))
    }
  }

  @ViewBuilder
  private var feedIcon: some View {
    if let feedIconURL {
      AsyncImage(url: feedIconURL) { phase in
        if let image = phase.image {
          image.resizable().scaledToFill()
        } else {
          Image(systemName: "dot.radiowaves.left.and.right")
        }
      }
      .frame(width: 20, height: 20)
      .clipShape(RoundedRectangle(cornerRadius: WorkbenchCornerRadius.badge))
      .accessibilityLabel("来源图标")
    }
  }

  @ViewBuilder
  func readerToolbar(
    for article: RSSArticle,
    speechArticle: RSSArticle
  ) -> some View {
    ViewThatFits(in: .horizontal) {
      readerToolbarExpandedContent(for: article, speechArticle: speechArticle)
      readerToolbarMediumContent(for: article, speechArticle: speechArticle)
      readerToolbarCompactContent(for: article, speechArticle: speechArticle)
      HStack(spacing: 6) {
        readerBackButton
        readerOverflowMenu(for: article, speechArticle: speechArticle)
        readerToolbarBusyIndicator
      }
    }
    .padding(.horizontal, WorkbenchSpacing.control)
    .padding(.vertical, WorkbenchSpacing.tight)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card))
    .overlay {
      RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
        .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .controlSize(.small)
    .popover(isPresented: $showsAnnotationSummary, arrowEdge: .bottom) {
      annotationSummary(for: article)
    }
  }

  @ViewBuilder
  private func readerToolbarExpandedContent(
    for article: RSSArticle,
    speechArticle: RSSArticle
  ) -> some View {
    HStack(alignment: .center, spacing: 6) {
      readerBackButton
      starredButton(for: article)
        .labelStyle(.iconOnly)
      readButton(for: article)
        .labelStyle(.iconOnly)
      if article.link != nil {
        fullTextButton(for: article)
      }
      Divider().frame(height: 14)
      translationControls
      readerReadingMenu(for: article, speechArticle: speechArticle)
      workflowIntegrationMenu(for: article)
      if article.link != nil {
        originalArticleButton(for: article)
      }
      readerOverflowMenu(for: article, speechArticle: speechArticle)
        .labelStyle(.iconOnly)
      readerToolbarBusyIndicator
    }
    .fixedSize(horizontal: true, vertical: false)
  }

  @ViewBuilder
  private func readerToolbarMediumContent(
    for article: RSSArticle,
    speechArticle: RSSArticle
  ) -> some View {
    HStack(alignment: .center, spacing: 6) {
      readerBackButton
      starredButton(for: article)
        .labelStyle(.iconOnly)
      readButton(for: article)
        .labelStyle(.iconOnly)
      if article.link != nil {
        fullTextButton(for: article)
      }
      translationControls
      readerReadingMenu(for: article, speechArticle: speechArticle)
      if article.link != nil {
        originalArticleButton(for: article)
          .labelStyle(.iconOnly)
      }
      readerOverflowMenu(for: article, speechArticle: speechArticle)
        .labelStyle(.iconOnly)
      readerToolbarBusyIndicator
    }
    .fixedSize(horizontal: true, vertical: false)
  }

  private func readerReadingMenu(
    for article: RSSArticle,
    speechArticle: RSSArticle
  ) -> some View {
    Menu {
      speechToggleButton(for: speechArticle)
      speechRateMenu
      Divider()
      readingComfortControls
      Toggle("加载远程图片", isOn: $allowRemoteImages)
      Divider()
      annotationSummaryButton(for: article)
      annotationActionItems
    } label: {
      Label("阅读", systemImage: "text.book.closed")
    }
    .menuStyle(.button)
    .accessibilityLabel("阅读设置与标注")
    .accessibilityIdentifier("rss-reader-reading-menu")
  }

  @ViewBuilder
  private func readerToolbarCompactContent(
    for article: RSSArticle,
    speechArticle: RSSArticle
  ) -> some View {
    HStack(alignment: .center, spacing: 6) {
      readerBackButton
      starredButton(for: article)
        .labelStyle(.iconOnly)
      readButton(for: article)
        .labelStyle(.iconOnly)
      if article.link != nil {
        fullTextButton(for: article)
          .labelStyle(.iconOnly)
      }
      if article.link != nil {
        originalArticleButton(for: article)
          .labelStyle(.iconOnly)
      }
      readerOverflowMenu(for: article, speechArticle: speechArticle)
        .labelStyle(.iconOnly)
      readerToolbarBusyIndicator
    }
  }

  @ViewBuilder
  private func fullTextButton(for article: RSSArticle) -> some View {
    if isShowingFullText {
      Button {
        onToggleFullText()
      } label: {
        Label(
          String(localized: "恢复摘要"),
          systemImage: "doc.plaintext"
        )
      }
      .workbenchProminentActionStyle()
      .disabled(isFetchingFullText)
      .help(String(localized: "恢复 RSS 原始摘要"))
      .accessibilityLabel("恢复 RSS 原始摘要")
      .accessibilityIdentifier("rss-reader-full-text-toggle")
    } else {
      Button {
        onToggleFullText()
      } label: {
        Label(
          String(localized: "提取全文"),
          systemImage: "sparkles"
        )
      }
      .buttonStyle(.bordered)
      .disabled(isFetchingFullText)
      .help(String(localized: "从原网站提取完整正文"))
      .accessibilityLabel("从原网站提取完整正文")
      .accessibilityIdentifier("rss-reader-full-text-toggle")
    }
  }

  @ViewBuilder
  private var readerBackButton: some View {
    if let onBack {
      Button("返回文章列表", systemImage: "chevron.left", action: onBack)
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .help("返回 RSS 文章列表")
        .accessibilityLabel("返回 RSS 文章列表")
    }
  }

  @ViewBuilder
  private var readerToolbarBusyIndicator: some View {
    if workflowIsBusy {
      ProgressView()
        .controlSize(.small)
        .accessibilityLabel("正在处理阅读内容")
    }
  }

  private func speechToggleButton(for article: RSSArticle) -> some View {
    let isCurrentArticle = speechController.currentArticleID == article.id
    let isActive = isCurrentArticle && speechController.isSpeaking
    let title: LocalizedStringKey
    let systemImage: String
    if !isActive {
      title = "听文章"
      systemImage = "speaker.wave.2"
    } else if speechController.isPaused {
      title = "继续朗读"
      systemImage = "play.fill"
    } else {
      title = "暂停朗读"
      systemImage = "pause.fill"
    }

    return Button {
      speechController.toggle(article: article)
    } label: {
      Label(title, systemImage: systemImage)
    }
    .buttonStyle(.bordered)
    .help(isActive ? (speechController.isPaused ? "继续朗读" : "暂停朗读") : "朗读正文")
    .accessibilityLabel(title)
    .accessibilityIdentifier("rss-reader-speech-toggle")
  }

  private var speechRateMenu: some View {
    Menu {
      Picker(
        "朗读速度",
        selection: Binding(
          get: { speechController.rateMultiplier },
          set: { speechController.setRateMultiplier($0) }
        )
      ) {
        ForEach(RSSArticleSpeechController.supportedRateMultipliers, id: \.self) { rate in
          Text("\(rate, specifier: "%.2f")x").tag(rate)
        }
      }
      if speechController.isSpeaking {
        Divider()
        Button("停止朗读", systemImage: "stop.fill", action: speechController.stop)
      }
    } label: {
      Label(
        "\(speechController.rateMultiplier, specifier: "%.2f")x",
        systemImage: "gauge.with.dots.needle.67percent"
      )
    }
    .menuStyle(.borderlessButton)
    .help("调整朗读速度，支持 1.0x 到 2.0x")
    .accessibilityLabel("朗读速度")
    .accessibilityValue("\(speechController.rateMultiplier, specifier: "%.2f")倍速")
    .accessibilityIdentifier("rss-reader-speech-rate")
  }

  private var translationControls: some View {
    RSSArticleTranslationControls(
      translation: translation,
      translationBackend: $translationBackend,
      targetCode: $translationTargetCode,
      customLanguage: $translationCustomLanguage,
      automaticTranslation: $automaticTranslation,
      isAppleTranslationAvailable: isAppleTranslationAvailable,
      isTranslating: translationIsRunning,
      isShowingTranslation: showsTranslatedArticle,
      onTranslate: onTranslate,
      onToggleDisplay: { showsTranslatedArticle.toggle() },
      onClear: onClearTranslation,
      dataSharingConsent: dataSharingConsent,
      onOpenAISettings: onOpenAISettings
    )
  }

  private func starredButton(for article: RSSArticle) -> some View {
    Button(action: onToggleStarred) {
      Label(
        article.isStarred ? "移出稍后阅读" : "加入稍后阅读",
        systemImage: article.isStarred ? "star.fill" : "star"
      )
    }
    .buttonStyle(.bordered)
    .accessibilityLabel(article.isStarred ? "将文章移出稍后阅读" : "将文章加入稍后阅读")
    .accessibilityIdentifier("rss-reader-star")
  }

  private func readButton(for article: RSSArticle) -> some View {
    Button(action: onToggleRead) {
      Label(
        article.isRead ? "标为未读" : "标为已读",
        systemImage: article.isRead ? "circle" : "checkmark.circle"
      )
    }
    .buttonStyle(.bordered)
    .accessibilityLabel(article.isRead ? "将文章标为未读" : "将文章标为已读")
    .accessibilityIdentifier("rss-reader-read-toggle")
  }

  private var readingComfortControls: some View {
    ReaderTypographyMenu(
      fontSize: $readingFontSize,
      lineSpacing: $readingLineSpacing,
      paragraphSpacing: $readingParagraphSpacing,
      fontFamily: $readingFontFamily,
      textAlignment: $readingTextAlignment,
      codeHighlightTheme: $readingCodeHighlightTheme,
      readingTheme: $readingTheme,
      accessibilityIdentifier: "rss-reader-comfort"
    )
  }

  private func annotationSummaryButton(for article: RSSArticle) -> some View {
    Button("查看标注", systemImage: "list.bullet.rectangle") {
      showsAnnotationSummary = true
    }
    .buttonStyle(.bordered)
    .help("查看当前文章的标签、高亮与批注")
    .accessibilityLabel("查看当前文章的标签、高亮与批注")
    .accessibilityIdentifier("rss-reader-annotation-summary")
  }

  @ViewBuilder
  private var annotationActionItems: some View {
    Button("高亮", systemImage: "highlighter", action: onBeginHighlight)
      .disabled(!hasSelectedText)
    Button("添加批注", systemImage: "note.text.badge.plus", action: onBeginNote)
      .disabled(!hasSelectedText)
    Divider()
    Button("编辑标签", systemImage: "tag", action: onEditTags)
  }

  private var hasSelectedText: Bool {
    !selectedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  private func readerOverflowMenu(
    for article: RSSArticle,
    speechArticle: RSSArticle
  ) -> some View {
    Menu {
      Button(
        article.isStarred ? "移出稍后阅读" : "加入稍后阅读",
        systemImage: article.isStarred ? "star.slash" : "star",
        action: onToggleStarred
      )
      Button(
        article.isRead ? "标为未读" : "标为已读",
        systemImage: article.isRead ? "circle" : "checkmark.circle",
        action: onToggleRead
      )
      if article.link != nil {
        Divider()
        Button(
          isShowingFullText ? String(localized: "恢复原始摘要") : String(localized: "提取原站全文"),
          systemImage: isShowingFullText ? "doc.plaintext" : "sparkles",
          action: onToggleFullText
        )
        .disabled(isFetchingFullText)
        if isShowingFullText {
          Button(
            String(localized: "重新提取原站全文"),
            systemImage: "arrow.clockwise",
            action: onRefreshFullText
          )
          .disabled(isFetchingFullText)
        }
        if let automaticFullTextExtraction {
          Toggle(String(localized: "打开截断文章时自动提取全文"), isOn: automaticFullTextExtraction)
        }
        Button("在系统浏览器中打开原文", systemImage: "safari", action: onOpenOriginal)
      }

      Divider()
      readerReadingMenu(for: article, speechArticle: speechArticle)
      translationControls
      workflowIntegrationMenu(for: article)
    } label: {
      Label("更多阅读操作", systemImage: "ellipsis.circle")
    }
    .menuStyle(.button)
    .accessibilityLabel("更多阅读操作")
    .accessibilityIdentifier("rss-reader-more-actions")
  }
}
