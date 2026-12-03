import AppKit
import PublishingWorkbenchCore
import SwiftUI

private struct DraftRepositoryCleanupConfirmation {
  let request: DraftRepositoryCleanupRequest
  let preview: LocalPublishPreview?
}

struct DraftLifecycleCenterView: View {
  enum Presentation: Equatable {
    case standalone
    case embedded
    case articleHistory(draftID: UUID)
  }

  @ObservedObject var store: WorkbenchStore
  let presentation: Presentation
  @Environment(\.dismiss) private var dismiss
  @State private var draftPendingPermanentDeletion: RecycledDraft?
  @State private var cleanupPendingExecution: DraftRepositoryCleanupConfirmation?
  @State private var remoteCleanupPendingExecution: DraftRepositoryCleanupRequest?
  @State private var remoteCleanupReviewClosurePending: DraftRepositoryCleanupRequest?
  @State private var versionPendingComparison: DraftVersionSnapshot?
  @State private var versionPendingRestore: DraftVersionSnapshot?
  @State private var copiedVersionID: UUID?
  @State private var recycleSearchText = ""
  @State private var isEmptyRecycleBinConfirmationPresented = false

  init(
    store: WorkbenchStore,
    presentation: Presentation = .standalone
  ) {
    self.store = store
    self.presentation = presentation
  }

  var selectedDraft: ArticleDraft? {
    if case .articleHistory(let draftID) = presentation {
      return store.draft(for: draftID)
    }
    return store.selectedDraft
  }

  var selectedDraftVersions: [DraftVersionSnapshot] {
    let draftID = isArticleHistory ? selectedDraft?.id : store.selectedDraftID
    guard let draftID else { return [] }
    return store.versions(for: draftID)
  }

  private var isArticleHistory: Bool {
    if case .articleHistory = presentation { return true }
    return false
  }

  var body: some View {
    lifecycleContent
      .frame(minWidth: isArticleHistory ? 420 : 700, minHeight: 560)
      .confirmationDialog(
        "永久删除文章？",
        isPresented: permanentDeletionPresented,
        titleVisibility: .visible,
        presenting: draftPendingPermanentDeletion
      ) { recycled in
        Button("永久删除", role: .destructive) {
          _ = store.permanentlyDeleteRecycledDraft(recycled.id)
          draftPendingPermanentDeletion = nil
        }
        Button("取消", role: .cancel) {
          draftPendingPermanentDeletion = nil
        }
      } message: { recycled in
        Text("「\(recycled.draft.title.nilIfEmpty ?? "未命名文章")」的回收站副本和版本历史将被删除。仓库待清理记录仍会保留。")
      }
      .confirmationDialog(
        "从网站下线这篇文章？",
        isPresented: remoteCleanupExecutionPresented,
        titleVisibility: .visible,
        presenting: remoteCleanupPendingExecution
      ) { request in
        Button("确认下线", role: .destructive) {
          let requestID = request.id
          remoteCleanupPendingExecution = nil
          Task {
            await store.publishRepositoryCleanupRequestOnline(requestID)
          }
        }
        Button("取消", role: .cancel) {
          remoteCleanupPendingExecution = nil
        }
      } message: { request in
        let strategy =
          store.profiles.first(where: { $0.id == request.siteProfileID })?
            .repositoryPublishStrategy == .direct
          ? String(localized: "直接提交远端删除")
          : String(localized: "创建下线 PR/MR")
        Text("将对 \(request.repositoryPath) \(strategy)。执行前会核对远端版本；远端文件已不存在时按成功处理。")
      }
      .confirmationDialog(
        "下线 PR/MR 已关闭？",
        isPresented: remoteCleanupReviewClosurePresented,
        titleVisibility: .visible,
        presenting: remoteCleanupReviewClosurePending
      ) { request in
        if store.recycledDrafts.contains(where: { $0.id == request.draftID }) {
          Button("确认已关闭并恢复文章") {
            if store.acknowledgeRemoteCleanupReviewClosed(request.id) {
              _ = store.restoreRecycledDraft(request.draftID)
            }
            remoteCleanupReviewClosurePending = nil
          }
        }
        Button("确认已关闭，重新加入下线队列") {
          _ = store.acknowledgeRemoteCleanupReviewClosed(request.id)
          remoteCleanupReviewClosurePending = nil
        }
        Button("取消", role: .cancel) {
          remoteCleanupReviewClosurePending = nil
        }
      } message: { request in
        Text(
          "请先在 GitHub/GitLab 确认该 PR/MR 已关闭且不会再被合并。错误确认可能导致恢复后的文章仍被远端合并操作删除。\n\n\(request.repositoryPath)"
        )
      }
      .confirmationDialog(
        "清理本地仓库文件？",
        isPresented: cleanupExecutionPresented,
        titleVisibility: .visible,
        presenting: cleanupPendingExecution
      ) { confirmation in
        Button("清理本地文件", role: .destructive) {
          _ = store.performLocalRepositoryCleanup(
            confirmation.request.id,
            preview: confirmation.preview
          )
          cleanupPendingExecution = nil
        }
        Button("取消", role: .cancel) {
          cleanupPendingExecution = nil
        }
      } message: { confirmation in
        Text("将从已配置的本地仓库删除 \(confirmation.request.repositoryPath)。该操作有路径保护和回滚，但仍需你后续检查并提交 Git 变更。")
      }
      .confirmationDialog(
        "恢复这个版本？",
        isPresented: versionRestorePresented,
        titleVisibility: .visible,
        presenting: versionPendingRestore
      ) { version in
        Button("恢复版本", role: .destructive) {
          _ = store.restoreDraftVersion(version.id)
          versionPendingRestore = nil
        }
        Button("取消", role: .cancel) {
          versionPendingRestore = nil
        }
      } message: { _ in
        Text("恢复前会自动保存当前内容；仓库路径、远端版本和内部发布状态会保留。")
      }
      .confirmationDialog(
        "清空回收站？",
        isPresented: $isEmptyRecycleBinConfirmationPresented,
        titleVisibility: .visible
      ) {
        Button("全部永久删除", role: .destructive) {
          let ids = store.recycledDrafts.map(\.id)
          for id in ids {
            _ = store.permanentlyDeleteRecycledDraft(id)
          }
          recycleSearchText = ""
        }
        Button("取消", role: .cancel) {}
      } message: {
        let countText = store.recycledDrafts.count.formatted()
        Text("将永久删除回收站中的全部 \(countText) 篇文章及其版本历史。仓库待清理记录仍会保留。")
      }
      .sheet(item: $versionPendingComparison) { version in
        DraftVersionComparisonView(store: store, sourceVersion: version)
      }
  }

  @ViewBuilder
  private var lifecycleContent: some View {
    if isArticleHistory {
      VStack(spacing: 0) {
        HStack {
          Text("历史版本")
            .font(.workbenchHeadline)
          Spacer()
        }
        .padding(WorkbenchSpacing.content)
        Divider()
        lifecycleList
        Divider()
        HStack {
          Spacer()
          closeButton
            .workbenchProminentActionStyle()
        }
        .padding(WorkbenchSpacing.content)
      }
    } else {
      NavigationStack {
        lifecycleList
          .navigationTitle("版本历史与回收站")
          .toolbar {
            if presentation == .standalone {
              ToolbarItem(placement: .confirmationAction) {
                closeButton
              }
            }
          }
      }
    }
  }

  private var lifecycleList: some View {
    List {
      versionHistorySection
      if !isArticleHistory {
        recycleBinSection
        repositoryCleanupSection
      }
    }
    .accessibilityIdentifier("data-management-drafts-task")
  }

  private var closeButton: some View {
    Button("完成") {
      dismiss()
    }
    .accessibilityIdentifier("data-management-drafts-task-close")
  }

  private var versionHistorySection: some View {
    Section {
      if let draft = selectedDraft {
        HStack {
          VStack(alignment: .leading, spacing: 3) {
            Text(draft.title.nilIfEmpty ?? "未命名文章")
              .font(.workbenchHeadline)
            Text("最多保留 30 个去重版本；连续编辑每 5 分钟最多记录一次。")
              .font(.workbenchMetadata)
              .foregroundStyle(.workbenchSecondary)
          }
          Spacer()
          Button {
            _ = store.createManualVersion(for: draft.id)
          } label: {
            Label("保存当前版本", systemImage: "camera")
          }
        }

        if selectedDraftVersions.isEmpty {
          EmptyStateView(
            title: "暂无版本历史",
            message: "编辑、手动保存、恢复或删除前会自动创建版本。",
            systemImage: "clock.arrow.circlepath",
            density: .inline
          )
        } else {
          ForEach(selectedDraftVersions) { version in
            let bodyText = version.draft.bodyMarkdown.trimmedForPublishing
            let charCountText = bodyText.count.formatted()
            HStack(alignment: .top, spacing: 12) {
              Image(systemName: version.reason == .manual ? "camera.fill" : "clock.fill")
                .foregroundStyle(.workbenchSecondary)
                .frame(width: 20)
              VStack(alignment: .leading, spacing: 4) {
                Text(version.reason.localizedDisplayNameKey)
                  .font(.workbenchMetadata.weight(.semibold))
                Text(
                  "\(version.capturedAt.formatted(date: .abbreviated, time: .shortened)) · 约 \(charCountText) 字"
                )
                .font(.workbenchMetadata)
                .foregroundStyle(.workbenchSecondary)
                Text(bodyText.nilIfEmpty ?? "空白正文")
                  .font(.workbenchMetadata)
                  .foregroundStyle(.workbenchSecondary)
                  .lineLimit(2)
              }
              Spacer()
              Button {
                ClipboardWriter.copy(
                  version.draft.bodyMarkdown,
                  successMessage: String(localized: "已复制历史版本正文。")
                ) {
                  EditorAccessibilityAnnouncementCenter.announce($0)
                }
                copiedVersionID = version.id
                Task { @MainActor in
                  do { try await Task.sleep(for: .seconds(1.5)) } catch {}
                  if copiedVersionID == version.id { copiedVersionID = nil }
                }
              } label: {
                if copiedVersionID == version.id {
                  Label("已复制", systemImage: "checkmark")
                    .foregroundStyle(WorkbenchTheme.success)
                } else {
                  Label("复制正文", systemImage: "doc.on.doc")
                }
              }
              .help("复制这个历史版本的 Markdown 正文")
              .disabled(bodyText.isEmpty)
              .accessibilityIdentifier("draft-version-copy-\(version.id.uuidString)")
              Button {
                versionPendingComparison = version
              } label: {
                Label("比较", systemImage: "arrow.left.arrow.right")
              }
              .help("比较这个版本与当前文章或其他版本")
              Button("恢复") {
                versionPendingRestore = version
              }
            }
          }
        }
      } else {
        EmptyStateView(title: "未选择文章", systemImage: "doc", density: .inline)
      }
    } header: {
      Label("当前文章版本", systemImage: "clock.arrow.circlepath")
    }
  }

  private var filteredRecycledDrafts: [RecycledDraft] {
    let sorted = store.recycledDrafts.sorted { $0.deletedAt > $1.deletedAt }
    let query = recycleSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return sorted }
    return sorted.filter { recycled in
      let candidates = [
        recycled.draft.title,
        recycled.draft.slug,
        recycled.draft.repositoryPath ?? "",
      ]
      return candidates.contains {
        $0.range(
          of: query,
          options: [.caseInsensitive, .diacriticInsensitive],
          range: nil,
          locale: .autoupdatingCurrent
        ) != nil
      }
    }
  }

  private var recycleBinSection: some View {
    Section {
      if store.recycledDrafts.isEmpty {
        Text("回收站为空")
          .foregroundStyle(.workbenchSecondary)
      } else {
        if store.recycledDrafts.count > 1 {
          HStack(spacing: WorkbenchSpacing.control) {
            TextField("筛选回收站文章", text: $recycleSearchText)
              .textFieldStyle(.roundedBorder)
              .accessibilityLabel("筛选回收站文章")
              .accessibilityIdentifier("draft-recycle-search")
            if !recycleSearchText.isEmpty {
              Button {
                recycleSearchText = ""
              } label: {
                Image(systemName: "xmark.circle.fill")
                  .foregroundStyle(.workbenchSecondary)
              }
              .buttonStyle(.borderless)
              .accessibilityLabel("清空回收站筛选")
            }
            Spacer(minLength: 0)
            Button(role: .destructive) {
              isEmptyRecycleBinConfirmationPresented = true
            } label: {
              Label("清空回收站…", systemImage: "trash.slash")
                .foregroundStyle(WorkbenchTheme.risk)
            }
            .tint(WorkbenchTheme.risk)
            .accessibilityIdentifier("draft-recycle-empty-all")
          }
        }
        if filteredRecycledDrafts.isEmpty {
          Text("没有匹配的回收站文章")
            .foregroundStyle(.workbenchSecondary)
        } else {
          ForEach(filteredRecycledDrafts) { recycled in
            VStack(alignment: .leading, spacing: 8) {
              HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                  Text(recycled.draft.title.nilIfEmpty ?? "未命名文章")
                    .font(.workbenchHeadline)
                  Text("删除于 \(recycled.deletedAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.workbenchMetadata)
                    .foregroundStyle(.workbenchSecondary)
                }
                Spacer()
                Button {
                  _ = store.restoreRecycledDraft(recycled.id)
                } label: {
                  Label("恢复", systemImage: "arrow.uturn.backward")
                    .foregroundStyle(WorkbenchTheme.success)
                }
                .help(Text("恢复文章并取消尚未执行的仓库清理请求"))

                Button(role: .destructive) {
                  draftPendingPermanentDeletion = recycled
                } label: {
                  Label("永久删除", systemImage: "trash")
                    .foregroundStyle(WorkbenchTheme.risk)
                }
                .tint(WorkbenchTheme.risk)
                .help(Text("永久删除回收站副本和版本历史"))
              }

              if let repositoryPath = recycled.draft.repositoryPath?.nilIfEmpty {
                Label(repositoryPath, systemImage: "externaldrive.badge.exclamationmark")
                  .font(.workbenchMetadata.monospaced())
                  .foregroundStyle(WorkbenchTheme.warning)
              }
            }
            .padding(.vertical, WorkbenchSpacing.tight)
          }
        }
      }
    } header: {
      Label("文章回收站", systemImage: "trash")
    } footer: {
      Text("恢复文章会自动取消尚未执行的仓库清理请求。")
    }
  }

  private var repositoryCleanupSection: some View {
    Section {
      if store.pendingRepositoryCleanupRequests.isEmpty {
        Text("没有待处理的仓库文件")
          .foregroundStyle(.workbenchSecondary)
      } else {
        ForEach(store.pendingRepositoryCleanupRequests) { request in
          VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
              VStack(alignment: .leading, spacing: 4) {
                Text(request.draftTitle.nilIfEmpty ?? "未命名文章")
                  .font(.workbenchHeadline)
                Text(request.repositoryPath)
                  .font(.workbenchMetadata.monospaced())
                  .textSelection(.enabled)
                if let profile = store.profiles.first(where: { $0.id == request.siteProfileID }) {
                  Label(profile.name, systemImage: "square.stack.3d.up")
                    .font(.workbenchMetadata)
                    .foregroundStyle(.workbenchSecondary)
                }
                cleanupPreviewSummary(request)
                Label(
                  request.remoteStatus.localizedDisplayName,
                  systemImage: remoteCleanupStatusImage(request.remoteStatus)
                )
                .font(.workbenchMetadata)
                .foregroundStyle(remoteCleanupStatusColor(request.remoteStatus))
                if let errorMessage = request.lastRemoteErrorMessage?.nilIfEmpty {
                  Text(errorMessage)
                    .font(.workbenchMetadata)
                    .foregroundStyle(WorkbenchTheme.warning)
                    .lineLimit(2)
                }
                if let reviewURL = request.remoteReviewURL?.nilIfEmpty,
                  let url = URL(string: reviewURL)
                {
                  Link("打开下线 PR/MR", destination: url)
                    .font(.workbenchMetadata)
                }
              }
              Spacer()
              if request.needsRemoteCleanup {
                Button("从网站下线…", role: .destructive) {
                  remoteCleanupPendingExecution = request
                }
                .disabled(store.isRemoteRepositoryPublishing || store.isRemoteRepositoryChecking)
              } else if request.isAwaitingRemoteReview {
                Button("PR/MR 已关闭…") {
                  remoteCleanupReviewClosurePending = request
                }
              }
              if request.needsLocalCleanup {
                Button("保留本地文件") {
                  _ = store.keepRepositoryFile(request.id)
                }
                Button("清理本地文件", role: .destructive) {
                  cleanupPendingExecution = DraftRepositoryCleanupConfirmation(
                    request: request,
                    preview: store.repositoryCleanupPreview(for: request.id)
                  )
                }
              }
            }
          }
          .padding(.vertical, WorkbenchSpacing.tight)
        }
      }
    } header: {
      Label("仓库待清理", systemImage: "externaldrive.badge.xmark")
    } footer: {
      Text("一键下线会核对远端版本、提交删除并清理本地 Markdown；PR/MR 模式会等待合并确认。可能被其他文章复用的图片不会自动删除。")
    }
  }

  @ViewBuilder
  private func cleanupPreviewSummary(_ request: DraftRepositoryCleanupRequest) -> some View {
    if let preview = store.repositoryCleanupPreview(for: request.id),
      let diff = preview.fileDiffs.first
    {
      Label(
        diff.status == .deleted ? "本地文件存在，等待清理" : "本地文件已不存在",
        systemImage: diff.status == .deleted ? "exclamationmark.triangle" : "checkmark.circle"
      )
      .font(.workbenchMetadata)
      .foregroundStyle(diff.status == .deleted ? WorkbenchTheme.warning : WorkbenchTheme.success)
    } else {
      Label("尚未配置可访问的本地仓库", systemImage: "questionmark.folder")
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
    }
  }

  private var permanentDeletionPresented: Binding<Bool> {
    Binding(
      get: { draftPendingPermanentDeletion != nil },
      set: { if !$0 { draftPendingPermanentDeletion = nil } }
    )
  }

  private var cleanupExecutionPresented: Binding<Bool> {
    Binding(
      get: { cleanupPendingExecution != nil },
      set: { if !$0 { cleanupPendingExecution = nil } }
    )
  }

  private var remoteCleanupExecutionPresented: Binding<Bool> {
    Binding(
      get: { remoteCleanupPendingExecution != nil },
      set: { if !$0 { remoteCleanupPendingExecution = nil } }
    )
  }

  private var remoteCleanupReviewClosurePresented: Binding<Bool> {
    Binding(
      get: { remoteCleanupReviewClosurePending != nil },
      set: { if !$0 { remoteCleanupReviewClosurePending = nil } }
    )
  }

  private func remoteCleanupStatusImage(
    _ status: DraftRepositoryRemoteCleanupStatus
  ) -> String {
    switch status {
    case .pending:
      return "globe.badge.chevron.backward"
    case .reviewRequested:
      return "arrow.triangle.pull"
    case .completed:
      return "checkmark.circle"
    }
  }

  private func remoteCleanupStatusColor(
    _ status: DraftRepositoryRemoteCleanupStatus
  ) -> Color {
    switch status {
    case .pending, .reviewRequested:
      return WorkbenchTheme.warning
    case .completed:
      return WorkbenchTheme.success
    }
  }

  private var versionRestorePresented: Binding<Bool> {
    Binding(
      get: { versionPendingRestore != nil },
      set: { if !$0 { versionPendingRestore = nil } }
    )
  }
}
