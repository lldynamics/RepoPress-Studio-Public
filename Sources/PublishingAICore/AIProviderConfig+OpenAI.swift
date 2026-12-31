import Foundation

// Official model card and retirement table checked 2026-12-25.
// https://developers.openai.com/api/docs/models/gpt-6-luna
// https://developers.openai.com/api/docs/deprecations
enum OpenAILuna {
  static let id = "gpt-6-luna"
  static let predecessors: Set<String> = [
    "gpt-4.1", "gpt-4.1-2025-04-14", "gpt-4.1-mini", "gpt-4.1-mini-2025-04-14",
  ]
  static let context = 1_050_000
  static let output = 128_000
  static let inputPrice = 0.10
  static let outputPrice = 0.50
}

extension AIProviderConfig {
  /// Resolve legacy selections at use time. Preserve raw saved profiles and
  /// historical replies, including explicit manual-provider configurations.
  func resolvedOpenAISelection(_ value: String) -> String {
    guard preset == .openAICompatible, OpenAILuna.predecessors.contains(value),
      AIKnownOpenAIChatCompatibility.isOfficialEndpoint(self)
    else { return value }
    return OpenAILuna.id
  }

  func usesOfficialLuna(_ model: String) -> Bool {
    model == OpenAILuna.id && (preset == .openAICompatible || preset == .custom)
      && AIKnownOpenAIChatCompatibility.isOfficialEndpoint(self)
  }

  /// Standard single-request text estimate. Never infer the provider from a name alone.
  public func lunaTextCostUSD(
    modelID: String, input: Int, output: Int, descriptor: AIModelDescriptor? = nil
  ) -> Double? {
    guard usesOfficialLuna(modelID) else { return nil }
    let rates = descriptor?.id == modelID ? descriptor : nil
    let inputRate = rates?.inputPricePerMillionUSD.flatMap { $0 >= 0 ? $0 : nil }
    let outputRate = rates?.outputPricePerMillionUSD.flatMap { $0 >= 0 ? $0 : nil }
    let long = input > 272_000
    let prompt = Double(input) * (inputRate ?? OpenAILuna.inputPrice) * (long ? 2 : 1)
    let completion = Double(output) * (outputRate ?? OpenAILuna.outputPrice) * (long ? 1.5 : 1)
    return (prompt + completion) / 1_000_000
  }
}

extension AIModelDescriptor {
  func applyingOpenAIDefaults(for config: AIProviderConfig?) -> Self {
    guard let config, config.usesOfficialLuna(id) else { return self }
    var value = self
    value.isVision = true
    value.isReasoning = true
    value.contextWindow = min(contextWindow ?? OpenAILuna.context, OpenAILuna.context)
    value.maxOutputTokens = min(maxOutputTokens ?? OpenAILuna.output, OpenAILuna.output)
    value.inputPricePerMillionUSD = inputPricePerMillionUSD ?? OpenAILuna.inputPrice
    value.outputPricePerMillionUSD = outputPricePerMillionUSD ?? OpenAILuna.outputPrice
    return value
  }
}
