import CryptoKit
import Foundation
import PublishingCoreSupport
import PublishingKnowledgeCore
import SwiftUI

enum RSSPodcastPlaybackRate: Double, CaseIterable, Identifiable, Sendable {
  case threeQuarters = 0.75
  case normal = 1.0
  case onePointTwoFive = 1.25
  case onePointFive = 1.5
  case onePointSevenFive = 1.75
  case double = 2.0

  var id: Double { rawValue }

  var floatRate: Float { Float(rawValue) }

  var label: String {
    switch self {
    case .threeQuarters: "0.75x"
    case .normal: "1.0x"
    case .onePointTwoFive: "1.25x"
    case .onePointFive: "1.5x"
    case .onePointSevenFive: "1.75x"
    case .double: "2.0x"
    }
  }

  static func normalized(_ rawValue: Double) -> RSSPodcastPlaybackRate {
    guard rawValue.isFinite, rawValue > 0 else { return .normal }
    let clamped = min(max(rawValue, 0.75), 2.0)
    return allCases.min { abs($0.rawValue - clamped) < abs($1.rawValue - clamped) } ?? .normal
  }

  var nextRate: RSSPodcastPlaybackRate {
    let all = Self.allCases
    guard let index = all.firstIndex(of: self) else { return .normal }
    return all[(index + 1) % all.count]
  }
}

struct RSSPodcastEpisodeContext: Equatable, Sendable {
  var articleID: String?
  var articleTitle: String?
  var articleLink: URL?
  var feedTitle: String?

  init(
    articleID: String? = nil,
    articleTitle: String? = nil,
    articleLink: URL? = nil,
    feedTitle: String? = nil
  ) {
    self.articleID = articleID?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
    self.articleTitle = articleTitle?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
    self.articleLink = articleLink
    self.feedTitle = feedTitle?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
  }
}

enum RSSPodcastPlaybackProgressStore {
  private static let positionsKey = "rssPodcastPlaybackPositionsByURL"
  private static let orderKey = "rssPodcastPlaybackOrderByURL"
  private static let rateKey = "rssPodcastPlaybackRate"
  static let maximumEntryCount = 256
  static let minimumSavedSeconds: TimeInterval = 1.0
  static let nearCompletionThresholdSeconds: TimeInterval = 2.0

  static func defaultBackingStore() -> UserDefaults {
    if SharedInboxAccessPolicy.isEnabled {
      return .standard
    }
    return UserDefaults(suiteName: "RSSPodcastIsolated.\(UUID().uuidString)") ?? .standard
  }

  static func loadRate(defaults: UserDefaults) -> RSSPodcastPlaybackRate {
    let stored = defaults.double(forKey: rateKey)
    guard stored > 0 else { return .normal }
    return RSSPodcastPlaybackRate.normalized(stored)
  }

  static func saveRate(_ rate: RSSPodcastPlaybackRate, defaults: UserDefaults) {
    defaults.set(rate.rawValue, forKey: rateKey)
  }

  static func loadPositions(defaults: UserDefaults) -> [String: TimeInterval] {
    guard let data = defaults.data(forKey: positionsKey),
      let decoded = try? JSONDecoder().decode([String: TimeInterval].self, from: data)
    else {
      return [:]
    }
    let positions = decoded.reduce(into: [String: TimeInterval]()) { result, entry in
      guard !entry.key.isEmpty, entry.value.isFinite, entry.value >= minimumSavedSeconds else {
        return
      }
      let key = privateStorageKey(entry.key)
      if result[key] == nil || isPrivateStorageKey(entry.key) {
        result[key] = entry.value
      }
    }
    if decoded.keys.contains(where: { !isPrivateStorageKey($0) }) {
      let order = loadOrder(defaults: defaults).filter { positions[$0] != nil }
      persist(positions: positions, order: order, defaults: defaults)
    }
    return positions
  }

  static func loadOrder(defaults: UserDefaults) -> [String] {
    guard let data = defaults.data(forKey: orderKey),
      let decoded = try? JSONDecoder().decode([String].self, from: data)
    else {
      return []
    }
    var seen = Set<String>()
    return decoded.filter { !$0.isEmpty }.map(privateStorageKey).filter { seen.insert($0).inserted }
  }

  static func savedPosition(for url: URL, defaults: UserDefaults) -> TimeInterval? {
    let key = canonicalKey(for: url)
    guard let seconds = loadPositions(defaults: defaults)[key],
      seconds >= minimumSavedSeconds
    else {
      return nil
    }
    return seconds
  }

  static func recordPosition(
    _ seconds: TimeInterval,
    duration: TimeInterval,
    for url: URL,
    defaults: UserDefaults
  ) {
    guard seconds.isFinite else { return }
    if duration.isFinite, duration > 0,
      seconds >= max(0, duration - nearCompletionThresholdSeconds)
    {
      clearPosition(for: url, defaults: defaults)
      return
    }
    guard seconds >= minimumSavedSeconds else { return }

    let key = canonicalKey(for: url)
    var positions = loadPositions(defaults: defaults)
    var order = loadOrder(defaults: defaults).filter { $0 != key && positions[$0] != nil }
    positions[key] = seconds
    order.insert(key, at: 0)
    if order.count > maximumEntryCount {
      let evicted = order.suffix(from: maximumEntryCount)
      for item in evicted {
        positions.removeValue(forKey: item)
      }
      order = Array(order.prefix(maximumEntryCount))
    }
    persist(positions: positions, order: order, defaults: defaults)
  }

  static func clearPosition(for url: URL, defaults: UserDefaults) {
    let key = canonicalKey(for: url)
    var positions = loadPositions(defaults: defaults)
    guard positions.removeValue(forKey: key) != nil else { return }
    let order = loadOrder(defaults: defaults).filter { $0 != key && positions[$0] != nil }
    persist(positions: positions, order: order, defaults: defaults)
  }

  private static func canonicalKey(for url: URL) -> String {
    privateStorageKey(url.isFileURL ? url.standardizedFileURL.path : url.absoluteString)
  }

  private static func isPrivateStorageKey(_ key: String) -> Bool {
    key.hasPrefix("sha256:") && key.count == 71
      && key.dropFirst(7).allSatisfy { $0.isHexDigit }
  }

  private static func privateStorageKey(_ identity: String) -> String {
    if isPrivateStorageKey(identity) { return identity }
    return "sha256:"
      + SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
  }

  private static func persist(
    positions: [String: TimeInterval],
    order: [String],
    defaults: UserDefaults
  ) {
    guard let posData = try? JSONEncoder().encode(positions),
      let orderData = try? JSONEncoder().encode(order)
    else {
      return
    }
    defaults.set(posData, forKey: positionsKey)
    defaults.set(orderData, forKey: orderKey)
  }
}

enum RSSPodcastTimestampCitationFormatter {
  static func markdown(
    timestampSeconds: TimeInterval,
    enclosure: RSSArticleEnclosure?,
    context: RSSPodcastEpisodeContext,
    locale: Locale = .autoupdatingCurrent
  ) -> String {
    let timeText = RSSAudioEnclosurePlaybackController.formatTime(timestampSeconds)
    let rawTitle =
      context.articleTitle
      ?? enclosure?.title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
      ?? String(localized: "播客单集")
    let sanitizedTitle = escapeMarkdownLinkLabel(rawTitle)
    let webURL = preferredWebCitationURL(enclosure: enclosure, context: context)
    let feedSuffix: String
    if let feedTitle = context.feedTitle, !feedTitle.isEmpty {
      feedSuffix = "（\(feedTitle)）"
    } else {
      feedSuffix = ""
    }

    if let webURL {
      return "> 🎙️ **[\(timeText)]** — [\(sanitizedTitle)](\(webURL.absoluteString))\(feedSuffix)"
    }
    let omitted = [context.articleLink, enclosure?.url].compactMap { $0 }
      .contains { RSSCitationURLPrivacy.containsCredentials($0) }
    let notice = omitted ? "\n> " + RSSCitationURLPrivacy.omissionNotice(locale: locale) : ""
    return "> 🎙️ **[\(timeText)]** — \(rawTitle)\(feedSuffix)\(notice)"
  }

  private static func preferredWebCitationURL(
    enclosure: RSSArticleEnclosure?,
    context: RSSPodcastEpisodeContext
  ) -> URL? {
    if let link = context.articleLink, isPublicWebScheme(link) {
      return link
    }
    if let enclosureURL = enclosure?.url, isPublicWebScheme(enclosureURL) {
      return enclosureURL
    }
    return nil
  }

  private static func isPublicWebScheme(_ url: URL) -> Bool {
    RSSCitationURLPrivacy.safeCitationURL(url) != nil
  }

  private static func escapeMarkdownLinkLabel(_ text: String) -> String {
    text
      .replacingOccurrences(of: "[", with: "\\[")
      .replacingOccurrences(of: "]", with: "\\]")
      .replacingOccurrences(of: "\n", with: " ")
  }
}

private struct RSSPodcastPlaybackControllerKey: EnvironmentKey {
  static var defaultValue: RSSAudioEnclosurePlaybackController {
    MainActor.assumeIsolated {
      RSSAudioEnclosurePlaybackController.shared
    }
  }
}

extension EnvironmentValues {
  var rssPodcastPlaybackController: RSSAudioEnclosurePlaybackController {
    get { self[RSSPodcastPlaybackControllerKey.self] }
    set { self[RSSPodcastPlaybackControllerKey.self] = newValue }
  }
}

// Preserve ordinary query-based permalinks; never create a broken stripped-token link.
enum RSSCitationURLPrivacy {
  static func containsCredentials(_ url: URL) -> Bool {
    RSSSubscriptionURLPrivacy.containsUserInfo(url)
      || !RSSSubscriptionURLPrivacy.suspectedCredentialQueryParameterNames(in: url).isEmpty
  }

  static func safeCitationURL(_ url: URL) -> URL? {
    guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
      url.host != nil, !containsCredentials(url)
    else { return nil }
    return url
  }

  static func omissionNotice(locale: Locale) -> String {
    locale.language.languageCode?.identifier == "en"
      ? "Source link omitted because it may contain credentials."
      : "来源链接可能包含凭据，已省略。"
  }
}
