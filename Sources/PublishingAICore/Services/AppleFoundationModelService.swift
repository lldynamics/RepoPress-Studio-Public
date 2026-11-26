import Foundation
import PublishingCoreSupport

#if canImport(FoundationModels)
  import FoundationModels
#endif

public enum AppleFoundationModelAvailability: Equatable, Hashable, Sendable {
  case available
  case unavailableUnsupportedOS
  case unavailableDeviceNotEligible
  case unavailableAppleIntelligenceNotEnabled
  case unavailableModelNotReady
  case unavailableOther(String)

  public var isAvailable: Bool {
    self == .available
  }

  public var localizedSummary: String {
    switch self {
    case .available:
      return CoreL10n.text("Apple 本机基础模型可用（完全离线、零 API 费用）")
    case .unavailableUnsupportedOS:
      return CoreL10n.text("需要 macOS 26 或更新系统以使用 Apple 本机基础模型。")
    case .unavailableDeviceNotEligible:
      return CoreL10n.text("当前 Mac 硬件不支持 Apple Intelligence 本机模型。")
    case .unavailableAppleIntelligenceNotEnabled:
      return CoreL10n.text("请在“系统设置 › Apple Intelligence 与 Siri”中启用 Apple Intelligence。")
    case .unavailableModelNotReady:
      return CoreL10n.text("Apple 本机基础模型正在下载或准备中，请稍后再试。")
    case .unavailableOther(let detail):
      return detail.isEmpty ? CoreL10n.text("Apple 本机基础模型当前不可用。") : detail
    }
  }
}

public enum AppleFoundationModelError: Error, LocalizedError, Equatable, Sendable {
  case unavailable(AppleFoundationModelAvailability)
  case emptyPrompt
  case generationFailed(String)

  public var errorDescription: String? {
    switch self {
    case .unavailable(let availability):
      return availability.localizedSummary
    case .emptyPrompt:
      return CoreL10n.text("提示词不能为空。")
    case .generationFailed(let message):
      return CoreL10n.format("Apple 本机模型生成失败：%@", message)
    }
  }
}

public protocol AppleFoundationTextGenerating: Sendable {
  func availability() -> AppleFoundationModelAvailability
  func generateText(prompt: String, systemInstructions: String?) async throws -> String
}

/// On-device adapter over Apple's `FoundationModels` framework (`macOS 26+`),
/// intended for lightweight zero-cost offline tasks (summaries, tags, titles)
/// with safe fallback on macOS 14–15.
public struct AppleFoundationModelService: AppleFoundationTextGenerating, Sendable {
  public static let modelIdentifier = "apple-foundation-on-device"

  public init() {}

  public func availability() -> AppleFoundationModelAvailability {
    #if canImport(FoundationModels)
      if #available(macOS 26.0, *) {
        switch SystemLanguageModel.default.availability {
        case .available:
          return .available
        case .unavailable(.deviceNotEligible):
          return .unavailableDeviceNotEligible
        case .unavailable(.appleIntelligenceNotEnabled):
          return .unavailableAppleIntelligenceNotEnabled
        case .unavailable(.modelNotReady):
          return .unavailableModelNotReady
        case .unavailable(let reason):
          return .unavailableOther(String(describing: reason))
        }
      }
      return .unavailableUnsupportedOS
    #else
      return .unavailableUnsupportedOS
    #endif
  }

  public func generateText(
    prompt: String,
    systemInstructions: String? = nil
  ) async throws -> String {
    let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedPrompt.isEmpty else {
      throw AppleFoundationModelError.emptyPrompt
    }
    let currentAvailability = availability()
    guard currentAvailability.isAvailable else {
      throw AppleFoundationModelError.unavailable(currentAvailability)
    }
    #if canImport(FoundationModels)
      if #available(macOS 26.0, *) {
        let trimmedInstructions = systemInstructions?
          .trimmingCharacters(in: .whitespacesAndNewlines)
        let session: LanguageModelSession
        if let trimmedInstructions, !trimmedInstructions.isEmpty {
          session = LanguageModelSession(
            model: .default,
            instructions: trimmedInstructions
          )
        } else {
          session = LanguageModelSession(model: .default)
        }
        do {
          let response = try await session.respond(to: trimmedPrompt)
          return response.content
        } catch {
          throw AppleFoundationModelError.generationFailed(error.localizedDescription)
        }
      }
    #endif
    throw AppleFoundationModelError.unavailable(.unavailableUnsupportedOS)
  }
}
