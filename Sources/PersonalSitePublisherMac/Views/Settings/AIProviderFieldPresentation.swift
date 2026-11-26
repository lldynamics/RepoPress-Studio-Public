import Foundation
import PublishingAICore
import SwiftUI

enum AIConnectionKind: String, CaseIterable, Identifiable {
  case legacyAccount
  case local
  case apiKey

  var id: String { rawValue }

  static func primaryChoices(including current: Self) -> [Self] {
    [.apiKey, .local]
  }

  init(preset: AIProviderPreset) {
    switch preset {
    case .codexAppServer:
      self = .legacyAccount
    case .local:
      self = .local
    case .openAICompatible, .deepSeek, .anthropic, .gemini, .siliconFlow, .moonshot, .zhipu,
      .openRouter, .custom:
      self = .apiKey
    }
  }

  var title: String {
    switch self {
    case .legacyAccount: return AIConnectionEntryPresentation.legacyTitle
    case .local: return String(localized: "本地模型")
    case .apiKey: return String(localized: "API 服务")
    }
  }

  var systemImage: String {
    switch self {
    case .legacyAccount: return "archivebox"
    case .local: return "desktopcomputer"
    case .apiKey: return "key.fill"
    }
  }
}

/// Read-only presentation for saved legacy configuration; no account backend remains.
struct AIConnectionEntryPresentation: Equatable {
  let isLegacyAccount: Bool

  init(config: AIProviderConfig) {
    isLegacyAccount = config.isRetiredAccountConnection
  }

  static var legacyTitle: String { String(localized: "旧版账户连接（已停用）") }
  static var legacyMessage: String {
    String(localized: "账户登录与 Codex 组件已移除。原配置与凭据保留，请新建 API Key 或本地连接后手动选择。")
  }

  static func profileTitle(_ profile: AIConnectionProfile) -> String {
    profile.config.isRetiredAccountConnection
      ? profile.name + " · " + legacyTitle : profile.name
  }

  static func siteCandidates(
    from profiles: [AIConnectionProfile], currentID: UUID
  ) -> [AIConnectionProfile] {
    profiles.filter { !$0.config.isRetiredAccountConnection || $0.id == currentID }
  }

  static func canBindToSite(_ profile: AIConnectionProfile) -> Bool {
    !profile.config.isRetiredAccountConnection
  }
}

struct AIProviderFieldPresentation: Equatable {
  let showsConnectionFieldsByDefault: Bool

  init(config: AIProviderConfig) {
    showsConnectionFieldsByDefault =
      config.preset == .custom || config.preset == .local
      || AIProviderSetupGuide.guide(for: config) == nil || !config.requiresAPIKey
  }
}

struct AIConnectionKindPicker: View {
  let selection: Binding<AIConnectionKind>

  var body: some View {
    if selection.wrappedValue == .legacyAccount {
      LabeledContent("连接方式", value: AIConnectionEntryPresentation.legacyTitle)
        .accessibilityIdentifier("settings-ai-legacy-connection-kind")
    } else {
      primaryPicker
    }
  }

  @ViewBuilder
  private var primaryPicker: some View {
    if WorkbenchTextScale.current == WorkbenchTextScale.standard {
      Picker(String(localized: "连接方式"), selection: selection) {
        ForEach(AIConnectionKind.primaryChoices(including: selection.wrappedValue)) { kind in
          Label(kind.title, systemImage: kind.systemImage).tag(kind)
        }
      }
      .pickerStyle(.segmented)
      .accessibilityLabel(String(localized: "AI 连接方式"))
      .accessibilityValue(selection.wrappedValue.title)
      .accessibilityIdentifier("settings-ai-connection-kind")
    } else {
      LabeledContent("连接方式") {
        WorkbenchScaledMenuPicker(
          title: String(localized: "AI 连接方式"),
          selection: Binding(
            get: { selection.wrappedValue.rawValue },
            set: {
              if let value = AIConnectionKind(rawValue: $0), value != .legacyAccount {
                selection.wrappedValue = value
              }
            }
          ),
          options: AIConnectionKind.primaryChoices(including: selection.wrappedValue)
            .map { .init(value: $0.rawValue, title: $0.title) },
          accessibilityIdentifier: "settings-ai-connection-kind"
        )
      }
    }
  }
}

struct AIProviderPresetPicker: View {
  let selection: Binding<AIProviderPreset>
  let presets: [AIProviderPreset]
  let config: AIProviderConfig

  var body: some View {
    LabeledContent("此连接的服务商") {
      WorkbenchScaledMenuPicker(
        title: String(localized: "此连接的服务商"),
        selection: Binding(
          get: { selection.wrappedValue.rawValue },
          set: {
            if let value = AIProviderPreset(rawValue: $0), presets.contains(value) {
              selection.wrappedValue = value
            }
          }
        ),
        options: presets.map {
          .init(
            value: $0.rawValue,
            title: AIProviderChoicePresentation.title(for: $0, currentConfig: config))
        },
        accessibilityIdentifier: "settings-ai-provider-preset"
      )
    }
  }
}
