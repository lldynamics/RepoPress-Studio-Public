import Foundation
import PublishingAICore

enum AIProviderChoicePresentation {
  static func title(for preset: AIProviderPreset, currentConfig: AIProviderConfig? = nil) -> String
  {
    switch preset {
    case .openAICompatible:
      if let currentConfig, currentConfig.preset == preset,
        currentConfig.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ \n"))
          != preset.defaultBaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ \n"))
      {
        return String(localized: "OpenAI 兼容接口（自定义地址）")
      }
      return String(localized: "OpenAI（官方服务）")
    case .custom:
      return String(localized: "其他 OpenAI 兼容接口")
    default:
      return preset.localizedDisplayName
    }
  }
}

enum AIConnectionManagementPresentation {
  static func renamed(_ connection: AIConnectionProfile, to name: String) -> AIConnectionProfile? {
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty, !connection.config.isRetiredAccountConnection else { return nil }
    var renamed = connection
    renamed.name = name
    return renamed
  }

  static func deletionRestriction(
    isRetired: Bool, connectionCount: Int, siteNames: [String], conversationCount: Int
  ) -> String? {
    if isRetired { return AIConnectionEntryPresentation.legacyMessage }
    if connectionCount <= 1 { return String(localized: "至少保留一个 AI 连接。请先添加其他连接。") }
    var reasons: [String] = []
    if !siteNames.isEmpty {
      reasons.append(String(localized: "正在被站点使用：\(siteNames.joined(separator: "、"))。"))
    }
    if conversationCount > 0 {
      reasons.append(String(localized: "正在被 \(conversationCount) 个通用对话使用（包含已归档对话）。"))
    }
    guard !reasons.isEmpty else { return nil }
    reasons.append(String(localized: "请先为这些站点或对话选择其他连接，再删除此连接。"))
    return reasons.joined(separator: " ")
  }
}

struct AIConnectionDeletionReview: Equatable {
  let connection: AIConnectionProfile
  let storageMode: String

  func matches(
    selectedID: UUID, connection: AIConnectionProfile?, storageMode: String, canDelete: Bool
  ) -> Bool {
    canDelete && selectedID == self.connection.id
      && connection == self.connection && storageMode == self.storageMode
  }
}
