import PublishingAICore
import PublishingCoreSupport
import SwiftUI

struct AIProviderSection<Credentials: View, Authorization: View>: View {
  let presetBinding: Binding<AIProviderPreset>
  let presetDisplayName: String
  let baseURL: Binding<String>
  let baseURLDisplayValue: String
  let model: Binding<String>
  let modelDisplayValue: String
  let requiresAPIKeyBinding: Binding<Bool>
  let requiresAPIKeyDisplayValue: String
  let connectionProfileID: UUID
  let discoverModels: (UUID, AIProviderConfig) async throws -> [AIModelDescriptor]
  let modelDiscoveryAuthorizationMessage: String?
  let modelDiscoveryAccessState: AIModelDiscoveryAccessState?
  let automaticDiscoveryIntent: AIAutomaticModelDiscoveryIntent?
  let restorePresetDefaults: () -> Void
  let credentials: Credentials
  let authorization: Authorization
  @State private var baseURLDraft: String
  @State private var discoveredModels: [AIModelDescriptor] = []
  @State private var isDiscoveringModels = false
  @State private var discoveryErrorMessage: String?
  @State private var modelDiscoveryTask: Task<Void, Never>?
  @State private var modelDiscoveryRequestID = UUID()
  @State private var isSearchPopoverPresented = false
  @State private var hasLoadedModels = false
  @State private var isConnectionFieldsExpanded = false
  @State private var automaticDiscovery = AIAutomaticModelDiscoveryState()
  @FocusState private var isBaseURLFocused: Bool

  init(
    presetBinding: Binding<AIProviderPreset>,
    presetDisplayName: String,
    baseURL: Binding<String>,
    baseURLDisplayValue: String,
    model: Binding<String>,
    modelDisplayValue: String,
    requiresAPIKeyBinding: Binding<Bool>,
    requiresAPIKeyDisplayValue: String,
    connectionProfileID: UUID,
    discoverModels: @escaping (UUID, AIProviderConfig) async throws -> [AIModelDescriptor],
    modelDiscoveryAuthorizationMessage: String? = nil,
    modelDiscoveryAccessState: AIModelDiscoveryAccessState? = nil,
    automaticDiscoveryIntent: AIAutomaticModelDiscoveryIntent? = nil,
    restorePresetDefaults: @escaping () -> Void,
    @ViewBuilder credentials: () -> Credentials,
    @ViewBuilder authorization: () -> Authorization
  ) {
    self.presetBinding = presetBinding
    self.presetDisplayName = presetDisplayName
    self.baseURL = baseURL
    self.baseURLDisplayValue = baseURLDisplayValue
    self.model = model
    self.modelDisplayValue = modelDisplayValue
    self.requiresAPIKeyBinding = requiresAPIKeyBinding
    self.requiresAPIKeyDisplayValue = requiresAPIKeyDisplayValue
    self.connectionProfileID = connectionProfileID
    self.discoverModels = discoverModels
    self.modelDiscoveryAuthorizationMessage = modelDiscoveryAuthorizationMessage
    self.modelDiscoveryAccessState = modelDiscoveryAccessState
    self.automaticDiscoveryIntent = automaticDiscoveryIntent
    self.restorePresetDefaults = restorePresetDefaults
    self.credentials = credentials()
    self.authorization = authorization()
    _baseURLDraft = State(initialValue: baseURL.wrappedValue)
  }

  var body: some View {
    Group {
      Section {
        if currentProviderConfig.isRetiredAccountConnection {
          LabeledContent("连接方式", value: AIConnectionEntryPresentation.legacyTitle)
          LabeledContent("服务", value: presetDisplayName)
          LabeledContent("模型", value: modelDisplayValue).textSelection(.enabled)
        } else {
          AIConnectionKindPicker(selection: connectionKindBinding)
          if AIConnectionKind(preset: presetBinding.wrappedValue) == .apiKey {
            AIProviderPresetPicker(
              selection: presetBinding, presets: apiKeyPresets, config: currentProviderConfig)
          }
          if fieldPresentation.showsConnectionFieldsByDefault {
            connectionFields
          } else {
            DisclosureGroup("地址与连接选项", isExpanded: $isConnectionFieldsExpanded) {
              connectionFields
            }
            .disclosureGroupStyle(
              WorkbenchDisclosureGroupStyle(toggleIdentifier: "settings-ai-provider-advanced"))
          }
          credentials
          authorization
        }
      } header: {
        Text("服务与凭据")
      } footer: {
        if currentProviderConfig.isRetiredAccountConnection {
          Text(AIConnectionEntryPresentation.legacyMessage)
        }
      }
      if !currentProviderConfig.isRetiredAccountConnection {
        Section("模型") { modelField }
      }
    }
    .onChange(of: automaticDiscoverySchedule, initial: true) { old, new in
      // One observation handles readiness and invalidation atomically. A later parent
      // invalidation tick cannot cancel a newly started configuration continuation.
      if old.identity != new.identity || old.baseURL != new.baseURL {
        baseURLDraft = baseURL.wrappedValue
      }
      if old.identity != new.identity || old.accessState != new.accessState
        || old.requiresAPIKey != new.requiresAPIKey || old.intent != new.intent
        || (old.isReady && !new.isReady) || (old.model != new.model && isDiscoveringModels)
      {
        invalidateModelDiscovery()
      }
      if automaticDiscovery.consume(
        new.intent, identity: new.identity, isReady: new.isReady)
      {
        fetchModelsFromAPI(openPicker: false)
      }
    }
    .onDisappear {
      invalidateModelDiscovery()
    }
  }

  private var currentProviderConfig: AIProviderConfig {
    AIProviderConfig(
      preset: presetBinding.wrappedValue, baseURL: baseURL.wrappedValue,
      model: model.wrappedValue, requiresAPIKey: requiresAPIKeyBinding.wrappedValue)
  }

  private var fieldPresentation: AIProviderFieldPresentation {
    AIProviderFieldPresentation(
      config: AIProviderConfig(
        preset: presetBinding.wrappedValue, baseURL: baseURL.wrappedValue,
        model: model.wrappedValue, requiresAPIKey: requiresAPIKeyBinding.wrappedValue))
  }

  private var connectionFields: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      baseURLField
      Toggle(String(localized: "需要 API 密钥"), isOn: requiresAPIKeyBinding)
        .accessibilityLabel(String(localized: "AI 需要 API Key"))
        .accessibilityValue(requiresAPIKeyDisplayValue)
      if isPresetModifiedFromDefault {
        Button("恢复为预设默认值", action: restorePresetDefaults)
          .buttonStyle(.borderless)
      }
    }
  }

  private var connectionKindBinding: Binding<AIConnectionKind> {
    Binding(
      get: { AIConnectionKind(preset: presetBinding.wrappedValue) },
      set: { kind in
        guard !currentProviderConfig.isRetiredAccountConnection else { return }
        switch kind {
        case .legacyAccount:
          return
        case .local:
          presetBinding.wrappedValue = .local
        case .apiKey:
          if !apiKeyPresets.contains(presetBinding.wrappedValue) {
            presetBinding.wrappedValue = .openAICompatible
          }
        }
      }
    )
  }

  private var apiKeyPresets: [AIProviderPreset] {
    [
      .openAICompatible,
      .deepSeek,
      .anthropic,
      .gemini,
      .siliconFlow,
      .moonshot,
      .zhipu,
      .openRouter,
      .custom,
    ]
  }

  private var isPresetModifiedFromDefault: Bool {
    let preset = presetBinding.wrappedValue
    guard preset != .custom, preset != .codexAppServer else { return false }
    return baseURLDraft != preset.defaultBaseURL
      || model.wrappedValue != preset.defaultModel
  }

  private var hasUnappliedBaseURL: Bool {
    baseURLDraft.trimmingCharacters(in: .whitespacesAndNewlines)
      != baseURL.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private var baseURLField: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: WorkbenchSpacing.tight) {
        TextField(
          String(localized: "API 基础地址"),
          text: $baseURLDraft
        )
        .textFieldStyle(.plain)
        .textContentType(.URL)
        .focused($isBaseURLFocused)
        .onSubmit(applyBaseURLDraft)
        .accessibilityLabel(String(localized: "AI Base URL"))
        .accessibilityValue(baseURLDraft.nilIfEmpty ?? String(localized: "未填写"))
        .accessibilityIdentifier("settings-ai-base-url")

        if !baseURLDraft.trimmedForPublishing.isEmpty {
          Button {
            baseURLDraft = ""
          } label: {
            Image(systemName: "xmark.circle.fill")
              .foregroundStyle(.workbenchSecondary)
              .frame(minWidth: 24, minHeight: 24)
              .contentShape(Rectangle())
          }
          .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
          .help(String(localized: "清空 API 基础地址"))
          .accessibilityLabel(String(localized: "清空 AI Base URL"))
          .accessibilityIdentifier("ai-base-url-clear")
        }
      }
      .modifier(AISettingsInputSurface(isFocused: isBaseURLFocused))

      if let message = AIProviderEndpointPresentation.visibleBaseURLValidationMessage(
        draft: baseURLDraft, validation: baseURLValidation)
      {
        Label(message, systemImage: "exclamationmark.triangle")
          .font(.workbenchMetadata)
          .foregroundStyle(WorkbenchTheme.warning)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityElement(children: .combine)
          .accessibilityIdentifier("ai-base-url-validation")
      }

      if hasUnappliedBaseURL {
        HStack(spacing: WorkbenchSpacing.control) {
          Label("地址修改尚未应用", systemImage: "pencil.and.outline")
            .font(.workbenchMetadata)
            .foregroundStyle(WorkbenchTheme.warning)

          Spacer(minLength: WorkbenchSpacing.control)

          Button("取消修改") {
            baseURLDraft = baseURL.wrappedValue
          }
          .controlSize(.small)

          Button("应用地址") {
            applyBaseURLDraft()
          }
          .workbenchProminentActionStyle()
          .controlSize(.small)
        }
      }
    }
  }

  private var modelCandidates: [AIModelDescriptor] {
    AIModelSelectionPresentation.candidates(from: discoveredModels)
  }

  private var modelField: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      LabeledContent("当前模型") {
        Text(currentProviderConfig.normalizedModel.nilIfEmpty ?? String(localized: "尚未选择模型"))
          .textSelection(.enabled)
          .accessibilityIdentifier("settings-ai-selected-model")
      }

      HStack(spacing: WorkbenchSpacing.control) {
        Button("选择模型") { isSearchPopoverPresented = true }
          .disabled(modelCandidates.isEmpty)
          .accessibilityIdentifier("settings-ai-model-select")
          .popover(isPresented: $isSearchPopoverPresented) {
            AIModelSearchPopoverView(
              models: modelCandidates, selectedModel: currentProviderConfig.normalizedModel,
              onSelect: { selected in
                model.wrappedValue = selected
                isSearchPopoverPresented = false
              }
            )
          }
        Button("刷新模型列表") { fetchModelsFromAPI(openPicker: true) }
          .disabled(isDiscoveringModels || !canDiscoverModels)
          .accessibilityIdentifier("settings-ai-model-refresh")
        if isDiscoveringModels {
          ProgressView().controlSize(.small)
          Text("正在获取模型…").font(.workbenchMetadata).foregroundStyle(.workbenchSecondary)
        }
      }
      if hasLoadedModels, !modelCandidates.isEmpty {
        Text("已获取 \(modelCandidates.count) 个可选模型")
          .font(.workbenchMetadata).foregroundStyle(.workbenchSecondary)
          .accessibilityIdentifier("settings-ai-model-count")
      }
      if model.wrappedValue.trimmedForPublishing.isEmpty {
        Label("尚未选择模型。请选择列表中的模型或手动填写；留空不会自动使用默认模型。", systemImage: "exclamationmark.triangle")
          .font(.workbenchMetadata).foregroundStyle(WorkbenchTheme.warning)
          .accessibilityIdentifier("settings-ai-model-required")
      }
      DisclosureGroup("手动填写模型 ID") {
        TextField(String(localized: "模型"), text: model)
          .textFieldStyle(.roundedBorder)
          .accessibilityLabel(String(localized: "AI 模型"))
          .accessibilityIdentifier("settings-ai-model")
        if !presetBinding.wrappedValue.defaultModel.isEmpty {
          Button("使用预设模型") { model.wrappedValue = presetBinding.wrappedValue.defaultModel }
        }
      }
      if let modelDiscoveryAuthorizationMessage {
        Text(modelDiscoveryAuthorizationMessage)
          .font(.workbenchMetadata).foregroundStyle(.workbenchSecondary)
      }
      if hasLoadedModels, !model.wrappedValue.trimmedForPublishing.isEmpty,
        !modelCandidates.contains(where: { $0.id == currentProviderConfig.normalizedModel })
      {
        Text("当前模型未出现在本次候选列表中，原选择已保留。请核对账户权限与文本接口支持；列表缺失不代表模型已下线。")
          .font(.workbenchMetadata).foregroundStyle(WorkbenchTheme.warning)
          .accessibilityIdentifier("settings-ai-model-not-listed")
      }
      if let selected = modelCandidates.first(where: {
        $0.id == currentProviderConfig.normalizedModel
      }) {
        DisclosureGroup("模型详情") { AIModelMetadataView(model: selected) }
      }
      Text("保存 API Key 并完成授权后，会自动获取模型列表。获取列表不会更换当前模型或发送生成请求。")
        .font(.workbenchMetadata).foregroundStyle(.workbenchSecondary)
      if let discoveryErrorMessage {
        Text(discoveryErrorMessage)
          .font(.workbenchMetadata).foregroundStyle(WorkbenchTheme.warning)
          .accessibilityLabel(String(localized: "模型发现失败"))
      }
    }
  }

  private func applyBaseURLDraft() {
    baseURL.wrappedValue = baseURLDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    baseURLDraft = baseURL.wrappedValue
  }

  private var automaticDiscoverySchedule: AIAutomaticModelDiscoverySchedule {
    .init(
      intent: automaticDiscoveryIntent,
      identity: connectionProfileID.uuidString + "|"
        + currentProviderConfig.dataSharingConsentIdentifier,
      isReady: canDiscoverModels, accessState: modelDiscoveryAccessState,
      baseURL: baseURL.wrappedValue, model: model.wrappedValue,
      requiresAPIKey: requiresAPIKeyBinding.wrappedValue)
  }

  private var canDiscoverModels: Bool {
    !currentProviderConfig.isRetiredAccountConnection
      && modelDiscoveryAuthorizationMessage == nil
      && !baseURL.wrappedValue.trimmedForPublishing.isEmpty
      && !hasUnappliedBaseURL
      && appliedBaseURLValidation.isUsable
  }

  private var baseURLValidation: AIConnectionEndpointValidation {
    AIConnectionEndpointValidation.validate(
      config: AIProviderConfig(
        preset: presetBinding.wrappedValue,
        baseURL: baseURLDraft,
        model: model.wrappedValue,
        requiresAPIKey: requiresAPIKeyBinding.wrappedValue
      )
    )
  }

  private var appliedBaseURLValidation: AIConnectionEndpointValidation {
    AIConnectionEndpointValidation.validate(
      config: AIProviderConfig(
        preset: presetBinding.wrappedValue,
        baseURL: baseURL.wrappedValue,
        model: model.wrappedValue,
        requiresAPIKey: requiresAPIKeyBinding.wrappedValue
      )
    )
  }

  private func fetchModelsFromAPI(openPicker: Bool) {
    guard canDiscoverModels else {
      discoveryErrorMessage =
        hasUnappliedBaseURL
        ? String(localized: "请先应用 API 基础地址，再拉取模型。")
        : (appliedBaseURLValidation.message ?? String(localized: "AI 接口地址无效。"))
      return
    }
    modelDiscoveryTask?.cancel()
    let requestID = UUID()
    modelDiscoveryRequestID = requestID
    isDiscoveringModels = true
    discoveryErrorMessage = nil
    let config = AIProviderConfig(
      preset: presetBinding.wrappedValue,
      baseURL: baseURL.wrappedValue,
      model: model.wrappedValue,
      requiresAPIKey: requiresAPIKeyBinding.wrappedValue
    )
    let requestedConnectionID = connectionProfileID
    modelDiscoveryTask = Task {
      do {
        let models = try await discoverModels(requestedConnectionID, config)
        try Task.checkCancellation()
        await MainActor.run {
          guard self.modelDiscoveryRequestID == requestID,
            self.connectionProfileID == requestedConnectionID,
            self.baseURL.wrappedValue == config.baseURL,
            self.model.wrappedValue == config.model,
            self.presetBinding.wrappedValue == config.preset,
            self.requiresAPIKeyBinding.wrappedValue == config.requiresAPIKey
          else { return }
          self.discoveredModels = models
          self.hasLoadedModels = true
          self.isSearchPopoverPresented = openPicker && !models.isEmpty
          self.isDiscoveringModels = false
          self.modelDiscoveryTask = nil
          if models.isEmpty {
            self.discoveryErrorMessage = String(localized: "未返回任何可用模型。")
          }
        }
      } catch is CancellationError {
        await MainActor.run {
          guard self.modelDiscoveryRequestID == requestID else { return }
          self.isDiscoveringModels = false
          self.modelDiscoveryTask = nil
        }
      } catch {
        await MainActor.run {
          guard self.modelDiscoveryRequestID == requestID else { return }
          self.isDiscoveringModels = false
          self.modelDiscoveryTask = nil
          self.discoveryErrorMessage = String(localized: "拉取模型列表失败：\(error.localizedDescription)")
        }
      }
    }
  }

  private func invalidateModelDiscovery() {
    modelDiscoveryRequestID = UUID()
    modelDiscoveryTask?.cancel()
    modelDiscoveryTask = nil
    isDiscoveringModels = false
    discoveredModels = []
    hasLoadedModels = false
    isSearchPopoverPresented = false
    discoveryErrorMessage = nil
  }
}

enum AIProviderEndpointPresentation {
  static func visibleBaseURLValidationMessage(
    draft: String, validation: AIConnectionEndpointValidation
  ) -> String? {
    guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
    return validation.message
  }
}
