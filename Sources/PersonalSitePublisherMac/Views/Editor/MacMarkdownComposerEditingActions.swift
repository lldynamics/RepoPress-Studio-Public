import AppKit
import PublishingMarkdownCore
import PublishingWorkbenchCore
import SwiftUI

extension MacMarkdownComposerView {
  var inlineDiagnostics: [MarkdownInlineDiagnostic] {
    guard appliedMarkdownAnalysisGeneration == markdownAnalysisGeneration else { return [] }
    return markdownAnalysis.diagnostics
  }

  var outlineItems: [MarkdownOutlineItem] {
    analysisState.displayedOutlineItems(for: draft.id)
  }

  var isOutlineSnapshotCurrent: Bool {
    analysisState.isOutlineSnapshotCurrent(for: draft.id)
  }

  func showOutline() {
    showWritingContextPanel(.outline)
  }

  func showDiagnostics() {
    isDiagnosticsPresented = true
    guard appliedMarkdownAnalysisGeneration != markdownAnalysisGeneration else { return }
    scheduleMarkdownAnalysis(immediate: true)
  }

  func scheduleMarkdownAnalysis(
    immediate: Bool = false,
    includeOutline: Bool? = nil,
    isAutomatic: Bool = false
  ) {
    if isAutomatic,
      !MarkdownEditorAutomationPolicy.allows(
        isAutomatic: true,
        isEnabled: isRealtimeAnalysisEnabled
      )
    {
      invalidateMarkdownAnalysis()
      return
    }
    markdownAnalysisTask?.cancel()
    markdownAnalysisTask = nil
    markdownAnalysisTaskIsAutomatic = false
    markdownAnalysisGeneration &+= 1
    let generation = markdownAnalysisGeneration
    let requestedMarkdown = editorBody
    let requestedDraftID = draft.id
    // Outline parsing is demand-driven. Diagnostics stay available while the
    // context panel is closed, but an automatic pass must not pay for a full
    // outline that cannot be observed. Explicit outline presentation passes
    // `includeOutline: true` below so it always gets a complete current
    // snapshot rather than relying on a diagnostics-only result.
    let shouldIncludeOutline = includeOutline ?? (activeWritingContextPanel == .outline)
    let prioritizeOutline = isAutomatic && shouldIncludeOutline
    let diagnosticContext = MarkdownInlineDiagnosticContext(
      knownArticleTitles: store.knownArticleTitlesForMarkdownDiagnostics,
      attachmentPaths: Set(
        draft.attachments.flatMap {
          [$0.relativePublishPath, $0.repositoryPath]
            .compactMap { $0.trimmedForPublishing.nilIfEmpty }
        }
      )
    )

    markdownAnalysisTaskIsAutomatic = isAutomatic
    markdownAnalysisTask = Task { @MainActor in
      defer {
        if markdownAnalysisGeneration == generation {
          markdownAnalysisTask = nil
          markdownAnalysisTaskIsAutomatic = false
        }
      }
      @MainActor func requestIsCurrent() async -> Bool {
        if prioritizeOutline {
          // A second keystroke can arrive before SwiftUI sees a new body.
          // Wait for the existing flush, including replacements. Undo may
          // restore the requested text without another onChange callback.
          while !Task.isCancelled, let coordinator = editorSessionState.commandTarget.coordinator,
            coordinator.pendingTextBindingValue != nil, let flush = coordinator.bindingFlushTask
          {
            await flush.value
          }
          guard editorSessionState.liveBodyMarkdown == requestedMarkdown else { return false }
        }
        return !Task.isCancelled && markdownAnalysisGeneration == generation
          && draft.id == requestedDraftID && editorBody == requestedMarkdown
      }
      var analyzeOutline = shouldIncludeOutline
      if !immediate {
        do {
          let clock = editorSessionState.analysisClock
          let regular = MarkdownEditorAutomationPolicy.automaticWorkIdleDelay
          let delay =
            prioritizeOutline ? MarkdownEditorAutomationPolicy.visibleOutlineIdleDelay : regular
          try await clock.sleep(for: delay)
          if prioritizeOutline, activeWritingContextPanel != .outline {
            analyzeOutline = false
            try await clock.sleep(for: regular - delay)
          }
        } catch {
          return
        }
      }
      guard await requestIsCurrent() else { return }
      let snapshot = await markdownAnalysisService.analyzeInBackground(
        requestedMarkdown,
        diagnosticContext: diagnosticContext,
        includeOutline: analyzeOutline,
        includeOutlineNavigation: true
      )
      guard await requestIsCurrent() else { return }
      let oldOutlineItems = markdownAnalysis.outlineItems
      collapsedOutlineItemIDs = MarkdownOutlinePresentationPolicy.remappedCollapsedItemIDs(
        oldItems: oldOutlineItems,
        newItems: snapshot.outlineItems,
        collapsedItemIDs: collapsedOutlineItemIDs
      )
      markdownAnalysis = snapshot
      markdownAnalysisDraftID = requestedDraftID
      appliedMarkdownAnalysisGeneration = generation
    }
  }

  func invalidateMarkdownAnalysis() {
    guard markdownAnalysisTask == nil || markdownAnalysisTaskIsAutomatic else { return }
    markdownAnalysisTask?.cancel()
    markdownAnalysisTask = nil
    markdownAnalysisTaskIsAutomatic = false
    markdownAnalysisGeneration &+= 1
  }

  func selectOutlineItem(_ item: MarkdownOutlineItem) {
    guard prepareOutlineAction(item) else { return }
    let bodyLength = (editorBody as NSString).length
    selectedRange = NSRange(
      location: min(max(item.headingLocation, 0), bodyLength),
      length: 0
    )
    selectionActionMessage = ""
    focusMarkdownText(
      for: UUID(),
      selectedRange: selectedRange,
      message: "已定位到「\(item.title)」。"
    )
  }

  func performOutlineAction(
    _ action: MarkdownOutlineSectionAction,
    item: MarkdownOutlineItem
  ) {
    guard prepareOutlineAction(item) else { return }
    switch action {
    case .expandWithAI, .condenseWithAI:
      selectedRange = item.sectionRange
      isFrontMatterSelection = false
      performConvergedSelectionAIAction(
        .rewriteSelection(
          AIPublishingRewriteConfiguration(
            operation: action == .expandWithAI ? .expand : .condense)))
    case .moveUp:
      applyOutlineEdit(
        outlineService.moveSectionEdit(in: editorBody, item: item, direction: .up),
        message: "已上移章节「\(item.title)」。"
      )
    case .moveDown:
      applyOutlineEdit(
        outlineService.moveSectionEdit(in: editorBody, item: item, direction: .down),
        message: "已下移章节「\(item.title)」。"
      )
    case .duplicate:
      applyOutlineEdit(
        outlineService.duplicateSectionEdit(in: editorBody, item: item),
        message: "已创建章节「\(item.title)」的副本。"
      )
    case .promoteSubtree:
      applyOutlineEdit(
        outlineService.adjustSubtreeLevelEdit(
          in: editorBody,
          item: item,
          direction: .promote
        ),
        message: String(localized: "已提升章节「\(item.title)」及子标题层级。")
      )
    case .demoteSubtree:
      applyOutlineEdit(
        outlineService.adjustSubtreeLevelEdit(
          in: editorBody,
          item: item,
          direction: .demote
        ),
        message: String(localized: "已降低章节「\(item.title)」及子标题层级。")
      )
    case .toggleBodyFold:
      toggleOutlineSectionBodyFold(item)
    case .delete:
      applyOutlineEdit(
        outlineService.deleteSectionEdit(in: editorBody, item: item),
        message: "已删除章节「\(item.title)」，可撤销。"
      )
    case .copyAnchorLink:
      guard let anchorLink = outlineService.anchorLink(for: item, in: editorBody) else {
        selectionActionMessage = String(localized: "章节已变化，请刷新大纲后重试。")
        return
      }
      ClipboardWriter.copy(
        anchorLink,
        successMessage: String(
          format: String(localized: "已复制锚点链接：%@"),
          anchorLink
        )
      ) { selectionActionMessage = $0 }
    }
  }

  func applyOutlineEdit(_ edit: MarkdownSmartEdit?, message: String) {
    guard let edit else {
      selectionActionMessage = String(localized: "章节已变化，请刷新大纲后重试。")
      return
    }
    let request = MarkdownTextEditRequest(expectedText: editorBody, edit: edit)
    pendingOutlineEdit = MarkdownPendingOutlineEdit(
      requestID: request.id, draftID: draft.id, bodyRevision: editorBodyRevision,
      successMessage: message)
    editorEditRequest = request
  }

  func toggleOutlineSectionBodyFold(_ item: MarkdownOutlineItem) {
    guard
      let section = MarkdownBodySectionFoldingService.foldableSections(in: editorBody)
        .first(where: { $0.headingLocation == item.headingLocation })
    else {
      selectionActionMessage = String(localized: "当前章节没有可折叠的正文内容。")
      return
    }
    setSectionBodyFolded(
      section, shouldFold: !foldedBodyHeadingLocations.contains(section.headingLocation))
  }

  func toggleCurrentSectionFold() {
    guard requireBodyEditingContext() else { return }
    if editorSessionState.commandTarget.coordinator != nil {
      guard editorSessionState.commandTarget.flushPendingWrites(for: draft.id) else {
        selectionActionMessage = String(localized: "请先完成当前输入，再切换章节折叠。")
        EditorAccessibilityAnnouncementCenter.announce(selectionActionMessage, priority: .high)
        return
      }
    }
    guard
      let section = MarkdownBodySectionFoldingService.activeSection(
        in: editorBody,
        at: selectedRange.location
      )
    else {
      selectionActionMessage = String(localized: "当前光标位置不在可折叠的标题章节内。")
      EditorAccessibilityAnnouncementCenter.announce(selectionActionMessage)
      return
    }
    setSectionBodyFolded(
      section,
      shouldFold: !foldedBodyHeadingLocations.contains(section.headingLocation)
    )
  }

  private func setSectionBodyFolded(_ section: MarkdownFoldableSection, shouldFold: Bool) {
    if shouldFold {
      let touchesBody =
        selectedRange.length == 0
        ? NSLocationInRange(selectedRange.location, section.collapsibleBodyRange)
        : NSIntersectionRange(selectedRange, section.collapsibleBodyRange).length > 0
      if touchesBody {
        selectedRange = NSRange(location: NSMaxRange(section.headingRange), length: 0)
      }
      foldedBodyHeadingLocations.insert(section.headingLocation)
      selectionActionMessage = String(localized: "已折叠章节「\(section.title)」正文。")
    } else {
      foldedBodyHeadingLocations.remove(section.headingLocation)
      selectionActionMessage = String(localized: "已展开章节「\(section.title)」正文。")
    }
    EditorAccessibilityAnnouncementCenter.announce(selectionActionMessage)
  }

  func replacingSelection(in draft: ArticleDraft, with markdown: String) -> ArticleDraft {
    let mutation = selectionEditingService.replacingSelection(
      in: draft,
      selectedRange: selectedRange,
      with: markdown
    )
    selectedRange = mutation.selectedRange
    return mutation.draft
  }

  func replacingRawSelection(in draft: ArticleDraft, with text: String) -> ArticleDraft {
    let mutation = selectionEditingService.replacingRawSelection(
      in: draft,
      selectedRange: selectedRange,
      with: text
    )
    selectedRange = mutation.selectedRange
    return mutation.draft
  }

  func applyMarkdownFormatting(_ command: MarkdownFormattingCommand) {
    guard requireBodyEditingContext() else { return }
    guard !MarkdownFormattingResponderBridge.perform(command) else { return }
    let service = MarkdownFormattingService()
    guard
      let edit = service.edit(
        in: editorBody,
        selectedRange: selectedRange,
        command: command
      )
    else { return }

    var updated = previewDraft
    updated.bodyMarkdown = (editorBody as NSString).replacingCharacters(
      in: edit.replacedRange,
      with: edit.replacement
    )
    selectedRange = edit.selectedRange
    requestUndoableBodyUpdate(updated)
  }

  func applyAdvancedMarkdownFormatting(
    _ command: MarkdownAdvancedFormattingCommand
  ) {
    guard requireBodyEditingContext() else { return }
    guard
      let edit = MarkdownAdvancedEditingService().formattingEdit(
        in: editorBody,
        selectedRange: selectedRange,
        command: command
      )
    else {
      return
    }
    applyAdvancedMarkdownEdit(edit)
  }

  private func applyAdvancedMarkdownEdit(_ edit: MarkdownSmartEdit) {
    selectedRange = edit.selectedRange
    editorEditRequest = MarkdownTextEditRequest(
      expectedText: editorBody,
      edit: edit
    )
  }

  func insertCodeBlock() {
    guard requireBodyEditingContext() else { return }
    let selected = selectedText(in: editorBody).trimmedForPublishing
    let body = selected.isEmpty ? "code" : selected
    requestUndoableBodyUpdate(
      replacingSelection(in: previewDraft, with: "```\n\(body)\n```")
    )
  }

  func insertTable() {
    guard requireBodyEditingContext() else { return }
    let table = """
      | 列 1 | 列 2 |
      | --- | --- |
      | 内容 | 内容 |
      """
    let source = editorBody as NSString
    let insertionRange = editingRange(in: source)
    let updated = replacingSelection(in: previewDraft, with: table)

    let updatedSource = updated.bodyMarkdown as NSString
    let searchStart = min(insertionRange.location, updatedSource.length)
    let searchRange = NSRange(
      location: searchStart,
      length: min(
        updatedSource.length - searchStart,
        (table as NSString).length + 2
      )
    )
    let insertedTableRange = updatedSource.range(of: table, options: [], range: searchRange)
    if insertedTableRange.location != NSNotFound {
      let firstHeaderRange = updatedSource.range(
        of: "列 1",
        options: [],
        range: insertedTableRange
      )
      if firstHeaderRange.location != NSNotFound {
        selectedRange = firstHeaderRange
      }
    }
    _ = requestUndoableBodyUpdate(updated)
  }

  func insertHorizontalRule() {
    guard requireBodyEditingContext() else { return }
    requestUndoableBodyUpdate(replacingSelection(in: previewDraft, with: "---"))
  }

  func insertInternalLink(_ suggestion: MarkdownInternalLinkSuggestion) {
    guard requireBodyEditingContext() else { return }
    let markdown = MarkdownInternalLinkService.markdownLink(
      to: suggestion,
      selectedText: selectedText(in: editorBody)
    )
    guard
      requestUndoableBodyUpdate(
        replacingRawSelection(in: previewDraft, with: markdown)
      )
    else { return }
    selectionActionMessage = String(localized: "已插入站内链接：\(suggestion.title)")
  }

  func insertSnippet(_ snippet: MarkdownSnippet) {
    guard requireBodyEditingContext() else { return }
    let markdown = MarkdownSnippetLibraryService.expandedMarkdown(for: snippet, draft: previewDraft)
    guard
      requestUndoableBodyUpdate(
        replacingSelection(in: previewDraft, with: markdown)
      )
    else { return }
    let kindName =
      snippet.kind == .articleTemplate
      ? String(localized: "文章模板") : String(localized: "正文片段")
    selectionActionMessage = String(localized: "已插入\(kindName)：\(snippet.title)")
  }

  @discardableResult
  func requireBodyEditingContext() -> Bool {
    guard isFrontMatterSelection else { return true }
    let message = String(localized: "请先将光标移到 Markdown 正文。")
    selectionActionMessage = message
    EditorAccessibilityAnnouncementCenter.announce(message, priority: .high)
    NSSound.beep()
    return false
  }

  func selectDiagnostic(_ diagnostic: MarkdownInlineDiagnostic) {
    selectedRange = clamped(diagnostic.range, length: (editorBody as NSString).length)
    EditorAccessibilityAnnouncementCenter.announce(
      "已定位：\(diagnostic.title)",
      priority: .high
    )
  }

  func applyDiagnosticQuickFix(_ diagnostic: MarkdownInlineDiagnostic) {
    guard let edit = MarkdownInlineDiagnosticService.quickFix(for: diagnostic, in: editorBody)
    else {
      selectionActionMessage = String(localized: "这项诊断没有可自动应用的修复。")
      return
    }
    editorEditRequest = MarkdownTextEditRequest(expectedText: editorBody, edit: edit)
    selectionActionMessage = String(localized: "已修复：\(diagnostic.title)")
  }

  func selectedText(in text: String) -> String {
    selectionEditingService.selectedText(in: text, selectedRange: selectedRange)
  }

  func editingRange(in source: NSString) -> NSRange {
    selectionEditingService.editingRange(in: source, selectedRange: selectedRange)
  }

  func activateEditorPane() {
    sceneCommandRouter.registerMarkdownEditor(commandActions, owner: sceneCommandOwnerID)
    syncActiveEditorSelection()
  }

  func syncActiveEditorSelection() {
    // The Store remains a compatibility bridge. A background composer may
    // retain its local caret, but it must never replace the key window's
    // selection or clear it while switching front-matter fields.
    guard isActiveEditorPane, workspaceWindowIsKey,
      let windowID = workspaceWindowSession?.windowID
    else { return }
    guard !isFrontMatterSelection else {
      store.clearActiveEditorSelection(
        for: draft.id,
        windowID: windowID
      )
      return
    }
    let source = editorBody as NSString
    let range = clamped(selectedRange, length: source.length)
    let selectedText = range.length > 0 ? source.substring(with: range) : ""
    store.updateActiveEditorSelection(
      draftID: draft.id,
      windowID: windowID,
      selectedRange: range,
      selectedText: selectedText,
      bodyUTF16Count: source.length
    )
  }

  func clamped(_ range: NSRange, length: Int) -> NSRange {
    selectionEditingService.clamped(range, length: length)
  }

  func formatChineseTypography() {
    guard requireBodyEditingContext() else { return }
    let service = ChineseTypographyFormattingService()
    let edit = service.formattingEdit(in: editorBody, selectedRange: selectedRange)
    guard let edit else {
      selectionActionMessage = String(localized: "当前正文排版已符合规范。")
      return
    }
    applyAdvancedMarkdownEdit(edit)
    selectionActionMessage = String(localized: "已完成中英文排版规范化（盘古间距）。")
    EditorAccessibilityAnnouncementCenter.announce("已完成中英文排版规范化。")
  }

  func copyForWeChatAndZhihu() {
    guard editorSessionState.commandTarget.flushPendingWrites(for: draft.id) else {
      selectionActionMessage = String(localized: "请先完成当前输入，再复制富文本。")
      EditorAccessibilityAnnouncementCenter.announce(selectionActionMessage, priority: .high)
      return
    }
    // The binding may have flushed just before this command while the
    // composer's onChange observer is still queued. Read the drained document.
    let profile = activeProfile
    let parts = frontMatterEditingService.splitDocument(editorDocument, profile: profile)
    let metadata = parts.map {
      frontMatterEditingService.applying($0.frontMatter, to: draft, profile: profile)
    }
    guard frontMatterIssue == nil, editorSessionState.invalidFrontMatterBaseBodyMarkdown == nil,
      let parts, let metadata, metadata.isValid
    else {
      selectionActionMessage = String(localized: "文章信息格式有误，请修正后再复制。")
      EditorAccessibilityAnnouncementCenter.announce(selectionActionMessage, priority: .high)
      return
    }
    let success = WeChatRichTextCopyService.copyToPasteboard(
      markdown: parts.bodyMarkdown,
      title: metadata.draft.title,
      pasteboard: richTextCopyPasteboard
    )
    if success {
      selectionActionMessage = String(localized: "已复制微信公众号/知乎排版富文本，可直接粘贴！")
      EditorAccessibilityAnnouncementCenter.announce("已复制微信公众号与知乎排版格式到剪贴板。")
    } else {
      selectionActionMessage = String(localized: "富文本复制失败，请重试。")
    }
  }
}

struct MarkdownPendingOutlineEdit {
  let requestID: UUID
  let draftID: UUID
  let bodyRevision: UInt64
  let successMessage: String
}

extension MacMarkdownComposerView {
  func prepareOutlineAction(_ item: MarkdownOutlineItem) -> Bool {
    guard isOutlineSnapshotCurrent,
      editorEditRequest == nil,
      editorSessionState.commandTarget.flushPendingWrites(for: draft.id),
      frontMatterIssue == nil,
      editorSessionState.invalidFrontMatterBaseBodyMarkdown == nil,
      editorSessionState.liveBodyMarkdown == editorBody,
      store.draftBodyEditorBuffer(for: draft.id).revision == editorBodyRevision,
      outlineService.outline(in: editorBody, scansPublicRisk: false).contains(where: {
        $0.headingRange == item.headingRange && $0.sectionRange == item.sectionRange
          && $0.title == item.title && $0.level == item.level
      })
    else {
      selectionActionMessage = String(localized: "章节已变化，请刷新大纲后重试。")
      return false
    }
    return true
  }

  func reorderOutlineSection(
    _ item: MarkdownOutlineItem, target: MarkdownOutlineItem,
    placement: MarkdownOutlineDropPlacement, expectedRevision: UInt64
  ) -> Bool {
    guard prepareOutlineAction(item), editorBodyRevision == expectedRevision,
      let edit = outlineService.reorderSectionEdit(
        in: editorBody, item: item, target: target, placement: placement)
    else { return false }
    applyOutlineEdit(edit, message: String(localized: "已重排章节，可撤销恢复。"))
    return true
  }

  func handleOutlineEditOutcome(_ outcome: MarkdownTextEditRequestOutcome) {
    guard let pending = pendingOutlineEdit, pending.requestID == outcome.id else { return }
    pendingOutlineEdit = nil
    guard draft.id == pending.draftID else { return }
    selectionActionMessage =
      outcome.wasApplied
      ? pending.successMessage : String(localized: "章节已变化，请刷新大纲后重试。")
    EditorAccessibilityAnnouncementCenter.announce(selectionActionMessage)
    scheduleMarkdownAnalysis(immediate: true, includeOutline: true)
  }
}
