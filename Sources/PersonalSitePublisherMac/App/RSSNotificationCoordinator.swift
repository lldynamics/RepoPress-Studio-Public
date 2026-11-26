import Foundation
import PublishingKnowledgeCore
import UserNotifications

@MainActor
final class RSSNotificationCoordinator {
  static let shared = RSSNotificationCoordinator()
  nonisolated static let sharedIdentifierPrefix = "rss-important-"
  static let identifierPrefix = sharedIdentifierPrefix

  struct DeliveryPayload: Equatable, Sendable {
    let identifier: String
    let title: String
    let body: String
    let userInfo: [String: String]
  }

  typealias AuthorizationStatusProvider = @Sendable () async -> UNAuthorizationStatus
  typealias RequestAdder = @Sendable (DeliveryPayload) async throws -> Void

  private let authorizationStatusProvider: AuthorizationStatusProvider
  private let requestAdder: RequestAdder

  init(
    authorizationStatusProvider: @escaping AuthorizationStatusProvider =
      RSSNotificationCoordinator.defaultAuthorizationStatus,
    requestAdder: @escaping RequestAdder = RSSNotificationCoordinator.defaultAddRequest
  ) {
    self.authorizationStatusProvider = authorizationStatusProvider
    self.requestAdder = requestAdder
  }

  private static var systemCenter: UNUserNotificationCenter? {
    canUseSystemNotificationCenter ? UNUserNotificationCenter.current() : nil
  }

  @Sendable
  static func defaultAuthorizationStatus() async -> UNAuthorizationStatus {
    if let center = systemCenter { return await center.notificationSettings().authorizationStatus }
    return .notDetermined
  }

  @Sendable
  static func defaultAddRequest(_ payload: DeliveryPayload) async throws {
    if let center = systemCenter { try await center.add(makeNotificationRequest(from: payload)) }
  }

  static func makePayload(for event: RSSImportantArticleNotificationEvent) -> DeliveryPayload {
    let title: String
    switch event.reason {
    case .vipFeed:
      title = String(format: String(localized: "VIP 订阅更新 · %@"), event.feedTitle)
    case .automationRule:
      title = String(format: String(localized: "RSS 规则提醒 · %@"), event.feedTitle)
    }
    return DeliveryPayload(
      identifier: "\(identifierPrefix)\(event.id)",
      title: title,
      body: event.articleTitle,
      userInfo: [
        "rssArticleID": event.articleID,
        "rssFeedID": event.feedID.uuidString,
      ]
    )
  }

  nonisolated static func shortcutRequest(
    from userInfo: [AnyHashable: Any]
  ) -> WorkbenchShortcutRequest? {
    guard let articleID = userInfo["rssArticleID"] as? String else { return nil }
    let trimmedID = articleID.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedID.isEmpty else { return nil }
    let feedID = (userInfo["rssFeedID"] as? String).flatMap(UUID.init(uuidString:))
    return .openRSSArticle(articleID: trimmedID, feedID: feedID)
  }

  static func makeNotificationRequest(from payload: DeliveryPayload) -> UNNotificationRequest {
    let content = UNMutableNotificationContent()
    content.title = payload.title
    content.body = payload.body
    content.sound = .default
    content.userInfo = payload.userInfo
    return UNNotificationRequest(identifier: payload.identifier, content: content, trigger: nil)
  }

  @discardableResult
  func deliver(_ events: [RSSImportantArticleNotificationEvent]) async -> Int {
    guard !events.isEmpty else { return 0 }
    let status = await authorizationStatusProvider()
    guard status == .authorized || status == .provisional else { return 0 }

    var sentCount = 0
    for event in events {
      let payload = Self.makePayload(for: event)
      do {
        try await requestAdder(payload)
        sentCount += 1
      } catch {
        continue
      }
    }
    return sentCount
  }

  static var canUseSystemNotificationCenter: Bool {
    canUseSystemNotificationCenter(
      bundleExtension: Bundle.main.bundleURL.pathExtension,
      isTestProcess: NSClassFromString("XCTestCase") != nil
    )
  }

  static func canUseSystemNotificationCenter(
    bundleExtension: String,
    isTestProcess: Bool
  ) -> Bool {
    !isTestProcess && bundleExtension == "app"
  }
}
