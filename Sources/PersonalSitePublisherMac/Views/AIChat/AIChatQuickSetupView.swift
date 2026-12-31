import Foundation
import PublishingAICore
import SwiftUI

/// The key lives only in this surface until the short connection check succeeds.
struct AIChatQuickSetupView: View {
  let existingPreset: AIProviderConfig?
  let storageHint: String
  let siteNames: [String]
  let remoteEnabled: Bool
  let setUp: @MainActor (AIProviderConfig, String, Bool, Bool) async -> String?
  let openSettings: () -> Void

  private enum Step { case service, discovering, credentials, checking, connected }

  private struct LocalModel {
    let kind: LocalAIEngineKind
    let config: AIProviderConfig

    var title: String { kind.localizedTitle + " · " + config.normalizedModel }
  }

  @State private var step = Step.service
  @State private var preset = AIProviderPreset.openAICompatible
  @State private var models: [LocalModel] = []
  @State private var localIndex = 0
  @State private var apiKey = ""
  @State private var model = ""
  @State private var authorized = false
  @State private var enableRemote = false
  @State private var acceptsSharedChange = false
  @State private var notice: String?

  private var config: AIProviderConfig {
    if models.indices.contains(localIndex) { return models[localIndex].config }
    var value = existingPreset ?? AIProviderConfig(preset: preset)
    if existingPreset == nil { value.applyPresetDefaults() }
    value.model = model.trimmingCharacters(in: .whitespacesAndNewlines)
    return value
  }

  private var canCheck: Bool {
    guard !config.normalizedModel.isEmpty, siteNames.count < 2 || acceptsSharedChange else {
      return false
    }
    return !config.requiresAPIKey
      || (!apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        && authorized && (remoteEnabled || enableRemote))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.content) {
      Label(String(localized: "快速连接 AI"), systemImage: "sparkles")
        .font(.workbenchHeadline)
      switch step {
      case .service, .discovering:
        servicePicker
      case .credentials:
        credentials
      case .checking:
        progress(String(localized: "3 / 3　正在检查连接…"))
        Text(verbatim: config.normalizedModel).foregroundStyle(.workbenchSecondary)
        Button(String(localized: "取消")) { step = .credentials }
      case .connected:
        Label(String(localized: "AI 连接正常，可以发送消息。"), systemImage: "checkmark.circle")
      }

      if let notice {
        Text(notice)
          .font(.workbenchSupporting)
          .foregroundStyle(.workbenchSecondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      Divider()
      Button(String(localized: "更多 AI 设置…")) {
        reset()
        openSettings()
      }
      .buttonStyle(.link)
      .disabled(step == .checking || step == .discovering)
      .accessibilityIdentifier("ai-assistant-configure-connection")
    }
    .font(.workbenchBody)
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("ai-assistant-missing-key-empty-state")
    .task(id: step) {
      switch step {
      case .discovering: await discoverModels()
      case .checking: await checkConnection()
      default: break
      }
    }
    .onChange(of: remoteEnabled) { _, enabled in
      if !enabled {
        authorized = false
        enableRemote = false
      }
    }
    .onDisappear { reset() }
  }

  @ViewBuilder private var servicePicker: some View {
    Text("1 / 3　选择服务").font(.workbenchSupporting.weight(.semibold))
    if let existingPreset {
      Text(verbatim: existingPreset.preset.localizedDisplayName)
      Text(verbatim: existingPreset.dataSharingDestination).foregroundStyle(.workbenchSecondary)
    } else {
      Picker(String(localized: "云服务商"), selection: $preset) {
        ForEach(AIProviderPreset.allCases.filter { $0 != .custom && $0 != .local }) { value in
          Text(verbatim: value.localizedDisplayName).tag(value)
        }
      }
      .disabled(step == .discovering)
      .accessibilityIdentifier("ai-quick-setup-provider")
    }
    Button(String(localized: "下一步")) {
      let provider = existingPreset?.preset ?? preset
      model = existingPreset?.normalizedModel ?? ""
      if model.isEmpty { model = provider.defaultModel }
      notice = nil
      step = .credentials
    }
    .workbenchProminentActionStyle()
    .disabled(step == .discovering)
    .accessibilityIdentifier("ai-quick-setup-next")

    if existingPreset == nil {
      Divider()
      if step == .discovering {
        progress(String(localized: "正在查找本机模型…"))
        Button(String(localized: "取消")) { reset() }
      } else {
        Button {
          notice = nil
          step = .discovering
        } label: {
          Label(String(localized: "发现本机模型"), systemImage: "desktopcomputer")
        }
        .accessibilityIdentifier("ai-quick-setup-discover")
      }
      hint(String(localized: "仅在本机查找 Ollama、LM Studio、vLLM 和 MLX。"))
    }
  }

  @ViewBuilder private var credentials: some View {
    Text("2 / 3　确认连接信息").font(.workbenchSupporting.weight(.semibold))
    if config.requiresAPIKey {
      Text(verbatim: config.preset.localizedDisplayName + " · " + config.dataSharingDestination)
        .textSelection(.enabled)
      SecureField(String(localized: "API Key"), text: $apiKey)
        .accessibilityLabel("API Key")
        .textFieldStyle(.roundedBorder)
        .accessibilityIdentifier("ai-quick-setup-key")
      hint(storageHint)
      TextField(String(localized: "模型 ID"), text: $model)
        .accessibilityLabel("模型 ID")
        .textFieldStyle(.roundedBorder)
        .accessibilityIdentifier("ai-quick-setup-model")
      hint(String(localized: "探测只发送简短测试消息，可能产生费用。使用 AI 时可能发送提示词、正文和资料片段。"))
      if !remoteEnabled {
        Toggle(String(localized: "开启远程 AI，恢复此前已授权的服务"), isOn: $enableRemote)
          .accessibilityIdentifier("ai-quick-setup-remote")
      }
      Toggle(String(localized: "允许向此服务发送测试消息和后续 AI 请求"), isOn: $authorized)
        .accessibilityIdentifier("ai-quick-setup-consent")
      hint(String(localized: "开始探测即保存授权，可在设置中撤销。"))
    } else {
      Picker(String(localized: "本机模型"), selection: $localIndex) {
        ForEach(models.indices, id: \.self) { index in
          Text(verbatim: models[index].title).tag(index)
        }
      }
      .accessibilityIdentifier("ai-quick-setup-local-model")
      Text(verbatim: config.dataSharingDestination).foregroundStyle(.workbenchSecondary)
      hint(String(localized: "仅向本机服务发送简短测试消息，无需 API Key。"))
    }
    if siteNames.count > 1 {
      Toggle(String(localized: "将此连接用于以下所有站点"), isOn: $acceptsSharedChange)
      hint(siteNames.joined(separator: " · "))
    } else if let site = siteNames.first {
      Label(site, systemImage: "folder").font(.workbenchMetadata)
    }
    HStack {
      Button(String(localized: "上一步")) { reset() }
      Spacer(minLength: 0)
      Button(String(localized: "检查并连接")) {
        notice = nil
        step = .checking
      }
      .workbenchProminentActionStyle()
      .disabled(!canCheck)
      .accessibilityIdentifier("ai-quick-setup-check")
    }
  }

  private func hint(_ text: String) -> some View {
    Text(text)
      .font(.workbenchMetadata)
      .foregroundStyle(.workbenchSecondary)
      .fixedSize(horizontal: false, vertical: true)
  }

  private func progress(_ text: String) -> some View {
    HStack {
      ProgressView().controlSize(.small)
      Text(text).font(.workbenchSupporting)
    }
  }

  private func reset() {
    apiKey = ""
    authorized = false
    enableRemote = false
    acceptsSharedChange = false
    models = []
    localIndex = 0
    model = ""
    notice = nil
    step = .service
  }

  private func discoverModels() async {
    let results = await LocalAIEngineDiscoveryService().discoverAll()
    guard !Task.isCancelled, step == .discovering else { return }
    models = results.filter(\.isAvailable).flatMap { engine in
      engine.models.compactMap { name -> LocalModel? in
        guard
          let config = AIProviderConfig().applyingDetectedLocalEngine(
            baseURL: engine.baseURL, model: name)
        else { return nil }
        return LocalModel(kind: engine.kind, config: config)
      }
    }
    if models.isEmpty {
      notice = String(localized: "没有找到可用模型。请启动本机服务并加载模型后重试。")
      step = .service
    } else {
      step = .credentials
    }
  }

  private func checkConnection() async {
    guard canCheck else {
      step = .credentials
      return
    }
    let failure = await setUp(config, apiKey, authorized, enableRemote)
    guard !Task.isCancelled, step == .checking else { return }
    apiKey = ""
    authorized = false
    enableRemote = false
    notice = failure
    step = failure == nil ? .connected : .credentials
  }
}
