import PublishingWorkbenchCore
import SwiftUI

struct TokenDeploymentTokenSection: View {
  let deploymentProvider: DeploymentProvider
  let deploymentTokenInput: Binding<String>
  let tokenAvailability: KeychainTokenAvailability
  let onSaveToken: () -> Bool
  let onDeleteToken: () -> Void
  let onRefreshTokenState: () -> Void
  @State private var isDeleteConfirmationPresented = false
  @State private var isTokenRevealed = false
  @State private var isJustSaved = false
  @State private var saveFailureMessage: String?
  @State private var saveFeedbackResetTask: Task<Void, Never>?
  @FocusState private var isDeploymentTokenFocused: Bool

  var body: some View {
    Section("部署凭据") {
      HStack(spacing: 8) {
        if isTokenRevealed {
          TextField(String(localized: "部署平台访问令牌"), text: deploymentTokenInput)
            .focused($isDeploymentTokenFocused)
            .font(.workbenchBody.monospaced())
            .accessibilityLabel("部署平台访问令牌")
        } else {
          SecureField(String(localized: "部署平台访问令牌"), text: deploymentTokenInput)
            .focused($isDeploymentTokenFocused)
            .accessibilityLabel("部署平台访问令牌")
        }

        Button {
          isTokenRevealed.toggle()
        } label: {
          Image(systemName: isTokenRevealed ? "eye.slash" : "eye")
            .foregroundStyle(.workbenchSecondary)
            .padding(2)
            .contentShape(Rectangle())
        }
        .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
        .help(isTokenRevealed ? "隐藏令牌" : "显示令牌明文")
        .accessibilityLabel(isTokenRevealed ? "隐藏部署访问令牌" : "显示部署访问令牌明文")
      }
      .accessibilityLabel("部署平台访问令牌")
      .accessibilityHint(deploymentTokenHint)

      HStack(alignment: .center, spacing: 10) {
        Button(String(localized: "保存部署访问令牌")) {
          isJustSaved = false
          saveFailureMessage = nil
          guard onSaveToken() else {
            saveFailureMessage = String(
              localized: "保存失败：无法写入系统钥匙串。请检查钥匙串权限后重试；输入内容仍保留。"
            )
            return
          }
          saveFeedbackResetTask?.cancel()
          isJustSaved = true
          saveFeedbackResetTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            isJustSaved = false
            saveFeedbackResetTask = nil
          }
        }
        .workbenchProminentActionStyle()
        .disabled(deploymentTokenInput.wrappedValue.trimmedForPublishing.isEmpty)

        if isJustSaved {
          AccessibleStatusMessage(
            message: String(localized: "已保存"), severity: .success,
            announcesNonUrgentStatus: true
          )
        } else if !deploymentTokenInput.wrappedValue.trimmedForPublishing.isEmpty {
          Text("待保存修改")
            .font(.workbenchMetadata.weight(.medium))
            .foregroundStyle(WorkbenchTheme.warning)
        }
      }
      .onChange(of: deploymentTokenInput.wrappedValue) { _, newValue in
        if !newValue.trimmedForPublishing.isEmpty {
          saveFeedbackResetTask?.cancel()
          saveFeedbackResetTask = nil
          isJustSaved = false
          saveFailureMessage = nil
        }
      }

      HStack {
        Label(deploymentTokenStatusText, systemImage: tokenStatusSystemImage)
          .foregroundStyle(tokenStatusColor)

        Spacer()

        Button(
          tokenAvailability.accessState == .accessFailed ? "重试" : "刷新状态",
          action: onRefreshTokenState
        )
        .buttonStyle(.borderless)

        if tokenAvailability.accessState == .accessFailed {
          Button("重新授权") {
            isDeploymentTokenFocused = true
          }
          .buttonStyle(.borderless)
          .help("重新输入并保存令牌，以重新触发系统授权提示。")
        }

        Button("删除", role: .destructive) {
          isDeleteConfirmationPresented = true
        }
        .buttonStyle(.borderless)
        .disabled(!tokenAvailability.hasToken)
      }

      if let accessFailureMessage = tokenAvailability.accessFailureMessage {
        Text(accessFailureMessage)
          .font(.workbenchMetadata)
          .foregroundStyle(WorkbenchTheme.warning)
          .textSelection(.enabled)
      }
      if let saveFailureMessage {
        AccessibleStatusMessage(message: saveFailureMessage, severity: .error)
          .textSelection(.enabled)
      }

      Text("部署访问令牌与仓库访问令牌使用独立的钥匙串项；切换部署平台后需要保存该平台自己的令牌。")
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
    }
    .confirmationDialog(
      "删除\(deploymentProvider.localizedDisplayName)部署访问令牌？",
      isPresented: $isDeleteConfirmationPresented,
      titleVisibility: .visible
    ) {
      Button("删除\(deploymentProvider.localizedDisplayName)部署访问令牌", role: .destructive) {
        onDeleteToken()
      }
      Button("取消", role: .cancel) {}
    } message: {
      Text("只会删除当前部署平台的独立钥匙串项，不会删除仓库访问令牌。")
    }
  }

  private var deploymentTokenStatusText: String {
    switch tokenAvailability.accessState {
    case .available:
      return String(localized: "已保存部署访问令牌")
    case .missing:
      return String(localized: "未保存部署访问令牌")
    case .accessFailed:
      return String(localized: "Keychain 读取失败")
    }
  }

  private var tokenStatusSystemImage: String {
    tokenAvailability.accessState == .accessFailed
      ? "exclamationmark.triangle"
      : (tokenAvailability.hasToken ? "checkmark.seal" : "key")
  }

  private var tokenStatusColor: Color {
    switch tokenAvailability.accessState {
    case .available:
      return WorkbenchTheme.success
    case .missing:
      return WorkbenchTheme.neutral
    case .accessFailed:
      return WorkbenchTheme.warning
    }
  }

  private var deploymentTokenHint: String {
    deploymentProvider == .custom
      ? String(localized: "仅用于自定义 HTTPS 状态端点")
      : String(localized: "仅用于当前部署平台的官方 API")
  }
}
