import Foundation
import PublishingMarkdownCore

struct MarkdownPendingFindReplacement {
  let requestID: UUID
  let draftID: UUID
  let selection: MarkdownFindScopeSnapshot?
  let edit: MarkdownSmartEdit
  let count: Int

  func rebasedSelection(bodyRevision: UInt64, body: String) -> MarkdownFindScopeSnapshot? {
    guard let selection, bodyRevision == selection.bodyRevision &+ 1,
      edit.replacedRange.location >= selection.range.location,
      NSMaxRange(edit.replacedRange) <= NSMaxRange(selection.range)
    else { return nil }
    let relativeRange = NSRange(
      location: edit.replacedRange.location - selection.range.location,
      length: edit.replacedRange.length
    )
    let selectedText = (selection.selectedText as NSString).replacingCharacters(
      in: relativeRange, with: edit.replacement
    )
    let newRange = NSRange(
      location: selection.range.location, length: (selectedText as NSString).length)
    let result = MarkdownFindScopeSnapshot(
      draftID: draftID, bodyRevision: bodyRevision, range: newRange, selectedText: selectedText
    )
    return result.isValid(for: draftID, bodyRevision: bodyRevision, body: body) ? result : nil
  }
}

extension MacMarkdownComposerView {
  func enqueueFindReplacement(edit: MarkdownSmartEdit, count: Int, expectedBody: String) {
    guard editorSessionState.liveBodyRevision == editorBodyRevision else {
      findReplaceMessage = String(localized: "正文正在同步，请稍后重试。")
      return
    }
    let request = MarkdownTextEditRequest(expectedText: expectedBody, edit: edit)
    pendingFindReplacement = MarkdownPendingFindReplacement(
      requestID: request.id, draftID: draft.id,
      selection: findScope == .selection ? findScopeSnapshot : nil,
      edit: edit, count: count
    )
    editorEditRequest = request
  }

  func handleFindReplacementOutcome(_ outcome: MarkdownTextEditRequestOutcome) {
    guard let pending = pendingFindReplacement, pending.requestID == outcome.id else { return }
    pendingFindReplacement = nil
    guard pending.draftID == draft.id else { return }
    if outcome.wasApplied {
      // Rebase only after AppKit acknowledges this exact request. An extra
      // live edit advances the revision again and deliberately rejects it.
      if pending.selection != nil {
        findScopeSnapshot = pending.rebasedSelection(
          bodyRevision: editorSessionState.liveBodyRevision,
          body: editorSessionState.liveBodyMarkdown
        )
      }
      syncEditorBodyFromStore()
      refreshFindMatchSnapshot()
      findReplaceMessage = String(format: String(localized: "已替换 %d 处，可撤销。"), pending.count)
    } else {
      findReplaceMessage = String(localized: "正文已变化，未应用替换。请重新预览。")
    }
  }
}

enum MarkdownBatchReplaceHelper {
  static func regexValidationMessage(query: String, usesRegularExpression: Bool) -> String? {
    guard usesRegularExpression, !query.isEmpty else { return nil }
    do {
      _ = try NSRegularExpression(pattern: query)
      return nil
    } catch {
      return String(localized: "查找正则表达式语法无效，请检查括号或转义字符。")
    }
  }

  static func filteredPreviews(
    _ previews: [MarkdownBatchReplacePreview],
    searchText: String,
    applicableOnly: Bool
  ) -> [MarkdownBatchReplacePreview] {
    let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    return previews.filter { preview in
      if applicableOnly && !preview.canApply {
        return false
      }
      guard !trimmed.isEmpty else { return true }
      return preview.title.localizedCaseInsensitiveContains(trimmed)
    }
  }

  static func planInBackground(
    documents: [MarkdownBatchReplaceDocument],
    query: String,
    replacement: String,
    options: MarkdownFindOptions,
    expectedOriginals: [MarkdownBatchReplaceOriginalSnapshot] = []
  ) async throws -> MarkdownBatchReplacePlan {
    let worker = Task.detached(priority: .userInitiated) {
      try MarkdownBatchFindReplacePlanningService().plan(
        documents: documents,
        query: query,
        replacement: replacement,
        options: options,
        expectedOriginals: expectedOriginals
      )
    }
    return try await withTaskCancellationHandler {
      try await worker.value
    } onCancel: {
      worker.cancel()
    }
  }
}

struct MarkdownBatchReplacePreviewPresentation: Equatable {
  let statusText: String
  let sourceExcerpt: String?

  init(preview: MarkdownBatchReplacePreview) {
    switch preview.status {
    case .ready:
      statusText = "\(preview.matchCount) 处匹配"
    case .noMatches:
      statusText = "无匹配"
    case .noChange:
      statusText = "替换后无变化"
    case .conflict(.duplicateDocumentIdentifier):
      statusText = "文章标识重复"
    case .conflict(.duplicateBaselineSnapshot):
      statusText = "预览快照重复"
    case .conflict(.sourceChangedSincePreview):
      statusText = "正文已变化"
    }

    guard let firstRange = preview.matchRanges.first else {
      sourceExcerpt = nil
      return
    }
    let source = preview.originalSnapshot.markdown as NSString
    guard firstRange.location >= 0, NSMaxRange(firstRange) <= source.length else {
      sourceExcerpt = nil
      return
    }
    let surrounding = source.paragraphRange(for: firstRange)
    let raw = source.substring(with: surrounding)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    sourceExcerpt = raw.count > 180 ? "\(raw.prefix(177))…" : raw
  }
}
