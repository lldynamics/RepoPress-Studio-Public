import Foundation
import PublishingWorkbenchCore
import SwiftUI

struct RepositoryWorktreePushRetryConfirmationView: View {
  let confirmation: RepositoryWorktreePushRetryConfirmation
  let isPublishing: Bool
  let cancelAction: () -> Void
  let confirmAction: () -> Void
  var feedback: PublishActionFeedback? = nil
  var reviewAgainAction: () -> Void = {}
  @State private var expandedCommitSHAs: Set<String> = []
  @State private var didCopySummary = false

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: WorkbenchSpacing.card) {
        Image(systemName: "arrow.up.circle.fill")
          .font(.workbenchTitle2)
          .foregroundStyle(.workbenchSecondary)
        VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
          Text("重试推送本地提交")
            .font(.workbenchHeadline)
          Text("不会再次提交文件；只会将下列已有提交以非强制方式推送到原分支。")
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
        }
        Spacer()
        Button {
          let summary = [
            "origin/\(confirmation.snapshot.branch)",
            "local: \(RepositoryWorktreePublishPresentation.shortSHA(confirmation.snapshot.localHeadSHA))",
            "remote: \(RepositoryWorktreePublishPresentation.shortSHA(confirmation.snapshot.remoteBranchSHA))",
            "commits: \(confirmation.snapshot.commitCount)",
            "origin: \(confirmation.snapshot.pushOriginURL)",
          ].joined(separator: "\n")
          ClipboardWriter.copy(
            summary,
            successMessage: String(localized: "已复制推送信息。")
          ) {
            EditorAccessibilityAnnouncementCenter.announce($0)
          }
          didCopySummary = true
          Task { @MainActor in
            do { try await Task.sleep(for: .seconds(1.5)) } catch {}
            didCopySummary = false
          }
        } label: {
          Label(
            didCopySummary ? "已复制信息" : "复制推送信息",
            systemImage: didCopySummary ? "checkmark" : "doc.on.doc"
          )
          .font(.workbenchMetadata)
        }
        .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
        .accessibilityIdentifier("publish-worktree-retry-copy-summary")
      }
      .padding(WorkbenchSpacing.spacious)

      Divider()

      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          targetCard
          safetyCard
          historyReview
          fileList
          Label(
            "确认时会重新验证工作区为空、远端仍是已审阅基线，且远端是本地 HEAD 的祖先。远端分叉时会停止，绝不强制推送。",
            systemImage: "lock.shield"
          )
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
          .fixedSize(horizontal: false, vertical: true)
        }
        .padding(WorkbenchSpacing.spacious)
      }

      Divider()

      RepositoryPublishConfirmationFeedback(
        feedback: feedback,
        isPublishing: isPublishing,
        isReviewComplete: isReviewComplete,
        reviewAgainAction: reviewAgainAction
      )
      HStack(spacing: 12) {
        if isPublishing {
          ProgressView()
            .controlSize(.small)
            .accessibilityLabel("正在重试推送本地提交")
        }
        Spacer()
        Button("取消", action: cancelAction)
          .keyboardShortcut(.cancelAction)
          .disabled(isPublishing)
        Button("确认并重试推送", action: confirmAction)
          .workbenchProminentActionStyle()
          .keyboardShortcut(.defaultAction)
          .disabled(
            isPublishing
              || !isReviewComplete
              || RepositoryPublishConfirmationFeedback.needsReview(feedback)
          )
          .accessibilityIdentifier("publish-worktree-retry-confirm")
      }
      .padding(WorkbenchSpacing.spacious)
    }
    .workbenchSheetSize(.wide)
    .onExitCommand {
      if !isPublishing {
        cancelAction()
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("publish-worktree-retry-confirmation")
  }

  private var targetCard: some View {
    VStack(alignment: .leading, spacing: 9) {
      Label("待推送提交", systemImage: "arrow.triangle.branch")
        .font(.workbenchHeadline)
      LabeledContent("分支", value: "origin/\(confirmation.snapshot.branch)")
      LabeledContent(
        "本地版本",
        value: RepositoryWorktreePublishPresentation.shortSHA(
          confirmation.snapshot.localHeadSHA
        )
      )
      LabeledContent(
        "远端版本",
        value: RepositoryWorktreePublishPresentation.shortSHA(
          confirmation.snapshot.remoteBranchSHA
        )
      )
      LabeledContent(
        "提交数",
        value: String(confirmation.snapshot.commitCount)
      )
      LabeledContent("目标 origin", value: confirmation.snapshot.pushOriginURL)
        .textSelection(.enabled)
    }
    .padding(WorkbenchSpacing.content)
    .background(
      WorkbenchBackgroundStyle.card,
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
    )
  }

  private var safetyCard: some View {
    let hasWarnings = !confirmation.safetyReport.warnings.isEmpty
    return VStack(alignment: .leading, spacing: 8) {
      Label(
        hasWarnings ? "需要重点复核" : "安全检查已通过",
        systemImage: hasWarnings ? "exclamationmark.triangle.fill" : "checkmark.shield.fill"
      )
      .font(.workbenchHeadline)
      .foregroundStyle(hasWarnings ? WorkbenchTheme.warning : WorkbenchTheme.success)
      ForEach(confirmation.safetyReport.warnings) { warning in
        VStack(alignment: .leading, spacing: 2) {
          Text(warning.title).font(.workbenchBody.weight(.semibold))
          Text(warning.message).font(.workbenchMetadata).foregroundStyle(.workbenchSecondary)
        }
      }
      Text(confirmation.sitePreflightResult?.message ?? "尚未生成站点检查证据。")
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
    }
    .padding(WorkbenchSpacing.content)
    .background(
      hasWarnings
        ? AnyShapeStyle(WorkbenchTheme.warning.opacity(0.08))
        : AnyShapeStyle(WorkbenchBackgroundStyle.card),
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
    )
  }

  private var fileList: some View {
    RepositoryWorktreeReviewFileList(
      entries: confirmation.snapshot.entries,
      reviews: confirmation.fileReviews
    )
    .accessibilityIdentifier("publish-worktree-file-list")
  }

  private var historyReview: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      HStack(spacing: WorkbenchSpacing.control) {
        Text("全部待推送历史").font(.workbenchHeadline)
        Spacer()
        if confirmation.snapshot.commitReviews.count > 1 {
          let allSHAs = Set(confirmation.snapshot.commitReviews.map(\.commitSHA))
          let allExpanded = !allSHAs.isEmpty && expandedCommitSHAs == allSHAs
          Button(allExpanded ? "全部收起" : "全部展开") {
            if allExpanded {
              expandedCommitSHAs.removeAll()
            } else {
              expandedCommitSHAs = allSHAs
            }
          }
          .buttonStyle(.borderless)
          .accessibilityIdentifier("publish-worktree-retry-toggle-all-commits")
        }
      }
      Text("推送包含这些提交中的历史内容，包括后来删除或改名的文件。请展开逐项审阅。")
        .font(.workbenchMetadata).foregroundStyle(.workbenchSecondary)
      ForEach(confirmation.snapshot.commitReviews) { commit in
        DisclosureGroup(
          RepositoryWorktreePublishPresentation.shortSHA(commit.commitSHA),
          isExpanded: Binding(
            get: { expandedCommitSHAs.contains(commit.commitSHA) },
            set: { isExpanded in
              if isExpanded {
                expandedCommitSHAs.insert(commit.commitSHA)
              } else {
                expandedCommitSHAs.remove(commit.commitSHA)
              }
            }
          )
        ) {
          RepositoryWorktreeReviewFileList(entries: commit.entries, reviews: commit.fileReviews)
        }
      }
    }
  }

  private var isReviewComplete: Bool {
    confirmation.snapshot.isHistoryReviewComplete
      && RepositoryWorktreeFileReview.isComplete(
        entries: confirmation.snapshot.entries,
        reviews: confirmation.fileReviews
      )
  }

}
