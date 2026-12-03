import PublishingWorkbenchCore
import SwiftUI

struct MarkdownHeadingMenuItems: View {
  let onSelectHeading: (Int) -> Void

  var body: some View {
    ForEach(1...6, id: \.self) { level in
      Button {
        onSelectHeading(level)
      } label: {
        Label("\(level) 级标题 (H\(level))", systemImage: "number")
      }
    }
  }
}

struct MarkdownListMenuItems: View {
  let onSelectUnorderedList: () -> Void
  let onSelectOrderedList: () -> Void
  let onSelectTaskList: () -> Void

  var body: some View {
    Button {
      onSelectUnorderedList()
    } label: {
      Label("无序列表", systemImage: "list.bullet")
    }
    Button {
      onSelectOrderedList()
    } label: {
      Label("有序列表", systemImage: "list.number")
    }
    Button {
      onSelectTaskList()
    } label: {
      Label("任务列表", systemImage: "checklist")
    }
  }
}

struct MarkdownFloatingBubbleToolbar: View {
  let isSelectionAIActionRunning: Bool
  let selectionAIActionAvailability:
    (AIPublishingActionKind) -> AIPublishingActionAvailabilityPresentation
  let onApplyFormatting: (MarkdownFormattingCommand) -> Void
  let onApplyAdvancedFormatting: (MarkdownAdvancedFormattingCommand) -> Void
  let onPerformSelectionAIAction: (AIPublishingActionKind) -> Void
  let onPerformConvergedSelectionAIAction: (AIPublishingActionConvergence) -> Void
  let onShowSelectionTools: () -> Void
  @Environment(\.colorSchemeContrast) private var colorSchemeContrast

  var body: some View {
    HStack(spacing: WorkbenchSpacing.tight) {
      iconButton("bold", title: "粗体（⌘B）") {
        onApplyFormatting(.bold)
      }
      iconButton("italic", title: "斜体（⌘I）") {
        onApplyFormatting(.italic)
      }
      iconButton("chevron.left.forwardslash.chevron.right", title: "行内代码（⌘E）") {
        onApplyAdvancedFormatting(.inlineCode)
      }

      divider

      Menu {
        Section("风格改写") {
          ForEach(AIPublishingRewriteStyle.allCases) { style in
            Button {
              onPerformConvergedSelectionAIAction(
                .rewriteSelection(AIPublishingRewriteConfiguration(style: style))
              )
            } label: {
              Label(style.localizedDisplayName, systemImage: "sparkles")
            }
          }
        }
        Section("文本处理") {
          ForEach(AIPublishingRewriteOperation.allCases.filter { $0 != .rewrite }) { operation in
            Button {
              onPerformConvergedSelectionAIAction(
                .rewriteSelection(AIPublishingRewriteConfiguration(operation: operation))
              )
            } label: {
              Label(operation.localizedDisplayName, systemImage: operation.systemImage)
            }
          }
        }
      } label: {
        Label("AI 操作", systemImage: "wand.and.sparkles")
          .font(.workbenchButtonLabel)
      }
      .menuIndicator(.hidden)
      .foregroundStyle(WorkbenchTheme.progress)
      .disabled(!selectionAIActionAvailability(.rewriteSelection).isEnabled)
      .help(
        selectionAIActionAvailability(.rewriteSelection).unavailableReason
          ?? String(localized: "润色与改写选区")
      )
      .accessibilityLabel("AI 操作")

      let translateAvailability = selectionAIActionAvailability(.translateSelectionToChinese)
      Menu {
        Button {
          onPerformSelectionAIAction(.translateSelectionToChinese)
        } label: {
          Label("翻译为中文", systemImage: "character.book.closed")
        }
        Button {
          onPerformSelectionAIAction(.translateSelectionToEnglish)
        } label: {
          Label(String(localized: "翻译为英文"), systemImage: "character.book.closed")
        }
      } label: {
        Label("翻译", systemImage: "arrow.triangle.2.circlepath")
          .font(.workbenchButtonLabel)
      }
      .menuIndicator(.hidden)
      .foregroundStyle(.workbenchSecondary)
      .disabled(isSelectionAIActionRunning || !translateAvailability.isEnabled)
      .help(
        isSelectionAIActionRunning
          ? String(localized: "AI 正在处理")
          : (translateAvailability.unavailableReason ?? String(localized: "AI 翻译选中文本"))
      )
      .accessibilityLabel("AI 翻译")

      iconButton(
        "ellipsis", title: "更多选区操作", action: onShowSelectionTools
      )
      .accessibilityIdentifier("markdown-selection-more-actions")

      if isSelectionAIActionRunning {
        ProgressView()
          .controlSize(.small)
          .accessibilityLabel("AI 正在处理")
      }
    }
    .padding(.horizontal, WorkbenchSpacing.control)
    .padding(.vertical, WorkbenchSpacing.tight)
    .background(
      bubbleBackground,
      in: Capsule()
    )
    .overlay(
      Capsule()
        .stroke(
          Color.primary.opacity(colorSchemeContrast == .increased ? 0.6 : 0.15),
          lineWidth: colorSchemeContrast == .increased ? 1.5 : 1
        )
    )
    .shadow(color: Color.black.opacity(0.15), radius: 6, x: 0, y: 3)
  }

  private var bubbleBackground: Material {
    colorSchemeContrast == .increased ? .thickMaterial : .thinMaterial
  }

  private var divider: some View {
    Divider()
      .frame(height: 14)
  }

  private func iconButton(
    _ systemName: String,
    title: LocalizedStringKey,
    action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Image(systemName: systemName)
        .font(.system(size: WorkbenchIconSize.inline, weight: .medium))
        .frame(minWidth: 24, minHeight: 24)
        .contentShape(Rectangle())
    }
    .buttonStyle(WorkbenchFocusRingButtonStyle())
    .foregroundStyle(.primary)
    .help(title)
    .accessibilityLabel(title)
  }
}

struct MarkdownSelectionBubblePresentationState: Equatable {
  static let presentationDelay: Duration = .milliseconds(200)

  private(set) var activeSelection: NSRange?
  private(set) var isVisible = false
  private(set) var selectionGeneration: UInt64 = 0

  @discardableResult
  mutating func selectionDidChange(to selection: NSRange) -> UInt64? {
    guard selection.length > 0 else {
      reset()
      return nil
    }
    if let activeSelection, NSEqualRanges(activeSelection, selection) {
      return selectionGeneration
    }
    selectionGeneration &+= 1
    activeSelection = selection
    isVisible = false
    return selectionGeneration
  }

  mutating func reset() {
    selectionGeneration &+= 1
    activeSelection = nil
    isVisible = false
  }

  @discardableResult
  mutating func revealIfCurrentSelection(
    _ selection: NSRange,
    generation: UInt64? = nil
  ) -> Bool {
    guard
      selection.length > 0,
      generation == nil || generation == selectionGeneration,
      let activeSelection,
      NSEqualRanges(activeSelection, selection)
    else {
      return false
    }
    isVisible = true
    return true
  }

  func shouldRender(for selection: NSRange) -> Bool {
    guard
      isVisible,
      selection.length > 0,
      let activeSelection
    else {
      return false
    }
    return NSEqualRanges(activeSelection, selection)
  }
}

struct MarkdownSelectionBubbleTaskID: Equatable {
  let draftID: UUID
  let location: Int
  let length: Int

  init(draftID: UUID, selectedRange: NSRange) {
    self.draftID = draftID
    location = selectedRange.location
    length = selectedRange.length
  }
}
