import Foundation
import PublishingCoreSupport

public struct AIConnectionTestReport: Equatable, Sendable {
  public var providerName: String
  public var model: String
  /// The configured model that was tested; the response may name a resolved alias.
  public var requestedModel: String
  public var endpoint: URL
  public var responsePreview: String
  public var capabilityProbeReport: AIProviderCapabilityProbeReport?

  public init(
    providerName: String,
    model: String,
    endpoint: URL,
    responsePreview: String,
    capabilityProbeReport: AIProviderCapabilityProbeReport? = nil,
    requestedModel: String? = nil
  ) {
    self.providerName = providerName
    self.model = model
    self.requestedModel = requestedModel ?? model
    self.endpoint = endpoint
    self.responsePreview = responsePreview
    self.capabilityProbeReport = capabilityProbeReport
  }

  public var headline: String {
    CoreL10n.format("%@ 连接正常", providerName)
  }

  public var detailText: String {
    CoreL10n.format("模型：%@\n接口地址：%@\n响应：%@", model, endpoint.absoluteString, responsePreview)
  }

  public var hasCapabilityEvidence: Bool {
    capabilityProbeReport?.results.isEmpty == false
  }
}

public enum AISettingsConnectionStatusLevel: Equatable, Sendable {
  case success
  case warning
  case info
}

public struct AISettingsConnectionPresentation: Equatable, Sendable {
  public var title: String
  public var message: String
  public var footnote: String
  public var systemImage: String
  public var level: AISettingsConnectionStatusLevel

  public init(
    title: String,
    message: String,
    footnote: String,
    systemImage: String,
    level: AISettingsConnectionStatusLevel
  ) {
    self.title = title
    self.message = message
    self.footnote = footnote
    self.systemImage = systemImage
    self.level = level
  }
}

public enum AISettingsConnectionPresentationService {
  public static func presentation(
    config: AIProviderConfig,
    tokenAvailability: KeychainTokenAvailability,
    report: AIConnectionTestReport?
  ) -> AISettingsConnectionPresentation {
    if config.isRetiredAccountConnection {
      return AISettingsConnectionPresentation(
        title: config.preset.displayName,
        message: AIChatCompletionClientError.retiredAccountConnection.localizedDescription,
        footnote: CoreL10n.text("原有配置已保留。请选择 API 或本地模型连接。"),
        systemImage: "exclamationmark.triangle",
        level: .warning
      )
    }
    if config.normalizedBaseURL.isEmpty {
      return AISettingsConnectionPresentation(
        title: CoreL10n.text("AI 服务尚未配置"),
        message: CoreL10n.text("API Base URL 尚未配置。"),
        footnote: CoreL10n.text("请先填写 API Base URL 和模型，再保存凭据并测试连接。"),
        systemImage: "gearshape",
        level: .warning
      )
    }

    if let report {
      return AISettingsConnectionPresentation(
        title: report.headline,
        message: report.detailText,
        footnote: CoreL10n.text("连接测试已返回响应，当前服务、模型和接口地址可用于 AI 功能。"),
        systemImage: "checkmark.circle",
        level: .success
      )
    }

    if config.requiresAPIKey,
      let accessFailureMessage = tokenAvailability.accessFailureMessage
    {
      return AISettingsConnectionPresentation(
        title: CoreL10n.text("AI 凭据读取失败"),
        message: accessFailureMessage,
        footnote: providerHelpText(config),
        systemImage: "exclamationmark.triangle",
        level: .warning
      )
    }

    if config.requiresAPIKey && !tokenAvailability.hasToken {
      return AISettingsConnectionPresentation(
        title: CoreL10n.text("AI API Key 未就绪"),
        message: CoreL10n.text("请先保存当前连接的 AI API Key，再测试连接。"),
        footnote: providerHelpText(config),
        systemImage: "key",
        level: .warning
      )
    }

    return AISettingsConnectionPresentation(
      title: CoreL10n.text("AI 连接尚未测试"),
      message: CoreL10n.text("建议保存配置后测试一次连接，确认接口地址、模型和 API Key 都可用。"),
      footnote: providerHelpText(config),
      systemImage: "network",
      level: .info
    )
  }

  private static func providerHelpText(_ config: AIProviderConfig) -> String {
    switch config.preset {
    case .codexAppServer:
      return CoreL10n.text(
        "原有配置已保留。请选择 API 或本地模型连接。"
      )
    case .deepSeek:
      return CoreL10n.text(
        "DeepSeek 默认接口地址：https://api.deepseek.com；快速/标准档使用 deepseek-v4-flash，高质量档使用 deepseek-v4-pro。"
      )
    case .local where config.isLocalEndpoint && config.requiresAPIKey:
      return CoreL10n.text("测试连接会使用保存的 API Key 请求本机开放AI兼容接口的 /chat/completions。")
    case .local where config.isLocalEndpoint:
      return CoreL10n.text("本地模型默认不需要 API Key，测试连接会请求本机开放AI兼容接口的 /chat/completions。")
    default:
      return CoreL10n.text("测试连接会向开放AI兼容接口的 /chat/completions 发送一次最小请求。")
    }
  }
}

public enum AIConnectionTestError: LocalizedError, Equatable {
  case missingBaseURL
  case invalidBaseURL(String)
  case missingModel
  case missingAPIKey

  public var errorDescription: String? {
    switch self {
    case .missingBaseURL:
      return CoreL10n.text("API Base URL 尚未配置。")
    case .invalidBaseURL(let value):
      return CoreL10n.format("AI 接口地址无效：%@", value)
    case .missingModel:
      return CoreL10n.text("请先填写 AI 模型名称。")
    case .missingAPIKey:
      return CoreL10n.text("请先保存 AI API Key，或关闭“需要 API Key”。")
    }
  }
}

public struct AIConnectionTestService: Sendable {
  private let client: AIChatCompletionClient
  private let capabilityProbeService: AIProviderCapabilityProbeService

  public init(
    client: AIChatCompletionClient = AIChatCompletionClient(),
    capabilityProbeService: AIProviderCapabilityProbeService? = nil
  ) {
    self.client = client
    self.capabilityProbeService =
      capabilityProbeService
      ?? AIProviderCapabilityProbeService(client: client)
  }

  public func testConnection(
    config: AIProviderConfig,
    apiKey: String?
  ) async throws -> AIConnectionTestReport {
    try await testConnection(
      config: config,
      apiKey: apiKey,
      probeCapabilities: [],
      forceRefresh: false
    )
  }

  package func testChatConnection(
    config: AIProviderConfig,
    apiKey: String?,
    model: String,
    authorizeTransmission: @escaping @Sendable () async throws -> Void
  ) async throws -> AIConnectionTestReport {
    try await AIConnectionTestService(
      client: client.authorizingNonStreamingRequests(authorizeTransmission),
      capabilityProbeService: capabilityProbeService
    ).testConnection(config: config, apiKey: apiKey, model: model, probeCapabilities: [])
  }

  public func testConnection(
    config: AIProviderConfig,
    apiKey: String?,
    model: String? = nil,
    probeCapabilities: Set<AIProviderCapabilityProbeKind>,
    forceRefresh: Bool = false
  ) async throws -> AIConnectionTestReport {
    guard !config.isRetiredAccountConnection else {
      throw AIChatCompletionClientError.retiredAccountConnection
    }
    guard !config.normalizedBaseURL.isEmpty else {
      throw AIConnectionTestError.missingBaseURL
    }

    let model = config.resolvedOpenAISelection(
      model?.trimmedForPublishing ?? config.normalizedModel)
    guard !model.isEmpty else {
      throw AIConnectionTestError.missingModel
    }

    let normalizedAPIKey = apiKey?.nilIfEmpty
    if config.requiresAPIKey && normalizedAPIKey == nil {
      throw AIConnectionTestError.missingAPIKey
    }

    guard let endpoint = config.chatCompletionsURL else {
      throw AIConnectionTestError.invalidBaseURL(config.normalizedBaseURL)
    }

    let probeReasoningEffort = AIKnownOpenAIChatCompatibility.connectionProbeReasoningEffort(
      config: config, model: model)
    let result = try await client.complete(
      request: AIChatCompletionRequest(
        model: model,
        messages: [
          AIChatMessage(role: "user", content: "Reply only OK.")
        ],
        temperature: probeReasoningEffort == nil ? 0 : nil,
        maximumOutputTokens: 8,
        reasoningEffort: probeReasoningEffort
      ),
      config: config,
      apiKey: normalizedAPIKey,
      purpose: .connectionTest
    )
    guard let responseText = result.content.trimmedForPublishing.nilIfEmpty else {
      throw AIChatCompletionClientError.emptyContent
    }

    let capabilityProbeReport: AIProviderCapabilityProbeReport?
    if probeCapabilities.isEmpty {
      capabilityProbeReport = nil
    } else {
      var testedConfig = config
      testedConfig.model = model
      capabilityProbeReport = try await capabilityProbeService.probe(
        config: testedConfig,
        apiKey: normalizedAPIKey,
        capabilities: probeCapabilities,
        forceRefresh: forceRefresh,
        existingChatProof: probeCapabilities.contains(.chat)
          ? AIProviderCapabilityChatProbeProof(
            key: AIProviderCapabilityCacheKey(config: testedConfig),
            result: result
          )
          : nil
      )
    }

    return AIConnectionTestReport(
      providerName: config.preset.displayName,
      model: result.rawModel?.nilIfEmpty ?? model,
      endpoint: endpoint,
      responsePreview: String(responseText.prefix(80)),
      capabilityProbeReport: capabilityProbeReport,
      requestedModel: model
    )
  }
}

/// A bounded, actionable connection-test failure. Provider bodies and arbitrary
/// localizedDescription values are deliberately not displayed: they can echo
/// credentials, request URLs or other private material.
public struct AIConnectionFailurePresentation: Equatable, Sendable {
  public let category: String
  public let httpStatus: Int?
  public let summary: String

  public var message: String {
    let status = httpStatus.map { "HTTP \($0) · " } ?? ""
    return CoreL10n.format("AI 连接测试失败（%@%@）：%@", status, category, summary)
  }

  private init(category: String, httpStatus: Int? = nil, summary: String) {
    self.category = category
    self.httpStatus = httpStatus
    self.summary = summary
  }

  public init(error: any Error) {
    if let failure = error as? AIChatCompletionClientError {
      switch failure {
      case .partialContentFailure(let underlying), .acceptedResponseFailure(let underlying):
        self.init(error: underlying)
      case .httpStatus(let status, let body, _):
        self = Self.http(status: status, body: body)
      case .networkFailure, .firstByteTimedOut, .resourceTimedOut:
        self.init(
          category: CoreL10n.text("网络"),
          summary: CoreL10n.text("连接中断或超时。请检查网络、代理及服务地址；本提示不包含请求地址或密钥。"))
      case .invalidBaseURL, .invalidProxyURL, .insecureCredentialURL:
        self.init(
          category: CoreL10n.text("地址配置"),
          summary: CoreL10n.text("请检查 API 基础地址和代理；携带密钥的远程服务必须使用 HTTPS。"))
      case .emptyContent:
        self.init(
          category: CoreL10n.text("空文本响应"),
          summary: CoreL10n.text("服务未返回可用文本，尚未完成生成验证；这不等同于认证失败。推理模型可能耗尽本次生成预算，请核对模型要求后再决定是否调整预算。"))
      case .outputLimitReachedBeforeContent:
        self.init(
          category: CoreL10n.text("请求未完成"),
          summary: failure.localizedDescription
        )
      case .invalidResponse:
        self.init(
          category: CoreL10n.text("响应格式"),
          summary: CoreL10n.text("服务未返回可用的文本响应。请核对模型是否支持当前文本接口。"))
      default:
        self.init(
          category: CoreL10n.text("请求未完成"),
          summary: CoreL10n.text("请求或授权状态已变化，或模型不支持当前请求。请核对连接配置后再决定是否重新测试。"))
      }
    } else if let failure = error as? AIConnectionTestError {
      switch failure {
      case .missingModel:
        self.init(
          category: CoreL10n.text("模型未选择"),
          summary: CoreL10n.text("请先选择或填写模型；留空不会自动使用预设模型。"))
      case .missingAPIKey:
        self.init(
          category: CoreL10n.text("凭据未就绪"),
          summary: CoreL10n.text("请在当前连接保存 API Key，再发送测试请求。"))
      case .missingBaseURL, .invalidBaseURL:
        self.init(
          category: CoreL10n.text("地址配置"),
          summary: CoreL10n.text("请填写有效的 API 基础地址，不要附加聊天接口的完整路径。"))
      }
    } else if (error as NSError).domain == NSURLErrorDomain {
      self.init(
        category: CoreL10n.text("网络"),
        summary: CoreL10n.text("网络连接失败。请检查网络、代理和服务地址。"))
    } else if error is CancellationError {
      self.init(
        category: CoreL10n.text("已取消"),
        summary: CoreL10n.text("本次测试已取消，未将它记为连接成功。"))
    } else {
      self.init(
        category: CoreL10n.text("未识别错误"),
        summary: CoreL10n.text("未取得可安全显示的详细原因。请核对地址、模型、凭据保存状态和网络；不要重复提交密钥。"))
    }
  }

  private static func http(status: Int, body: String) -> Self {
    let category: String
    let summary: String
    switch status {
    case 401:
      category = CoreL10n.text("身份验证")
      summary = CoreL10n.text("请检查 Key 是否有效、是否保存在当前连接，以及是否属于该服务。")
    case 403:
      category = CoreL10n.text("访问权限")
      summary = CoreL10n.text("请检查账户、项目和模型权限，以及服务的地区限制。")
    case 404:
      category = CoreL10n.text("模型或路径")
      summary = CoreL10n.text("请检查模型 ID 和 API 基础地址；模型也可能对该项目不可用。")
    case 429:
      let quota = AIProviderHTTPErrorIdentifiers(body: body).isQuotaFailure
      category = quota ? CoreL10n.text("余额或配额") : CoreL10n.text("请求限流")
      summary =
        quota
        ? CoreL10n.text("服务明确返回余额或配额不足。请到对应账户、项目检查额度与用量。")
        : CoreL10n.text("请求受到速率限制；不能据此判断余额不足。请检查并发及服务限流要求。")
    case 400, 405, 422:
      category = CoreL10n.text("模型或请求参数")
      let details = AIProviderHTTPErrorIdentifiers(body: body).parameterDetails
      let base = CoreL10n.text("当前模型可能不支持此接口或参数。请核对模型的文本接口要求。")
      summary =
        details.isEmpty
        ? base : base + " " + CoreL10n.format("已知错误标识：%@", details.joined(separator: " / "))
    case 500...599:
      category = CoreL10n.text("服务异常")
      summary = CoreL10n.text("服务端暂时异常，请查看服务状态后再决定是否重新测试。")
    default:
      category = CoreL10n.text("HTTP 请求失败")
      summary = CoreL10n.text("服务拒绝了请求。请核对地址、模型与账户权限。")
    }
    return Self(category: category, httpStatus: status, summary: summary)
  }
}
