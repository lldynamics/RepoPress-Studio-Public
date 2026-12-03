import Foundation
import PublishingCoreSupport

public enum AIWritingStylePreset: String, Codable, CaseIterable, Identifiable, Sendable {
  case wechatArticle
  case techTutorial
  case newsBriefing
  case socialPost
  case technicalNote
  case personalEssay
  case custom

  public var id: String { rawValue }

  /// Maps profiles saved before the public preset was generalized to the
  /// equivalent technical-note preset. Encoding always writes the public ID.
  public init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    let rawValue = try container.decode(String.self)
    if rawValue == "jinfangZola" {
      self = .technicalNote
      return
    }
    guard let preset = Self(rawValue: rawValue) else {
      throw DecodingError.dataCorruptedError(
        in: container,
        debugDescription: "Unknown AI writing style preset: \(rawValue)"
      )
    }
    self = preset
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(rawValue)
  }

  public var displayName: String {
    switch self {
    case .wechatArticle:
      return CoreL10n.text("微信公众号")
    case .techTutorial:
      return CoreL10n.text("技术实战")
    case .newsBriefing:
      return CoreL10n.text("快讯简报")
    case .socialPost:
      return CoreL10n.text("社交问答")
    case .technicalNote:
      return CoreL10n.text("技术笔记")
    case .personalEssay:
      return CoreL10n.text("个人随笔")
    case .custom:
      return CoreL10n.text("自定义")
    }
  }

  fileprivate var defaultTone: String {
    switch self {
    case .wechatArticle:
      return "生动、亲切、通透，善用故事化引入与结构化小标题，语言通俗且有说服力。"
    case .techTutorial:
      return "严谨、准确、逻辑清晰，重视原理剖析、分步实操与避坑指南。"
    case .newsBriefing:
      return "极简、客观、高度精炼，突出时效性，直奔主题，避免主观抒情。"
    case .socialPost:
      return "随和真诚、观点鲜明、互动感强，善用金句提炼与生活化比喻。"
    case .technicalNote:
      return "准确、结构清晰，优先说明背景、做法、限制和结论。"
    case .personalEssay:
      return "自然、真诚，有个人观察，但不写成宣传文案。"
    case .custom:
      return ""
    }
  }

  fileprivate var defaultAudience: String {
    switch self {
    case .wechatArticle:
      return "中文自媒体受众、关注效率、个人成长、实用技巧与深度思考的读者。"
    case .techTutorial:
      return "软件工程师、开发者、技术架构师与计算机相关专业学习者。"
    case .newsBriefing:
      return "希望在短时间内掌握核心动态、行业趋势与新闻要点的忙碌读者。"
    case .socialPost:
      return "社交媒体活跃探索者、技术与生活社区讨论者。"
    case .technicalNote:
      return "需要复现步骤、判断取舍或理解实现细节的技术读者。"
    case .personalEssay:
      return "熟悉作者长期主题、希望快速了解观点和背景的个人网站读者。"
    case .custom:
      return ""
    }
  }

  fileprivate var defaultSummaryGuidance: String {
    switch self {
    case .wechatArticle:
      return "生成 60 到 100 字引人入胜的导读摘要，抛出核心痛点或悬念，吸引读者阅读全文。"
    case .techTutorial:
      return "生成 80 到 140 字结构化摘要，概述技术背景、核心方案选型与最终落地收益。"
    case .newsBriefing:
      return "生成 50 字以内的 TL;DR 一句话核心要点，快速概括最重要事实。"
    case .socialPost:
      return "生成 40 到 80 字金句式摘要，提炼出最具启发性或共鸣的核心观点。"
    case .technicalNote:
      return "生成 60 到 120 字中文摘要，突出技术对象、关键步骤和适用边界。"
    case .personalEssay:
      return "生成 60 到 140 字中文摘要，保留个人视角，避免空泛鸡汤。"
    case .custom:
      return ""
    }
  }

  fileprivate var defaultTagGuidance: String {
    switch self {
    case .wechatArticle:
      return "优先提取热点关键词、受众兴趣和内容分类标签，3 到 5 个。"
    case .techTutorial:
      return "提取核心语言、框架、算法或架构工具名，保持专业规范。"
    case .newsBriefing:
      return "提取事件主体、涉及机构/产品和所属行业标签。"
    case .socialPost:
      return "提取话题标签、讨论主题与生活哲学。"
    case .technicalNote:
      return "优先使用技术栈、问题域和具体工具名，避免重复 title 里的长词组。"
    case .personalEssay:
      return "优先使用主题、场景和长期栏目标签，数量少而稳定。"
    case .custom:
      return ""
    }
  }

  fileprivate var defaultSEOGuidance: String {
    switch self {
    case .wechatArticle:
      return "检查标题是否具有吸引力、头图与朋友圈分享卡片是否工整、文章首尾互动引导是否完整。"
    case .techTutorial:
      return "检查代码块是否有完整语法高亮、步骤标题是否包含技术关键词、报错与排错方案是否易于检索。"
    case .newsBriefing:
      return "确保首段包含 5W1H 核心事实，方便社交媒体与 RSS 阅读器抓取首要资讯。"
    case .socialPost:
      return "突出核心金句，提升社交网络传播与引用率。"
    case .technicalNote:
      return "重点检查标题是否包含技术对象、摘要是否可搜索、代码块和图片说明是否完整。"
    case .personalEssay:
      return "重点检查分享卡片是否清楚、摘要是否有具体主题、标签是否和站点长期分类一致。"
    case .custom:
      return ""
    }
  }
}

public struct AIWritingStyleConfig: Codable, Hashable, Sendable {
  public static let maximumTerminologyCount = 24
  public static let maximumTerminologyCharacterCount = 80
  public static let maximumExemplarCount = 4
  public static let maximumRuleCharacterCount = 1_000

  public var preset: AIWritingStylePreset
  public var tone: String
  public var audience: String
  public var summaryGuidance: String
  public var tagGuidance: String
  public var seoGuidance: String
  /// Site-owned words and product names that AI should use consistently.
  /// Kept with the writing profile rather than an AI connection so terminology
  /// cannot leak to another site that shares the same provider configuration.
  public var preferredTerminology: [String]
  /// Expressions that should not appear in generated copy for this site.
  public var avoidedExpressions: [String]
  /// Article identities only. Article text is rebuilt locally at request time
  /// and is never persisted into the style profile.
  public var exemplarArticleIDs: [UUID]

  public init(
    preset: AIWritingStylePreset = .technicalNote,
    tone: String? = nil,
    audience: String? = nil,
    summaryGuidance: String? = nil,
    tagGuidance: String? = nil,
    seoGuidance: String? = nil,
    preferredTerminology: [String] = [],
    avoidedExpressions: [String] = [],
    exemplarArticleIDs: [UUID] = []
  ) {
    self.preset = preset
    self.tone = tone ?? preset.defaultTone
    self.audience = audience ?? preset.defaultAudience
    self.summaryGuidance = summaryGuidance ?? preset.defaultSummaryGuidance
    self.tagGuidance = tagGuidance ?? preset.defaultTagGuidance
    self.seoGuidance = seoGuidance ?? preset.defaultSEOGuidance
    self.preferredTerminology = Self.normalizedTerminology(preferredTerminology)
    self.avoidedExpressions = Self.normalizedTerminology(avoidedExpressions)
    self.exemplarArticleIDs = Array(
      Self.unique(exemplarArticleIDs).prefix(Self.maximumExemplarCount)
    )
  }

  public static let `default` = AIWritingStyleConfig()

  public mutating func applyPreset(_ preset: AIWritingStylePreset) {
    self.preset = preset
    guard preset != .custom else {
      return
    }

    tone = preset.defaultTone
    audience = preset.defaultAudience
    summaryGuidance = preset.defaultSummaryGuidance
    tagGuidance = preset.defaultTagGuidance
    seoGuidance = preset.defaultSEOGuidance
  }

  public mutating func normalizeWhitespace() {
    tone = normalized(tone)
    audience = normalized(audience)
    summaryGuidance = normalized(summaryGuidance)
    tagGuidance = normalized(tagGuidance)
    seoGuidance = normalized(seoGuidance)
    preferredTerminology = Self.normalizedTerminology(preferredTerminology)
    avoidedExpressions = Self.normalizedTerminology(avoidedExpressions)
    exemplarArticleIDs = Array(Self.unique(exemplarArticleIDs).prefix(Self.maximumExemplarCount))
  }

  public var promptInstructions: String {
    [
      ("语气", bounded(tone)),
      ("目标读者", bounded(audience)),
      ("摘要规则", bounded(summaryGuidance)),
      ("标签规则", bounded(tagGuidance)),
      ("SEO 检查重点", bounded(seoGuidance)),
      ("优先使用术语", Self.normalizedTerminology(preferredTerminology).joined(separator: "、")),
      ("避免表达", Self.normalizedTerminology(avoidedExpressions).joined(separator: "、")),
    ]
    .filter { !$0.1.isEmpty }
    .map { "- \($0.0)：\($0.1)" }
    .joined(separator: "\n")
  }

  private func normalized(_ value: String) -> String {
    value.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private func bounded(_ value: String) -> String {
    String(normalized(value).prefix(Self.maximumRuleCharacterCount))
  }

  private static func normalizedTerminology(_ values: [String]) -> [String] {
    var result: [String] = []
    var seen = Set<String>()
    for rawValue in values {
      let value = String(
        rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
          .prefix(maximumTerminologyCharacterCount)
      )
      guard !value.isEmpty, seen.insert(value).inserted else { continue }
      result.append(value)
      if result.count == maximumTerminologyCount { break }
    }
    return result
  }

  private static func unique<T: Hashable>(_ values: [T]) -> [T] {
    var seen = Set<T>()
    return values.filter { seen.insert($0).inserted }
  }

  private enum CodingKeys: String, CodingKey {
    case preset
    case tone
    case audience
    case summaryGuidance
    case tagGuidance
    case seoGuidance
    case preferredTerminology
    case avoidedExpressions
    case exemplarArticleIDs
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let preset =
      try container.decodeIfPresent(AIWritingStylePreset.self, forKey: .preset)
      ?? .technicalNote
    self.init(
      preset: preset,
      tone: try container.decodeIfPresent(String.self, forKey: .tone),
      audience: try container.decodeIfPresent(String.self, forKey: .audience),
      summaryGuidance: try container.decodeIfPresent(String.self, forKey: .summaryGuidance),
      tagGuidance: try container.decodeIfPresent(String.self, forKey: .tagGuidance),
      seoGuidance: try container.decodeIfPresent(String.self, forKey: .seoGuidance),
      preferredTerminology: try container.decodeIfPresent(
        [String].self, forKey: .preferredTerminology) ?? [],
      avoidedExpressions: try container.decodeIfPresent(
        [String].self, forKey: .avoidedExpressions) ?? [],
      exemplarArticleIDs: try container.decodeIfPresent(
        [UUID].self, forKey: .exemplarArticleIDs) ?? []
    )
  }
}
