import AppKit
import PublishingPreviewCore
import PublishingWorkbenchCore
import SwiftUI

struct LocalSitePreviewPanelView: View {
  let store: WorkbenchStore
  @ObservedObject private var state: WorkbenchLocalSitePreviewFeatureFacade
  @StateObject private var externalBrowserPreviewCoordinator: ExternalBrowserPreviewCoordinator
  @State private var navigationError: String?
  @State private var pendingAuthorizationRequest: LocalSitePreviewAuthorizationRequest?
  @State private var didCopyPreviewURL = false

  init(store: WorkbenchStore, state: WorkbenchLocalSitePreviewFeatureFacade) {
    self.store = store
    _state = ObservedObject(wrappedValue: state)
    _externalBrowserPreviewCoordinator = StateObject(
      wrappedValue: ExternalBrowserPreviewCoordinator(store: store)
    )
  }

  var body: some View {
    VStack(spacing: 0) {
      header
      Divider()
      content
    }
    .localSitePreviewTrustConfirmation(
      request: $pendingAuthorizationRequest,
      entryPoint: .panel,
      authorize: { request in
        state.authorizeAndStart(request)
      }
    )
    .onChange(of: state.activeProfileID) {
      navigationError = nil
      pendingAuthorizationRequest = nil
      externalBrowserPreviewCoordinator.cancelPendingOpen()
    }
    .onChange(of: state.selectedDraftID) { _, draftID in
      externalBrowserPreviewCoordinator.cancelPendingOpen(ifDraftIsNoLongerCurrent: draftID)
    }
    .onChange(of: state.runtimeStatus.isRunning) {
      navigationError = nil
    }
    .onDisappear {
      externalBrowserPreviewCoordinator.cancelPendingOpen()
    }
    .externalBrowserPreviewPresentation(coordinator: externalBrowserPreviewCoordinator)
  }

  static func endpointSummary(
    plan: LocalSitePreviewPlan,
    runtimePreviewURL: URL?
  ) -> String {
    let siteName = plan.siteKind.localizedDisplayName
    if let runtimePreviewURL, let endpoint = formattedEndpoint(from: runtimePreviewURL) {
      return "\(siteName) · \(endpoint)"
    }
    if let planEndpoint = formattedEndpoint(from: plan.previewURL) {
      return "\(siteName) · \(planEndpoint)"
    }
    if let port = plan.port, port > 0 {
      return "\(siteName) · 127.0.0.1:\(port)"
    }
    return "\(siteName) · \(String(localized: "启动时分配本地端口"))"
  }

  static func canOpenInBrowser(
    isRunning: Bool,
    previewURL: URL?,
    isCoordinatorBusy: Bool
  ) -> Bool {
    isRunning && previewURL != nil && !isCoordinatorBusy
  }

  private static func formattedEndpoint(from url: URL) -> String? {
    guard let host = url.host, !host.isEmpty else { return nil }
    if let port = url.port, port > 0 {
      return "\(host):\(port)"
    }
    return nil
  }

  private var header: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: WorkbenchSpacing.card) {
        headerTitleBlock
        Spacer(minLength: WorkbenchSpacing.control)
        headerControls
      }
      VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
        headerTitleBlock
        headerControls
      }
    }
    .padding(WorkbenchSpacing.content)
  }

  private var headerTitleBlock: some View {
    VStack(alignment: .leading, spacing: 3) {
      Text("本地站点预览")
        .font(.workbenchTitle2.weight(.semibold))
      if let plan = state.plan {
        Text(
          Self.endpointSummary(
            plan: plan,
            runtimePreviewURL: state.runtimeStatus.previewURL
          )
        )
        .font(.workbenchMetadata.monospaced())
        .foregroundStyle(.workbenchSecondary)
      } else {
        Text("尚未识别可启动的本地站点")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      }
    }
  }

  private var headerControls: some View {
    WorkbenchFlowLayout(spacing: WorkbenchSpacing.control, lineSpacing: WorkbenchSpacing.tight) {
      if let plan = state.plan, plan.siteKind == .jinfang {
        Picker(
          "预览范围",
          selection: Binding(
            get: { state.plan?.includesDrafts ?? false },
            set: { includesDrafts in
              externalBrowserPreviewCoordinator.cancelPendingOpen()
              pendingAuthorizationRequest = nil
              if let disposition = state.setJinfangPreviewIncludesDrafts(includesDrafts) {
                pendingAuthorizationRequest = LocalSitePreviewTrustConfirmationPolicy.request(
                  from: disposition, entryPoint: .panel
                )
              }
            }
          )
        ) {
          Text("公开内容").tag(false)
          Text("包含草稿").tag(true)
        }
        .pickerStyle(.segmented)
        .frame(minWidth: 190)
        .fixedSize()
        .accessibilityIdentifier("local-site-preview-visibility")
      }

      if let activePreviewURL = previewURL {
        Button {
          ClipboardWriter.copy(
            activePreviewURL.absoluteString,
            successMessage: String(localized: "已复制本地预览链接。")
          ) {
            EditorAccessibilityAnnouncementCenter.announce($0)
          }
          didCopyPreviewURL = true
          Task { @MainActor in
            do {
              try await Task.sleep(for: .seconds(1.5))
              didCopyPreviewURL = false
            } catch {}
          }
        } label: {
          Label(
            didCopyPreviewURL ? String(localized: "已复制") : String(localized: "复制链接"),
            systemImage: didCopyPreviewURL ? "checkmark" : "link"
          )
        }
        .buttonStyle(.bordered)
        .fixedSize()
        .accessibilityIdentifier("local-site-preview-copy-url")

        Button {
          if let disposition = state.reload() {
            pendingAuthorizationRequest = LocalSitePreviewTrustConfirmationPolicy.request(
              from: disposition,
              entryPoint: .panel
            )
          }
        } label: {
          Label("刷新", systemImage: "arrow.clockwise")
        }
        .buttonStyle(.bordered)
        .fixedSize()
        .disabled(!state.runtimeStatus.isRunning)

        Button {
          openPreviewInBrowser()
        } label: {
          Label("浏览器打开", systemImage: "safari")
        }
        .buttonStyle(.bordered)
        .fixedSize()
        .disabled(
          !Self.canOpenInBrowser(
            isRunning: state.runtimeStatus.isRunning,
            previewURL: activePreviewURL,
            isCoordinatorBusy: externalBrowserPreviewCoordinator.isBusy
          )
        )
      }

      if state.runtimeStatus.isRunning {
        Button {
          externalBrowserPreviewCoordinator.cancelPendingOpen()
          state.stop()
        } label: {
          Label("停止", systemImage: "stop.circle")
        }
        .buttonStyle(.bordered)
        .fixedSize()
      } else {
        Button {
          requestStart()
        } label: {
          Label("启动预览", systemImage: "play.circle")
        }
        .workbenchProminentActionStyle()
        .fixedSize()
        .disabled(state.plan?.diagnostics.isReadyToStart != true)
      }
    }
  }

  @ViewBuilder
  private var content: some View {
    if let plan = state.plan, plan.siteKind == .quartz,
      state.runtimeStatus.isRunning, !state.runtimeStatus.isReachable
    {
      VStack(spacing: 16) {
        ProgressView()
        Text("正在构建 Quartz 4 静态预览…")
          .foregroundStyle(.workbenchSecondary)
        statusBar
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else if let plan = state.plan, state.runtimeStatus.isRunning {
      VStack(spacing: 0) {
        LocalSitePreviewWebView(
          url: state.runtimeStatus.previewURL ?? plan.previewURL,
          reloadToken: state.refreshToken,
          isServerReachable: state.runtimeStatus.isReachable,
          onNavigationError: { message in
            navigationError = message
          }
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)

        statusBar
      }
    } else if let plan = state.plan {
      ScrollView {
        diagnosticsView(plan: plan)
          .frame(maxWidth: 760, alignment: .leading)
          .padding(WorkbenchSpacing.spacious)
          .frame(maxWidth: .infinity, alignment: .center)
      }
    } else {
      EmptyStateView(
        title: "没有可用的本地预览",
        message: "请先为当前站点选择本地仓库，然后扫描仓库以识别启动命令。",
        systemImage: "safari"
      )
    }
  }

  private var statusBar: some View {
    HStack(spacing: 8) {
      Image(systemName: state.runtimeStatus.isReachable ? "checkmark.circle.fill" : "play.circle")
        .foregroundStyle(
          state.runtimeStatus.isReachable ? WorkbenchTheme.success : WorkbenchTheme.progress)
      Text(state.runtimeStatus.message)
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
      if let navigationError {
        Text("· " + navigationError)
          .font(.workbenchMetadata)
          .foregroundStyle(WorkbenchTheme.warning)
          .lineLimit(1)
      }
      Spacer()
      if let pid = state.runtimeStatus.processIdentifier {
        Text("PID \(pid)")
          .font(.workbenchMetadata.monospaced())
          .foregroundStyle(.workbenchSecondary)
      }
    }
    .padding(.horizontal, WorkbenchSpacing.card)
    .padding(.vertical, WorkbenchSpacing.control)
    .background(WorkbenchBackgroundStyle.card)
  }

  private func diagnosticsView(plan: LocalSitePreviewPlan) -> some View {
    VStack(alignment: .leading, spacing: 16) {
      VStack(alignment: .leading, spacing: 5) {
        Label(
          plan.diagnostics.statusTitle,
          systemImage: plan.diagnostics.isReadyToStart
            ? "checkmark.seal" : "exclamationmark.triangle"
        )
        .font(.workbenchHeadline)
        .foregroundStyle(
          plan.diagnostics.isReadyToStart ? WorkbenchTheme.success : WorkbenchTheme.warning)
        Text(state.runtimeStatus.message)
          .font(.workbenchBody)
          .foregroundStyle(.workbenchSecondary)
      }

      VStack(alignment: .leading, spacing: 8) {
        Text("启动命令")
          .font(.workbenchBody.weight(.semibold))
        Text(plan.command)
          .font(.workbenchMetadata.monospaced())
          .textSelection(.enabled)
          .padding(WorkbenchSpacing.card)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(
            WorkbenchBackgroundStyle.control,
            in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card))
      }

      if !plan.diagnostics.dependencies.isEmpty {
        VStack(alignment: .leading, spacing: 8) {
          Text("依赖与脚本")
            .font(.workbenchBody.weight(.semibold))
          ForEach(plan.diagnostics.dependencies) { dependency in
            HStack(alignment: .top, spacing: 8) {
              Image(systemName: dependencyIcon(dependency.status))
                .foregroundStyle(dependencyColor(dependency.status))
              VStack(alignment: .leading, spacing: 2) {
                Text(dependency.name)
                  .font(.workbenchBody.weight(.medium))
                Text(dependency.detail)
                  .font(.workbenchMetadata)
                  .foregroundStyle(.workbenchSecondary)
                if let suggestedAction = dependency.suggestedAction {
                  Text(suggestedAction)
                    .font(.workbenchMetadata)
                    .foregroundStyle(WorkbenchTheme.warning)
                }
              }
            }
          }
        }
      }

      if !plan.diagnostics.issues.isEmpty {
        VStack(alignment: .leading, spacing: 8) {
          Text("仓库提示")
            .font(.workbenchBody.weight(.semibold))
          ForEach(plan.diagnostics.issues) { issue in
            Label(
              issue.message,
              systemImage: issue.severity.isBlocking ? "xmark.octagon" : "info.circle"
            )
            .font(.workbenchMetadata)
            .foregroundStyle(
              issue.severity.isBlocking ? WorkbenchTheme.risk : WorkbenchTheme.secondaryText
            )
          }
        }
      }

      if !state.runtimeStatus.isRunning,
        !state.runtimeStatus.recentLogLines.isEmpty
      {
        VStack(alignment: .leading, spacing: 8) {
          Text("SSG / 构建失败详情")
            .font(.workbenchBody.weight(.semibold))
          ForEach(state.runtimeStatus.diagnostics) { diagnostic in
            Text(verbatim: "\(diagnostic.relativePath):\(diagnostic.line): \(diagnostic.message)")
              .font(.workbenchMetadata.monospaced())
              .textSelection(.enabled)
          }
          Text(verbatim: state.runtimeStatus.recentLogLines.suffix(20).joined(separator: "\n"))
            .font(.workbenchMetadata.monospaced())
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
      }

      ForEach(plan.notes, id: \.self) { note in
        Label(note, systemImage: "lightbulb")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      }
    }
    .padding(WorkbenchSpacing.content)
    .background(
      WorkbenchBackgroundStyle.card, in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.panel)
    )
  }

  private func dependencyIcon(_ status: LocalSitePreviewDependencyStatus) -> String {
    switch status {
    case .available:
      return "checkmark.circle.fill"
    case .warning:
      return "exclamationmark.triangle.fill"
    case .missing, .invalid:
      return "xmark.circle.fill"
    }
  }

  private func dependencyColor(_ status: LocalSitePreviewDependencyStatus) -> Color {
    switch status {
    case .available:
      return WorkbenchTheme.success
    case .warning:
      return WorkbenchTheme.warning
    case .missing, .invalid:
      return WorkbenchTheme.risk
    }
  }

  private var previewURL: URL? {
    state.runtimeStatus.previewURL ?? state.plan?.previewURL
  }

  private func openPreviewInBrowser() {
    if let draftID = state.selectedDraftID,
      let draft = store.draft(for: draftID),
      !draft.isGeneralDraft,
      draft.belongs(toSiteProfileID: state.activeProfileID),
      draft.repositoryPath?.normalizedRelativePath().nilIfEmpty != nil
    {
      externalBrowserPreviewCoordinator.openSiteHome(for: draftID)
    } else {
      externalBrowserPreviewCoordinator.openRunningSiteHome()
    }
  }

  private func requestStart() {
    pendingAuthorizationRequest = LocalSitePreviewTrustConfirmationPolicy.request(
      from: state.start(),
      entryPoint: .panel
    )
  }
}
