import AppKit
import PublishingWorkbenchCore
import SwiftUI

struct AIKeychainSection: View {
  let aiAPIKeyInput: Binding<String>
  let shouldFocusInput: Bool
  let navigationRequestID: UUID
  let config: AIProviderConfig
  let storageMode: AICredentialStorageMode
  let tokenAvailability: KeychainTokenAvailability
  let actionMessage: String?
  let onSaveAPIKey: () -> Bool
  let onContinueAfterSave: () -> Void
  let onDeleteAPIKey: () -> Void
  let onRefreshState: () -> Void
  let onChangeStorageMode: @MainActor @Sendable (AICredentialStorageMode) -> Void
  @FocusState private var isAPIKeyFocused: Bool
  @State private var isDeleteConfirmationPresented = false
  @State private var isKeyRevealed = false
  @State private var isJustSaved = false
  @State private var saveFailureMessage: String?
  @State private var saveFeedbackResetTask: Task<Void, Never>?

  var body: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      HStack {
        Text("API Key").font(.workbenchBody.weight(.semibold))
        Spacer()
        if tokenAvailability.hasToken {
          Label("已保存 API Key", systemImage: "checkmark.seal")
            .font(.workbenchMetadata).foregroundStyle(WorkbenchTheme.success)
        }
      }
      HStack(spacing: WorkbenchSpacing.control) {
        if isKeyRevealed {
          TextField("API Key", text: aiAPIKeyInput, prompt: Text(keyInputPlaceholder))
            .focused($isAPIKeyFocused)
            .font(.workbenchBody.monospaced())
            .accessibilityLabel("AI API Key")
            .accessibilityHint("输入后保存到\(storageModeTitle(storageMode))")
            .accessibilityIdentifier("settings-ai-key-input")
        } else {
          SecureField("API Key", text: aiAPIKeyInput, prompt: Text(keyInputPlaceholder))
            .focused($isAPIKeyFocused)
            .accessibilityLabel("AI API Key")
            .accessibilityHint("输入后保存到\(storageModeTitle(storageMode))")
            .accessibilityIdentifier("settings-ai-key-input")
        }

        Button {
          isKeyRevealed.toggle()
        } label: {
          Image(systemName: isKeyRevealed ? "eye.slash" : "eye")
            .foregroundStyle(.workbenchSecondary)
        }
        .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
        .accessibilityIdentifier("settings-ai-key-visibility")
        .help(
          isKeyRevealed
            ? String(localized: "隐藏正在输入的 API Key")
            : String(localized: "显示正在输入的 API Key")
        )
        .accessibilityLabel(
          isKeyRevealed
            ? String(localized: "隐藏正在输入的 API Key")
            : String(localized: "显示正在输入的 API Key")
        )
      }
      .modifier(AISettingsInputSurface(isFocused: isAPIKeyFocused))

      HStack(alignment: .center, spacing: WorkbenchSpacing.control) {
        Button("保存 API Key") {
          saveAPIKey(continuingSetup: true)
        }
        .workbenchProminentActionStyle()
        .disabled(aiAPIKeyInput.wrappedValue.trimmedForPublishing.isEmpty)
        .accessibilityLabel("保存 AI API Key")
        .accessibilityIdentifier("settings-ai-key-save-continue")

        if isJustSaved {
          AccessibleStatusMessage(
            message: String(localized: "已保存"), severity: .success,
            announcesNonUrgentStatus: true
          )
        } else if !aiAPIKeyInput.wrappedValue.trimmedForPublishing.isEmpty {
          Text("待保存修改")
            .font(.workbenchMetadata.weight(.medium))
            .foregroundStyle(WorkbenchTheme.warning)
        } else if !tokenAvailability.hasToken {
          Label(tokenStatusTitle, systemImage: tokenStatusSystemImage)
            .font(.workbenchMetadata)
            .foregroundStyle(tokenStatusColor)
        }
      }
      .onChange(of: aiAPIKeyInput.wrappedValue) { _, newValue in
        if !newValue.trimmedForPublishing.isEmpty {
          saveFeedbackResetTask?.cancel()
          saveFeedbackResetTask = nil
          isJustSaved = false
          saveFailureMessage = nil
        }
      }

      if let accessFailureMessage = tokenAvailability.accessFailureMessage {
        AccessibleStatusMessage(
          message: accessFailureMessage,
          severity: .error
        )
        .textSelection(.enabled)
      } else if let feedback = AIKeychainActionFeedback(message: actionMessage) {
        AccessibleStatusMessage(
          message: feedback.message,
          severity: feedback.isError ? .error : .success,
          announcesNonUrgentStatus: true
        )
        .textSelection(.enabled)
      }
      if let saveFailureMessage {
        AccessibleStatusMessage(message: saveFailureMessage, severity: .error)
          .textSelection(.enabled)
      }

      DisclosureGroup("密钥保存与管理") {
        Picker("保存位置", selection: storageModeBinding) {
          ForEach(AICredentialStorageMode.allCases) { mode in
            Text(storageModeTitle(mode)).tag(mode)
          }
        }
        .accessibilityLabel("AI API Key 保存位置")
        .accessibilityHint("只更改当前连接的保存位置，不迁移已有密钥")
        .accessibilityIdentifier("settings-ai-key-storage-mode")

        HStack {
          Label(
            tokenStatusTitle,
            systemImage: tokenStatusSystemImage
          )
          .foregroundStyle(tokenStatusColor)

          Spacer()

          Button(tokenAvailability.accessState == .accessFailed ? "重试" : "刷新状态") {
            onRefreshState()
          }
          .buttonStyle(.borderless)
          .accessibilityLabel(
            tokenAvailability.accessState == .accessFailed ? "重试读取 AI Key 状态" : "刷新 AI Key 状态"
          )

          if tokenAvailability.accessState == .accessFailed {
            Button("重新授权") {
              isAPIKeyFocused = true
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("settings-ai-key-reauthorize")
            .help("重新输入并保存 API Key，以重新触发系统授权提示。")
          }

          Button("删除", role: .destructive) {
            isDeleteConfirmationPresented = true
          }
          .buttonStyle(.borderless)
          .disabled(!tokenAvailability.hasToken)
          .accessibilityLabel("删除 AI API Key")
        }

        HStack(spacing: 6) {
          Image(systemName: storageModeSystemImage)
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
          Text(storageModeExplanation)
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
        }
        .padding(.top, WorkbenchSpacing.tight)
      }
    }
    .disclosureGroupStyle(
      WorkbenchDisclosureGroupStyle(toggleIdentifier: "settings-ai-key-management")
    )
    .task(id: navigationRequestID) {
      guard shouldFocusInput else { return }
      isAPIKeyFocused = true
    }
    .onChange(of: config.dataSharingConsentIdentifier) { _, _ in
      isKeyRevealed = false
      aiAPIKeyInput.wrappedValue = ""
      isJustSaved = false
      saveFailureMessage = nil
    }
    .onDisappear {
      saveFeedbackResetTask?.cancel()
      saveFeedbackResetTask = nil
    }
    .confirmationDialog(
      "删除\(config.normalizedDisplayName) API Key？",
      isPresented: $isDeleteConfirmationPresented,
      titleVisibility: .visible
    ) {
      Button("删除\(config.normalizedDisplayName) API Key", role: .destructive) {
        onDeleteAPIKey()
      }
      Button("取消", role: .cancel) {}
    } message: {
      Text("删除后，使用当前服务的 AI 写作、对话和批量建议将不可用，直到重新保存 Key。")
    }
  }

  func saveAPIKey(continuingSetup: Bool) {
    isJustSaved = false
    saveFailureMessage = nil
    guard
      AIAPIKeySaveAction.perform(
        input: aiAPIKeyInput, save: onSaveAPIKey,
        continueSetup: continuingSetup ? onContinueAfterSave : nil
      )
    else {
      saveFailureMessage = String(
        localized:
          "保存失败：无法写入\(storageModeTitle(storageMode))。请检查存储权限后重试；输入内容仍保留。"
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

  private var storageModeBinding: Binding<AICredentialStorageMode> {
    Binding(
      get: { storageMode },
      set: { mode in
        onChangeStorageMode(mode)
      }
    )
  }

  private func storageModeTitle(_ mode: AICredentialStorageMode) -> String {
    switch mode {
    case .localFile:
      return String(localized: "本地配置文件（明文）")
    case .keychain:
      return String(localized: "系统钥匙串（推荐）")
    case .session:
      return String(localized: "仅本次会话")
    }
  }

  private var storageModeSystemImage: String {
    switch storageMode {
    case .localFile:
      return "doc.badge.gearshape"
    case .keychain:
      return "lock.shield.fill"
    case .session:
      return "clock.badge.checkmark"
    }
  }

  private var storageModeExplanation: String {
    switch storageMode {
    case .localFile:
      return String(
        localized: "以明文保存在本机应用支持目录（权限 0600），请勿共享该配置文件；应用不会访问钥匙串。")
    case .keychain:
      return String(localized: "推荐保存到 macOS 系统钥匙串，仅在启用此项时读写对应钥匙串项目。")
    case .session:
      return String(localized: "仅保存在应用内存中，退出后自动清除，不写入磁盘或钥匙串。")
    }
  }

  private var keyInputPlaceholder: String {
    tokenAvailability.hasToken
      ? String(localized: "已保存；填写新 Key 可替换")
      : String(localized: "在此粘贴 API Key")
  }

  private var tokenStatusTitle: LocalizedStringKey {
    switch tokenAvailability.accessState {
    case .available:
      return "已保存 API Key"
    case .missing:
      return "未保存 API Key"
    case .accessFailed:
      return "凭据读取失败"
    }
  }

  private var tokenStatusSystemImage: String {
    switch tokenAvailability.accessState {
    case .available:
      return "checkmark.seal"
    case .missing:
      return "key"
    case .accessFailed:
      return "exclamationmark.triangle"
    }
  }

  private var tokenStatusColor: Color {
    switch tokenAvailability.accessState {
    case .available:
      return WorkbenchTheme.success
    case .missing:
      return WorkbenchTheme.secondaryText
    case .accessFailed:
      return WorkbenchTheme.warning
    }
  }

  static func sanitizeAPIKey(_ raw: String) -> String {
    var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if (text.hasPrefix("\"") && text.hasSuffix("\""))
      || (text.hasPrefix("'") && text.hasSuffix("'"))
    {
      text = String(text.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    return text
  }
}

enum AIAPIKeySaveAction {
  /// Only successful storage consumes the input and continues explicit setup.
  /// Any remote model discovery still requires an already-authorized destination.
  @MainActor static func perform(
    input: Binding<String>, save: () -> Bool, continueSetup: (() -> Void)?
  ) -> Bool {
    input.wrappedValue = AIKeychainSection.sanitizeAPIKey(input.wrappedValue)
    guard save() else { return false }
    input.wrappedValue = ""
    continueSetup?()
    return true
  }
}

struct AIKeychainActionFeedback: Equatable {
  let message: String
  let isError: Bool

  init?(message: String?) {
    guard let message = message?.trimmedForPublishing.nilIfEmpty else { return nil }
    let lowercasedMessage = message.lowercased()
    guard
      message.contains("API Key")
        || message.contains("API Base URL")
        || lowercasedMessage.contains("keychain")
    else {
      return nil
    }

    self.message = message
    isError =
      message.contains("失败")
      || message.contains("尚未配置")
      || lowercasedMessage.contains("failed")
      || lowercasedMessage.contains("not configured")
      || lowercasedMessage.contains("unavailable")
      || lowercasedMessage.contains("error")
  }
}
