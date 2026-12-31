import Foundation

extension AIChatCompletionClient {
  /// A local planner for prompt construction. The supplied snapshot may already
  /// be frozen by a privacy preview, so only its configuration scope is checked.
  public func requestTokenBudget(
    for config: AIProviderConfig,
    model: String? = nil,
    modelBudget: AIModelBudgetSnapshot? = nil
  ) -> AIChatRequestTokenBudget {
    let resolvedModel = config.requestModel(resolving: model ?? config.normalizedModel)
    let limits = modelBudget.flatMap {
      $0.matchesConfiguration(config) ? $0.limits(for: resolvedModel) : nil
    }
    return AIChatRequestTokenBudget(model: resolvedModel, config: config, modelLimits: limits)
  }

  /// Reuses discovery evidence without refreshing it or accessing credentials.
  public func cachedModelBudgetSnapshot(
    for config: AIProviderConfig,
    apiKey: String?
  ) async -> AIModelBudgetSnapshot? {
    await modelDiscoveryService.cachedBudgetSnapshot(for: config, apiKey: apiKey)
  }
}
