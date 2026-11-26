import SwiftUI

struct RSSWorkflowFeedback: View {
  let message: String
  let onDismiss: () -> Void

  var body: some View {
    HStack(alignment: .top, spacing: WorkbenchSpacing.control) {
      Label(message, systemImage: "info.circle")
        .font(.workbenchBody)
        .foregroundStyle(.primary)
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
      Button(String(localized: "关闭反馈"), systemImage: "xmark", action: onDismiss)
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .help(String(localized: "关闭反馈"))
        .accessibilityLabel(String(localized: "关闭反馈"))
        .accessibilityIdentifier("rss-feedback-dismiss")
    }
    .padding(WorkbenchSpacing.card)
    .frame(maxWidth: 360, alignment: .leading)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control))
    .overlay {
      RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
        .strokeBorder(.separator.opacity(0.45))
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel(message)
    .accessibilityIdentifier("rss-workflow-feedback")
  }
}

struct RSSUndoToastOverlay: View {
  let canUndoLastDeletion: Bool
  let canUndoLastBatchRead: Bool
  let undoLastDeletion: () -> Void
  let undoLastBatchRead: () -> Void
  @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion

  private var isPresented: Bool {
    canUndoLastDeletion || canUndoLastBatchRead
  }

  var body: some View {
    ZStack(alignment: .bottomLeading) {
      if isPresented {
        HStack(alignment: .center, spacing: WorkbenchSpacing.content) {
          if canUndoLastBatchRead {
            Button("撤销全部已读", action: undoLastBatchRead)
              .buttonStyle(.bordered)
              .accessibilityLabel("撤销上一次批量标记已读")
              .accessibilityIdentifier("rss-undo-batch-read")
          }
          if canUndoLastDeletion {
            Button("撤销删除", action: undoLastDeletion)
              .buttonStyle(.bordered)
              .accessibilityLabel("撤销删除订阅和本地缓存")
              .accessibilityIdentifier("rss-undo-deletion")
          }
        }
        .padding(.horizontal, WorkbenchSpacing.content)
        .padding(.vertical, WorkbenchSpacing.control)
        .workbenchGlassSurface(
          material: .regularMaterial,
          in: Capsule()
        )
        .shadow(color: .black.opacity(0.16), radius: 8, x: 0, y: 3)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("RSS 撤销操作")
        .padding(WorkbenchSpacing.content)
        .transition(
          WorkbenchMotion.statusTransition(reduceMotion: accessibilityReduceMotion)
        )
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
    .animation(
      WorkbenchMotion.animation(
        for: .statusChange,
        reduceMotion: accessibilityReduceMotion
      ),
      value: isPresented
    )
  }
}
