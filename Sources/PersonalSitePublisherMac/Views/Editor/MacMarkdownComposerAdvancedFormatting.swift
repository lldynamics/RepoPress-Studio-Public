import AppKit
import PublishingMarkdownCore
import SwiftUI

struct MarkdownCalloutMenuItems: View {
  let onSelectCallout: (MarkdownCalloutKind) -> Void

  var body: some View {
    ForEach(MarkdownCalloutKind.allCases) { kind in
      Button {
        onSelectCallout(kind)
      } label: {
        Label(kind.localizedMenuTitle, systemImage: kind.menuSystemImage)
      }
    }
  }
}

extension MarkdownCalloutKind {
  var localizedMenuTitle: String {
    switch self {
    case .note:
      String(localized: "备注 (Note)")
    case .tip:
      String(localized: "技巧 (Tip)")
    case .important:
      String(localized: "重要 (Important)")
    case .warning:
      String(localized: "警告 (Warning)")
    case .caution:
      String(localized: "危险 (Caution)")
    case .letter:
      String(localized: "书信 (Letter)")
    }
  }

  var menuSystemImage: String {
    switch self {
    case .note:
      "info.circle"
    case .tip:
      "lightbulb"
    case .important:
      "exclamationmark.bubble"
    case .warning:
      "exclamationmark.triangle"
    case .caution:
      "flame"
    case .letter:
      "envelope"
    }
  }
}

extension MacMarkdownComposerView {
  func applyMenuAdvancedMarkdownFormatting(_ command: MarkdownAdvancedFormattingCommand) {
    if editorSessionState.commandTarget.coordinator != nil {
      guard editorSessionState.commandTarget.flushPendingWrites(for: draft.id) else {
        selectionActionMessage = String(localized: "请先完成当前输入，再应用格式。")
        EditorAccessibilityAnnouncementCenter.announce(selectionActionMessage, priority: .high)
        return
      }
    }
    applyAdvancedMarkdownFormatting(command)
  }

  func applyMenuChineseTypography() {
    if editorSessionState.commandTarget.coordinator != nil {
      guard editorSessionState.commandTarget.flushPendingWrites(for: draft.id) else {
        selectionActionMessage = String(localized: "请先完成当前输入，再执行中英文排版。")
        EditorAccessibilityAnnouncementCenter.announce(selectionActionMessage, priority: .high)
        return
      }
    }
    formatChineseTypography()
  }

  func applyMarkdownLineEditing(_ command: MarkdownLineEditingCommand) {
    guard requireBodyEditingContext() else { return }
    if MarkdownLineEditingResponderBridge.perform(command) {
      return
    }
    if editorSessionState.commandTarget.coordinator != nil {
      guard editorSessionState.commandTarget.flushPendingWrites(for: draft.id) else {
        selectionActionMessage = String(localized: "请先完成当前输入，再执行行编辑。")
        EditorAccessibilityAnnouncementCenter.announce(selectionActionMessage, priority: .high)
        return
      }
    }
    guard
      let edit = MarkdownAdvancedEditingService().lineEdit(
        in: editorBody,
        selectedRange: selectedRange,
        command: command
      )
    else {
      return
    }
    selectedRange = edit.selectedRange
    editorEditRequest = MarkdownTextEditRequest(
      expectedText: editorBody,
      edit: edit
    )
  }

  func applyMarkdownTableEditing(_ command: MarkdownTableEditingCommand) {
    guard requireBodyEditingContext() else { return }
    if MarkdownTableEditingResponderBridge.perform(command) {
      return
    }
    if editorSessionState.commandTarget.coordinator != nil {
      guard editorSessionState.commandTarget.flushPendingWrites(for: draft.id) else {
        selectionActionMessage = String(localized: "请先完成当前输入，再编辑表格。")
        EditorAccessibilityAnnouncementCenter.announce(selectionActionMessage, priority: .high)
        return
      }
    }
    guard
      let edit = MarkdownTableEditingService().edit(
        in: editorBody,
        selectedRange: selectedRange,
        command: command
      )
    else {
      return
    }
    selectedRange = edit.selectedRange
    editorEditRequest = MarkdownTextEditRequest(
      expectedText: editorBody,
      edit: edit
    )
  }
}
