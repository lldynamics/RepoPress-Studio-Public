import AppKit
import Foundation
import PublishingWorkbenchCore
import SwiftUI

/// A single, keyboard-discoverable editor overlay for the active structured
/// hunk. It intentionally creates no per-hunk view hierarchy.
struct EditorAIReviewHunkPresentation: Equatable {
  let id: String
  let originalRange: NSRange
  let originalText: String
  let replacementText: String
  let reason: String
}

/// The editor prepares this once per render pass and shares it with both the
/// AppKit decoration and the SwiftUI review controls.
struct EditorAIReviewPresentation {
  let session: AIInlineStructuredEditReviewSession
  let hunk: EditorAIReviewHunkPresentation
  let position: (current: Int, total: Int)
  let decision: AIStructuredEditDecision

  var textViewPresentation: MarkdownEditorInlineAIReviewPresentation {
    MarkdownEditorInlineAIReviewPresentation(
      hunkID: hunk.id,
      bodyRange: hunk.originalRange,
      replacementText: hunk.replacementText
    )
  }
}

/// A real responder lets Tab and a click enter review without taking focus from the editor
/// when a suggestion arrives. Only the focused control handles these keys.
private struct EditorAIReviewKeyboardButton: NSViewRepresentable {
  let onShortcut: (EditorAIReviewShortcut) -> Void

  func makeNSView(context: Context) -> ReviewButton {
    let button = ReviewButton()
    button.title = String(localized: "键盘审阅")
    button.image = NSImage(systemSymbolName: "keyboard", accessibilityDescription: nil)
    button.imagePosition = .imageLeading
    button.bezelStyle = .rounded
    button.controlSize = .small
    button.setAccessibilityIdentifier("editor-ai-review-keyboard")
    button.target = button
    button.action = #selector(ReviewButton.focusForReview)
    return button
  }

  func updateNSView(_ button: ReviewButton, context: Context) {
    button.isEnabled = context.environment.isEnabled
    button.onShortcut = onShortcut
  }

  final class ReviewButton: NSButton {
    var onShortcut: ((EditorAIReviewShortcut) -> Void)?
    private var keyMonitor: Any?
    override var acceptsFirstResponder: Bool { isEnabled }

    @objc func focusForReview() {
      window?.makeFirstResponder(self)
    }

    override func becomeFirstResponder() -> Bool {
      guard super.becomeFirstResponder() else { return false }
      guard keyMonitor == nil else { return true }
      // SwiftUI can dispatch the chat Send equivalent before a child receives keyDown.
      // Intercept only while this button holds focus, before window equivalents run.
      keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
        let consumed = MainActor.assumeIsolated { self?.handle(event) == true }
        return consumed ? nil : event
      }
      bezelColor = .controlAccentColor
      return true
    }

    override func resignFirstResponder() -> Bool {
      guard super.resignFirstResponder() else { return false }
      stopReviewKeys()
      return true
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
      if newWindow !== window { stopReviewKeys() }
      super.viewWillMove(toWindow: newWindow)
    }

    private func stopReviewKeys() {
      if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
      keyMonitor = nil
      bezelColor = nil
    }

    private func handle(_ event: NSEvent) -> Bool {
      guard let window, window.isVisible, window.firstResponder === self, event.window === window,
        NSApp.keyWindow == nil || NSApp.keyWindow === window,
        window.attachedSheet == nil, isEnabled, !isHiddenOrHasHiddenAncestor,
        let shortcut = EditorAIReviewShortcut(event: event)
      else { return false }
      if !event.isARepeat { onShortcut?(shortcut) }
      return true
    }
  }
}

enum EditorAIReviewShortcut {
  case previous, next, accept, reject, apply, exit

  init?(event: NSEvent) {
    guard event.type == .keyDown, let key = event.charactersIgnoringModifiers?.lowercased() else {
      return nil
    }
    let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
    if flags == .command && key == "\r" {
      self = .apply
      return
    }
    guard flags.isEmpty else { return nil }
    switch key {
    case "k": self = .previous
    case "j": self = .next
    case "y": self = .accept
    case "n": self = .reject
    case "\u{1B}": self = .exit
    default: return nil
    }
  }
}

struct EditorAIReviewBar: View {
  let hunk: EditorAIReviewHunkPresentation
  let position: (current: Int, total: Int)
  let decision: AIStructuredEditDecision
  let decisionSummary: AIInlineStructuredEditDecisionSummary
  let onPrevious: () -> Void
  let onNext: () -> Void
  let onAccept: () -> Void
  let onReject: () -> Void
  let onAcceptAll: () -> Void
  let onRejectAll: () -> Void
  let onApply: () -> Void
  let onExit: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Label("AI 修改审阅 \(position.current)/\(position.total)", systemImage: "text.badge.checkmark")
          .font(.workbenchBody.weight(.semibold))
        Spacer()
        EditorAIReviewKeyboardButton(onShortcut: performShortcut)
          .fixedSize()
          .help("聚焦后使用审阅快捷键，返回正文即可继续输入。")
        Button("退出", action: onExit)
          .accessibilityIdentifier("editor-ai-review-exit")
      }
      Text("K 上一项 · J 下一项 · Y 选择 · N 跳过 · ⌘↩ 应用所选 · Esc 退出")
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("editor-ai-review-key-hints")
      Text(hunk.reason)
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
        .lineLimit(2)
      Label(decisionLabel, systemImage: decisionIcon)
        .font(.workbenchMetadata.weight(.medium))
        .foregroundStyle(decisionColor)
      Text(
        "待处理 \(decisionSummary.pending.formatted()) · 已接受 \(decisionSummary.accepted.formatted()) · 已拒绝 \(decisionSummary.rejected.formatted())"
      )
      .font(.workbenchMetadata)
      .foregroundStyle(.workbenchSecondary)
      AIChangeComparisonView(
        before: hunk.originalText,
        after: hunk.replacementText
      )
      .reviewingAIRewrite(
        AIRewriteReview(before: hunk.originalText, after: hunk.replacementText)
      )
      HStack {
        Button(action: onPrevious) { Label("上一个", systemImage: "chevron.up") }
          .accessibilityIdentifier("editor-ai-review-previous")
        Button(action: onNext) { Label("下一个", systemImage: "chevron.down") }
          .accessibilityIdentifier("editor-ai-review-next")
        Spacer()
        Button(action: onReject) { Label("取消选择", systemImage: "xmark") }
          .tint(decision == .rejected ? WorkbenchTheme.risk : nil)
          .accessibilityIdentifier("editor-ai-review-reject")
        Button(action: onAccept) { Label("选择应用", systemImage: "checkmark") }
          .tint(decision == .accepted ? WorkbenchTheme.success : nil)
          .accessibilityIdentifier("editor-ai-review-accept")
      }
      HStack {
        Button("选择全部修改", action: onAcceptAll)
          .accessibilityIdentifier("editor-ai-review-accept-all")
        Button("取消全部选择", action: onRejectAll)
          .accessibilityIdentifier("editor-ai-review-reject-all")
        Spacer()
        Button(action: onApply) { Label("应用所选修改", systemImage: "checkmark.seal") }
          .workbenchProminentActionStyle()
          .accessibilityIdentifier("editor-ai-review-apply")
      }
    }
    .padding(WorkbenchSpacing.card)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.panel))
    .overlay(
      RoundedRectangle(cornerRadius: WorkbenchCornerRadius.panel).stroke(
        WorkbenchTheme.success.opacity(0.25))
    )
    .accessibilityElement(children: .contain)
    .accessibilityLabel("编辑器内 AI 修改审阅")
    .accessibilityValue(decisionLabel)
  }

  private func performShortcut(_ shortcut: EditorAIReviewShortcut) {
    switch shortcut {
    case .previous: onPrevious()
    case .next: onNext()
    case .accept: onAccept()
    case .reject: onReject()
    case .apply: onApply()
    case .exit: onExit()
    }
  }

  private var decisionLabel: String {
    switch decision {
    case .pending: "当前修改待选择是否应用"
    case .accepted: "当前修改已选择应用"
    case .rejected: "当前修改未选择应用"
    }
  }

  private var decisionIcon: String {
    switch decision {
    case .pending: "circle.dashed"
    case .accepted: "checkmark.circle.fill"
    case .rejected: "xmark.circle.fill"
    }
  }

  private var decisionColor: Color {
    switch decision {
    case .pending: WorkbenchTheme.secondaryText
    case .accepted: WorkbenchTheme.success
    case .rejected: WorkbenchTheme.risk
    }
  }
}

extension MacMarkdownComposerView {
  var inlineStructuredEditReviewPresentation: EditorAIReviewPresentation? {
    guard let session = inlineAIReviewState.session(for: draft.id) else {
      return nil
    }
    let proposal =
      session.review.document.changes.first { $0.id == session.currentHunkID }
      ?? session.review.document.changes.first
    guard let proposal else { return nil }
    let hunk = EditorAIReviewHunkPresentation(
      id: proposal.id,
      originalRange: proposal.range.nsRange,
      originalText: proposal.originalText,
      replacementText: proposal.replacementText,
      reason: proposal.reason
    )
    let ids = session.review.document.changes.map(\.id)
    let index = session.currentHunkID.flatMap { ids.firstIndex(of: $0) } ?? 0
    return EditorAIReviewPresentation(
      session: session,
      hunk: hunk,
      position: (index + 1, ids.count),
      decision: session.review.decision(for: hunk.id)
    )
  }

  func applyInlineStructuredEditReview() {
    guard pendingInlineStructuredEditApplyRequestID == nil else { return }
    guard editorEditRequest == nil else {
      selectionActionMessage = String(localized: "请等待当前编辑操作完成后再应用 AI 修改。")
      EditorAccessibilityAnnouncementCenter.announce(selectionActionMessage)
      return
    }
    guard
      let session = aiActions.validatedInlineStructuredEditReviewSession(
        for: draft,
        body: editorBody
      )
    else {
      selectionActionMessage = String(localized: "尚未接受任何修改。")
      EditorAccessibilityAnnouncementCenter.announce(selectionActionMessage)
      return
    }
    let result: AIStructuredEditApplicationResult
    do {
      result = try AIStructuredEditReviewService.apply(session.review, to: session.sourceBody)
    } catch {
      selectionActionMessage = String(localized: "AI 修改无法应用：\(error.localizedDescription)")
      EditorAccessibilityAnnouncementCenter.announce(selectionActionMessage)
      return
    }
    guard result.hasAppliedChanges else {
      selectionActionMessage = String(localized: "尚未接受任何修改。")
      EditorAccessibilityAnnouncementCenter.announce(selectionActionMessage)
      return
    }
    guard result.finalBody != editorBody else {
      selectionActionMessage = String(localized: "接受的修改未改变正文。")
      EditorAccessibilityAnnouncementCenter.announce(selectionActionMessage)
      return
    }
    var updated = draft
    updated.bodyMarkdown = result.finalBody
    guard requestUndoableBodyUpdate(updated), let requestID = editorEditRequest?.id else {
      selectionActionMessage = String(localized: "AI 修改未能加入编辑器撤销队列。")
      EditorAccessibilityAnnouncementCenter.announce(selectionActionMessage)
      return
    }
    pendingInlineStructuredEditApplyRequestID = requestID
    selectionActionMessage = "正在应用所选修改的 AI 修改…"
  }
}
