import Foundation
import PublishingMarkdownCore

extension MacMarkdownComposerView {
  func showFindReplace() {
    syncEditorBodyFromStore()
    let wasPresented = isFindReplacePresented
    let selected = selectedText(in: editorBody).trimmedForPublishing
    if !selected.isEmpty, !selected.contains("\n") {
      findQuery = selected
    }
    isFindReplacePresented = true
    if !wasPresented {
      freezeFindSelectionScope()
    }
    findReplaceMessage = findQuery.isEmpty ? "输入查找内容。" : ""
  }

  func setFindScope(_ scope: MarkdownFindScope) {
    guard scope != .selection || currentFindScopeRange != nil || findScopeSnapshot != nil else {
      findReplaceMessage = String(localized: "打开查找时没有可用选区。")
      return
    }
    guard scope != .selection || hasUsableFindSelectionScope else {
      findReplaceMessage = String(localized: "选区已变化，请重新打开查找。")
      return
    }
    findScope = scope
    findReplaceMessage = ""
    refreshFindMatchSnapshot()
  }

  func findNext() {
    find(.next)
  }

  func findPrevious() {
    find(.previous)
  }

  func find(_ direction: MarkdownFindDirection) {
    isFindReplacePresented = true
    guard !findQuery.isEmpty else {
      findReplaceMessage = "输入查找内容。"
      EditorAccessibilityAnnouncementCenter.announceFindMessage(
        String(localized: "输入查找内容。")
      )
      return
    }
    guard !findMatchRefreshCoordinator.isPending else {
      let message = String(localized: "正在搜索…")
      findReplaceMessage = message
      EditorAccessibilityAnnouncementCenter.announceFindMessage(message)
      return
    }

    do {
      if let errorMessage = findMatchSnapshot.errorMessage {
        throw MarkdownFindReplaceError.invalidRegularExpression(errorMessage)
      }
      guard
        let result = findMatchSnapshot.result(
          selectedRange: selectedRange,
          direction: direction
        )
      else {
        findReplaceMessage = "没有找到匹配。"
        EditorAccessibilityAnnouncementCenter.announceFindMessage(
          String(localized: "没有找到匹配。")
        )
        return
      }

      selectedRange = result.range
      if result.didWrap {
        findReplaceMessage =
          direction == .next
          ? "已从开头继续查找。"
          : "已从末尾继续查找。"
      } else {
        findReplaceMessage = ""
      }
      EditorAccessibilityAnnouncementCenter.announceFindResult(
        result,
        direction: direction
      )
    } catch {
      findReplaceMessage = error.localizedDescription
      EditorAccessibilityAnnouncementCenter.announceFindMessage(
        error.localizedDescription,
        isError: true
      )
    }
  }

  func applyPendingFindReplacePreview() {
    guard let preview = pendingFindReplacePreview else { return }
    guard editorSessionState.liveBodyRevision == editorBodyRevision,
      preview.isValid(
        for: draft.id,
        bodyRevision: editorSessionState.liveBodyRevision,
        body: editorSessionState.liveBodyMarkdown
      )
    else {
      pendingFindReplacePreview = nil
      findReplaceMessage = String(localized: "正文已变化，替换预览已失效。")
      return
    }
    pendingFindReplacePreview = nil
    enqueueFindReplacement(
      edit: preview.edit,
      count: preview.replacementCount,
      expectedBody: preview.expectedBody
    )
  }

  func discardPendingFindReplacePreview() {
    pendingFindReplacePreview = nil
  }

  func replaceCurrentOrNext() {
    isFindReplacePresented = true
    guard !findQuery.isEmpty else {
      findReplaceMessage = "输入查找内容。"
      return
    }
    guard let scopeRange = currentFindScopeRange else {
      findReplaceMessage = String(localized: "选区已变化，请重新打开查找。")
      return
    }
    let body = editorBody
    let bodyRevision = editorBodyRevision
    let query = findQuery
    let replacement = replacementText
    let options = findOptions
    let requestedDraftID = draft.id
    let requestedSelection = selectedRange
    findReplaceMessage = String(localized: "正在计算替换…")
    editorSessionState.findReplacePlanningCoordinator.schedule(
      .init(
        kind: .current(selectedRange: requestedSelection), body: body,
        scopeRange: scopeRange, query: query, replacement: replacement, options: options
      )
    ) { [weak editorSessionState] result in
      guard let editorSessionState,
        requestedDraftID == draft.id,
        selectedRange == requestedSelection,
        editorSessionState.liveBodyRevision == bodyRevision,
        editorBody == body,
        findQuery == query,
        replacementText == replacement,
        findOptions == options,
        currentFindScopeRange == scopeRange
      else { return }
      switch result {
      case .current(let mutation):
        guard let mutation else {
          findReplaceMessage = "没有找到可替换内容。"
          return
        }
        enqueueFindReplacement(edit: mutation.edit, count: 1, expectedBody: body)
      case .failure(let message):
        findReplaceMessage = message
      case .preview:
        return
      }
    }
  }

  func replaceAll() {
    guard editorSessionState.liveBodyRevision == editorBodyRevision else {
      findReplaceMessage = String(localized: "正文正在同步，请稍后重试。")
      return
    }
    isFindReplacePresented = true
    guard !findQuery.isEmpty else {
      findReplaceMessage = "输入查找内容。"
      return
    }
    guard let scopeRange = currentFindScopeRange else {
      findReplaceMessage = String(localized: "选区已变化，请重新打开查找。")
      return
    }
    let body = editorBody
    let bodyRevision = editorBodyRevision
    let query = findQuery
    let replacement = replacementText
    let options = findOptions
    let scope = findScope
    let requestedDraftID = draft.id
    let requestedSelection = selectedRange
    findReplaceMessage = String(localized: "正在计算替换…")
    editorSessionState.findReplacePlanningCoordinator.schedule(
      .init(
        kind: .all(
          draftID: requestedDraftID,
          bodyRevision: bodyRevision,
          scope: scope,
          selectedRange: requestedSelection
        ),
        body: body, scopeRange: scopeRange, query: query,
        replacement: replacement, options: options
      )
    ) { [weak editorSessionState] result in
      guard let editorSessionState,
        requestedDraftID == draft.id,
        editorSessionState.liveBodyRevision == bodyRevision,
        editorBody == body,
        findQuery == query,
        replacementText == replacement,
        findOptions == options,
        findScope == scope,
        currentFindScopeRange == scopeRange
      else { return }
      switch result {
      case .preview(let preview):
        guard preview.replacementCount > 0 else {
          findReplaceMessage = "没有找到可替换内容。"
          return
        }
        pendingFindReplacePreview = preview
        findReplaceMessage = String(
          format: String(localized: "请检查 %d 处变化后确认。"), preview.replacementCount
        )
      case .failure(let message):
        findReplaceMessage = message
      case .current:
        return
      }
    }
  }
}
