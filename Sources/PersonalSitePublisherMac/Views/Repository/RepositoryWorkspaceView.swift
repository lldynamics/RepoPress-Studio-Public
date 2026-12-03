import AppKit
import PublishingSyncCore
import PublishingWorkbenchCore
import SwiftUI

struct RepositoryWorkspaceView: View {
  @WorkspaceModuleVisibilityStorage var moduleVisibility
  @Environment(\.workbenchAccentColor) var workbenchAccentColor
  let store: WorkbenchStore
  @ObservedObject private var workspaceObservation: WorkbenchRepositoryWorkspaceObservationFacade
  @StateObject var externalBrowserPreviewCoordinator: ExternalBrowserPreviewCoordinator
  @Binding var stage: RepositoryContextStage
  @Binding var changedFileSelection: RepositoryChangedFileSelection?
  @Environment(\.openSettings) var openSettings
  @Environment(\.publishCommandAction) var publishCommandAction
  @Environment(\.localSitePreviewCommandAction) var localSitePreviewCommandAction
  @Environment(\.settingsWorkspaceCommandAction) var settingsWorkspaceCommandAction
  @Environment(\.showPublishChecks) var showPublishChecks
  @State var isOverviewMoreToolsExpanded = false
  @State var pendingRepositoryCreationTarget: SiteOperationConfirmationTarget?
  @State var createsPrivateRepository = true
  @State var repositoryCreationFailureMessage: String?
  @State var pendingRemoteArticleImport: RemoteArticleImportConfirmation?
  @State var pendingRepositorySafeSyncConfirmation: RepositorySafeSyncConfirmation?
  @State var pendingRepositoryRebaseSyncConfirmation: RepositoryRebaseSyncConfirmation?

  init(
    store: WorkbenchStore,
    stage: Binding<RepositoryContextStage>,
    changedFileSelection: Binding<RepositoryChangedFileSelection?>
  ) {
    self.store = store
    _workspaceObservation = ObservedObject(
      wrappedValue: store.repositoryWorkspaceObservation
    )
    _externalBrowserPreviewCoordinator = StateObject(
      wrappedValue: ExternalBrowserPreviewCoordinator(store: store)
    )
    _stage = stage
    _changedFileSelection = changedFileSelection
  }

  var body: some View {
    VStack(spacing: 0) {
      if stage == .history, hasPendingRepositoryRecovery {
        repositoryWorkflowBanner
          .padding(.horizontal, WorkbenchSpacing.page)
          .padding(.top, WorkbenchSpacing.card)
      }
      if stage == .history {
        ReleaseHistoryDetailView(store: store)
      } else {
        repositoryContent
          .accessibilityElement(children: .contain)
          .accessibilityIdentifier("repository-workspace")
      }
    }
    .sheet(item: $pendingRepositoryCreationTarget) { target in
      let profile = target.profile
      RemoteRepositoryCreationConfirmationView(
        siteName: profile.name,
        providerName: profile.repositoryProvider.localizedDisplayName,
        owner: profile.repoOwner,
        repositoryName: profile.repoName,
        createsPrivateRepository: $createsPrivateRepository,
        isCreating: store.isRemoteRepositoryChecking,
        failureMessage: repositoryCreationFailureMessage,
        cancelAction: {
          pendingRepositoryCreationTarget = nil
        },
        createAction: { createRepositoryFromConfirmation(target) }
      )
    }
    .sheet(item: $pendingRemoteArticleImport) { confirmation in
      RemoteArticleImportPreviewView(
        siteName: confirmation.target.profile.name,
        repositoryName: confirmation.target.profile.repositoryDisplayName,
        files: confirmation.files,
        cancelAction: {
          pendingRemoteArticleImport = nil
        },
        confirmAction: { repositoryPaths in
          let frozenPaths = repositoryPaths
          pendingRemoteArticleImport = nil
          Task { @MainActor in
            _ = await store.importRemoteArticleDraftsFromRepository(
              repositoryPaths: frozenPaths,
              expectedTarget: confirmation.target
            )
          }
        }
      )
    }
    .sheet(item: $pendingRepositorySafeSyncConfirmation) { confirmation in
      RepositorySafeSyncConfirmationView(
        confirmation: confirmation,
        isApplying: store.isLocalRepositoryBranchOperationRunning,
        feedback: store.publishActionFeedback,
        cancelAction: {
          pendingRepositorySafeSyncConfirmation = nil
        },
        confirmAction: {
          applyRepositorySafeSync(confirmation)
        }
      )
    }
    .sheet(item: $pendingRepositoryRebaseSyncConfirmation) { confirmation in
      RepositoryRebaseSyncConfirmationView(
        confirmation: confirmation,
        isApplying: store.isLocalRepositoryBranchOperationRunning,
        feedback: store.publishActionFeedback,
        cancelAction: {
          pendingRepositoryRebaseSyncConfirmation = nil
        },
        confirmAction: {
          applyRepositoryRebaseSync(confirmation)
        }
      )
    }
    .onChange(of: store.repositoryReport) { _, report in
      let reconciled = RepositoryChangedFileSelectionPresentation.reconciledSelection(
        changedFileSelection,
        localFiles: report?.changedFiles ?? [],
        remoteFiles: report?.remoteChangedFiles ?? []
      )
      if changedFileSelection != reconciled {
        changedFileSelection = reconciled
      }
    }
    .externalBrowserPreviewPresentation(coordinator: externalBrowserPreviewCoordinator)
    .onChange(of: store.activeProfile) {
      externalBrowserPreviewCoordinator.cancelPendingOpen()
      pendingRepositoryCreationTarget = nil
      pendingRemoteArticleImport = nil
      pendingRepositorySafeSyncConfirmation = nil
      pendingRepositoryRebaseSyncConfirmation = nil
    }
    .onDisappear {
      externalBrowserPreviewCoordinator.cancelPendingOpen()
    }
  }

  private var hasPendingRepositoryRecovery: Bool {
    store.repositoryOperationLifecycle?.isOperationInProgress == true
      || store.repositoryRebaseRecoveryContext != nil
      || store.repositoryRebaseRecoveryDiagnostic != nil
  }

  private var repositoryContent: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 20) {
        VStack(alignment: .leading, spacing: 5) {
          Text(repositoryPageTitle)
            .font(.workbenchPageTitle)
            .accessibilityAddTraits(.isHeader)
          Text(repositoryPageSubtitle)
            .font(.workbenchPageSubtitle)
            .foregroundStyle(.workbenchSecondary)
        }

        repositoryPrimaryActions
        repositoryWorkflowBanner
        repositoryPrimaryContent
      }
      .workbenchOperationalPageLayout()
    }
    // Each page starts with its own viewport. Reusing a deeply scrolled lazy
    // stack for a shorter page can leave its content outside the visible area.
    .id(stage)
  }

  private var repositoryPageTitle: LocalizedStringKey {
    switch stage {
    case .changes:
      return "文件变更"
    case .overview, .history:
      return "站点"
    }
  }

  private var repositoryPageSubtitle: LocalizedStringKey {
    switch stage {
    case .changes:
      return "先处理网站更新，再审阅这台 Mac 上的变化，确认后进入统一发布流程。"
    case .overview, .history:
      return "管理仓库、图片资源和发布记录；最终写入与发布统一在发布流程中确认。"
    }
  }

  @ViewBuilder
  private var repositoryPrimaryContent: some View {
    if hasSelectedRepository {
      if store.repositoryReport != nil || stage == .overview {
        repositoryStageContent
      } else {
        repositoryScanRequiredState
      }
    } else {
      repositoryGettingStartedGuide
    }
  }

  private func createRepositoryFromConfirmation(_ target: SiteOperationConfirmationTarget) {
    let privateRepository = createsPrivateRepository
    repositoryCreationFailureMessage = nil
    Task { @MainActor in
      let result = await store.createRemoteRepositoryForActiveProfile(
        privateRepository: privateRepository,
        expectedTarget: target
      )
      guard pendingRepositoryCreationTarget?.id == target.id else { return }
      guard result != nil else {
        repositoryCreationFailureMessage = store.publishActionMessage
        return
      }
      store.refreshPublishPreviewInBackground()
      pendingRepositoryCreationTarget = nil
    }
  }

  func presentRemoteArticleImportPreview(_ files: [RepositoryChangedFile]) {
    let confirmation = RemoteArticleImportConfirmation(profile: store.activeProfile, files: files)
    pendingRemoteArticleImport = confirmation.files.isEmpty ? nil : confirmation
  }

  func presentRepositoryCreationConfirmation() {
    createsPrivateRepository = true
    repositoryCreationFailureMessage = nil
    pendingRepositoryCreationTarget = SiteOperationConfirmationTarget(profile: store.activeProfile)
  }

  private func applyRepositorySafeSync(_ confirmation: RepositorySafeSyncConfirmation) {
    Task { @MainActor in
      guard await store.applyRepositorySafeSync(confirmation) != nil else { return }
      pendingRepositorySafeSyncConfirmation = nil
    }
  }

  private func applyRepositoryRebaseSync(_ confirmation: RepositoryRebaseSyncConfirmation) {
    Task { @MainActor in
      let result = await store.applyRepositoryRebaseSync(confirmation)
      if result != nil || store.repositoryMergeConflictSession?.conflicts.isEmpty == false {
        pendingRepositoryRebaseSyncConfirmation = nil
      }
    }
  }

  func openDataManagement(_ section: DataManagementSection = .migration) {
    SettingsNavigation.present(
      destination: .data(SettingsDataDestination(rawValue: section.rawValue) ?? .migration),
      workspaceAction: settingsWorkspaceCommandAction
    ) {
      openSettings()
    }
  }
}

struct RepositorySiteCheckButton: View {
  let profile: SiteProfile
  let branch: String?
  @State private var showsCheck = false

  var body: some View {
    Button {
      showsCheck = true
    } label: {
      Label("站点验收", systemImage: "checkmark.seal")
    }
    .buttonStyle(.bordered)
    .accessibilityIdentifier("repository-action-site-check")
    .sheet(isPresented: $showsCheck) {
      RepositorySiteCheckSheet(profile: profile, branch: branch)
    }
  }
}

private struct RepositorySiteCheckSheet: View {
  let profile: SiteProfile
  let branch: String?
  @Environment(\.dismiss) private var dismiss
  @State private var result: RepositoryPublishPreflightResult?
  @State private var authorization: RepositoryPublishBuildAuthorization?
  @State private var confirmed = false

  var body: some View {
    Group {
      if let request = result?.authorizationRequest, !confirmed {
        RepositoryPublishBuildTrustConfirmationView(
          request: request,
          cancelAction: { dismiss() },
          confirmAction: {
            authorization = request.authorize()
            result = nil
            confirmed = true
          }
        )
      } else {
        VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
          Text("站点验收").font(.workbenchTitle2.weight(.semibold))
          if let branch {
            Label {
              Text(verbatim: branch)
            } icon: {
              Image(systemName: "arrow.triangle.branch")
            }
          }
          Text("仅在临时目录生成公开版本，结束后清理。")
          if let result {
            Text(verbatim: result.message).textSelection(.enabled)
            if !result.diagnostics.isEmpty {
              ScrollView {
                Text(verbatim: result.diagnostics.joined(separator: "\n"))
                  .font(.workbenchMetadata.monospaced()).textSelection(.enabled)
                  .frame(maxWidth: .infinity, alignment: .leading)
              }
              .frame(maxHeight: 200)
            }
          } else {
            ProgressView()
              .controlSize(.small)
              .accessibilityLabel(Text("站点验收"))
          }
          HStack {
            Spacer()
            Button("关闭") { dismiss() }
              .keyboardShortcut(.cancelAction)
          }
        }
        .padding(WorkbenchSpacing.spacious)
        .frame(width: 520, alignment: .leading)
      }
    }
    .task(id: confirmed) {
      let grant = authorization
      let task = Task.detached(priority: .userInitiated) { [profile] in
        RepositoryPublishPreflightService().run(profile: profile, authorization: grant)
      }
      let outcome = await withTaskCancellationHandler {
        await task.value
      } onCancel: {
        task.cancel()
      }
      guard !Task.isCancelled else { return }
      result = outcome
    }
    .accessibilityIdentifier("repository-site-check-sheet")
  }

}

struct RepositoryProvenanceSignButton: View {
  let store: WorkbenchStore
  let branch: String?
  @State private var showsSheet = false

  var body: some View {
    Button {
      showsSheet = true
    } label: {
      Label("签发存证", systemImage: "signature")
    }
    .buttonStyle(.bordered)
    .help("对公开构建快照的 provenance.txt 签发 OpenPGP 分离式签名与可选 OpenTimestamps 时间戳")
    .accessibilityIdentifier("repository-action-sign-provenance")
    .sheet(isPresented: $showsSheet) {
      RepositoryProvenanceSignSheet(store: store, branch: branch)
    }
  }
}

private struct RepositoryProvenanceSignSheet: View {
  let store: WorkbenchStore
  let branch: String?
  @Environment(\.dismiss) private var dismiss
  @State private var gpgKeyID = ""
  @State private var stampOpenTimestamps = false
  @State private var previewReport: JinfangProvenanceSignatureReport?
  @State private var signedReport: JinfangProvenanceSignatureReport?
  @State private var errorMessage: String?
  @State private var isLoadingPreview = false
  @State private var isSigning = false
  @State private var previewRefreshToken = 0

  var body: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      Text("签发密码学存证")
        .font(.workbenchTitle2.weight(.semibold))

      if let branch {
        Label {
          Text(verbatim: branch)
        } icon: {
          Image(systemName: "arrow.triangle.branch")
        }
        .font(.workbenchMetadata.monospaced())
        .foregroundStyle(.workbenchSecondary)
      }

      Text("在隔离临时目录生成公开快照后，为 provenance.txt 签发 OpenPGP 分离式签名并写入 static/pgp/，绝不读取或暴露 private/ 私密内容。")
        .font(.workbenchSupporting)
        .foregroundStyle(.workbenchSecondary)
        .fixedSize(horizontal: false, vertical: true)

      Divider()

      provenancePreviewBlock

      VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
        Text("签名选项")
          .font(.workbenchBody.weight(.semibold))
        TextField("GPG Key ID 或指纹（留空使用本机默认私钥）", text: $gpgKeyID)
          .textFieldStyle(.roundedBorder)
          .font(.workbenchBody.monospaced())
          .disabled(isSigning)
          .accessibilityLabel("GPG Key ID 或指纹")
          .accessibilityIdentifier("repository-provenance-gpg-key")
        Toggle("同时加盖 OpenTimestamps 比特币日历时间戳 (.ots)", isOn: $stampOpenTimestamps)
          .font(.workbenchBody)
          .disabled(isSigning)
          .accessibilityIdentifier("repository-provenance-stamp-ots")
      }

      if let signedReport {
        signedResultBlock(signedReport)
      }
      if let errorMessage {
        Label {
          Text(verbatim: errorMessage)
            .textSelection(.enabled)
        } icon: {
          Image(systemName: "exclamationmark.triangle.fill")
        }
        .font(.workbenchSupporting)
        .foregroundStyle(WorkbenchTheme.risk)
        .accessibilityIdentifier("repository-provenance-error")
      }

      HStack(spacing: WorkbenchSpacing.control) {
        Button("重新预检") {
          previewRefreshToken &+= 1
        }
        .disabled(isLoadingPreview || isSigning)
        .accessibilityIdentifier("repository-provenance-refresh-preview")

        Spacer()

        Button("关闭") { dismiss() }
          .keyboardShortcut(.cancelAction)

        Button {
          runSignAction()
        } label: {
          if isSigning {
            ProgressView()
              .controlSize(.small)
              .accessibilityLabel(Text("签发存证"))
          } else {
            Text("签发存证")
          }
        }
        .workbenchProminentActionStyle()
        .keyboardShortcut(.defaultAction)
        .disabled(isSigning || isLoadingPreview)
        .accessibilityIdentifier("repository-provenance-confirm-sign")
      }
    }
    .padding(WorkbenchSpacing.spacious)
    .frame(width: 560, alignment: .leading)
    .task(id: previewRefreshToken) {
      await loadDryRunPreview()
    }
    .accessibilityIdentifier("repository-provenance-sign-sheet")
  }

  @ViewBuilder
  private var provenancePreviewBlock: some View {
    let activeReport = signedReport ?? previewReport
    VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
      HStack {
        Text("全站密码学快照摘要")
          .font(.workbenchBody.weight(.semibold))
        Spacer()
        if isLoadingPreview {
          ProgressView()
            .controlSize(.small)
            .accessibilityLabel(Text("正在计算全站摘要"))
        }
      }
      if let report = activeReport {
        if let merkle = report.merkleRoot {
          Text(verbatim: "Merkle Root: \(merkle)")
            .font(.workbenchMetadata.monospaced())
            .textSelection(.enabled)
        }
        if let sha = report.provenanceSha256 {
          Text(verbatim: "provenance SHA-256: \(sha)")
            .font(.workbenchMetadata.monospaced())
            .textSelection(.enabled)
        }
        if let sigPath = report.sigPath {
          let otsPath = report.otsPath ?? "static/pgp/provenance.txt.ots"
          Text(verbatim: "PGP: \(sigPath)  ·  OTS: \(otsPath)")
            .font(.workbenchMetadata.monospaced())
            .foregroundStyle(.workbenchSecondary)
            .textSelection(.enabled)
        }
      } else if !isLoadingPreview {
        Text("点击“重新预检”计算当前公开快照的 Merkle Root 与 provenance.txt 哈希。")
          .font(.workbenchSupporting)
          .foregroundStyle(.workbenchSecondary)
      }
    }
  }

  private func signedResultBlock(_ report: JinfangProvenanceSignatureReport) -> some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
      Label("已完成站点密码学存证签发", systemImage: "checkmark.seal.fill")
        .font(.workbenchBody.weight(.medium))
        .foregroundStyle(WorkbenchTheme.success)
      if report.pgpSigned == true {
        Text("OpenPGP 分离式签名已写入仓库静态目录。")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      } else if let pgpError = report.pgpError, !pgpError.isEmpty {
        Text(verbatim: "PGP: \(pgpError)")
          .font(.workbenchMetadata.monospaced())
          .foregroundStyle(WorkbenchTheme.warning)
      }
      if report.otsStamped == true {
        Text("OpenTimestamps 日历时间戳已写入仓库静态目录。")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      } else if let otsError = report.otsError, !otsError.isEmpty {
        Text(verbatim: "OTS: \(otsError)")
          .font(.workbenchMetadata.monospaced())
          .foregroundStyle(WorkbenchTheme.warning)
      }
    }
    .accessibilityIdentifier("repository-provenance-result")
  }

  private func loadDryRunPreview() async {
    isLoadingPreview = true
    errorMessage = nil
    defer { isLoadingPreview = false }
    do {
      let report = try await store.signActiveJinfangProvenance(dryRun: true)
      guard !Task.isCancelled else { return }
      previewReport = report
    } catch {
      guard !Task.isCancelled else { return }
      errorMessage = describeProvenanceError(error)
    }
  }

  private func runSignAction() {
    isSigning = true
    errorMessage = nil
    signedReport = nil
    let cleanKey = gpgKeyID.trimmingCharacters(in: .whitespacesAndNewlines)
    let stampOTS = stampOpenTimestamps
    Task { @MainActor in
      defer { isSigning = false }
      do {
        let report = try await store.signActiveJinfangProvenance(
          gpgKeyID: cleanKey.isEmpty ? nil : cleanKey,
          stampOpenTimestamps: stampOTS,
          dryRun: false
        )
        signedReport = report
        previewReport = report
        await store.repository.scanAsync()
      } catch {
        errorMessage = describeProvenanceError(error)
      }
    }
  }

  private func describeProvenanceError(_ error: Error) -> String {
    if let signingError = error as? JinfangProvenanceSigningError {
      switch signingError {
      case .notJinfangRepository:
        return String(localized: "当前仓库不是已识别的 Jinfang 站点工作树。")
      case .missingStudioScript:
        return String(localized: "未找到 scripts/studio.mjs 存证签发入口脚本。")
      case .missingNodeRuntime:
        return String(localized: "未检测到受信任的 Node.js 运行时，无法执行存证构建。")
      case .executionFailed(let detail):
        return detail
      }
    }
    return error.localizedDescription
  }
}
