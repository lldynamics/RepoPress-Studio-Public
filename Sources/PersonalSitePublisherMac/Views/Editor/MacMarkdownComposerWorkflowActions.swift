import AppKit
import PublishingMarkdownCore
import PublishingWorkbenchCore

extension MacMarkdownComposerView {
  var markdownEditorToolbarActions: MarkdownEditorToolbarActions {
    let aiAvailability = markdownComposerAIAvailabilitySnapshot
    return MarkdownEditorToolbarActions(
      onShowFindReplace: showFindReplace,
      onShowOutline: showOutline,
      onShowShortcutHelp: {
        isShortcutHelpPresented = true
      },
      onOpenAIContextInspector: showAIContextInspector,
      onOpenAITemplateLibrary: {
        isAITemplateLibraryPresented = true
      },
      onRequestInlineAICompletion: requestInlineGhostText,
      onExportDocument: performMarkdownDocumentExport,
      // Menu state is render-local; action handlers below still read live state.
      selectionAIActionAvailability: { kind in
        aiAvailability.selectionAvailability(for: kind)
      },
      articleAIActionAvailability: { kind in
        aiAvailability.articleAvailability(for: kind)
      },
      onPerformSelectionAIAction: performSelectionAIAction,
      onPerformArticleAIAction: performArticleAIAction,
      onPerformConvergedSelectionAIAction: performConvergedSelectionAIAction,
      onPerformConvergedArticleAIAction: performConvergedArticleAIAction,
      onPasteAIPromptToClipboard: pasteAIPromptToClipboard,
      isAIEnabled: aiAvailability.isAIEnabled,
      isBodySelectionActive: !isFrontMatterSelection && aiAvailability.hasSelectedText,
      canRequestInlineAICompletion: !isFrontMatterSelection && selectedRange.length == 0
        && aiAvailability.hasBodyText && !isSelectionAIActionRunning,
      onPrepareVersionHistory: {
        guard editorSessionState.commandTarget.flushPendingWrites(for: draft.id) else {
          selectionActionMessage = String(localized: "请先完成当前输入，再查看历史版本。")
          EditorAccessibilityAnnouncementCenter.announce(selectionActionMessage)
          return false
        }
        return true
      },
      onFormatChineseTypography: formatChineseTypography,
      onCopyForWeChatAndZhihu: copyForWeChatAndZhihu,
      onShowImageInfo: activeInsertedImageMetadataBinding == nil
        ? nil : { showWritingContextPanel(.imageInfo) },
      onToggleLiveEditing: toggleLiveEditing,
      onShowLiveEditingHistory: showLiveEditingHistory,
      isSplitPreviewPresented: isSplitPreviewPresented,
      isActiveEditorPane: isActiveEditorPane,
      onToggleSplitPreview: toggleSplitPreview
    )
  }

  var markdownCursorPosition: MarkdownCursorPosition? {
    markdownCursorContextSnapshot?.position
  }

  var activeMarkdownFenceMatch: MarkdownFenceMatch? {
    markdownCursorContextSnapshot?.fenceMatch
  }

  var markdownCursorCompletion: MarkdownCompletionContext? {
    markdownCursorCompletionSnapshot
  }

  /// Refreshes the cursor snapshot only when the body revision or selection
  /// changes.  Completion is intentionally trigger-gated so ordinary cursor
  /// movement never builds the article/snippet candidate list.
  func refreshMarkdownCursorContextSnapshot() {
    guard !isFrontMatterSelection else {
      markdownCursorContextSnapshot = nil
      markdownCursorCompletionSnapshot = nil
      return
    }

    let snapshot = editorSessionState.markdownCursorContextService.snapshot(
      in: editorBody,
      selectedRange: selectedRange,
      revision: editorBodyRevision
    )
    guard markdownCursorContextSnapshot != snapshot else { return }
    markdownCursorContextSnapshot = snapshot
    markdownCursorCompletionSnapshot = nil

    let completionService = editorSessionState.markdownCursorCompletionService
    guard
      completionService.shouldBuildCompletion(
        in: editorBody,
        selectedRange: selectedRange
      )
    else {
      return
    }

    let source = editorBody as NSString
    let lineRange = source.lineRange(for: selectedRange)
    let linePrefix = source.substring(
      with: NSRange(
        location: lineRange.location, length: selectedRange.location - lineRange.location))
    let articles =
      MarkdownCursorCompletionService.needsArticleCatalog(linePrefix: linePrefix)
      ? editorSessionState.markdownCompletionArticleCatalog.articles(
        among: editorState.drafts, currentDraft: draft, profile: activeProfile)
      : []
    let assets =
      linePrefix.contains("](")
      ? buildCompletionAssets()
      : []
    markdownCursorCompletionSnapshot = completionService.completion(
      in: editorBody,
      selectedRange: selectedRange,
      context: snapshot,
      articles: articles,
      snippets: markdownSSGSnippets,
      knowledgeLookup: completionKnowledgeMatches,
      assets: assets,
      internalLinkCandidateLimit: 12,
      documentVersion: MarkdownCompletionDocumentVersion(
        documentID: draft.id,
        revision: editorSessionState.markdownCompletionBodyVersion
      )
    )
  }

  private func completionKnowledgeMatches(
    query: String, limit: Int
  ) -> MarkdownCompletionKnowledgeMatches {
    MarkdownCompletionKnowledgeMatches(
      in: store.knowledge.documents, query: query, limit: limit,
      title: { $0.isArchived ? nil : $0.title.nilIfEmpty },
      source: MarkdownKnowledgeCompletionCitation.sourceLabel,
      isMoreRecent: { $0.importedAt > $1.importedAt },
      makeItem: { doc in
        let title = doc.title.trimmedForPublishing
        let citation = MarkdownKnowledgeCompletionCitation(
          title: title, summary: doc.summary.trimmedForPublishing, sourceURL: doc.sourceURL)
        return MarkdownCompletionKnowledgeItem(
          id: doc.id, title: title,
          subtitle: MarkdownKnowledgeCompletionCitation.sourceLabel(for: doc),
          replacement: citation.markdown, revisionID: doc.currentRevisionID,
          quotedExcerpt: citation.quotedExcerpt)
      })
  }

  private func buildCompletionAssets() -> [MarkdownCompletionAsset] {
    var seenPaths = Set<String>()
    return draft.attachments.compactMap { attachment in
      let rawPath = attachment.relativePublishPath.trimmedForPublishing
      let path = rawPath.isEmpty ? attachment.repositoryPath.trimmedForPublishing : rawPath
      guard !path.isEmpty, seenPaths.insert(path).inserted else { return nil }
      let name =
        attachment.originalFilename.trimmedForPublishing.isEmpty
        ? (path as NSString).lastPathComponent
        : attachment.originalFilename.trimmedForPublishing
      return MarkdownCompletionAsset(
        path: path,
        displayName: name,
        altText: attachment.altText.trimmedForPublishing
      )
    }
  }

  func jumpToMarkdownLine(_ line: Int) {
    guard
      requireBodyEditingContext(),
      let range = MarkdownCursorContextService().jumpTarget(
        in: editorBody,
        line: line
      )
    else {
      selectionActionMessage = String(localized: "行号超出正文范围。")
      return
    }
    focusBodyRange(
      range,
      message: String(format: String(localized: "已跳转到第 %lld 行。"), Int64(line))
    )
  }

  func copyCurrentCodeBlock() -> Bool {
    guard requireBodyEditingContext(), let match = activeMarkdownFenceMatch,
      let code = MarkdownCodeCopy.source(
        in: editorBody, selectedRange: selectedRange, expected: match)
    else { return false }
    richTextCopyPasteboard.clearContents()
    let copied = richTextCopyPasteboard.setString(code, forType: .string)
    selectionActionMessage = copied ? String(localized: "已复制") : String(localized: "复制失败，请重试。")
    EditorAccessibilityAnnouncementCenter.announce(selectionActionMessage)
    return copied
  }

  func jumpToCounterpartFence() {
    guard requireBodyEditingContext(), let match = activeMarkdownFenceMatch else {
      return
    }
    guard let closingRange = match.closingMarkerRange else {
      focusBodyRange(
        match.openingMarkerRange,
        message: String(localized: "这个代码围栏尚未闭合，已定位到起始标记。")
      )
      return
    }
    let target =
      selectedRange.location <= NSMaxRange(match.openingMarkerRange)
      ? closingRange
      : match.openingMarkerRange
    focusBodyRange(
      target,
      message: String(localized: "已定位到匹配的代码围栏标记。")
    )
  }

  func handleEditorEditRequestOutcome(_ outcome: MarkdownTextEditRequestOutcome) {
    guard editorEditRequest?.id == outcome.id else { return }
    editorEditRequest = nil
    if let pending = editorSessionState.completionInsertionState.pending,
      pending.requestID == outcome.id
    {
      if let candidate = editorSessionState.completionInsertionState.consume(
        outcome, currentDraftID: draft.id)
      {
        recordKnowledgeCompletionBacklinkIfNeeded(for: candidate)
        selectionActionMessage = String(localized: "已插入\(candidate.title)。")
      } else if pending.draftID == draft.id {
        selectionActionMessage = String(localized: "补全上下文已经变化，请重新输入触发词。")
      }
    }
    handleAttachmentInsertionOutcome(outcome)
    handleFindReplacementOutcome(outcome)
    handleDuplicateTitleRemovalOutcome(outcome)
    handleOutlineEditOutcome(outcome)
    if let pending = pendingSlashAIRequest, pending.requestID == outcome.id {
      pendingSlashAIRequest = nil
      if outcome.wasApplied, pending.draftID == draft.id {
        performArticleAIAction(.continueArticle)
      }
    }
    guard pendingInlineStructuredEditApplyRequestID == outcome.id else { return }
    pendingInlineStructuredEditApplyRequestID = nil
    if outcome.wasApplied {
      aiActions.endInlineStructuredEditReview(for: draft.id)
      selectionActionMessage = String(localized: "已应用接受的 AI 修改；可用撤销恢复。")
    } else {
      selectionActionMessage = String(localized: "文章已变化，AI 修改未应用；审阅内容仍保留。")
    }
    EditorAccessibilityAnnouncementCenter.announce(selectionActionMessage)
  }

  func applyMarkdownCompletion(_ candidate: MarkdownCompletionCandidate) {
    guard requireBodyEditingContext() else { return }
    guard
      let edit = MarkdownCursorCompletionService().edit(
        applying: candidate,
        in: editorBody
      )
    else {
      selectionActionMessage = String(localized: "补全上下文已经变化，请重新输入触发词。")
      return
    }
    let request = MarkdownTextEditRequest(expectedText: editorBody, edit: edit)
    editorSessionState.completionInsertionState.pending = (request.id, draft.id, candidate)
    editorEditRequest = request
  }

  func recordKnowledgeCompletionBacklinkIfNeeded(for candidate: MarkdownCompletionCandidate) {
    guard candidate.kind == .knowledgeReference, let reference = candidate.knowledgeReference
    else { return }
    let knowledge = store.knowledge
    let target = KnowledgeBacklinkTarget(
      kind: .articleDraft, id: draft.id.uuidString,
      title: draft.title.nilIfEmpty ?? "当前文章", location: "正文")
    Task {
      await knowledge.recordDocumentBacklink(
        documentID: reference.documentID, revisionID: reference.revisionID,
        quotedExcerpt: reference.quotedExcerpt, target: target)
    }
  }

  func insertMarkdownCompletionTrigger(_ trigger: MarkdownCompletionTrigger) {
    guard requireBodyEditingContext() else { return }
    let source = editorBody as NSString
    guard selectedRange.location >= 0, NSMaxRange(selectedRange) <= source.length else {
      return
    }
    let insertion = trigger.insertion(
      in: source,
      selectedRange: selectedRange
    )
    let edit = MarkdownSmartEdit(
      replacedRange: selectedRange,
      replacement: insertion.text,
      selectedRange: NSRange(
        location: selectedRange.location + insertion.caretUTF16Offset,
        length: 0
      )
    )
    editorEditRequest = MarkdownTextEditRequest(
      expectedText: editorBody,
      edit: edit
    )
    selectionActionMessage = trigger.feedbackMessage
  }

  func performMarkdownDocumentExport(_ format: MarkdownDocumentExportFormat) {
    guard editorSessionState.commandTarget.flushPendingWrites(for: draft.id) else {
      selectionActionMessage = String(localized: "请先完成当前输入，再导出文章。")
      EditorAccessibilityAnnouncementCenter.announce(selectionActionMessage)
      return
    }
    guard frontMatterIssue == nil else {
      selectionActionMessage = String(localized: "文章信息格式有误，请修正后再导出。原文仍保留在编辑器中。")
      EditorAccessibilityAnnouncementCenter.announce(selectionActionMessage)
      return
    }
    let title = draft.title
    let markdown = editorBody
    Task { @MainActor in
      do {
        let plan = try MarkdownDocumentExportPlanningService().plan(
          title: title,
          markdown: markdown,
          format: format
        )
        let result = try await MarkdownDocumentExportExecutor.execute(plan)
        selectionActionMessage = result.userMessage
        EditorAccessibilityAnnouncementCenter.announce(result.userMessage)
      } catch {
        let message = String(
          format: String(localized: "导出失败：%@"),
          error.localizedDescription
        )
        selectionActionMessage = message
        EditorAccessibilityAnnouncementCenter.announce(message)
      }
    }
  }

  private func focusBodyRange(_ range: NSRange, message: String) {
    selectedRange = range
    markdownTextFocusRequest = MarkdownTextFocusRequest(
      id: UUID(),
      selectedRange: range
    )
    selectionActionMessage = message
  }
}

enum MarkdownCompletionTrigger: String, CaseIterable, Identifiable {
  case slash
  case internalLink
  case codeLanguage

  var id: String { rawValue }

  var insertedText: String {
    switch self {
    case .slash:
      "/"
    case .internalLink:
      "[["
    case .codeLanguage:
      "```"
    }
  }

  func insertion(
    in source: NSString,
    selectedRange: NSRange
  ) -> (text: String, caretUTF16Offset: Int) {
    let baseText = insertedText
    guard self != .internalLink else {
      return (baseText, (baseText as NSString).length)
    }
    let lineRange = source.lineRange(
      for: NSRange(location: selectedRange.location, length: 0)
    )
    let prefixRange = NSRange(
      location: lineRange.location,
      length: selectedRange.location - lineRange.location
    )
    let prefix = source.substring(with: prefixRange)
    let linePrefix = prefix.trimmingCharacters(in: .whitespaces)
    let leadingNewline = linePrefix.isEmpty ? "" : "\n"
    let text = leadingNewline + baseText
    let caretOffset: Int
    switch self {
    case .slash:
      caretOffset = (text as NSString).length
    case .codeLanguage:
      caretOffset = (leadingNewline as NSString).length + 3
    case .internalLink:
      caretOffset = (text as NSString).length
    }
    return (text, caretOffset)
  }

  var title: String {
    switch self {
    case .slash:
      String(localized: "块命令（/表格、/代码、/图片、/脚注）")
    case .internalLink:
      String(localized: "文章链接（[[文章]]）")
    case .codeLanguage:
      String(localized: "代码语言（```swift）")
    }
  }

  var systemImage: String {
    switch self {
    case .slash:
      "slash.circle"
    case .internalLink:
      "link"
    case .codeLanguage:
      "chevron.left.forwardslash.chevron.right"
    }
  }

  var feedbackMessage: String {
    switch self {
    case .slash:
      String(localized: "已输入 /；继续输入表格、代码、图片或脚注，然后从工具栏选择补全。")
    case .internalLink:
      String(localized: "已输入 [[；继续输入文章名，然后从工具栏选择补全。")
    case .codeLanguage:
      String(localized: "已输入代码围栏；继续输入语言名，然后从工具栏选择补全。")
    }
  }
}

/// Keeps destination resolution out of repeated cursor-only completion work.
/// Full draft/profile equality deliberately covers routing inputs (including
/// translation and imported paths) without a second manually maintained list.
@MainActor
final class MarkdownCompletionArticleCatalog {
  private var profile: SiteProfile?
  private var entries: [UUID: (draft: ArticleDraft, article: MarkdownCompletionArticle)] = [:]
  private(set) var destinationBuildCount = 0

  func articles(
    among drafts: [ArticleDraft], currentDraft: ArticleDraft, profile: SiteProfile
  ) -> [MarkdownCompletionArticle] {
    if self.profile != profile {
      entries.removeAll(keepingCapacity: true)
      self.profile = profile
    }
    var retained: [UUID: (draft: ArticleDraft, article: MarkdownCompletionArticle)] = [:]
    let articles = drafts.compactMap { candidate -> MarkdownCompletionArticle? in
      guard candidate.id != currentDraft.id, !candidate.isGeneralDraft,
        !candidate.isPrivate || currentDraft.isPrivate,
        candidate.belongs(toSiteProfileID: currentDraft.siteProfileID)
      else { return nil }
      if let entry = entries[candidate.id], entry.draft == candidate,
        entry.draft.title.utf8.elementsEqual(candidate.title.utf8),
        entry.draft.slug.utf8.elementsEqual(candidate.slug.utf8)
      {
        retained[candidate.id] = entry
        return entry.article
      }
      let title = candidate.title.trimmedForPublishing
      let slug = candidate.slug.trimmedForPublishing
      guard !title.isEmpty || !slug.isEmpty else { return nil }
      let article = MarkdownCompletionArticle(
        id: candidate.id,
        title: title.nilIfEmpty ?? slug,
        slug: slug,
        destination: MarkdownInternalLinkService.destination(for: candidate, profile: profile),
        sourceReference: MarkdownInternalLinkService.sourceReference(
          for: candidate, profile: profile),
        headings: MarkdownCursorCompletionService.extractHeadings(in: candidate.bodyMarkdown)
      )
      destinationBuildCount += 1
      retained[candidate.id] = (candidate, article)
      return article
    }
    entries = retained
    return articles
  }
}

struct MarkdownKnowledgeCompletionCitation {
  let markdown: String
  let quotedExcerpt: String?

  static func sourceLabel(for document: KnowledgeDocument) -> String {
    if let name = document.sourceName.nilIfEmpty { return name }
    guard let summary = document.summary.nilIfEmpty else { return String(localized: "本地资料库") }
    return String(summary.prefix(40))
  }

  init(title: String, summary: String, sourceURL: URL?, locale: Locale = .current) {
    if let url = sourceURL.flatMap(RSSCitationURLPrivacy.safeCitationURL) {
      let label = title.replacingOccurrences(of: "\\", with: "\\\\")
        .replacingOccurrences(of: "[", with: "\\[")
        .replacingOccurrences(of: "]", with: "\\]")
      markdown = "[\(label)](\(url.absoluteString))"
      quotedExcerpt = nil
      return
    }
    quotedExcerpt = summary.isEmpty ? nil : String(summary.prefix(120))
    let text = quotedExcerpt.map { "> \($0) —— 《\(title)》" } ?? "《\(title)》"
    if let sourceURL, RSSCitationURLPrivacy.containsCredentials(sourceURL) {
      markdown = text + "\n> " + RSSCitationURLPrivacy.omissionNotice(locale: locale)
    } else {
      markdown = text
    }
  }
}

enum MarkdownCodeCopy {
  // Recheck only on click. The cursor context may predate a pending text edit.
  static func source(in body: String, selectedRange: NSRange, expected: MarkdownFenceMatch)
    -> String?
  {
    guard expected.closingMarkerRange != nil, expected.bodyRange.length > 0,
      MarkdownCursorContextService().fenceMatch(in: body, selectedRange: selectedRange) == expected
    else { return nil }
    return (body as NSString).substring(with: expected.bodyRange)
  }
}
