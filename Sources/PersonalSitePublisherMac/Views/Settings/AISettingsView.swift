import PublishingAICore
import PublishingWorkbenchCore
import SwiftUI

struct AISettingsView<SiteSections: View>: View {
  let activeProfileBinding: Binding<SiteProfile>
  let connectionProfiles: [AIConnectionProfile]
  let referencingSiteProfiles: [SiteProfile]
  let activeConnectionProfileID: UUID
  let selectedConnectionProfileID: Binding<UUID>
  let updateConnectionProfile: (AIConnectionProfile) -> Bool
  let renameConnectionProfile: (UUID, String) -> Bool
  let reconfigureConnectionProfile:
    (UUID, AIProviderConfig, AIProviderConfig, [UUID: String]) -> Bool
  let createConnectionProfile: (String, AIProviderPreset) -> AIConnectionProfile?
  let connectionConfigurationStates: () -> [UUID: AIConnectionConfigurationState]
  let currentActionMessage: () -> String?
  let deleteConnectionProfile: (UUID) -> Bool
  let deletableConnectionProfiles: [AIConnectionProfile]
  let credentialStorageMode: AICredentialStorageMode
  let tokenAvailability: KeychainTokenAvailability
  let isActionRunning: Bool
  let actionMessage: String?
  let dataSharingConsent: AIDataSharingConsentPresentation
  let shouldFocusAPIKey: Bool
  let healthNavigationRequestID: UUID
  let navigationDestination: SettingsDestination?
  let navigationRequestID: UUID
  let selectedSubsection: SettingsSubsection
  let saveAPIKey: (String) -> Bool
  let deleteAPIKey: () -> Void
  let refreshKeyAvailability: () -> Void
  let setCredentialStorageMode: (AICredentialStorageMode) -> Void
  let testConnection: (Set<AIProviderCapabilityProbeKind>) async -> AIConnectionTestReport?
  let discoverModels: (UUID, AIProviderConfig) async throws -> [AIModelDescriptor]
  let setRemoteAIEnabled: (Bool) -> Void
  let grantDataSharingConsent: () -> Void
  let revokeDataSharingConsent: () -> Void
  let siteSections: SiteSections
  var connectionDeletionRestriction: String? = nil

  @State private var isAdvancedExpanded = false
  @State private var aiAPIKeyInput = ""
  @State private var aiConnectionReport: AIConnectionTestReport?
  @State private var isConnectionReportStale = false
  @State private var connectionTestTask: Task<Void, Never>?
  @State private var connectionTestRequestID = UUID()
  @State private var hasAttemptedConnectionTest = false
  @State private var selectedCapabilityProbes: Set<AIProviderCapabilityProbeKind> = []
  @State private var connectionUpdateFailed = false
  @State private var reconfiguration = AIConnectionReconfigurationState()
  @State private var reconfigurationExpired = false
  @State private var consentPromptRequestID: UUID?
  @State private var credentialFeedback: AIConnectionScopedFeedback?
  @State private var modelDiscoveryIntent: AIAutomaticModelDiscoveryIntent?
  @State private var pendingConnectionSwitch: AIConnectionDraftSwitch?

  var body: some View {
    Group {
      Form {
        AIConnectionProfilesSection(
          profiles: connectionProfiles,
          referencingSiteProfiles: referencingSiteProfiles,
          selectedProfileID: connectionSelectionBinding,
          createProfile: createConnectionProfile,
          deleteProfile: deleteConnectionProfile,
          deletableProfiles: deletableConnectionProfiles,
          presentation: .sharedEditor,
          currentSiteName: activeProfile.name,
          subsectionAnchor: .aiConnection,
          credentialStorageMode: credentialStorageMode,
          deletionRestriction: connectionDeletionRestriction,
          configurationStates: connectionConfigurationStates()
        )

        AIProviderSection(
          presetBinding: aiPresetBinding,
          presetDisplayName: activeConnection.config.preset.localizedDisplayName,
          baseURL: aiProviderStringBinding(\.baseURL),
          baseURLDisplayValue: activeConnection.config.baseURL,
          model: aiProviderStringBinding(\.model),
          modelDisplayValue: activeConnection.config.normalizedModel,
          requiresAPIKeyBinding: aiProviderBoolBinding(\.requiresAPIKey),
          requiresAPIKeyDisplayValue: activeConnection.config.requiresAPIKey
            ? String(localized: "开启")
            : String(localized: "关闭"),
          connectionProfileID: activeConnection.id,
          discoverModels: discoverModels,
          modelDiscoveryAuthorizationMessage: modelDiscoveryAuthorizationMessage,
          modelDiscoveryAccessState: modelDiscoveryAccessState,
          automaticDiscoveryIntent: modelDiscoveryIntent,
          restorePresetDefaults: stagePresetDefaults,
          credentials: {
            AIConnectionAliasField(connection: activeConnection, save: renameConnectionProfile)
            inlineCredentials
          },
          authorization: { inlineAuthorization }
        )
        .id("ai-setup-provider")

        if connectionUpdateFailed {
          AccessibleStatusMessage(
            message: connectionUpdateFailureMessage,
            severity: .error
          )
          .textSelection(.enabled)
          .accessibilityIdentifier("settings-ai-connection-update-error")
        }
        if reconfigurationExpired {
          AccessibleStatusMessage(
            message: String(localized: "连接或引用站点已变化，本次确认已取消。请检查当前配置后重试。"),
            severity: .warning
          )
          .accessibilityIdentifier("settings-ai-reconfigure-expired")
        }

        if !activeConnection.config.isRetiredAccountConnection {
          if activeConnection.config.preset == .local {
            LocalAIEngineDiscoverySection { baseURL, model in
              applyLocalAIConfiguration(baseURL: baseURL, model: model)
            }
            .id("ai-setup-local")
          }
          AIConnectionTestSection(
            config: activeConnection.config,
            tokenAvailability: tokenAvailability,
            dataSharingConsent: dataSharingConsent,
            report: isConnectionReportStale ? nil : aiConnectionReport,
            isReportStale: isConnectionReportStale,
            isAIActionRunning: isActionRunning,
            isConnectionTestRunning: connectionTestTask != nil,
            hasAttemptedConnectionTest: hasAttemptedConnectionTest,
            actionMessage: actionMessage,
            selectedProbeCapabilities: $selectedCapabilityProbes,
            onTestConnection: startConnectionTest
          )
          .id("ai-setup-test")

          AIAdvancedSettingsSection(
            settings: aiAdvancedSettingsBinding,
            reasoningSupport: activeConnection.config.capabilitySupport(for: .reasoningControl),
            subsectionAnchor: .aiAdvanced,
            isExpanded: $isAdvancedExpanded
          )
        }
        siteSections
      }
      .formStyle(.grouped)
      .padding(WorkbenchSpacing.content)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .onChange(of: aiAPIKeyInput) { _, _ in
        invalidateConnectionReport()
      }
      .onChange(of: activeConnection.config) { oldConfig, newConfig in
        expireReconfigurationIfNeeded()
        guard
          configurationWithoutProbeEvidence(oldConfig)
            != configurationWithoutProbeEvidence(newConfig)
        else { return }
        invalidateConnectionReport()
      }
      .onChange(of: activeConnectionProfileID) { _, _ in
        expireReconfigurationIfNeeded()
        aiAPIKeyInput = ""
        credentialFeedback = nil
        modelDiscoveryIntent = nil
        connectionUpdateFailed = false
        selectedCapabilityProbes = []
        invalidateConnectionReport()
      }
      .onChange(of: tokenAvailability) { _, _ in
        invalidateConnectionReport()
      }
      .onChange(of: dataSharingConsent) { _, _ in
        invalidateConnectionReport()
      }
      .onChange(of: credentialStorageMode) { _, _ in
        invalidateConnectionReport()
      }
      .onChange(of: currentReferencingSites) { _, _ in
        expireReconfigurationIfNeeded()
      }
      .onChange(of: connectionProfiles) { _, _ in
        expireReconfigurationIfNeeded()
      }
      .task(id: selectedSubsection) {
        if selectedSubsection == .aiAdvanced {
          isAdvancedExpanded = true
        }
      }
      .onDisappear {
        reconfiguration.cancel()
        pendingConnectionSwitch = nil
        modelDiscoveryIntent = nil
        aiAPIKeyInput = ""
        invalidateConnectionReport()
      }
      .confirmationDialog(
        "未保存的 API Key",
        isPresented: Binding(
          get: { pendingConnectionSwitch != nil },
          set: { if !$0 { pendingConnectionSwitch = nil } }), titleVisibility: .visible
      ) {
        Button("保存后切换") { finishConnectionSwitch(saving: true) }
        Button("不保存并切换", role: .destructive) { finishConnectionSwitch(saving: false) }
        Button("取消", role: .cancel) { pendingConnectionSwitch = nil }
      } message: {
        Text("当前连接的 Key 尚未保存。切换前可先保存，或保留当前页面继续填写。")
      }
      .sheet(item: $reconfiguration.pending) { request in
        AIConnectionReconfigurationConfirmation(
          request: request,
          onConfirm: { confirmReconfiguration(request.id) },
          onCancel: { reconfiguration.cancel() }
        )
      }
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("ai-settings")
    }
  }

  @ViewBuilder
  private var inlineCredentials: some View {
    if AIConnectionSetupPresentation.showsCredentials(for: activeConnection.config) {
      AIKeychainSection(
        aiAPIKeyInput: $aiAPIKeyInput,
        shouldFocusInput: shouldFocusAPIKey,
        navigationRequestID: healthNavigationRequestID,
        config: activeConnection.config,
        storageMode: credentialStorageMode,
        tokenAvailability: tokenAvailability,
        actionMessage: credentialFeedback?.message(
          for: AIConnectionConsentRequest.contextIdentity(for: activeConnection)),
        onSaveAPIKey: saveEnteredKey,
        onContinueAfterSave: {
          // Queue once after successful storage; the provider waits for explicit authorization.
          queueModelDiscovery()
          if AIConnectionConsentRequest.needsReview(dataSharingConsent) {
            consentPromptRequestID = UUID()
          }
        },
        onDeleteAPIKey: {
          connectionUpdateFailed = false
          deleteAPIKey()
          credentialFeedback = AIConnectionScopedFeedback(
            identity: AIConnectionConsentRequest.contextIdentity(for: activeConnection),
            message: currentActionMessage())
          aiAPIKeyInput = ""
          invalidateConnectionReport()
        },
        onRefreshState: refreshKeyAvailability,
        onChangeStorageMode: { mode in
          connectionUpdateFailed = false
          setCredentialStorageMode(mode)
          credentialFeedback = nil
          aiAPIKeyInput = ""
          invalidateConnectionReport()
        }
      )
      .id(activeConnection.id)
    }
  }

  private var inlineAuthorization: some View {
    AIDataSharingConsentSection(
      presentation: dataSharingConsent,
      setRemoteAIEnabled: { enabled in
        setRemoteAIEnabled(enabled)
        invalidateConnectionReport()
      },
      grantConsent: {
        grantDataSharingConsent()
        invalidateConnectionReport()
        queueModelDiscovery()
      },
      revokeConsent: {
        revokeDataSharingConsent()
        invalidateConnectionReport()
      },
      connectionIdentity: AIConnectionConsentRequest.contextIdentity(for: activeConnection),
      promptRequestID: consentPromptRequestID
    )
  }

  private func saveEnteredKey() -> Bool {
    connectionUpdateFailed = false
    let didSave = saveAPIKey(aiAPIKeyInput)
    credentialFeedback = AIConnectionScopedFeedback(
      identity: AIConnectionConsentRequest.contextIdentity(for: activeConnection),
      message: didSave ? nil : currentActionMessage())
    guard didSave else { return false }
    aiAPIKeyInput = ""
    invalidateConnectionReport()
    return true
  }

  private var modelDiscoveryAccessState: AIModelDiscoveryAccessState {
    .init(
      hasCredential: tokenAvailability.hasToken,
      hasCredentialFailure: tokenAvailability.accessFailureMessage != nil,
      isAuthorized: dataSharingConsent.isGranted, storageMode: credentialStorageMode.rawValue)
  }

  private var connectionSelectionBinding: Binding<UUID> {
    Binding(
      get: { selectedConnectionProfileID.wrappedValue },
      set: { id in
        guard id != activeConnectionProfileID else { return }
        if aiAPIKeyInput.trimmedForPublishing.isEmpty {
          selectedConnectionProfileID.wrappedValue = id
        } else {
          pendingConnectionSwitch = .init(
            sourceIdentity: AIConnectionConsentRequest.contextIdentity(for: activeConnection),
            targetID: id)
        }
      })
  }

  private func finishConnectionSwitch(saving: Bool) {
    guard let request = pendingConnectionSwitch,
      request.matches(
        sourceIdentity: AIConnectionConsentRequest.contextIdentity(for: activeConnection),
        availableIDs: connectionProfiles.map(\.id))
    else { return }
    if saving,
      !AIAPIKeySaveAction.perform(
        input: $aiAPIKeyInput, save: saveEnteredKey, continueSetup: nil)
    {
      return
    }
    aiAPIKeyInput = ""
    pendingConnectionSwitch = nil
    selectedConnectionProfileID.wrappedValue = request.targetID
  }

  private func queueModelDiscovery() {
    modelDiscoveryIntent = AIAutomaticModelDiscoveryIntent(
      connectionID: activeConnection.id, config: activeConnection.config)
  }

  private var modelDiscoveryAuthorizationMessage: String? {
    if activeConnection.config.isRetiredAccountConnection {
      return AIConnectionEntryPresentation.legacyMessage
    }
    if activeConnection.config.requiresAPIKey {
      if let message = tokenAvailability.accessFailureMessage { return message }
      if !tokenAvailability.hasToken { return String(localized: "先保存 API Key，再获取可用模型。") }
    }
    if !dataSharingConsent.isGranted { return String(localized: "先启用此服务的数据发送授权，再获取模型列表。") }
    return nil
  }

  private var activeProfile: SiteProfile {
    activeProfileBinding.wrappedValue
  }

  private var activeConnection: AIConnectionProfile {
    connectionProfiles.first(where: { $0.id == activeConnectionProfileID })
      ?? AIConnectionProfile(
        id: activeConnectionProfileID,
        name: activeProfile.aiProviderConfig.normalizedDisplayName,
        config: activeProfile.aiProviderConfig
      )
  }

  private var aiPresetBinding: Binding<AIProviderPreset> {
    Binding(
      get: { activeConnection.config.preset },
      set: { preset in
        guard !activeConnection.config.isRetiredAccountConnection,
          preset != .codexAppServer,
          preset != activeConnection.config.preset
        else { return }
        var config = activeConnection.config
        config.preset = preset
        config.applyPresetDefaults()
        stageReconfiguration(config)
      }
    )
  }

  private func aiProviderStringBinding(
    _ keyPath: WritableKeyPath<AIProviderConfig, String>
  ) -> Binding<String> {
    Binding(
      get: { activeConnection.config[keyPath: keyPath] },
      set: { value in
        guard !activeConnection.config.isRetiredAccountConnection else { return }
        var connection = activeConnection
        connection.config[keyPath: keyPath] = value
        if keyPath == \.baseURL {
          stageReconfiguration(connection.config)
          return
        }
        invalidateConnectionReport()
        _ = commitConnectionUpdate(connection)
      }
    )
  }

  private func aiProviderBoolBinding(
    _ keyPath: WritableKeyPath<AIProviderConfig, Bool>
  ) -> Binding<Bool> {
    Binding(
      get: { activeConnection.config[keyPath: keyPath] },
      set: { value in
        guard !activeConnection.config.isRetiredAccountConnection else { return }
        var config = activeConnection.config
        config[keyPath: keyPath] = value
        stageReconfiguration(config)
      }
    )
  }

  private var aiAdvancedSettingsBinding: Binding<AIProviderAdvancedSettings> {
    Binding(
      get: { activeConnection.config.resolvedAdvancedSettings },
      set: { settings in
        guard !activeConnection.config.isRetiredAccountConnection else { return }
        invalidateConnectionReport()
        var connection = activeConnection
        connection.config.advancedSettings = settings.isDefault ? nil : settings
        _ = commitConnectionUpdate(connection)
      }
    )
  }

  private func applyLocalAIConfiguration(baseURL: String, model: String)
    -> LocalAIConfigurationApplicationResult
  {
    guard !activeConnection.config.isRetiredAccountConnection,
      let localConfig = activeConnection.config.applyingDetectedLocalEngine(
        baseURL: baseURL,
        model: model
      )
    else { return .failed }
    guard localConfig != activeConnection.config else { return .applied }
    stageReconfiguration(localConfig)
    return .pendingConfirmation
  }

  private var currentReferencingSites: [UUID: String] {
    AIConnectionReconfigurationState.referencingSites(
      for: activeConnectionProfileID,
      in: referencingSiteProfiles.map { ($0.id, $0.name, $0.aiConnectionProfileID) })
  }

  private func stagePresetDefaults() {
    var config = activeConnection.config
    config.applyPresetDefaults()
    stageReconfiguration(config)
  }

  private func stageReconfiguration(_ config: AIProviderConfig) {
    guard !activeConnection.config.isRetiredAccountConnection, !config.isRetiredAccountConnection
    else { return }
    connectionUpdateFailed = false
    reconfigurationExpired = false
    reconfiguration.stage(
      connection: activeConnection, proposedConfig: config,
      referencingSites: currentReferencingSites)
  }

  private func expireReconfigurationIfNeeded() {
    guard let request = reconfiguration.pending,
      !request.matches(
        selectedConnectionID: activeConnectionProfileID,
        connection: connectionProfiles.first { $0.id == activeConnectionProfileID },
        referencingSites: currentReferencingSites)
    else { return }
    reconfiguration.cancel()
    reconfigurationExpired = true
  }

  private func confirmReconfiguration(_ requestID: UUID) {
    let result = reconfiguration.confirm(
      requestID: requestID, selectedConnectionID: activeConnectionProfileID,
      connection: connectionProfiles.first { $0.id == activeConnectionProfileID },
      referencingSites: currentReferencingSites, commit: reconfigureConnectionProfile)
    connectionUpdateFailed = result == .failed
    reconfigurationExpired = result == .expired
    if result == .applied {
      aiAPIKeyInput = ""
      invalidateConnectionReport()
    }
  }

  @discardableResult
  private func commitConnectionUpdate(_ connection: AIConnectionProfile) -> Bool {
    let didUpdate = updateConnectionProfile(connection)
    connectionUpdateFailed = !didUpdate
    return didUpdate
  }

  private var connectionUpdateFailureMessage: String {
    guard let actionMessage = actionMessage?.trimmedForPublishing.nilIfEmpty,
      Self.isActionableConnectionFailureMessage(actionMessage)
    else {
      return String(localized: "AI 连接未更改，请检查凭据和地址后重试。")
    }
    return actionMessage
  }

  private static func isActionableConnectionFailureMessage(_ message: String) -> Bool {
    let lowercasedMessage = message.lowercased()
    return message.contains("失败")
      || message.contains("未更改")
      || message.contains("未切换")
      || lowercasedMessage.contains("failed")
      || lowercasedMessage.contains("error")
  }

  private func invalidateConnectionReport() {
    connectionTestRequestID = UUID()
    connectionTestTask?.cancel()
    connectionTestTask = nil
    hasAttemptedConnectionTest = false
    guard aiConnectionReport != nil else { return }
    isConnectionReportStale = true
  }

  private func startConnectionTest() {
    guard !activeConnection.config.isRetiredAccountConnection, !isActionRunning else { return }
    connectionTestTask?.cancel()
    let requestID = UUID()
    let connectionID = activeConnection.id
    let config = activeConnection.config
    connectionTestRequestID = requestID
    aiConnectionReport = nil
    isConnectionReportStale = false
    hasAttemptedConnectionTest = true

    connectionTestTask = Task { @MainActor in
      defer {
        // A newer request owns the marker after a superseding edit or test;
        // otherwise every exit path, including cancellation, clears it.
        if connectionTestRequestID == requestID {
          connectionTestTask = nil
        }
      }
      let report = await testConnection(selectedCapabilityProbes)
      guard !Task.isCancelled,
        connectionTestRequestID == requestID,
        activeConnection.id == connectionID,
        configurationWithoutProbeEvidence(activeConnection.config)
          == configurationWithoutProbeEvidence(config)
      else {
        return
      }
      aiConnectionReport = report
      isConnectionReportStale = false
    }
  }

  private func configurationWithoutProbeEvidence(
    _ config: AIProviderConfig
  ) -> AIProviderConfig {
    var sanitized = config
    sanitized.capabilityProbeEvidence = nil
    return sanitized
  }

}
