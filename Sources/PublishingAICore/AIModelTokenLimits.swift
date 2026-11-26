import Foundation

/// Provider-advertised limits. Input, output and combined context are distinct
/// constraints; missing or nonpositive fields do not override local defaults.
public struct AIModelTokenLimits: Hashable, Sendable {
  public let contextWindow: Int?
  public let maxInputTokens: Int?
  public let maxOutputTokens: Int?

  public init(
    contextWindow: Int? = nil,
    maxInputTokens: Int? = nil,
    maxOutputTokens: Int? = nil
  ) {
    self.contextWindow = contextWindow.flatMap { $0 > 0 ? $0 : nil }
    self.maxInputTokens = maxInputTokens.flatMap { $0 > 0 ? $0 : nil }
    self.maxOutputTokens = maxOutputTokens.flatMap { $0 > 0 ? $0 : nil }
  }

  public init?(descriptor: AIModelDescriptor) {
    guard descriptor.hasProviderMetadata else { return nil }
    self.init(
      contextWindow: descriptor.contextWindow,
      maxInputTokens: descriptor.maxInputTokens,
      maxOutputTokens: descriptor.maxOutputTokens
    )
    guard contextWindow != nil || maxInputTokens != nil || maxOutputTokens != nil else {
      return nil
    }
  }
}
