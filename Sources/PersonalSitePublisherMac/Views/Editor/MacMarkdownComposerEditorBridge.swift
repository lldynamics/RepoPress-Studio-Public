import AppKit
import PublishingCoreSupport
import PublishingMarkdownCore
import PublishingWorkbenchCore
import SwiftUI

extension MacMarkdownComposerView {
  var previewDraft: ArticleDraft {
    var updated = draft
    updated.bodyMarkdown = editorBody
    return updated
  }

  var editorBufferRevision: UInt64 {
    editorState.draftBodyEditorBuffer(for: draft.id).revision
  }

  func stageEditorBody(replacingBaseBody baseBodyMarkdown: String) {
    if MarkdownSourceEquality.matches(editorSessionState.liveBodyMarkdown, editorBody) {
      if editorBodyRevision != editorSessionState.liveBodyRevision {
        editorBodyRevision = editorSessionState.liveBodyRevision
      }
      return
    }
    guard
      let result = store.stageDraftBody(
        editorBody,
        for: draft.id,
        baseRevision: editorBodyRevision,
        replacingBaseBody: baseBodyMarkdown,
        notifyEditorObservers: false,
        preserveRejectedBody: true
      )
    else {
      return
    }

    if !result.wasAccepted {
      preserveRejectedEditorBody(
        editorBody, baseRevision: editorBodyRevision,
        currentRevision: result.buffer.revision, recovery: result.conflictRecovery
      )
    }
    editorBodyRevision = result.buffer.revision
    editorSessionState.liveBodyMarkdown = result.buffer.bodyMarkdown
    editorSessionState.liveBodyRevision = result.buffer.revision
    if result.wasAccepted {
      workspaceWindowSession?.writingTabsState.promotePreviewTabIfNeeded(draft.id)
      return
    }

    editorSessionState.markdownCursorContextService.invalidateCache()
    editorBody = result.buffer.bodyMarkdown
  }

  /// Stages the NSTextView's body immediately while leaving the published
  /// editor Binding untouched until its coalesced flush. The live revision is
  /// the optimistic base for the next keystroke, so a true multi-window
  /// conflict cannot be silently rebased over another writer.
  func handleLiveEditorBodyChange(from previousBody: String, to updatedBody: String) {
    if !MarkdownSourceEquality.matches(previousBody, updatedBody) && !isFocusModeActive {
      workspaceWindowSession?.collapseInspectorForBodyEditing(draftID: draft.id)
    }
    guard frontMatterIssue == nil else { return }
    guard
      let result = store.stageDraftBody(
        updatedBody,
        for: draft.id,
        baseRevision: editorSessionState.liveBodyRevision,
        replacingBaseBody: previousBody,
        notifyEditorObservers: false,
        preserveRejectedBody: true
      )
    else {
      return
    }

    if !result.wasAccepted {
      preserveRejectedEditorBody(
        updatedBody, baseRevision: editorSessionState.liveBodyRevision,
        currentRevision: result.buffer.revision, recovery: result.conflictRecovery
      )
    }
    editorSessionState.liveBodyRevision = result.buffer.revision
    guard result.wasAccepted else {
      editorSessionState.liveBodyMarkdown = result.buffer.bodyMarkdown
      editorSessionState.markdownCursorContextService.invalidateCache()
      editorBody = result.buffer.bodyMarkdown
      editorBodyRevision = result.buffer.revision
      synchronizeDocumentBodyFromBuffer(previousBody: previousBody)
      return
    }

    if !MarkdownSourceEquality.matches(previousBody, updatedBody) {
      workspaceWindowSession?.writingTabsState.promotePreviewTabIfNeeded(draft.id)
    }
    editorSessionState.liveBodyMarkdown = updatedBody
    // A burst ending at the original document has no text binding change.
    _ = editorSessionState.acknowledgeLiveBuffer(result.buffer)
  }

  func handleEditorBodyChange(
    from previousBody: String,
    to updatedBody: String
  ) {
    // SwiftUI may deliver a queued observer snapshot after the session state
    // has moved on. Rebuilding the document from that snapshot would pair an
    // old body with the current document and feed stale text back to AppKit.
    guard frontMatterIssue == nil, MarkdownSourceEquality.matches(updatedBody, editorBody) else {
      return
    }
    if !foldedBodyHeadingLocations.isEmpty {
      foldedBodyHeadingLocations =
        MarkdownBodySectionFoldingService.remappedFoldedHeadingLocations(
          previousMarkdown: previousBody,
          updatedMarkdown: updatedBody,
          foldedHeadingLocations: foldedBodyHeadingLocations
        )
    }
    syncActiveEditorSelection()
    stageEditorBody(replacingBaseBody: previousBody)
    refreshFindMatchSnapshot()
    synchronizeDocumentBodyFromBuffer(previousBody: previousBody)
    scheduleMarkdownAnalysis(isAutomatic: true)
    refreshMarkdownCursorContextSnapshot()
    saveCurrentEditorSession()
  }

  func handleCanonicalFrontMatterChange(_ updatedFrontMatter: String) {
    guard frontMatterIssue == nil else { return }
    if ignoredCanonicalFrontMatter == updatedFrontMatter {
      ignoredCanonicalFrontMatter = nil
    } else {
      synchronizeDocumentFrontMatter(updatedFrontMatter)
    }
  }

  func syncEditorBodyFromStore(force: Bool = false) {
    guard force || frontMatterIssue == nil else { return }
    let buffer = editorState.draftBodyEditorBuffer(for: draft.id)
    guard force || buffer.revision != editorBodyRevision else { return }
    // The live text view owns the next coalesced document binding flush.
    if !force && editorSessionState.acknowledgeLiveBuffer(buffer) { return }
    let previousBody = editorBody
    editorSessionState.markdownCursorContextService.invalidateCache()
    editorBody = buffer.bodyMarkdown
    editorBodyRevision = buffer.revision
    editorSessionState.liveBodyMarkdown = buffer.bodyMarkdown
    editorSessionState.liveBodyRevision = buffer.revision
    // A file conversion can replace both the body image URL and its cover
    // metadata. Keep the document at this same revision before the queued
    // front-matter observer can combine new metadata with the previous body.
    synchronizeDocumentBodyFromBuffer(previousBody: previousBody)
    refreshFindMatchSnapshot()
    refreshMarkdownCursorContextSnapshot()
  }

  func applyEditorDocument(from previousDocument: String, to document: String) {
    // The modifier's callback carries a value snapshot. Ignore it if a newer
    // document has already been installed in the shared session state.
    guard MarkdownSourceEquality.matches(document, editorDocument) else { return }
    // Keyboard edits normally change only the body. Reuse the previous
    // front-matter boundary instead of normalizing and splitting the entire
    // document once for the document binding and again for the body binding.
    if frontMatterIssue == nil,
      let bodyOnlyEdit = bodyOnlyDocumentEdit(
        from: previousDocument,
        to: document
      )
    {
      editorDocumentBodyOffsetCache = bodyOnlyEdit.bodyUTF16Offset
      if !MarkdownSourceEquality.matches(bodyOnlyEdit.bodyMarkdown, editorBody) {
        editorBody = bodyOnlyEdit.bodyMarkdown
      }
      return
    }

    guard
      let parts = frontMatterEditingService.splitDocument(
        document,
        profile: activeProfile
      )
    else {
      beginInvalidFrontMatterRecoveryIfNeeded()
      frontMatterIssue = .invalidDelimiter
      // The body boundary is unknowable while the delimiter is invalid.
      // Preserve the last valid offset/body and save only the complete raw
      // document in the editor-session recovery record.
      saveCurrentEditorSession()
      return
    }
    let metadataResult = frontMatterEditingService.applying(
      parts.frontMatter,
      to: draft,
      profile: activeProfile
    )
    guard metadataResult.isValid else {
      beginInvalidFrontMatterRecoveryIfNeeded()
      frontMatterIssue = metadataResult.issue
      saveCurrentEditorSession()
      return
    }

    let wasRecoveringInvalidDocument =
      frontMatterIssue != nil
      || editorSessionState.invalidFrontMatterBaseBodyMarkdown != nil
    if wasRecoveringInvalidDocument,
      !MacMarkdownFrontMatterRecoveryConflictPolicy.hasMatchingMetadataRevision(
        baseline: editorSessionState.invalidFrontMatterBaseMetadataRevision,
        current: draft.editorMetadataRevision
      )
    {
      frontMatterIssue = .concurrentBodyChange
      selectionActionMessage = String(
        localized: "另一窗口已修改文章信息；恢复原文仍保留，请复制原文后决定如何合并。"
      )
      EditorAccessibilityAnnouncementCenter.announce(selectionActionMessage)
      saveCurrentEditorSession()
      return
    }
    if wasRecoveringInvalidDocument,
      !stageRecoveredFrontMatterBody(parts.bodyMarkdown)
    {
      frontMatterIssue = .concurrentBodyChange
      selectionActionMessage = String(
        localized: "另一窗口已修改正文；恢复原文仍保留，请复制原文后决定如何合并。"
      )
      EditorAccessibilityAnnouncementCenter.announce(selectionActionMessage)
      saveCurrentEditorSession()
      return
    }

    frontMatterIssue = nil
    editorDocumentBodyOffsetCache = parts.bodyUTF16Offset
    if metadataResult.draft != draft {
      ignoredCanonicalFrontMatter = frontMatterEditingService.render(
        draft: metadataResult.draft,
        profile: activeProfile
      )
      draft = metadataResult.draft
    }
    if !MarkdownSourceEquality.matches(parts.bodyMarkdown, editorBody) {
      editorBody = parts.bodyMarkdown
    }
    editorSessionState.invalidFrontMatterBaseBodyMarkdown = nil
    editorSessionState.invalidFrontMatterBaseBodyRevision = nil
    editorSessionState.invalidFrontMatterBaseMetadataRevision = nil
    saveCurrentEditorSession()
  }

  private func beginInvalidFrontMatterRecoveryIfNeeded() {
    guard editorSessionState.invalidFrontMatterBaseBodyMarkdown == nil else { return }
    editorSessionState.invalidFrontMatterBaseBodyMarkdown =
      editorSessionState.liveBodyMarkdown
    editorSessionState.invalidFrontMatterBaseBodyRevision =
      editorSessionState.liveBodyRevision
    editorSessionState.invalidFrontMatterBaseMetadataRevision = draft.editorMetadataRevision
  }

  private func stageRecoveredFrontMatterBody(_ recoveredBody: String) -> Bool {
    let baseBody = editorSessionState.invalidFrontMatterBaseBodyMarkdown ?? editorBody
    guard
      let result = store.stageRecoveredDraftBody(
        recoveredBody,
        for: draft.id,
        matchingBaseBody: baseBody,
        notifyEditorObservers: false
      ),
      result.wasAccepted
    else {
      return false
    }

    editorBodyRevision = result.buffer.revision
    editorSessionState.liveBodyMarkdown = result.buffer.bodyMarkdown
    editorSessionState.liveBodyRevision = result.buffer.revision
    return true
  }

  private func bodyOnlyDocumentEdit(
    from previousDocument: String,
    to updatedDocument: String
  ) -> (bodyMarkdown: String, bodyUTF16Offset: Int)? {
    let bodyUTF16Offset = editorDocumentBodyOffsetCache
    guard
      let previousPrefix = MarkdownDocumentBodyBoundary.prefix(
        in: previousDocument, bodyUTF16Offset: bodyUTF16Offset, matchingBody: editorBody
      )
    else { return nil }

    let updatedSource = updatedDocument as NSString
    guard updatedSource.length >= bodyUTF16Offset else { return nil }
    guard
      MarkdownSourceEquality.matches(updatedSource.substring(to: bodyUTF16Offset), previousPrefix)
    else {
      return nil
    }

    return (
      bodyMarkdown: updatedSource.substring(from: bodyUTF16Offset),
      bodyUTF16Offset: bodyUTF16Offset
    )
  }

  static func documentBodyMatches(_ body: String, in document: String, atUTF16Offset offset: Int)
    -> Bool
  {
    let source = document as NSString
    guard offset >= 0, offset <= source.length else { return false }
    let range = NSRange(location: offset, length: source.length - offset)
    return range.length == (body as NSString).length
      && source.compare(body, options: .literal, range: range) == .orderedSame
  }

  func synchronizeDocumentBodyFromBuffer(previousBody: String? = nil) {
    guard frontMatterIssue == nil else { return }
    // Keyboard edits arrive with the exact body that was previously rendered.
    // Replacing that suffix preserves front matter without reparsing the whole
    // document or rebuilding its front-matter model on every keystroke.
    if Self.documentBodyMatches(
      editorBody, in: editorDocument, atUTF16Offset: editorDocumentBodyOffsetCache)
    {
      return
    }

    if let previousBody,
      let prefix = MarkdownDocumentBodyBoundary.prefix(
        in: editorDocument, bodyUTF16Offset: editorDocumentBodyOffsetCache,
        matchingBody: previousBody
      )
    {
      let updatedDocument = prefix + editorBody
      guard !MarkdownSourceEquality.matches(editorDocument, updatedDocument) else { return }
      editorDocument = updatedDocument
      return
    }

    // Keep a defensive fallback for external edits, draft switches and an
    // invalid document that no longer has the expected body suffix.
    guard let parts = editorDocumentParts else {
      let updatedDocument = frontMatterEditingService.composeDocument(
        frontMatter: canonicalFrontMatter,
        bodyMarkdown: editorBody
      )
      editorDocumentBodyOffsetCache =
        (updatedDocument as NSString).length
        - (editorBody as NSString).length
      editorDocument = updatedDocument
      return
    }
    guard !MarkdownSourceEquality.matches(parts.bodyMarkdown, editorBody) else { return }
    let updatedDocument = frontMatterEditingService.composeDocument(
      frontMatter: parts.frontMatter,
      bodyMarkdown: editorBody
    )
    editorDocumentBodyOffsetCache =
      (updatedDocument as NSString).length
      - (editorBody as NSString).length
    editorDocument = updatedDocument
  }

  func synchronizeDocumentFrontMatter(_ frontMatter: String) {
    let body = editorDocumentParts?.bodyMarkdown ?? editorBody
    let updatedDocument = frontMatterEditingService.composeDocument(
      frontMatter: frontMatter,
      bodyMarkdown: body
    )
    guard !MarkdownSourceEquality.matches(editorDocument, updatedDocument) else {
      frontMatterIssue = nil
      return
    }
    editorDocumentBodyOffsetCache =
      (updatedDocument as NSString).length
      - (body as NSString).length
    editorDocument = updatedDocument
    frontMatterIssue = nil
  }

  func resetEditorDocumentFromDraft() {
    ignoredCanonicalFrontMatter = nil
    frontMatterIssue = nil
    editorSessionState.invalidFrontMatterBaseBodyMarkdown = nil
    editorSessionState.invalidFrontMatterBaseBodyRevision = nil
    editorSessionState.invalidFrontMatterBaseMetadataRevision = nil
    isFrontMatterSelection = false
    editorDocument = frontMatterEditingService.renderDocument(
      draft: draft,
      profile: activeProfile,
      bodyMarkdown: editorBody
    )
    editorDocumentBodyOffsetCache =
      (editorDocument as NSString).length
      - (editorBody as NSString).length
  }

  @discardableResult
  func applyDraftUpdate(_ updated: ArticleDraft) -> Bool {
    guard
      let result = store.replaceDraftBody(
        updated.bodyMarkdown,
        for: updated.id,
        expectedRevision: editorBodyRevision,
        notifyEditorObservers: false
      )
    else { return false }
    editorBody = result.buffer.bodyMarkdown
    editorBodyRevision = result.buffer.revision
    editorSessionState.liveBodyMarkdown = result.buffer.bodyMarkdown
    editorSessionState.liveBodyRevision = result.buffer.revision
    refreshMarkdownCursorContextSnapshot()
    guard result.wasAccepted else {
      selectionActionMessage = String(localized: "另一窗口已更新正文，刚才的编辑命令未应用；已同步到最新版本。")
      return false
    }
    draft = updated
    return true
  }

  /// Routes programmatic body-only changes through the live `NSTextView`.
  /// AppKit then registers the edit in the same undo stack as keyboard input.
  @discardableResult
  func requestUndoableBodyUpdate(
    _ updated: ArticleDraft,
    selectionOverride: NSRange? = nil
  ) -> Bool {
    guard updated.id == draft.id else { return false }
    guard
      let edit = MarkdownTextMutationService.edit(
        from: editorBody,
        to: updated.bodyMarkdown,
        selectedRange: selectionOverride ?? selectedRange
      )
    else {
      return MarkdownSourceEquality.matches(updated.bodyMarkdown, editorBody)
    }
    editorEditRequest = MarkdownTextEditRequest(
      expectedText: editorBody,
      edit: edit
    )
    return true
  }

  @discardableResult
  func insertKnowledgeMarkdown(
    _ markdown: String,
    at range: NSRange,
    citation: KnowledgeCitation? = nil
  ) -> Bool {
    guard requireBodyEditingContext() else { return false }
    let normalized = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
    let source = editorBody as NSString
    guard !normalized.isEmpty,
      range.location >= 0,
      range.length >= 0,
      range.location <= source.length,
      NSMaxRange(range) <= source.length
    else {
      return false
    }

    let before = source.substring(with: NSRange(location: 0, length: range.location))
    let afterStart = NSMaxRange(range)
    let after = source.substring(
      with: NSRange(location: afterStart, length: source.length - afterStart)
    )
    let nl = draft.bodyMarkdown.contains("\r\n") ? "\r\n" : "\n"
    let leadingSeparator = before.isEmpty || before.last?.isNewline == true ? "" : nl + nl
    let trailingSeparator = after.isEmpty || after.first?.isNewline == true ? "" : nl + nl
    let replacement = leadingSeparator + normalized + trailingSeparator
    var updated = draft
    updated.bodyMarkdown = source.replacingCharacters(in: range, with: replacement)
    let insertionEndRange = NSRange(
      location: range.location
        + (leadingSeparator as NSString).length
        + (normalized as NSString).length,
      length: 0
    )
    guard requestUndoableBodyUpdate(updated, selectionOverride: range) else { return false }
    selectedRange = insertionEndRange
    if let citation {
      Task {
        await store.knowledge.recordBacklinks(
          citations: [citation],
          target: KnowledgeBacklinkTarget(
            kind: .articleDraft,
            id: draft.id.uuidString,
            title: draft.title.nilIfEmpty ?? "当前文章",
            location: "正文"
          )
        )
      }
    }
    selectionActionMessage = String(localized: "已从资料库插入引用块。")
    return true
  }

  func applyEditorFocusRequest() {
    guard let request = editorState.editorFocusRequest, request.draftID == draft.id,
      workspaceWindowSession?.consumeEditorFocusRequest(request.id) ?? true
    else {
      return
    }

    if request.field == "handoff" {
      guard let item = store.makeBrowserWorkbenchSession().writingHandoff(), item.fromBrowser,
        item.draftID == draft.id, item.version == request.query,
        editorBody.utf8.elementsEqual(store.draftBodyEditorBuffer(for: draft.id).bodyMarkdown.utf8),
        let caret = item.nativeCaret(in: editorBody)
      else {
        selectionActionMessage = String(localized: "文章或续写位置已更新，请重新查看。")
        return
      }
      focusMarkdownText(
        for: request.id, selectedRange: NSRange(location: caret, length: 0),
        message: String(localized: "已定位到浏览器上次保存的位置。"))
      return
    }

    if request.field == "title" {
      titleFocusRequestID = request.id
      return
    }

    guard request.field == nil || request.field == "body" else {
      let field = request.field ?? String(localized: "元数据")
      selectionActionMessage = String(localized: "问题在 \(field) 字段，右侧可直接处理。")
      return
    }

    let text = editorBody as NSString
    if let requestedRange = request.selectedRange,
      requestedRange.location >= 0,
      NSMaxRange(requestedRange) <= text.length
    {
      let expectedQuery = request.query?.trimmedForPublishing
      let selectedText = text.substring(with: requestedRange)
      if expectedQuery?.isEmpty != false
        || selectedText.compare(
          expectedQuery ?? "",
          options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        ) == .orderedSame
      {
        focusMarkdownText(
          for: request.id,
          selectedRange: requestedRange,
          message: String(localized: "已定位到正文匹配内容。")
        )
        return
      }
    }

    if let query = request.query?.trimmedForPublishing, !query.isEmpty {
      let range = text.range(
        of: query,
        options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
      )
      if range.location != NSNotFound {
        focusMarkdownText(
          for: request.id,
          selectedRange: range,
          message: String(localized: "已定位到正文匹配内容。")
        )
        return
      }
    }

    focusMarkdownText(
      for: request.id,
      selectedRange: NSRange(location: 0, length: 0),
      message: String(localized: "已定位到正文。")
    )
  }

  func focusMarkdownText(
    for requestID: UUID,
    selectedRange: NSRange,
    message: String
  ) {
    self.selectedRange = selectedRange
    markdownTextFocusRequest = MarkdownTextFocusRequest(
      id: requestID,
      selectedRange: selectedRange
    )
    selectionActionMessage = message
  }
}
