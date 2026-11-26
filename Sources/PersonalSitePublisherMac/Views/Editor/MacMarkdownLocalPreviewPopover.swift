import PublishingPreviewCore
import PublishingWorkbenchCore
import SwiftUI

struct MacMarkdownLocalPreviewPopover: View {
  @EnvironmentObject private var state: WorkbenchLocalSitePreviewFeatureFacade
  let draftID: UUID
  let currentArticlePath: String?
  @ObservedObject var coordinator: ExternalBrowserPreviewCoordinator

  @State private var isCheckingReachability = false
  @State private var pendingAuthorizationRequest: LocalSitePreviewAuthorizationRequest?

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      header
      Divider()
      content
    }
    .frame(width: 360)
    .task(id: state.activeProfileID) {
      pendingAuthorizationRequest = nil
      state.refreshStatus()
      while !Task.isCancelled {
        do {
          try await Task.sleep(for: .seconds(2))
        } catch {
          break
        }
        state.refreshStatus()
      }
    }
    .onChange(of: state.activeProfileID) {
      coordinator.cancelPendingOpen()
    }
    .localSitePreviewTrustConfirmation(
      request: $pendingAuthorizationRequest,
      entryPoint: .markdownPopover,
      authorize: { request in
        state.authorizeAndStart(request)
      }
    )
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("markdown-local-site-preview-popover")
  }

  private var header: some View {
    HStack(spacing: 9) {
      Label(
        "本地预览",
        systemImage: state.runtimeStatus.isRunning ? "safari" : "play.rectangle"
      )
      .font(.workbenchHeadline)

      Spacer(minLength: 8)

      statusBadge
    }
    .padding(.horizontal, WorkbenchSpacing.content)
    .padding(.vertical, WorkbenchSpacing.card)
  }

  @ViewBuilder
  private var content: some View {
    if let plan = state.plan {
      VStack(alignment: .leading, spacing: 12) {
        VStack(alignment: .leading, spacing: 3) {
          Text("\(plan.siteKind.localizedDisplayName) · \(plan.previewURL.absoluteString)")
            .font(.workbenchMetadata.monospaced())
            .foregroundStyle(.workbenchSecondary)
            .lineLimit(1)
            .truncationMode(.middle)

          Text(state.runtimeStatus.message)
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
            .lineLimit(2)
        }

        if plan.siteKind == .jinfang {
          Picker(
            "预览范围",
            selection: Binding(
              get: { state.plan?.includesDrafts ?? false },
              set: { includesDrafts in
                coordinator.cancelPendingOpen()
                pendingAuthorizationRequest = nil
                if let disposition = state.setJinfangPreviewIncludesDrafts(includesDrafts) {
                  pendingAuthorizationRequest = LocalSitePreviewTrustConfirmationPolicy.request(
                    from: disposition, entryPoint: .markdownPopover
                  )
                }
              }
            )
          ) {
            Text("公开内容").tag(false)
            Text("包含草稿").tag(true)
          }
          .pickerStyle(.segmented)
          .accessibilityIdentifier("markdown-local-preview-visibility")
        }

        HStack(spacing: 8) {
          startStopButton

          Button {
            state.refreshStatus()
          } label: {
            Image(systemName: "arrow.clockwise")
              .accessibilityLabel("刷新状态")
          }
          .buttonStyle(.bordered)
          .help(String(localized: "刷新本地预览状态"))
          .accessibilityIdentifier("markdown-local-preview-refresh-status")
        }

        HStack(spacing: 8) {
          Button {
            Task { @MainActor in
              isCheckingReachability = true
              await state.verifyReachability()
              isCheckingReachability = false
            }
          } label: {
            Label("检测端口", systemImage: "network")
          }
          .buttonStyle(.bordered)
          .disabled(!state.runtimeStatus.isRunning || isCheckingReachability)
          .accessibilityIdentifier("markdown-local-preview-check-port")

          Button {
            if let disposition = state.reload() {
              pendingAuthorizationRequest = LocalSitePreviewTrustConfirmationPolicy.request(
                from: disposition,
                entryPoint: .markdownPopover
              )
            }
          } label: {
            Label("刷新预览", systemImage: "arrow.triangle.2.circlepath")
          }
          .buttonStyle(.bordered)
          .disabled(!state.runtimeStatus.isRunning)
          .accessibilityIdentifier("markdown-local-preview-reload")
        }

        HStack(spacing: 8) {
          Button {
            coordinator.openCurrentArticle(for: draftID)
          } label: {
            Label("打开当前文章", systemImage: "safari")
          }
          .buttonStyle(.bordered)
          .disabled(coordinator.isBusy)
          .accessibilityIdentifier("markdown-local-preview-open-browser")
        }

        if !plan.diagnostics.isReadyToStart {
          diagnosticsHint(plan: plan)
        }

        runtimeDiagnostics
      }
      .padding(WorkbenchSpacing.content)
    } else {
      VStack(alignment: .leading, spacing: 8) {
        Label("尚未配置本地站点", systemImage: "exclamationmark.triangle")
          .font(.workbenchBody.weight(.semibold))
          .foregroundStyle(WorkbenchTheme.warning)
        Text("当前写作界面没有可用的本地仓库，暂时无法启动预览。")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
        Text("请在站点设置中选择仓库并完成扫描。")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      }
      .padding(WorkbenchSpacing.content)
    }
  }

  private var statusBadge: some View {
    Label(statusTitle, systemImage: statusIcon)
      .font(.workbenchMetadata)
      .foregroundStyle(statusColor)
  }

  private var statusTitle: String {
    if state.runtimeStatus.isReachable {
      return String(localized: "可访问")
    }
    if state.runtimeStatus.isRunning {
      return String(localized: "启动中")
    }
    return String(localized: "未启动")
  }

  private var statusIcon: String {
    if state.runtimeStatus.isReachable {
      return "checkmark.circle.fill"
    }
    if state.runtimeStatus.isRunning {
      return "play.circle"
    }
    return "stop.circle"
  }

  private var statusColor: Color {
    if state.runtimeStatus.isReachable {
      return WorkbenchTheme.success
    }
    if state.runtimeStatus.isRunning {
      return WorkbenchTheme.progress
    }
    return WorkbenchTheme.secondaryText
  }

  private var previewURL: URL? {
    state.runtimeStatus.previewURL ?? state.plan?.previewURL
  }

  @ViewBuilder
  private var startStopButton: some View {
    if state.runtimeStatus.isRunning {
      startStopButtonBody
        .buttonStyle(.bordered)
    } else {
      startStopButtonBody
        .workbenchProminentActionStyle()
    }
  }

  private var startStopButtonBody: some View {
    Button {
      if state.runtimeStatus.isRunning {
        coordinator.cancelPendingOpen()
        state.stop()
      } else {
        pendingAuthorizationRequest = LocalSitePreviewTrustConfirmationPolicy.request(
          from: state.start(),
          entryPoint: .markdownPopover
        )
      }
    } label: {
      Label(
        state.runtimeStatus.isRunning ? "停止预览" : "启动预览",
        systemImage: state.runtimeStatus.isRunning ? "stop.circle" : "play.circle"
      )
    }
    .disabled(!state.runtimeStatus.isRunning && state.plan?.diagnostics.isReadyToStart != true)
    .accessibilityIdentifier("markdown-local-preview-start-stop")
  }

  private func diagnosticsHint(plan: LocalSitePreviewPlan) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Label(plan.diagnostics.statusTitle, systemImage: "exclamationmark.triangle")
        .font(.workbenchMetadata.weight(.medium))
        .foregroundStyle(WorkbenchTheme.warning)

      if let blockingIssue = plan.diagnostics.issues.first(where: { $0.severity.isBlocking }) {
        Text(blockingIssue.message)
      } else if let dependency = plan.diagnostics.dependencies.first(where: {
        $0.status == .missing || $0.status == .invalid
      }) {
        Text(dependency.detail)
      } else {
        Text("请先完成本地预览所需的仓库配置。")
      }
    }
    .font(.workbenchMetadata)
    .foregroundStyle(.workbenchSecondary)
    .padding(WorkbenchSpacing.control)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      WorkbenchBackgroundStyle.control,
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
    )
    .accessibilityIdentifier("markdown-local-preview-diagnostics")
  }

  @ViewBuilder
  private var runtimeDiagnostics: some View {
    let matchingDiagnostics = state.runtimeStatus.diagnostics.filter { diagnostic in
      diagnostic.targets(relativeArticlePath: currentArticlePath)
    }
    if !matchingDiagnostics.isEmpty {
      VStack(alignment: .leading, spacing: 6) {
        Label("当前文章的预览错误", systemImage: "exclamationmark.triangle.fill")
          .font(.workbenchMetadata.weight(.medium))
          .foregroundStyle(WorkbenchTheme.warning)

        ForEach(matchingDiagnostics) { diagnostic in
          Button {
            coordinator.cancelPendingOpen()
            NotificationCenter.default.post(
              name: .markdownLocalPreviewDiagnosticJumpRequested,
              object: MarkdownLocalPreviewDiagnosticJumpRequest(
                draftID: draftID,
                line: diagnostic.line
              )
            )
          } label: {
            Label("跳转到第 \(diagnostic.line) 行", systemImage: "arrow.turn.down.right")
          }
          .buttonStyle(.bordered)
          .help(diagnostic.message)
          .accessibilityIdentifier("markdown-local-preview-jump-to-error-line")
        }
      }
      .font(.workbenchMetadata)
      .padding(WorkbenchSpacing.control)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        WorkbenchBackgroundStyle.control,
        in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card))
    }
  }
}

extension Notification.Name {
  static let markdownLocalPreviewDiagnosticJumpRequested = Notification.Name(
    "markdownLocalPreviewDiagnosticJumpRequested"
  )
}

struct MarkdownLocalPreviewDiagnosticJumpRequest {
  let draftID: UUID
  let line: Int
}
