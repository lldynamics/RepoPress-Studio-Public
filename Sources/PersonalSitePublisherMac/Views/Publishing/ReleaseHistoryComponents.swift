import Foundation
import PublishingWorkbenchCore
import SwiftUI

struct ReleaseHistoryFailureGroup: Identifiable {
  let cause: String
  let entries: [ReleaseLedgerEntry]

  var id: String { cause }
  var latestDate: Date { entries.map(\.record.createdAt).max() ?? .distantPast }

  var affectedObjectSummary: String {
    let objects = entries.compactMap { entry in
      entry.record.markdownPath?.nilIfEmpty
        ?? entry.record.draftTitle?.nilIfEmpty
        ?? entry.record.siteName?.nilIfEmpty
    }
    let uniqueObjects = Array(NSOrderedSet(array: objects)).compactMap { $0 as? String }
    guard !uniqueObjects.isEmpty else { return "涉及发布记录" }
    if uniqueObjects.count == 1 { return uniqueObjects[0] }
    return "\(uniqueObjects[0]) 等 \(uniqueObjects.count) 项"
  }
}

extension ReleaseHistoryDetailView {
  func releaseFailureGroupCard(_ group: ReleaseHistoryFailureGroup) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      VStack(alignment: .leading, spacing: 6) {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          Label("重复失败", systemImage: "exclamationmark.triangle")
            .font(.workbenchBody.weight(.semibold))
            .foregroundStyle(WorkbenchTheme.risk)
          Text("\(group.entries.count) 条")
            .font(.workbenchMetadata.monospacedDigit())
            .foregroundStyle(.workbenchSecondary)
          Spacer(minLength: 8)
          Text("最近：\(group.latestDate.workbenchShortText)")
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
        }
        Text(group.cause)
          .font(.workbenchBody.weight(.medium))
          .lineLimit(2)
        Text("受影响：\(group.affectedObjectSummary)")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
          .lineLimit(1)
      }

      // Repeated failures stay listed so every attempt's recovery actions remain visible.
      LazyVStack(alignment: .leading, spacing: 10) {
        ForEach(group.entries) { entry in releaseRecordCard(entry) }
      }
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier(
        "release-history-failure-attempts-\(RepositoryAccessibilityIdentifier.token(for: group.id))"
      )
      .padding(.top, WorkbenchSpacing.control)
    }
    .padding(WorkbenchSpacing.content)
    .background(
      WorkbenchBackgroundStyle.card, in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
    )
    .accessibilityElement(children: .contain)
    .accessibilityLabel("重复失败分组")
    .accessibilityValue(
      "\(group.cause)，\(group.entries.count) 条，最近 \(group.latestDate.workbenchShortText)"
    )
    .accessibilityIdentifier(
      "release-history-failure-group-\(RepositoryAccessibilityIdentifier.token(for: group.id))")
  }

  func deploymentRecheckButton(
    _ entry: ReleaseLedgerEntry,
    accessibilityIdentifier: String
  ) -> some View {
    Button {
      Task {
        if entry.record.articlePublishTrackingRequest != nil {
          await store.recheckArticlePublication(entry.record)
        } else {
          await store.refreshDeploymentStatus(for: entry.record)
        }
      }
    } label: {
      releaseHistoryActionLabel("重试检查", systemImage: "checkmark.icloud")
    }
    .disabled(
      store.isDeploymentStatusChecking || !store.canCheckDeploymentStatus(for: entry.record)
    )
    .accessibilityIdentifier(accessibilityIdentifier)
  }

  func releaseHistoryActionLabel(
    _ title: LocalizedStringKey,
    systemImage: String
  ) -> some View {
    Label(title, systemImage: systemImage)
  }
}

enum ReleaseHistoryRecordPresentation: Identifiable {
  case failureGroup(ReleaseHistoryFailureGroup)
  case entry(ReleaseLedgerEntry)

  var id: String {
    switch self {
    case .failureGroup(let group):
      return "failure-group:\(group.id)"
    case .entry(let entry):
      return "entry:\(entry.id.uuidString)"
    }
  }
}

enum ReleaseHistoryPresentation {
  static func records(for entries: [ReleaseLedgerEntry]) -> [ReleaseHistoryRecordPresentation] {
    let groupedFailures = Dictionary(grouping: entries.filter(isFailure), by: failureCause)
    let retainedGroups = groupedFailures.filter { $0.value.count > 1 }
    var emittedCauses = Set<String>()

    return entries.compactMap { entry in
      let cause = failureCause(entry)
      if isFailure(entry), let groupEntries = retainedGroups[cause] {
        guard emittedCauses.insert(cause).inserted else { return nil }
        return .failureGroup(ReleaseHistoryFailureGroup(cause: cause, entries: groupEntries))
      }
      return .entry(entry)
    }
  }

  static func failureCause(_ entry: ReleaseLedgerEntry) -> String {
    if let signal = entry.deploymentStatus?.signals.first(where: { $0.level == .failed }) {
      if let log = signal.logExcerpt.first(where: { $0.level == .error })?.message.nilIfEmpty {
        return stableSummary(log)
      }
      if let message = signal.message.nilIfEmpty {
        return stableSummary(message)
      }
      if let title = signal.title.nilIfEmpty {
        return stableSummary(title)
      }
    }
    if let deploymentMessage = entry.deploymentStatus?.message.nilIfEmpty {
      return stableSummary(deploymentMessage)
    }
    if let message = entry.statusMessage.nilIfEmpty {
      return stableSummary(message)
    }
    return stableSummary(entry.record.summary.nilIfEmpty ?? entry.record.title)
  }

  private static func isFailure(_ entry: ReleaseLedgerEntry) -> Bool {
    entry.status == .failed || entry.deploymentStatus?.level == .failed
  }

  private static func stableSummary(_ value: String) -> String {
    let normalized =
      value
      .split(whereSeparator: \.isWhitespace)
      .joined(separator: " ")
    return String(normalized.prefix(140))
  }
}

struct DeploymentStatusTrendChart: View {
  var history: [DeploymentStatusSnapshot]

  private var orderedHistory: [DeploymentStatusSnapshot] {
    history.sorted { $0.checkedAt < $1.checkedAt }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Label("部署趋势", systemImage: "chart.bar.xaxis")
        .font(.workbenchMetadata.weight(.semibold))
        .foregroundStyle(.workbenchSecondary)

      HStack(alignment: .bottom, spacing: 5) {
        ForEach(orderedHistory) { snapshot in
          RoundedRectangle(cornerRadius: WorkbenchCornerRadius.chartBar)
            .fill(color(for: snapshot.level))
            .frame(width: 18, height: height(for: snapshot.level))
            .help(
              "\(snapshot.checkedAt.workbenchShortText) · \(snapshot.level.localizedDisplayName) · \(snapshot.message)"
            )
            .accessibilityLabel("\(snapshot.checkedAt.workbenchShortText) 的部署状态")
            .accessibilityValue("\(snapshot.level.localizedDisplayName)：\(snapshot.message)")
        }
      }
      .frame(height: 42, alignment: .bottom)
      .accessibilityElement(children: .contain)
      .accessibilityLabel("部署趋势")
      .accessibilityValue(
        String(localized: "共 \(orderedHistory.count) 条部署状态记录")
      )

      HStack(spacing: 10) {
        trendLegend("正常", color: WorkbenchTheme.success)
        trendLegend("部署中", color: WorkbenchTheme.progress)
        trendLegend("失败", color: WorkbenchTheme.risk)
        trendLegend("未知", color: WorkbenchTheme.secondaryText)
      }
    }
    .padding(WorkbenchSpacing.control)
    .background(
      WorkbenchBackgroundStyle.card,
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control))
  }

  private func height(for level: DeploymentStatusLevel) -> CGFloat {
    switch level {
    case .success:
      return 34
    case .running:
      return 24
    case .failed:
      return 34
    case .unknown:
      return 16
    }
  }

  private func color(for level: DeploymentStatusLevel) -> Color {
    switch level {
    case .success:
      return WorkbenchTheme.success
    case .running:
      return WorkbenchTheme.progress
    case .failed:
      return WorkbenchTheme.risk
    case .unknown:
      return WorkbenchTheme.secondaryText
    }
  }

  private func trendLegend(_ title: String, color: Color) -> some View {
    HStack(spacing: 4) {
      Circle()
        .fill(color)
        .frame(width: 6, height: 6)
      Text(title)
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
    }
  }
}

enum DangerousReleaseAction: Identifiable {
  case resumeReview(ReleaseRecord)
  case withdrawReview(ReleaseRecord)
  case rollbackRemote(ReleaseRecord)

  var id: String {
    switch self {
    case .resumeReview(let record):
      return "resume-review-\(record.id)"
    case .withdrawReview(let record):
      return "withdraw-\(record.id)"
    case .rollbackRemote(let record):
      return "rollback-\(record.id)"
    }
  }

  var confirmButtonTitle: String {
    switch self {
    case .resumeReview:
      return "继续创建 PR/MR"
    case .withdrawReview:
      return "确认撤回 Review"
    case .rollbackRemote:
      return "确认执行回滚"
    }
  }

  var confirmationMessage: String {
    switch self {
    case .resumeReview(let record):
      let owner = record.repoOwner?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      let name = record.repoName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      let repository =
        owner.isEmpty || name.isEmpty
        ? String(localized: "未知仓库") : "\(owner)/\(name)"
      let host =
        record.repositoryBaseURL
        .flatMap { URLComponents(string: $0)?.host } ?? String(localized: "未知 API 主机")
      let branch = record.branchName ?? "-"
      let destination = String(localized: "将向 \(host) 的仓库 \(repository) 继续创建或获取 PR/MR。")
      let operation = String(localized: "将复用远端分支 \(branch) 与已写入的 commit，不会重新上传文件或自动合并。")
      return "\(destination)\n\(operation)"
    case .withdrawReview(let record):
      return "将通过远端 API 关闭这条 PR/MR：\(record.reviewTitle ?? record.title)。这个操作会影响线上 Review 流程。"
    case .rollbackRemote(let record):
      let target = record.shortCommitSHA ?? record.commitSHA ?? record.title
      return "将通过远端 API 为提交 \(target) 创建回滚提交。执行前请确认当前线上状态。"
    }
  }

  var buttonRole: ButtonRole? {
    switch self {
    case .resumeReview:
      return nil
    case .withdrawReview, .rollbackRemote:
      return .destructive
    }
  }
}
