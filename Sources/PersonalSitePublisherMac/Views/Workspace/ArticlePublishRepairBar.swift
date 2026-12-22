import PublishingDomainContracts
import SwiftUI

/// Window-local state for a repair entered from the publishing checklist.
/// It deliberately keeps the exact article identity so a return to the
/// checks cannot silently switch to another draft.
struct ArticlePublishRepairSession: Identifiable, Equatable {
  let id = UUID()
  let draftID: UUID
  let target: PublishReadinessTarget
}

/// A non-modal return path while an author repairs a publishing issue in the
/// editor or article Inspector. It never publishes; returning first rebuilds
/// the current preview and then reopens the regular publishing checklist.
struct ArticlePublishRepairBar: View {
  let session: ArticlePublishRepairSession
  let isReturningToPublishChecks: Bool
  let returnToPublishChecks: () -> Void
  var nextIssue: (() -> Void)? = nil
  let endRepair: () -> Void

  var body: some View {
    HStack(spacing: 12) {
      Image(systemName: "wrench.and.screwdriver")
        .foregroundStyle(WorkbenchTheme.warning)
        .accessibilityHidden(true)

      VStack(alignment: .leading, spacing: 2) {
        Text("正在修复发布问题")
          .font(.workbenchBody.weight(.semibold))
        Text(session.target.title)
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      }

      Spacer(minLength: 12)

      if let nextIssue {
        Button("复检并看下一项", action: nextIssue)
          .disabled(isReturningToPublishChecks)
          .accessibilityIdentifier("article-publish-repair-next")
      }
      Button("结束修复", action: endRepair)
        .buttonStyle(.borderless)
        .disabled(isReturningToPublishChecks)
        .accessibilityIdentifier("article-publish-repair-end")

      Button {
        returnToPublishChecks()
      } label: {
        Label(
          isReturningToPublishChecks ? "正在刷新发布预览" : "返回发布检查",
          systemImage: "arrow.uturn.backward"
        )
      }
      .workbenchProminentActionStyle()
      .disabled(isReturningToPublishChecks)
      .accessibilityIdentifier("article-publish-repair-return")
      .accessibilityLabel("返回发布检查")
      .accessibilityHint("重新生成当前文章的发布预览，不会自动发布")
    }
    .padding(.horizontal, WorkbenchSpacing.content)
    .padding(.vertical, WorkbenchSpacing.control)
    .frame(maxWidth: 720)
    .background(
      .regularMaterial,
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.panel, style: .continuous)
    )
    .overlay {
      RoundedRectangle(cornerRadius: WorkbenchCornerRadius.panel, style: .continuous)
        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
    }
    .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("article-publish-repair-bar")
    .accessibilityLabel("正在修复发布问题")
    .accessibilityValue(session.target.title)
  }
}
