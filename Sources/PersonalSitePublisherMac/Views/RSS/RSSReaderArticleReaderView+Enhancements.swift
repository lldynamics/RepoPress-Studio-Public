import PublishingKnowledgeCore
import SwiftUI

struct RSSOnDeviceAISummaryAction: Sendable {
  let run: @MainActor @Sendable (RSSArticle) -> Void
}

private struct RSSOnDeviceAISummaryActionKey: EnvironmentKey {
  static let defaultValue: RSSOnDeviceAISummaryAction? = nil
}

extension EnvironmentValues {
  var rssOnDeviceAISummaryAction: RSSOnDeviceAISummaryAction? {
    get { self[RSSOnDeviceAISummaryActionKey.self] }
    set { self[RSSOnDeviceAISummaryActionKey.self] = newValue }
  }
}

struct RSSReaderEnhancementStrip: View {
  @Environment(\.rssOnDeviceAISummaryAction) private var onGenerateOnDeviceAISummary
  let article: RSSArticle
  var feedTitle: String? = nil
  let headings: [RSSArticleHeading]
  @Binding var showsFindBar: Bool
  @Binding var findQuery: String
  let findTotalMatches: Int
  let findCurrentMatch: Int
  @Binding var showsAISummaryCard: Bool
  let aiSummary: RSSArticleAISummary?
  let isGeneratingAISummary: Bool
  let aiSummaryError: String?
  let onSelectHeading: (RSSArticleHeading) -> Void
  let onStepFind: (Int) -> Void
  let onCloseFind: () -> Void
  let onGenerateAISummary: () -> Void
  let onApplySuggestedTags: ([String]) -> Void
  var onInsertPodcastTimestamp: (() -> Void)? = nil
  var allowsPrivateNetworkAccess: Bool = false
  var mediaCacheDirectoryURL: URL? = nil
  var enforcesManagedLocalDirectory: Bool = false
  private var shouldShowAISummaryCard: Bool {
    showsAISummaryCard || isGeneratingAISummary || aiSummaryError != nil
  }

  var body: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
      HStack(spacing: WorkbenchSpacing.control) {
        if !headings.isEmpty {
          RSSArticleTOCBar(headings: headings, onSelectHeading: onSelectHeading)
        }
        Button {
          if showsFindBar {
            onCloseFind()
          } else {
            showsFindBar = true
          }
        } label: {
          Label(
            showsFindBar ? "收起查找" : "页内查找",
            systemImage: "magnifyingglass"
          )
          .font(.workbenchMetadata)
        }
        .buttonStyle(.bordered)
        .help("在当前文章内查找文本 (⌘F)")
        .accessibilityIdentifier("rss-reader-toggle-find")

        Button {
          if aiSummary == nil && !isGeneratingAISummary {
            showsAISummaryCard = true
            onGenerateAISummary()
          } else {
            showsAISummaryCard.toggle()
          }
        } label: {
          Label(
            shouldShowAISummaryCard ? "收起 AI 摘要" : "AI 摘要",
            systemImage: "sparkles"
          )
          .font(.workbenchMetadata)
        }
        .buttonStyle(.bordered)
        .disabled(isGeneratingAISummary)
        .help("生成或查看这篇文章的 AI 论点与要点摘要")
        .accessibilityIdentifier("rss-reader-toggle-ai-summary")

        if let onGenerateOnDeviceAISummary {
          Button {
            showsAISummaryCard = true
            onGenerateOnDeviceAISummary.run(article)
          } label: {
            Label("本机摘要", systemImage: "apple.intelligence")
              .font(.workbenchMetadata)
          }
          .buttonStyle(.bordered)
          .disabled(isGeneratingAISummary)
          .help("使用 Apple 本机基础模型离线生成文章摘要（零 API 费用）")
          .accessibilityIdentifier("rss-reader-on-device-ai-summary")
        }

        Spacer(minLength: 0)
      }

      if showsFindBar {
        RSSArticleFindBar(
          query: $findQuery,
          totalMatches: findTotalMatches,
          currentMatchIndex: findCurrentMatch,
          onPrevious: { onStepFind(-1) },
          onNext: { onStepFind(1) },
          onClose: onCloseFind
        )
      }

      RSSReaderPodcastObserver(
        article: article,
        feedTitle: feedTitle,
        allowsPrivateNetworkAccess: allowsPrivateNetworkAccess,
        mediaCacheDirectoryURL: mediaCacheDirectoryURL,
        enforcesManagedLocalDirectory: enforcesManagedLocalDirectory,
        onInsertPodcastTimestamp: onInsertPodcastTimestamp
      )

      if shouldShowAISummaryCard {
        RSSAISummaryCardView(
          summary: aiSummary,
          isGenerating: isGeneratingAISummary,
          errorMessage: aiSummaryError,
          onGenerate: onGenerateAISummary,
          onGenerateOnDevice: onGenerateOnDeviceAISummary.map { action in
            { action.run(article) }
          },
          onApplySuggestedTags: onApplySuggestedTags
        )
      }
    }
    .padding(.top, WorkbenchSpacing.tight)
  }

  @ViewBuilder
  static func lightboxSheet(
    for tapped: RSSArticleTappedImage,
    article: RSSArticle,
    onSaveCachedImageToKnowledge: ((RSSArticle, URL, String) async -> Void)?
  ) -> some View {
    RSSArticleImageLightboxSheet(
      image: tapped,
      articleTitle: article.title,
      onSaveToKnowledge: onSaveCachedImageToKnowledge.map { saveAction in
        { url, alt in
          await saveAction(article, url, alt)
        }
      }
    )
  }
}

extension RSSArticleReader {
  func workflowIntegrationMenu(for article: RSSArticle) -> some View {
    Menu {
      if moduleVisibility.libraryEnabled {
        Section("保存到资料库") {
          workflowSaveActionItems(for: article)
        }
      }
      Section("用于写作") {
        workflowWritingActionItems(for: article)
      }
    } label: {
      Label("导出/联动", systemImage: "arrow.up.forward.square")
    }
    .menuStyle(.button)
    .disabled(workflowIsBusy)
    .help("将当前文章保存到资料库，或联动到写作")
    .accessibilityLabel("导出与联动")
    .accessibilityHint("保存文章、摘录笔记、插入写作引用或新建灵感草稿")
    .accessibilityIdentifier("rss-reader-workflow-menu")
  }

  @ViewBuilder
  func workflowSaveActionItems(for article: RSSArticle) -> some View {
    if moduleVisibility.libraryEnabled {
      workflowActionButton(
        "保存文章摘要",
        systemImage: "doc.text",
        article: article,
        action: onSaveToKnowledge
      )
      workflowActionButton(
        "摘录并添加笔记",
        systemImage: "note.text.badge.plus",
        article: article,
        action: onAddExcerptNote
      )
    }
  }

  @ViewBuilder
  func workflowWritingActionItems(for article: RSSArticle) -> some View {
    workflowActionButton(
      "插入当前文章",
      systemImage: "arrow.down.doc",
      article: article,
      action: onInsertReference
    )
    workflowActionButton(
      "新建灵感草稿",
      systemImage: "square.and.pencil",
      article: article,
      action: onCreateInspirationDraft
    )
    if let onOpenHighlightCompilation {
      Divider()
      Button("多篇高亮批注汇总成稿…", systemImage: "highlighter") {
        onOpenHighlightCompilation()
      }
      .disabled(workflowIsBusy)
    }
  }

  func workflowActionButton(
    _ title: LocalizedStringKey,
    systemImage: String,
    article: RSSArticle,
    action: @escaping (RSSArticle) -> Void
  ) -> some View {
    Button(title, systemImage: systemImage) { action(article) }
      .disabled(workflowIsBusy)
      .accessibilityLabel(title)
  }

  @ViewBuilder
  func originalArticleButton(for article: RSSArticle) -> some View {
    if let link = article.link {
      Button("打开原文", systemImage: "safari", action: onOpenOriginal)
        .buttonStyle(.bordered)
        .accessibilityLabel("在浏览器中打开原文")
        .help(link.absoluteString)
    }
  }

  func annotationSummary(for article: RSSArticle) -> some View {
    RSSReaderAnnotationSummaryPopover(
      article: article,
      highlights: highlights,
      onEditTags: onEditTags,
      onDeleteHighlight: onDeleteHighlight,
      onClose: { showsAnnotationSummary = false },
      onSelectHighlight: { highlight in
        showsTranslatedArticle = false
        scrollToHighlightID = highlight.id
        scrollToHighlightTrigger &+= 1
      },
      onUpdateHighlightColor: onUpdateHighlightColor,
      onOpenHighlightCompilation: onOpenHighlightCompilation.map { openAction in
        {
          showsAnnotationSummary = false
          openAction()
        }
      }
    )
  }
}

// Keep periodic playback invalidations out of the find, outline and AI summary UI.
private struct RSSReaderPodcastObserver: View {
  let article: RSSArticle
  let feedTitle: String?
  let allowsPrivateNetworkAccess: Bool
  let mediaCacheDirectoryURL: URL?
  let enforcesManagedLocalDirectory: Bool
  let onInsertPodcastTimestamp: (() -> Void)?
  @ObservedObject private var sharedAudioPlayback = RSSAudioEnclosurePlaybackController.shared

  private var audioEnclosure: RSSArticleEnclosure? {
    article.enclosures.first(where: { $0.kind == .audio })
  }

  private var displayedAudioPlayerContext:
    (
      enclosure: RSSArticleEnclosure,
      articleID: String?,
      articleTitle: String,
      articleLink: URL?,
      feedTitle: String?
    )?
  {
    if let audioEnclosure {
      return (audioEnclosure, article.id, article.title, article.link, feedTitle)
    }
    if let active = sharedAudioPlayback.activeEnclosure,
      sharedAudioPlayback.isPlaying || sharedAudioPlayback.isLoading
    {
      return (
        active,
        sharedAudioPlayback.activeArticleID,
        sharedAudioPlayback.activeArticleTitle ?? article.title,
        sharedAudioPlayback.activeArticleLink,
        sharedAudioPlayback.activeFeedTitle
      )
    }
    return nil
  }

  var body: some View {
    if let audioContext = displayedAudioPlayerContext {
      let shownotesSource =
        audioEnclosure != nil
        ? (article.contentHTML.nilIfEmpty ?? article.summaryHTML.nilIfEmpty ?? article.readableText)
        : ""
      let parsedChapters = RSSPodcastChapterParser.parseShownotes(shownotesSource)
      RSSAudioEnclosurePlayerBar(
        enclosure: audioContext.enclosure,
        articleID: audioContext.articleID,
        articleTitle: audioContext.articleTitle,
        articleLink: audioContext.articleLink,
        feedTitle: audioContext.feedTitle,
        allowsPrivateNetworkAccess: allowsPrivateNetworkAccess,
        allowedLocalDirectoryURL: mediaCacheDirectoryURL,
        enforcesManagedLocalDirectory: enforcesManagedLocalDirectory,
        chapters: parsedChapters,
        onInsertTimestampCitation: onInsertPodcastTimestamp
      )
    }
  }
}

extension RSSArticleReader {
  func localizedTranslationTargetName(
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
}
