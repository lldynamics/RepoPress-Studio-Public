import Foundation
import PublishingCoreSupport

public struct RSSArticleEnclosure: Codable, Hashable, Identifiable, Sendable {
  public enum Kind: String, Codable, CaseIterable, Hashable, Sendable {
    case audio
    case video
    case other
  }

  public var id: String
  public var url: URL
  public var mimeType: String?
  public var byteLength: Int?
  public var durationSeconds: TimeInterval?
  public var title: String?
  public var kind: Kind

  public init(
    id: String? = nil,
    url: URL,
    mimeType: String? = nil,
    byteLength: Int? = nil,
    durationSeconds: TimeInterval? = nil,
    title: String? = nil,
    kind: Kind? = nil
  ) {
    self.id = id ?? url.absoluteString
    self.url = url
    self.mimeType = mimeType?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
    self.byteLength = byteLength.flatMap { $0 > 0 ? $0 : nil }
    self.durationSeconds = durationSeconds.flatMap { $0 > 0 ? $0 : nil }
    self.title = title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
    self.kind = kind ?? Self.inferredKind(mimeType: self.mimeType, url: url)
  }

  public static func inferredKind(mimeType: String?, url: URL) -> Kind {
    let normalizedType =
      mimeType?
      .split(separator: ";", maxSplits: 1)
      .first?
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased() ?? ""
    if normalizedType.hasPrefix("audio/") { return .audio }
    if normalizedType.hasPrefix("video/") { return .video }
    let ext = url.pathExtension.lowercased()
    if ["mp3", "m4a", "aac", "ogg", "opus", "wav", "flac", "aiff"].contains(ext) {
      return .audio
    }
    if ["mp4", "m4v", "mov", "webm", "mkv", "m3u8"].contains(ext) {
      return .video
    }
    return .other
  }
}

public enum RSSSmartViewKind: String, Codable, CaseIterable, Hashable, Sendable {
  case todayPicks
  case annotated
  case audioPodcasts
  case custom
}

public struct RSSSmartView: Codable, Hashable, Identifiable, Sendable {
  public static let todayPicksID = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 1))
  public static let annotatedID = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 2))
  public static let audioPodcastsID = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 3))

  public static var builtInViews: [RSSSmartView] {
    [
      RSSSmartView(
        id: todayPicksID,
        name: CoreL10n.text("今日精选"),
        iconName: "sparkles",
        kind: .todayPicks,
        unreadOnly: false,
        starredOnly: false,
        hasHighlights: false,
        hasAudioEnclosure: false,
        publishedWithinDays: 1,
        folder: nil,
        tags: [],
        query: "",
        isBuiltIn: true,
        sortOrder: 0
      ),
      RSSSmartView(
        id: annotatedID,
        name: CoreL10n.text("含高亮批注"),
        iconName: "highlighter",
        kind: .annotated,
        unreadOnly: false,
        starredOnly: false,
        hasHighlights: true,
        hasAudioEnclosure: false,
        publishedWithinDays: nil,
        folder: nil,
        tags: [],
        query: "",
        isBuiltIn: true,
        sortOrder: 1
      ),
      RSSSmartView(
        id: audioPodcastsID,
        name: CoreL10n.text("音频播客"),
        iconName: "headphones",
        kind: .audioPodcasts,
        unreadOnly: false,
        starredOnly: false,
        hasHighlights: false,
        hasAudioEnclosure: true,
        publishedWithinDays: nil,
        folder: nil,
        tags: [],
        query: "",
        isBuiltIn: true,
        sortOrder: 2
      ),
    ]
  }

  public let id: UUID
  public var name: String
  public var iconName: String
  public var kind: RSSSmartViewKind
  public var unreadOnly: Bool
  public var starredOnly: Bool
  public var hasHighlights: Bool
  public var hasAudioEnclosure: Bool
  public var publishedWithinDays: Int?
  public var folder: String?
  public var tags: [String]
  public var query: String
  public var isBuiltIn: Bool
  public var sortOrder: Int

  public init(
    id: UUID = UUID(),
    name: String,
    iconName: String = "tray.full",
    kind: RSSSmartViewKind = .custom,
    unreadOnly: Bool = false,
    starredOnly: Bool = false,
    hasHighlights: Bool = false,
    hasAudioEnclosure: Bool = false,
    publishedWithinDays: Int? = nil,
    folder: String? = nil,
    tags: [String] = [],
    query: String = "",
    isBuiltIn: Bool = false,
    sortOrder: Int = 100
  ) {
    self.id = id
    let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
    self.name = trimmedName.isEmpty ? CoreL10n.text("智能视图") : trimmedName
    self.iconName =
      iconName.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? "tray.full"
    self.kind = kind
    self.unreadOnly = unreadOnly
    self.starredOnly = starredOnly
    self.hasHighlights = hasHighlights
    self.hasAudioEnclosure = hasAudioEnclosure
    self.publishedWithinDays = publishedWithinDays.flatMap { $0 > 0 ? $0 : nil }
    self.folder = folder?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
    self.tags = RSSArticle.normalizedTags(tags)
    self.query = query.trimmingCharacters(in: .whitespacesAndNewlines)
    self.isBuiltIn = isBuiltIn
    self.sortOrder = sortOrder
  }
}

public struct RSSAutomationRule: Codable, Hashable, Identifiable, Sendable {
  public enum MatchField: String, Codable, CaseIterable, Hashable, Sendable {
    case title
    case body
    case author
    case tag
    case feedTitle
  }

  public enum MatchMode: String, Codable, CaseIterable, Hashable, Sendable {
    case contains
    case notContains
    case regex
    case equals
  }

  public enum ActionKind: String, Codable, CaseIterable, Hashable, Sendable {
    case markRead
    case star
    case addTag
    case notify
  }

  public let id: UUID
  public var name: String
  public var isEnabled: Bool
  public var targetFeedIDs: [UUID]
  public var matchField: MatchField
  public var matchMode: MatchMode
  public var pattern: String
  public var actionKind: ActionKind
  public var actionTag: String?
  public var createdAt: Date
  public var updatedAt: Date

  public init(
    id: UUID = UUID(),
    name: String,
    isEnabled: Bool = true,
    targetFeedIDs: [UUID] = [],
    matchField: MatchField = .title,
    matchMode: MatchMode = .contains,
    pattern: String,
    actionKind: ActionKind = .star,
    actionTag: String? = nil,
    createdAt: Date = Date(),
    updatedAt: Date = Date()
  ) {
    self.id = id
    let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
    self.name = trimmedName.isEmpty ? CoreL10n.text("自动化规则") : trimmedName
    self.isEnabled = isEnabled
    self.targetFeedIDs = targetFeedIDs
    self.matchField = matchField
    self.matchMode = matchMode
    self.pattern = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
    self.actionKind = actionKind
    self.actionTag = actionTag?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
    self.createdAt = createdAt
    self.updatedAt = updatedAt
  }
}

public struct RSSArticleAISummary: Codable, Hashable, Sendable {
  public let articleID: String
  public var bullets: [String]
  public var thesis: String
  public var suggestedTags: [String]
  public var model: String
  public var providerName: String
  public var updatedAt: Date
  public var contentHash: String

  public init(
    articleID: String,
    bullets: [String],
    thesis: String,
    suggestedTags: [String],
    model: String,
    providerName: String,
    updatedAt: Date = Date(),
    contentHash: String
  ) {
    self.articleID = articleID
    self.bullets =
      bullets
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
    self.thesis = thesis.trimmingCharacters(in: .whitespacesAndNewlines)
    self.suggestedTags = RSSArticle.normalizedTags(suggestedTags)
    self.model = model
    self.providerName = providerName
    self.updatedAt = updatedAt
    self.contentHash = contentHash
  }
}
