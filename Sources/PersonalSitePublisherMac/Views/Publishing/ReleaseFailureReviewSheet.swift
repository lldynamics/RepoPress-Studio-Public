import PublishingWorkbenchCore
import SwiftUI

extension PublishFailureDiagnosis {
  var recoveryAdvice: String {
    switch self {
    case .checkRepository:
      String(localized: "核对站点设置中的仓库目录、远端地址和仓库名称，确认它们指向同一项目。")
    case .checkBranch:
      String(localized: "核对当前分支和站点的目标分支，确认远端存在该分支后再审阅。")
    case .checkIndex:
      String(localized: "先在 Git 中检查已暂存的文件，单独处理这些改动后再审阅发布清单。")
    case .resolveConflicts:
      String(localized: "先在 Git 中解决合并冲突，确认文件内容后再重新审阅。")
    case .compareVersions:
      String(localized: "先比较本地和远端版本，保留需要的修改并完成同步后再审阅。")
    case .reviewFiles:
      String(localized: "检查列出的文件是否存在、大小和路径是否符合要求，并从发布清单中排除不应公开的文件。")
    case .refreshReview:
      String(localized: "重新打开发布清单，逐项核对最新差异和目标分支后再确认。")
    case .fixPreflight:
      String(localized: "查看发布前检查的阻断项，修复后重新运行检查。")
    case .verifyPush:
      String(localized: "本地提交已保留。先用“核对或重新推送”确认远端状态，避免重复提交。")
    case .verifyRemoteChanges:
      String(localized: "远端可能已有改动。先核对分支、提交和 PR/MR 状态，避免重复写入。")
    case .checkAccess:
      String(localized: "检查仓库账号、访问令牌有效期和目标分支的写入权限。")
    case .waitForService:
      String(localized: "等待服务恢复或限流解除，再核对远端是否已收到本次改动。")
    case .checkConnection:
      String(localized: "检查网络和仓库服务是否可用，恢复连接后先核对远端提交。")
    case .checkSigning:
      String(localized: "检查站点的 SSH 提交签名设置，确认签名密钥使用完整的本地文件路径。")
    case .reviewHooks:
      String(localized: "核对仓库位置和 Git hooks 目录。确认脚本来源、内容和文件类型后，再检查站点中的信任设置。")
    case .fixHook:
      String(localized: "检查失败的 Git hook 及其检查结果，修复后重新审阅文件和提交说明。")
    case .checkFileAccess:
      String(localized: "确认项目文件和保存目录允许当前用户访问，并检查所在磁盘是否只读。")
    case .checkDiskSpace:
      String(localized: "检查项目和临时文件所在磁盘的可用空间与存储配额，腾出空间后重新审阅。")
    case .checkRemoteTarget:
      String(localized: "核对远端仓库、分支和文件路径，并确认当前账号可以查看目标。")
    case .reduceUpload:
      String(localized: "本次请求过大。请检查附件大小，压缩大文件或拆分发布批次后重新审阅。")
    case .reviewRequest:
      String(localized: "核对分支名、文件路径和提交内容。创建 PR 或 MR 时，请先检查是否已有同一来源分支的请求。")
    }
  }
}

extension PublishActionFeedback {
  var messageWithAdvice: String {
    guard let diagnosis else { return message }
    return message + "\n" + diagnosis.recoveryAdvice
  }
}

struct PublishFailureAdvice: View {
  let diagnosis: PublishFailureDiagnosis?

  var body: some View {
    if let diagnosis {
      Label(diagnosis.recoveryAdvice, systemImage: "lightbulb")
        .font(.workbenchBody)
        .fixedSize(horizontal: false, vertical: true)
        .textSelection(.enabled)
        .accessibilityIdentifier("publish-failure-advice")
    }
  }
}

enum ReleaseFailureReviewContext {
  static func canReview(
    _ record: ReleaseRecord,
    profile: SiteProfile,
    drafts: [ArticleDraft],
    batchPlan: BatchPublishPlan? = nil
  )
    -> Bool
  {
    guard record.kind == .remotePublishFailure, record.siteProfileID == profile.id else {
      return false
    }
    if let target = record.targetBranch?.trimmedForPublishing.nilIfEmpty,
      target != (profile.branch.trimmedForPublishing.nilIfEmpty ?? "main")
    {
      return false
    }
    if let owner = record.repoOwner, owner != profile.repoOwner { return false }
    if let repository = record.repoName, repository != profile.repoName { return false }
    if let provider = record.repositoryProvider, provider != profile.repositoryProvider {
      return false
    }
    if let baseURL = record.repositoryBaseURL, baseURL != profile.repositoryBaseURL { return false }
    if !record.batchItems.isEmpty {
      return batchScopeMatches(record, profile: profile, drafts: drafts, batchPlan: batchPlan)
    }
    guard let draftID = record.draftID else { return true }
    return drafts.contains { $0.id == draftID && $0.belongs(toSiteProfileID: profile.id) }
  }

  static func batchScopeMatches(
    _ record: ReleaseRecord,
    profile: SiteProfile,
    drafts: [ArticleDraft],
    batchPlan: BatchPublishPlan?
  ) -> Bool {
    guard !record.batchItems.isEmpty,
      let batchPlan,
      batchPlan.profileID == profile.id
    else { return false }

    let historicalDraftIDs = Set(record.batchItems.map(\.draftID))
    let currentDraftIDs = Set(batchPlan.remotePublishableItems.map(\.draftID))
    guard historicalDraftIDs == currentDraftIDs else { return false }

    return historicalDraftIDs.allSatisfy { draftID in
      drafts.contains { $0.id == draftID && $0.belongs(toSiteProfileID: profile.id) }
    }
  }

  static func diagnosticSummary(for record: ReleaseRecord) -> String {
    var lines: [String] = [record.title]
    if let summary = record.summary.trimmedForPublishing.nilIfEmpty, summary != record.title {
      lines.append(summary)
    }
    if let diagnosis = record.failureDiagnosis {
      lines.append(diagnosis.recoveryAdvice)
    }
    if let siteName = record.siteName?.trimmedForPublishing.nilIfEmpty {
      lines.append("\(String(localized: "站点"))：\(siteName)")
    }
    if let markdownPath = record.markdownPath?.trimmedForPublishing.nilIfEmpty {
      lines.append("\(String(localized: "文章路径"))：\(markdownPath)")
    }
    if let branchName = record.branchName?.trimmedForPublishing.nilIfEmpty {
      lines.append("\(String(localized: "原分支"))：\(branchName)")
    }
    if let targetBranch = record.targetBranch?.trimmedForPublishing.nilIfEmpty {
      lines.append("\(String(localized: "原目标分支"))：\(targetBranch)")
    }
    lines.append("\(String(localized: "记录时间"))：\(record.createdAt.workbenchShortText)")
    return lines.joined(separator: "\n")
  }
}

/// Keeps the failed record visible and points back to the two publish
/// actions. Nothing is published from here; every retry is reviewed again.
struct ReleaseFailureReviewSheet: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.publishCommandAction) private var publishCommandAction
  @ObservedObject private var publishing: WorkbenchPublishingFeatureFacade
  @ObservedObject private var history: WorkbenchReleaseHistoryObservationFacade
  @State private var didCopySummary = false
  let store: WorkbenchStore
  let record: ReleaseRecord

  init(store: WorkbenchStore, record: ReleaseRecord) {
    self.store = store
    self.record = record
    _publishing = ObservedObject(wrappedValue: store.publishing)
    _history = ObservedObject(wrappedValue: store.releaseHistoryObservation)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      VStack(alignment: .leading, spacing: WorkbenchSpacing.icon) {
        HStack(spacing: WorkbenchSpacing.control) {
          Text("重新审阅发布")
            .font(.workbenchHeadline)
          Spacer()
          Button {
            ClipboardWriter.copy(
              ReleaseFailureReviewContext.diagnosticSummary(for: record),
              successMessage: String(localized: "已复制失败摘要。")
            ) { _ in
              didCopySummary = true
            }
          } label: {
            Label(
              didCopySummary ? "已复制摘要" : "复制失败摘要",
              systemImage: didCopySummary ? "checkmark" : "doc.on.doc"
            )
            .font(.workbenchMetadata)
          }
          .buttonStyle(.borderless)
          .accessibilityIdentifier("release-failure-copy-summary")
        }
        Text(record.title)
          .font(.workbenchBody.weight(.medium))
          .textSelection(.enabled)
        if let summary = record.summary.trimmedForPublishing.nilIfEmpty, summary != record.title {
          Text(summary)
            .font(.workbenchMetadata)
            .foregroundStyle(WorkbenchTheme.risk)
            .textSelection(.enabled)
        }
        PublishFailureAdvice(diagnosis: record.failureDiagnosis)
        if let markdownPath = record.markdownPath?.trimmedForPublishing.nilIfEmpty {
          WorkbenchPathIdentity(path: markdownPath)
        }
        if let branch = record.branchName {
          Text("原分支：\(branch)")
            .font(.workbenchMetadata)
        }
        if let target = record.targetBranch {
          Text("原目标分支：\(target)")
            .font(.workbenchMetadata)
        }
        Text("记录时间：\(record.createdAt.workbenchShortText)")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
        Text("重新发布会再次打开确认页，核对全部文件和目标分支；不会自动重试。")
          .font(.workbenchBody)
          .foregroundStyle(.workbenchSecondary)
      }
      .padding(WorkbenchSpacing.content)
      Divider()
      if canContinueReview {
        HStack(spacing: WorkbenchSpacing.control) {
          if let draftID = record.draftID {
            Button("打开这篇文章") {
              _ = store.focusDraft(draftID, section: .writing)
              dismiss()
            }
            .help("回到写作页后，用“发布这篇”重新发布")
          }
          Button("发布全部仓库改动…") {
            dismiss()
            publishCommandAction?.publishAll()
          }
          .disabled(publishCommandAction?.canPublishAll != true)
          Spacer()
          Button("关闭") { dismiss() }
            .keyboardShortcut(.cancelAction)
        }
        .padding(WorkbenchSpacing.content)
      } else {
        EmptyStateView(
          title: "发布上下文已变化",
          message: "原记录、站点或文章已变化，请关闭后重新核对。",
          systemImage: "exclamationmark.triangle",
          density: .compactPane
        )
        HStack {
          Spacer()
          Button("关闭") { dismiss() }
            .keyboardShortcut(.cancelAction)
        }
        .padding(WorkbenchSpacing.content)
      }
    }
    .frame(minWidth: 520, idealWidth: 600)
    .onExitCommand { dismiss() }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("release-failure-review-sheet")
  }

  private var canContinueReview: Bool {
    guard store.activeProfileReleaseRecords.contains(where: { $0.id == record.id }),
      ReleaseFailureReviewContext.canReview(
        record,
        profile: publishing.activeProfile,
        drafts: publishing.drafts,
        batchPlan: publishing.batchPublishPlan
      )
    else { return false }
    return !record.batchItems.isEmpty || record.draftID == nil
      || publishing.selectedDraftID == record.draftID
  }
}
