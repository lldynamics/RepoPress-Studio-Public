import AppKit
import ImageIO
import PublishingCoreSupport
import UniformTypeIdentifiers
import PublishingKnowledgeCore
import PublishingWorkbenchCore
import SwiftUI

extension RSSReaderView {
  var errorAlertBinding: Binding<Bool> {
    Binding(
      get: { presentation.errorMessage != nil },
      set: { isPresented in
        if !isPresented { presentation.errorMessage = nil }
      }
    )
  }

  var selectedArticleHeader: RSSArticleHeader? {
    presentation.articleHeader(id: presentation.selectedArticleID, in: store)
  }

  var selectedFeedTitle: String? {
    guard let article = selectedArticleHeader else { return nil }
    return store.feeds.first { $0.id == article.feedID }?.displayTitle
  }

  var selectedFeed: RSSFeed? {
    guard let article = selectedArticleHeader else { return nil }
    return store.feeds.first { $0.id == article.feedID }
  }

  var selectedArticleAISummary: RSSArticleAISummary? {
    guard let articleID = selectedArticleHeader?.id else { return nil }
    return store.aiSummary(for: articleID)
  }

  var isSelectedArticleGeneratingAISummary: Bool {
    guard let articleID = selectedArticleHeader?.id else { return false }
    return generatingAISummaryArticleIDs.contains(articleID)
  }

  var selectedArticleAISummaryError: String? {
    guard let articleID = selectedArticleHeader?.id else { return nil }
    return aiSummaryErrorsByArticleID[articleID]
  }

  func effectiveAutomaticFullTextExtraction(for feedID: UUID?) -> Bool {
    let feed = feedID.flatMap { id in store.feeds.first { $0.id == id } }
    return RSSReaderUserPreferences.effectiveAutomaticFullTextExtraction(
      feed: feed,
      globalDefault: automaticFullTextExtractionEnabled
    )
  }

  func effectiveAutomaticTranslation(for feedID: UUID?) -> Bool {
    let feed = feedID.flatMap { id in store.feeds.first { $0.id == id } }
    return RSSReaderUserPreferences.effectiveAutomaticTranslation(
      feed: feed,
      globalDefault: automaticTranslationEnabled
    )
  }

  func triggerInlineMediaPrefetchIfAllowed(for articleID: String, force: Bool = false) {
    guard force || allowRemoteImages else { return }
    Task {
      _ = await store.cacheInlineMediaIfNeeded(for: articleID, force: force)
    }
  }

  func generateAISummary(for article: RSSArticle) {
    guard !generatingAISummaryArticleIDs.contains(article.id) else { return }
    generatingAISummaryArticleIDs.insert(article.id)
    aiSummaryErrorsByArticleID.removeValue(forKey: article.id)
    let effectiveArticle = presentation.effectiveArticle(for: article)
    let bodyOverride = effectiveArticle.readableText.nilIfEmpty
    Task { @MainActor in
      defer { generatingAISummaryArticleIDs.remove(article.id) }
      do {
        let summary = try await workbenchStore.ai.summarizeRSSArticle(
          effectiveArticle,
          bodyTextOverride: bodyOverride
        )
        try store.saveAISummary(summary)
      } catch {
        aiSummaryErrorsByArticleID[article.id] = error.localizedDescription
      }
    }
  }

  func generateOnDeviceAISummary(for article: RSSArticle) {
    guard !generatingAISummaryArticleIDs.contains(article.id) else { return }
    generatingAISummaryArticleIDs.insert(article.id)
    aiSummaryErrorsByArticleID.removeValue(forKey: article.id)
    let effectiveArticle = presentation.effectiveArticle(for: article)
    let bodyOverride = effectiveArticle.readableText.nilIfEmpty
    Task { @MainActor in
      defer { generatingAISummaryArticleIDs.remove(article.id) }
      do {
        let summary = try await workbenchStore.ai.summarizeRSSArticleWithAppleFoundationModel(
          effectiveArticle,
          bodyTextOverride: bodyOverride
        )
        try store.saveAISummary(summary)
      } catch {
        aiSummaryErrorsByArticleID[article.id] = error.localizedDescription
      }
    }
  }

  func applySuggestedTags(_ suggestedTags: [String], to article: RSSArticle) {
    var merged = article.tags
    for tag in suggestedTags {
      let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else { continue }
      let exists = merged.contains {
        $0.localizedCaseInsensitiveCompare(trimmed) == .orderedSame
      }
      if !exists {
        merged.append(trimmed)
      }
    }
    store.setArticleTags(merged, for: article.id)
    selectedArticlePayload?.tags = store.articleHeader(id: article.id)?.tags ?? merged
    workflowMessage = String(localized: "已将 AI 推荐标签应用到当前文章。")
  }

  func saveCachedImageToKnowledge(
    article: RSSArticle,
    imageURL: URL,
    alt: String
  ) async {
    guard imageURL.isFileURL else {
      workflowMessage = String(localized: "仅支持将已缓存的本地图片保存到资料库。")
      return
    }
    guard !workflowIsBusy else {
      workflowMessage = String(localized: "正在处理另一项 RSS 操作，请稍候。")
      return
    }
    workflowIsBusy = true
    defer { workflowIsBusy = false }

    do {
      let title = alt.nilIfEmpty ?? article.title
      let prepared = try await Task.detached(priority: .utility) {
        try RSSCachedImageKnowledgeHelper.prepareImportFileURL(
          from: imageURL, preferredTitle: title)
      }.value
      defer {
        if let temporaryURL = prepared.temporaryURL {
          try? FileManager.default.removeItem(at: temporaryURL)
        }
      }
      try Task.checkCancellation()
      let preview = try await workbenchStore.knowledge.makeImportPreview(
        sourceURL: prepared.importURL
      )
      _ = try await workbenchStore.knowledge.commit(preview)
      workflowMessage = String(localized: "已将缓存图片保存到资料库。")
    } catch {
      workflowMessage = String(localized: "图片保存到资料库失败：\(error.localizedDescription)")
    }
  }

  func handleTriageShortcut(_ shortcut: RSSReaderTriageShortcut) {
    switch shortcut {
    case .nextArticle:
      selectRelativeArticle(1)
    case .previousArticle:
      selectRelativeArticle(-1)
    case .toggleRead:
      toggleSelectedArticleRead()
    case .toggleStarred:
      toggleSelectedArticleStarred()
    case .openOriginal:
      openOriginal()
    case .toggleFullText:
      guard let actionArticle = selectedArticle else { return }
      presentation.toggleFullText(for: actionArticle, store: store)
      if effectiveAutomaticTranslation(for: actionArticle.feedID) {
        requestTranslation(for: actionArticle, backend: translationBackend, force: false)
      }
    case .findInPage:
      findBarToggleTrigger &+= 1
    }
  }

  func beginHighlight(withNote: Bool) {
    guard let article = selectedArticle else { return }
    let text = selectedReaderText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else {
      workflowMessage = String(localized: withNote ? "请先在正文中选取要批注的文字。" : "请先在正文中选取要高亮的文字。")
      return
    }
    highlightDraft = RSSHighlightDraft(
      articleID: article.id,
      text: text,
      initialNote: withNote ? "" : ""
    )
  }

  func insertPodcastTimestampFromReader() {
    let inserted = RSSPodcastTimestampCitationFormatter.insertIntoActiveDraft(
      playback: .shared,
      store: workbenchStore,
      returnsToWriting: true
    )
    if inserted {
      let timeText = RSSAudioEnclosurePlaybackController.formatTime(
        RSSAudioEnclosurePlaybackController.shared.elapsedSeconds
      )
      workflowMessage = String(
        format: String(localized: "已将播客时间戳 [%@] 与节目引用插入当前草稿。"),
        timeText
      )
    }
  }

  func makeHighlightCompilationSheet() -> some View {
    RSSHighlightCompilationSheet(
      rssStore: store,
      profileOptions: workbenchStore.profiles.map {
        RSSHighlightCompilationProfileOption(id: $0.id, name: $0.name)
      },
      defaultProfileID: workbenchStore.activeProfileID,
      initialArticleID: presentation.selectedArticleID,
      onCreateDraft: { payload in
        let targetProfile = workbenchStore.profiles.first { $0.id == payload.targetProfileID }
        _ = workbenchStore.createDraftWithContent(
          title: payload.title,
          summary: payload.summary,
          bodyMarkdown: payload.bodyMarkdown,
          tags: payload.tags,
          asGeneralDraft: payload.asGeneralDraft,
          targetProfile: payload.asGeneralDraft ? nil : targetProfile,
          selectCreatedDraft: true
        )
        workbenchStore.setPublishActionMessage(
          String(
            format: String(localized: "已将 %lld 篇文章的 %lld 条高亮批注合成为结构化草稿。"),
            Int64(payload.articleCount),
            Int64(payload.highlightCount)
          ),
          status: .success
        )
      }
    )
  }

  func recordReadingProgress(_ value: Double, for articleID: String) {
    guard value.isFinite else { return }
    let normalized = min(max(value, 0), 1)
    let previousProgress = readingProgressByArticle[articleID]
    guard
      RSSReadingProgressPolicy.shouldRecord(
        previousProgress: previousProgress,
        progress: normalized
      )
    else {
      return
    }
    readingProgressByArticle[articleID] = normalized
    initializeReadingProgressRecencyIfNeeded()
    readingProgressSequence &+= 1
    readingProgressRecency[articleID] = readingProgressSequence
    while readingProgressByArticle.count > RSSReadingProgressStore.maximumEntryCount,
      let evictedID = readingProgressRecency.min(by: { $0.value < $1.value })?.key
    {
      readingProgressByArticle.removeValue(forKey: evictedID)
      readingProgressRecency.removeValue(forKey: evictedID)
    }
    scheduleReadingProgressPersistence()

    if RSSReaderUserPreferences.shouldAutomaticallyMarkReadAtEnd(
      enabled: automaticMarkReadAtEndEnabled,
      previousProgress: previousProgress,
      progress: normalized
    ) {
      markArticleReadFromProgress(articleID)
    }
  }

  func scheduleReadingProgressPersistence() {
    readingProgressSaveTask?.cancel()
    let values = readingProgressByArticle
    let recency = readingProgressRecency
    let revision = RSSReadingProgressPersistenceRevision.next()
    readingProgressSaveTask = Task {
      try? await Task.sleep(nanoseconds: 350_000_000)
      guard !Task.isCancelled else { return }
      await RSSReadingProgressPersistence.shared.save(
        values,
        recencyByArticleID: recency,
        revision: revision
      )
      if !Task.isCancelled {
        readingProgressSaveTask = nil
      }
    }
  }

  func persistReadingProgressAfterDisappear() {
    readingProgressSaveTask?.cancel()
    initializeReadingProgressRecencyIfNeeded()
    let values = readingProgressByArticle
    let recency = readingProgressRecency
    let revision = RSSReadingProgressPersistenceRevision.next()
    readingProgressSaveTask = Task {
      await RSSReadingProgressPersistence.shared.save(
        values,
        recencyByArticleID: recency,
        revision: revision
      )
    }
  }

  func initializeReadingProgressRecencyIfNeeded() {
    guard readingProgressRecency.isEmpty, !readingProgressByArticle.isEmpty else { return }
    let existingOrder = readingProgressOrder.filter { readingProgressByArticle[$0] != nil }
    var sequence = UInt64(existingOrder.count)
    for (offset, articleID) in existingOrder.enumerated() {
      readingProgressRecency[articleID] = sequence - UInt64(offset)
    }
    for articleID in readingProgressByArticle.keys where readingProgressRecency[articleID] == nil {
      sequence &+= 1
      readingProgressRecency[articleID] = sequence
    }
    readingProgressSequence = max(readingProgressSequence, sequence)
  }
}

extension RSSPodcastTimestampCitationFormatter {
  @MainActor
  @discardableResult
  static func insertIntoActiveDraft(
    playback: RSSAudioEnclosurePlaybackController,
    store: WorkbenchStore,
    preferredWindowDraftID: UUID? = nil,
    returnsToWriting: Bool = true
  ) -> Bool {
    let fragment = markdown(
      timestampSeconds: playback.elapsedSeconds,
      enclosure: playback.activeEnclosure,
      context: playback.episodeContext
    )
    let explicitDraftID: UUID?
    if let preferredWindowDraftID, store.selectedDraftID != preferredWindowDraftID {
      explicitDraftID = preferredWindowDraftID
    } else {
      explicitDraftID = nil
    }
    guard
      let target = KnowledgeArticleInsertionService.captureRSSDraftInsertionTarget(
        in: store,
        draftID: explicitDraftID
      )
    else {
      return false
    }
    let timeLabel = RSSAudioEnclosurePlaybackController.formatTime(playback.elapsedSeconds)
    return KnowledgeArticleInsertionService.insert(
      fragment,
      message: String(
        format: String(localized: "已将播客时间戳 [%@] 与节目引用插入当前草稿。"),
        timeLabel
      ),
      targeting: target,
      into: store,
      returnsToWriting: returnsToWriting
    )
  }
}

enum RSSCachedImageKnowledgeHelper {
  private static let directImportExtensions: Set<String> = [
    "jpg", "jpeg", "png", "heic", "heif", "webp",
  ]

  static func prepareImportFileURL(
    from sourceURL: URL,
    preferredTitle: String,
    temporaryDirectory: URL = FileManager.default.temporaryDirectory
  ) throws -> (importURL: URL, temporaryURL: URL?) {
    let limit = RSSArticleMediaCacheService.maximumImageByteCount
    let bytes = try BoundedFileReader.data(at: sourceURL, maximumByteCount: limit)
    if directImportExtensions.contains(sourceURL.pathExtension.lowercased()) {
      return (sourceURL, nil)
    }
    let failure = RSSReaderError.persistence("无法将当前图片格式转换为资料库支持的图片")
    let options = [kCGImageSourceShouldCache: false] as CFDictionary
    let png = NSMutableData()
    guard let source = CGImageSourceCreateWithData(bytes as CFData, options),
      let dimensions = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = dimensions[kCGImagePropertyPixelWidth] as? Int,
      let height = dimensions[kCGImagePropertyPixelHeight] as? Int,
      (1...16_384).contains(width), (1...16_384).contains(height),
      width <= 40_000_000 / height,
      let image = CGImageSourceCreateImageAtIndex(source, 0, options),
      let destination = CGImageDestinationCreateWithData(
        png, UTType.png.identifier as CFString, 1, nil)
    else { throw failure }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination), png.length <= 25 * 1_024 * 1_024 else {
      throw failure
    }
    let sanitizedStem =
      preferredTitle
      .replacingOccurrences(of: "/", with: "-")
      .replacingOccurrences(of: ":", with: "-")
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .prefix(40)
    let stem = sanitizedStem.isEmpty ? "rss-image" : String(sanitizedStem)
    let tempURL = temporaryDirectory.appendingPathComponent(
      "\(stem)-\(UUID().uuidString.prefix(8)).png",
      isDirectory: false
    )
    try (png as Data).write(to: tempURL, options: .withoutOverwriting)
    return (tempURL, tempURL)
  }
}
