import Foundation
import SwiftUI

/// Only display data. The session keeps the original, unmodified Git confirmation.
struct CompactArticleUpdate {
  let profileID: UUID
  let draftID: UUID
  let site: String
  let title: String
  let path: String
  let branch: String
  let diff: RepositoryDiffPresentation.Summary
}

struct CompactArticleUpdateConfirmationView: View {
  let update: CompactArticleUpdate
  let fullReviewAction: () -> Void
  let cancelAction: () -> Void
  let confirmAction: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.content) {
      HStack {
        Label("更新文章", systemImage: "arrow.up.circle")
          .font(.workbenchHeadline)
        Spacer()
        Text(verbatim: "\(update.site) · origin/\(update.branch)")
          .foregroundStyle(.workbenchSecondary)
          .lineLimit(2)
      }
      Text(verbatim: update.title)
        .font(.workbenchTitle2)
        .lineLimit(2)
        .help(update.title)

      VStack(spacing: WorkbenchSpacing.tight) {
        HStack {
          Text(verbatim: update.path)
            .lineLimit(2)
            .truncationMode(.middle)
            .help(update.path)
          Spacer()
          Text(verbatim: "+\(update.diff.addedCount)").foregroundStyle(WorkbenchTheme.success)
          Text(verbatim: "−\(update.diff.removedCount)").foregroundStyle(WorkbenchTheme.risk)
        }
        .font(.workbenchMetadata.monospaced())
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(update.diff.lines) { line in
              let color = self.color(for: line.kind)
              Text(verbatim: line.text.isEmpty ? " " : line.text)
                .font(.workbenchMetadata.monospaced())
                .foregroundStyle(color)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, WorkbenchSpacing.tight)
                .padding(.vertical, 2)
                .background(color.opacity(line.kind == .context ? 0 : 0.09))
            }
          }
          .textSelection(.enabled)
        }
        .frame(height: 240)
        .background(
          WorkbenchBackgroundStyle.control,
          in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
        )
        .accessibilityIdentifier("publish-compact-update-diff")
      }
      Text("仅提交并推送上面的文件。可在工具栏查看推送和上线核验进度。")
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
        .fixedSize(horizontal: false, vertical: true)
      HStack {
        Button("查看完整审阅", action: fullReviewAction)
          .buttonStyle(.link)
          .accessibilityIdentifier("publish-compact-full-review")
        Spacer()
        Button("取消", action: cancelAction)
          .keyboardShortcut(.cancelAction)
          .accessibilityIdentifier("publish-worktree-cancel")
        Text(verbatim: "⌘↩").workbenchShortcutKeycap()
        Button("确认更新", action: confirmAction)
          .workbenchProminentActionStyle()
          .keyboardShortcut(.return, modifiers: .command)
          .accessibilityIdentifier("publish-worktree-confirm")
      }
    }
    .padding(WorkbenchSpacing.spacious)
    .frame(width: 560)
    .workbenchAccessibilityContainer(identifier: "publish-compact-update")
  }

  private func color(for kind: RepositoryDiffPresentation.LineKind) -> Color {
    switch kind {
    case .addition: WorkbenchTheme.success
    case .deletion: WorkbenchTheme.risk
    case .hunkHeader: WorkbenchTheme.info
    case .metadata: WorkbenchTheme.secondaryText
    case .context: .primary
    }
  }
}
