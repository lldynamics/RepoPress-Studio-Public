import Foundation
import PublishingAICore
import PublishingCoreSupport

public enum AIUsageOperationKind: String, Codable, Hashable, CaseIterable, Sendable {
  case chat
  case batchMaintenance
  case metadataSuggestion
  case rssSummary
  case translation
  case writingStyle
  case other
}

public struct AIUsageRecord: Identifiable, Codable, Equatable, Hashable, Sendable {
  public var id: UUID
  public var timestamp: Date
  public var modelID: String
  public var operationKind: AIUsageOperationKind
  public var promptTokens: Int
  public var completionTokens: Int
  public var totalTokens: Int
  public var estimatedCostUSD: Double?

  public init(
    id: UUID = UUID(),
    timestamp: Date = Date(),
    modelID: String,
    operationKind: AIUsageOperationKind,
    promptTokens: Int,
    completionTokens: Int,
    totalTokens: Int? = nil,
    estimatedCostUSD: Double? = nil
  ) {
    self.id = id
    self.timestamp = timestamp
    self.modelID = modelID
    self.operationKind = operationKind
    self.promptTokens = max(0, promptTokens)
    self.completionTokens = max(0, completionTokens)
    self.totalTokens = max(0, totalTokens ?? (max(0, promptTokens) + max(0, completionTokens)))
    self.estimatedCostUSD = estimatedCostUSD
  }
}

public struct AIUsageBucketSummary: Equatable, Sendable {
  public var requestCount: Int
  public var promptTokens: Int
  public var completionTokens: Int
  public var totalTokens: Int
  public var estimatedCostUSD: Double

  public static let empty = AIUsageBucketSummary(
    requestCount: 0, promptTokens: 0, completionTokens: 0, totalTokens: 0, estimatedCostUSD: 0)

  public init(
    requestCount: Int,
    promptTokens: Int,
    completionTokens: Int,
    totalTokens: Int,
    estimatedCostUSD: Double
  ) {
    self.requestCount = requestCount
    self.promptTokens = promptTokens
    self.completionTokens = completionTokens
    self.totalTokens = totalTokens
    self.estimatedCostUSD = estimatedCostUSD
  }
}

public struct AIUsageModelBreakdown: Identifiable, Equatable, Sendable {
  public var id: String { modelID }
  public var modelID: String
  public var requestCount: Int
  public var totalTokens: Int
  public var estimatedCostUSD: Double

  public init(modelID: String, requestCount: Int, totalTokens: Int, estimatedCostUSD: Double) {
    self.modelID = modelID
    self.requestCount = requestCount
    self.totalTokens = totalTokens
    self.estimatedCostUSD = estimatedCostUSD
  }
}

public struct AIUsageDashboardSummary: Equatable, Sendable {
  public var today: AIUsageBucketSummary
  public var last30Days: AIUsageBucketSummary
  public var allTime: AIUsageBucketSummary
  public var byModel: [AIUsageModelBreakdown]

  public init(
    today: AIUsageBucketSummary,
    last30Days: AIUsageBucketSummary,
    allTime: AIUsageBucketSummary,
    byModel: [AIUsageModelBreakdown]
  ) {
    self.today = today
    self.last30Days = last30Days
    self.allTime = allTime
    self.byModel = byModel
  }
}

public struct AIBatchMaintenanceCostEstimate: Equatable, Sendable {
  public var articleCount: Int
  public var estimatedInputTokens: Int
  public var estimatedOutputTokensLow: Int
  public var estimatedOutputTokensHigh: Int
  public var estimatedCostUSDLow: Double?
  public var estimatedCostUSDHigh: Double?
  public var hasPricingMetadata: Bool
  public var truncatedArticleCount: Int

  public init(
    articleCount: Int,
    estimatedInputTokens: Int,
    estimatedOutputTokensLow: Int,
    estimatedOutputTokensHigh: Int,
    estimatedCostUSDLow: Double?,
    estimatedCostUSDHigh: Double?,
    hasPricingMetadata: Bool,
    truncatedArticleCount: Int
  ) {
    self.articleCount = articleCount
    self.estimatedInputTokens = estimatedInputTokens
    self.estimatedOutputTokensLow = estimatedOutputTokensLow
    self.estimatedOutputTokensHigh = estimatedOutputTokensHigh
    self.estimatedCostUSDLow = estimatedCostUSDLow
    self.estimatedCostUSDHigh = estimatedCostUSDHigh
    self.hasPricingMetadata = hasPricingMetadata
    self.truncatedArticleCount = truncatedArticleCount
  }

  public var estimatedTotalTokensLow: Int { estimatedInputTokens + estimatedOutputTokensLow }
  public var estimatedTotalTokensHigh: Int { estimatedInputTokens + estimatedOutputTokensHigh }
}

/// Local-only token & cost ledger aggregating persisted AI conversations and
/// additional non-chat AI operations (batch maintenance, metadata, translation).
public struct AIUsageLedgerService: Sendable {
  public static let maximumPersistedRecords = 5_000
  public static let maximumLedgerFileBytes = 8 * 1_024 * 1_024

  public init() {}

  public static func ledgerFileURL(forWorkbenchFileURL workbenchFileURL: URL) -> URL {
    let dir = workbenchFileURL.deletingLastPathComponent()
    let stem = workbenchFileURL.deletingPathExtension().lastPathComponent
    return dir.appendingPathComponent("\(stem).ai-usage-ledger.json", isDirectory: false)
  }

  public func loadRecords(from fileURL: URL) -> [AIUsageRecord] {
    guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
    do {
      let data = try BoundedFileReader.data(
        at: fileURL,
        maximumByteCount: Self.maximumLedgerFileBytes
      )
      let decoder = JSONDecoder()
      decoder.dateDecodingStrategy = .iso8601
      return try decoder.decode([AIUsageRecord].self, from: data)
    } catch {
      return []
    }
  }

  public func appendRecord(_ record: AIUsageRecord, to fileURL: URL) throws {
    var existing = loadRecords(from: fileURL)
    existing.append(record)
    if existing.count > Self.maximumPersistedRecords {
      existing = Array(existing.suffix(Self.maximumPersistedRecords))
    }
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.sortedKeys]
    let data = try encoder.encode(existing)
    try FileManager.default.createDirectory(
      at: fileURL.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    try data.write(to: fileURL, options: [.atomic])
  }

  public func clearRecords(at fileURL: URL) throws {
    guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
    try FileManager.default.removeItem(at: fileURL)
  }

  public func summarize(
    conversations: [AIConversation],
    additionalRecords: [AIUsageRecord] = [],
    pricingByModelID: [String: AIModelDescriptor] = [:],
    connections: [AIConnectionProfile] = [],
    now: Date = Date(),
    calendar: Calendar = Calendar(identifier: .gregorian)
  ) -> AIUsageDashboardSummary {
    var combined = additionalRecords
    for conversation in conversations {
      let config = connections.first { $0.id == conversation.connectionProfileID }?.config
      for message in conversation.messages {
        guard message.role == .assistant, let usage = message.tokenUsage else { continue }
        let prompt = max(0, usage.promptTokens ?? 0)
        let completion = max(0, usage.completionTokens ?? 0)
        let total = max(0, usage.totalTokens ?? (prompt + completion))
        guard prompt > 0 || completion > 0 || total > 0 else { continue }
        let modelID =
          message.model?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
          ?? conversation.selectedModel.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
          ?? "unknown"
        let cost = Self.estimatedCostUSD(
          modelID: modelID,
          promptTokens: prompt,
          completionTokens: completion,
          descriptor: pricingByModelID[modelID], config: config
        )
        combined.append(
          AIUsageRecord(
            id: message.id,
            timestamp: message.createdAt,
            modelID: modelID,
            operationKind: .chat,
            promptTokens: prompt,
            completionTokens: completion,
            totalTokens: total,
            estimatedCostUSD: cost
          )
        )
      }
    }

    let startOfToday = calendar.startOfDay(for: now)
    let thirtyDaysAgo = calendar.date(byAdding: .day, value: -30, to: now) ?? startOfToday

    var today = AIUsageBucketSummary.empty
    var last30 = AIUsageBucketSummary.empty
    var allTime = AIUsageBucketSummary.empty
    var modelTotals: [String: (count: Int, tokens: Int, cost: Double)] = [:]

    for record in combined {
      let cost =
        record.estimatedCostUSD
        ?? Self.estimatedCostUSD(
          modelID: record.modelID,
          promptTokens: record.promptTokens,
          completionTokens: record.completionTokens,
          descriptor: pricingByModelID[record.modelID]
        )
        ?? 0
      accumulate(record, cost: cost, into: &allTime)
      if record.timestamp >= thirtyDaysAgo {
        accumulate(record, cost: cost, into: &last30)
      }
      if record.timestamp >= startOfToday {
        accumulate(record, cost: cost, into: &today)
      }
      var bucket = modelTotals[record.modelID] ?? (0, 0, 0)
      bucket.count += 1
      bucket.tokens += record.totalTokens
      bucket.cost += cost
      modelTotals[record.modelID] = bucket
    }

    let byModel = modelTotals.map { modelID, value in
      AIUsageModelBreakdown(
        modelID: modelID,
        requestCount: value.count,
        totalTokens: value.tokens,
        estimatedCostUSD: value.cost
      )
    }.sorted {
      if $0.totalTokens != $1.totalTokens { return $0.totalTokens > $1.totalTokens }
      return $0.modelID.localizedCaseInsensitiveCompare($1.modelID) == .orderedAscending
    }

    return AIUsageDashboardSummary(
      today: today,
      last30Days: last30,
      allTime: allTime,
      byModel: byModel
    )
  }

  public static func estimatedCostUSD(
    modelID: String,
    promptTokens: Int,
    completionTokens: Int,
    descriptor: AIModelDescriptor? = nil,
    config: AIProviderConfig? = nil
  ) -> Double? {
    if let estimate = config?.lunaTextCostUSD(
      modelID: modelID, input: promptTokens, output: completionTokens, descriptor: descriptor)
    {
      return estimate
    }
    if let inputPrice = descriptor?.inputPricePerMillionUSD,
      let outputPrice = descriptor?.outputPricePerMillionUSD,
      inputPrice >= 0, outputPrice >= 0
    {
      return (Double(promptTokens) * inputPrice + Double(completionTokens) * outputPrice)
        / 1_000_000.0
    }
    guard let fallback = fallbackPricingPerMillionUSD(for: modelID) else { return nil }
    return (Double(promptTokens) * fallback.input + Double(completionTokens) * fallback.output)
      / 1_000_000.0
  }

  private static func fallbackPricingPerMillionUSD(
    for modelID: String
  ) -> (input: Double, output: Double)? {
    let lower = modelID.lowercased()
    if lower.contains("apple-foundation") || lower.contains("ollama") || lower.contains("local") {
      return (0, 0)
    }
    if lower.contains("gpt-4o-mini") { return (0.15, 0.60) }
    if lower.contains("gpt-4o") { return (2.50, 10.00) }
    if lower.contains("gpt-4.1-mini") { return (0.40, 1.60) }
    if lower.contains("gpt-4.1-nano") { return (0.10, 0.40) }
    if lower.contains("gpt-4.1") { return (2.00, 8.00) }
    if lower.contains("claude-3-5-haiku") || lower.contains("claude-haiku") { return (0.80, 4.00) }
    if lower.contains("claude") && lower.contains("sonnet") { return (3.00, 15.00) }
    if lower.contains("claude") && lower.contains("opus") { return (15.00, 75.00) }
    if lower.contains("gemini") && lower.contains("flash") { return (0.15, 0.60) }
    if lower.contains("gemini") && lower.contains("pro") { return (1.25, 10.00) }
    if lower.contains("deepseek-chat") { return (0.27, 1.10) }
    if lower.contains("deepseek-reasoner") { return (0.55, 2.19) }
    return nil
  }

  private func accumulate(
    _ record: AIUsageRecord,
    cost: Double,
    into bucket: inout AIUsageBucketSummary
  ) {
    bucket.requestCount += 1
    bucket.promptTokens += record.promptTokens
    bucket.completionTokens += record.completionTokens
    bucket.totalTokens += record.totalTokens
    bucket.estimatedCostUSD += cost
  }
}

/// Estimates input/output token volume and USD range before running an
/// `AIBatchMaintenanceQueue` so users can verify cost upfront.
public struct AIBatchMaintenanceCostEstimator: Sendable {
  private static let tokenizer = LocalBPETokenizer(encoding: .o200kBase)

  public init() {}

  public func estimate(
    drafts: [ArticleDraft],
    operation: AIBatchMaintenanceOperation,
    profile: SiteProfile,
    modelID: String,
    descriptor: AIModelDescriptor? = nil,
    config: AIProviderConfig? = nil,
    relatedDraftCount: Int = 0,
    maximumBodyCharacters: Int = AIBatchMaintenanceService.maximumBodyCharacters
  ) -> AIBatchMaintenanceCostEstimate {
    guard !drafts.isEmpty else {
      return AIBatchMaintenanceCostEstimate(
        articleCount: 0,
        estimatedInputTokens: 0,
        estimatedOutputTokensLow: 0,
        estimatedOutputTokensHigh: 0,
        estimatedCostUSDLow: nil,
        estimatedCostUSDHigh: nil,
        hasPricingMetadata: false,
        truncatedArticleCount: 0
      )
    }

    let bodyLimit = max(1, maximumBodyCharacters)
    let styleOverhead = Self.tokenizer.tokenCount(profile.aiWritingStylePromptInstructions) + 260
    let relatedIndexOverhead =
      operation == .internalLinksReview ? min(relatedDraftCount, 40) * 28 : 0

    var totalInputTokens = 0
    var truncatedCount = 0
    let perArticleOutput = Self.outputRange(for: operation)
    var lunaCost: (low: Double, high: Double)?
    for draft in drafts {
      if draft.bodyMarkdown.count > bodyLimit {
        truncatedCount += 1
      }
      let boundedBody = String(draft.bodyMarkdown.prefix(bodyLimit))
      let articleText =
        String(draft.title.prefix(300)) + "\n"
        + String(draft.summary.prefix(500)) + "\n"
        + draft.tags.prefix(30).joined(separator: ",") + "\n"
        + boundedBody
      let input = styleOverhead + relatedIndexOverhead + Self.tokenizer.tokenCount(articleText)
      totalInputTokens += input
      // The long-context threshold applies to a single request, never the aggregate batch.
      if let low = config?.lunaTextCostUSD(
        modelID: modelID, input: input, output: perArticleOutput.low, descriptor: descriptor),
        let high = config?.lunaTextCostUSD(
          modelID: modelID, input: input, output: perArticleOutput.high, descriptor: descriptor)
      {
        lunaCost = ((lunaCost?.low ?? 0) + low, (lunaCost?.high ?? 0) + high)
      }
    }

    let outputLow = perArticleOutput.low * drafts.count
    let outputHigh = perArticleOutput.high * drafts.count
    func aggregateCost(output: Int) -> Double? {
      AIUsageLedgerService.estimatedCostUSD(
        modelID: modelID, promptTokens: totalInputTokens, completionTokens: output,
        descriptor: descriptor)
    }
    let costLow = lunaCost?.low ?? aggregateCost(output: outputLow)
    let costHigh = lunaCost?.high ?? aggregateCost(output: outputHigh)

    return AIBatchMaintenanceCostEstimate(
      articleCount: drafts.count,
      estimatedInputTokens: totalInputTokens,
      estimatedOutputTokensLow: outputLow,
      estimatedOutputTokensHigh: outputHigh,
      estimatedCostUSDLow: costLow,
      estimatedCostUSDHigh: costHigh,
      hasPricingMetadata: costLow != nil && costHigh != nil,
      truncatedArticleCount: truncatedCount
    )
  }

  private static func outputRange(for operation: AIBatchMaintenanceOperation) -> (
    low: Int, high: Int
  ) {
    switch operation {
    case .summary: return (140, 320)
    case .tags: return (40, 110)
    case .metadata: return (180, 420)
    case .terminologyReview: return (300, 900)
    case .internalLinksReview: return (350, 1_000)
    }
  }
}

extension WorkbenchStore {
  public var aiUsageLedgerFileURL: URL {
    AIUsageLedgerService.ledgerFileURL(forWorkbenchFileURL: persistenceStore.persistence.fileURL)
  }
}

extension WorkbenchAIStore {
  func recordNonChatUsage(
    modelID: String,
    config: AIProviderConfig? = nil,
    operationKind: AIUsageOperationKind,
    tokenUsage: AIChatTokenUsage?,
    fallbackPromptMessages: [AIChatMessage]? = nil,
    fallbackPromptText: String? = nil,
    fallbackCompletionText: String? = nil
  ) {
    let trimmedModel =
      modelID.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? "unknown"
    let tokenizer = LocalBPETokenizer(encoding: .o200kBase)
    let promptTokens: Int
    let completionTokens: Int
    let totalTokens: Int
    if let tokenUsage,
      (tokenUsage.promptTokens ?? 0) > 0 || (tokenUsage.completionTokens ?? 0) > 0
        || (tokenUsage.totalTokens ?? 0) > 0
    {
      promptTokens = max(0, tokenUsage.promptTokens ?? 0)
      completionTokens = max(0, tokenUsage.completionTokens ?? 0)
      totalTokens = max(promptTokens + completionTokens, tokenUsage.totalTokens ?? 0)
    } else {
      let resolvedPrompt =
        fallbackPromptText
        ?? fallbackPromptMessages.map(Self.flattenedText(from:))
      promptTokens = resolvedPrompt.map { tokenizer.tokenCount($0) } ?? 0
      completionTokens = fallbackCompletionText.map { tokenizer.tokenCount($0) } ?? 0
      totalTokens = promptTokens + completionTokens
    }
    guard totalTokens > 0 else { return }
    let cost = AIUsageLedgerService.estimatedCostUSD(
      modelID: trimmedModel,
      promptTokens: promptTokens,
      completionTokens: completionTokens, config: config
    )
    let record = AIUsageRecord(
      modelID: trimmedModel,
      operationKind: operationKind,
      promptTokens: promptTokens,
      completionTokens: completionTokens,
      totalTokens: totalTokens,
      estimatedCostUSD: cost
    )
    guard let ledgerFileURL = store.aiUsageLedgerFileURL else { return }
    do {
      try AIUsageLedgerService().appendRecord(record, to: ledgerFileURL)
    } catch {
      // Ledger persistence is auxiliary telemetry and must never fail an AI action.
    }
  }

  private static func flattenedText(from messages: [AIChatMessage]) -> String {
    messages.compactMap { message -> String? in
      guard let content = message.content else { return nil }
      switch content {
      case .text(let text):
        return text
      case .parts(let parts):
        return parts.compactMap(\.text).joined(separator: "\n")
      }
    }.joined(separator: "\n")
  }
}
