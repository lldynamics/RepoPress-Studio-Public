import PublishingAICore
import PublishingCoreSupport
import SwiftUI

enum AIConnectionTestAvailability: Equatable {
  case legacyAccount
  case ready
  case missingBaseURL
  case invalidEndpoint(AIConnectionEndpointValidation)
  case missingModel
  case missingAPIKey
  case credentialAccessFailed(String)
  case consentRequired

  init(
    config: AIProviderConfig,
    tokenAvailability: KeychainTokenAvailability,
    dataSharingConsent: AIDataSharingConsentPresentation
  ) {
    if config.isRetiredAccountConnection {
      self = .legacyAccount
    } else if config.normalizedBaseURL.isEmpty {
      self = .missingBaseURL
    } else if AIConnectionEndpointValidation.validate(config: config) != .ready {
      self = .invalidEndpoint(AIConnectionEndpointValidation.validate(config: config))
    } else if config.requiresAPIKey,
      let accessFailureMessage = tokenAvailability.accessFailureMessage
    {
      self = .credentialAccessFailed(accessFailureMessage)
    } else if config.requiresAPIKey && !tokenAvailability.hasToken {
      self = .missingAPIKey
    } else if !dataSharingConsent.isGranted {
      self = .consentRequired
    } else if config.normalizedModel.isEmpty {
      self = .missingModel
    } else {
      self = .ready
    }
  }

  var isEnabled: Bool {
    self == .ready
  }

  var message: String {
    switch self {
    case .legacyAccount:
      return AIConnectionEntryPresentation.legacyMessage
    case .ready:
      return String(localized: "准备就绪，可以发送一次最小请求验证当前服务。")
    case .missingBaseURL:
      return String(localized: "请先在“连接与服务”中填写 API 基础地址。")
    case .invalidEndpoint(let validation):
      return validation.message ?? String(localized: "AI 接口地址无效。")
    case .missingModel:
      return String(localized: "请先选择模型；留空不会自动使用默认模型。也可展开“手动填写模型 ID”输入。")
    case .missingAPIKey:
      return String(localized: "请先保存当前连接所需的 API Key。")
    case .credentialAccessFailed(let detail):
      return String(localized: "凭据读取失败：\(detail)")
    case .consentRequired:
      return String(localized: "请先在上方明确同意 AI 数据发送授权。")
    }
  }

  var systemImage: String {
    switch self {
    case .legacyAccount:
      return "archivebox"
    case .ready:
      return "checkmark.circle"
    case .missingBaseURL, .invalidEndpoint, .missingModel:
      return "gearshape"
    case .missingAPIKey:
      return "key"
    case .credentialAccessFailed:
      return "exclamationmark.triangle"
    case .consentRequired:
      return "hand.raised"
    }
  }
}

struct AIConnectionTestSection: View {
  let config: AIProviderConfig
  let tokenAvailability: KeychainTokenAvailability
  let dataSharingConsent: AIDataSharingConsentPresentation
  let report: AIConnectionTestReport?
  let isReportStale: Bool
  let isAIActionRunning: Bool
  let isConnectionTestRunning: Bool
  let hasAttemptedConnectionTest: Bool
  let actionMessage: String?
  @Binding var selectedProbeCapabilities: Set<AIProviderCapabilityProbeKind>
  let onTestConnection: () -> Void
  @State private var isExpanded = false

  var body: some View {
    if config.isRetiredAccountConnection {
      Section(AIConnectionEntryPresentation.legacyTitle) {
        Text(AIConnectionEntryPresentation.legacyMessage)
      }
    } else {
      connectionTestControls
    }
  }

  private var connectionTestControls: some View {
    Section {
      DisclosureGroup("测试连接与能力", isExpanded: $isExpanded) {
        connectionStatus

        Button {
          onTestConnection()
        } label: {
          HStack(spacing: 5) {
            Image(systemName: "network")
            Text(
              isConnectionTestRunning
                ? String(localized: "正在测试…")
                : String(localized: "发送测试请求")
            )
          }
        }
        .workbenchProminentActionStyle()
        .disabled(!availability.isEnabled || isAIActionRunning || isConnectionTestRunning)
        .accessibilityLabel(
          isConnectionTestRunning
            ? String(localized: "正在测试 AI 连接")
            : String(localized: "测试 AI 连接")
        )
        .accessibilityHint(availability.message)
        .accessibilityIdentifier("settings-ai-test-connection")

        if !availability.isEnabled {
          Label(availability.message, systemImage: availability.systemImage)
            .font(.workbenchBody)
            .foregroundStyle(WorkbenchTheme.warning)
            .accessibilityElement(children: .combine)
        } else if !hasAttemptedConnectionTest && !isReportStale {
          Text(availability.message)
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
        }

        Text("发送最小测试请求，可能消耗 API 额度；不发送文章或资料库内容。")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)

        DisclosureGroup("可选能力探测") { capabilityProbeSelection }
          .disclosureGroupStyle(.automatic)
      }
      .disclosureGroupStyle(
        WorkbenchDisclosureGroupStyle(toggleIdentifier: "settings-ai-connection-test-disclosure"))
    }
  }

  private var capabilityProbeSelection: some View {
    VStack(alignment: .leading, spacing: 5) {
      Text("默认不额外探测。勾选后会增加对应请求；选择普通对话会复用本次最小 ping。")
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
      ForEach(AIProviderCapabilityProbeKind.allCases.filter { $0 != .toolCalling }) { capability in
        Toggle(
          localizedProbeCapabilityName(capability),
          isOn: probeBinding(for: capability)
        )
        .toggleStyle(.checkbox)
        .disabled(!availability.isEnabled || isAIActionRunning || isConnectionTestRunning)
        .accessibilityIdentifier("settings-ai-capability-probe-\(capability.rawValue)")
      }
    }
    .padding(.top, WorkbenchSpacing.tight)
    .accessibilityElement(children: .contain)
  }

  private func probeBinding(
    for capability: AIProviderCapabilityProbeKind
  ) -> Binding<Bool> {
    Binding(
      get: { selectedProbeCapabilities.contains(capability) },
      set: { isSelected in
        if isSelected {
          selectedProbeCapabilities.insert(capability)
        } else {
          selectedProbeCapabilities.remove(capability)
        }
      }
    )
  }

  private var availability: AIConnectionTestAvailability {
    AIConnectionTestAvailability(
      config: config,
      tokenAvailability: tokenAvailability,
      dataSharingConsent: dataSharingConsent
    )
  }

  @ViewBuilder
  private var connectionStatus: some View {
    if isConnectionTestRunning {
      AccessibleStatusMessage(
        message: String(localized: "正在测试 AI 连接…"),
        severity: .info,
        announcesNonUrgentStatus: true
      )
    } else if isReportStale {
      AccessibleStatusMessage(
        message: String(localized: "AI 配置、授权或 Key 已变化，之前的连接测试结果已失效。"),
        severity: .warning,
        movesAccessibilityFocusForUrgentStatus: false
      )
    } else if hasAttemptedConnectionTest, let report {
      AccessibleStatusMessage(
        message: report.headline,
        severity: .success,
        announcesNonUrgentStatus: true
      )
      Text(report.detailText)
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
        .textSelection(.enabled)
      if let capabilityProbeReport = report.capabilityProbeReport {
        VStack(alignment: .leading, spacing: 4) {
          Text("能力探测结果")
            .font(.workbenchMetadata.weight(.semibold))
          ForEach(
            capabilityProbeReport.results.values.sorted {
              $0.capability.rawValue < $1.capability.rawValue
            },
            id: \.capability
          ) { result in
            Text(
              "\(localizedProbeCapabilityName(result.capability))：\(localizedProbeOutcomeName(result.outcome))"
            )
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
          }
        }
        .padding(.top, 2)
        .accessibilityElement(children: .combine)
      }
    } else if hasAttemptedConnectionTest {
      AccessibleStatusMessage(
        message: actionMessage
          ?? String(localized: "AI 连接测试失败，请检查地址、授权、凭据和网络后重试。"),
        severity: .error
      )
    } else {
      let presentation = AISettingsConnectionPresentationService.presentation(
        config: config,
        tokenAvailability: tokenAvailability,
        report: nil
      )
      Label(presentation.title, systemImage: presentation.systemImage)
        .font(.workbenchBody.weight(.semibold))
        .foregroundStyle(statusColor(presentation.level))
      Text(presentation.message)
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
        .textSelection(.enabled)
    }
  }

  private func statusColor(_ level: AISettingsConnectionStatusLevel) -> Color {
    switch level {
    case .success:
      return WorkbenchTheme.success
    case .warning:
      return WorkbenchTheme.warning
    case .info:
      return WorkbenchTheme.secondaryText
    }
  }

  private func localizedProbeCapabilityName(
    _ capability: AIProviderCapabilityProbeKind
  ) -> String {
    switch capability {
    case .chat:
      return CoreL10n.text("普通对话")
    case .streamingResponse:
      return CoreL10n.text("流式响应")
    case .toolCalling:
      return CoreL10n.text("工具调用")
    case .structuredOutput:
      return CoreL10n.text("结构化输出")
    case .visionInput:
      return CoreL10n.text("视觉输入")
    }
  }

  private func localizedProbeOutcomeName(
    _ outcome: AIProviderCapabilityProbeOutcome
  ) -> String {
    switch outcome {
    case .supported:
      return CoreL10n.text("支持")
    case .unsupported:
      return CoreL10n.text("不支持")
    case .inconclusive:
      return CoreL10n.text("未知（结果不确定）")
    }
  }
}
