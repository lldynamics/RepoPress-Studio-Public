import Foundation

enum WorkbenchShortcutRequest: Equatable, Sendable {
  case newArticle
  case publishCurrentArticle
  case siteChecks
  case openArticle(UUID)
  case subscribeRSSFeed(URL)
  case openRSSArticle(articleID: String?, feedID: UUID?)
  case quickNote(text: String, title: String?, isPrivate: Bool)
  case search(query: String)
  case openNote(UUID)
  case saveWeb(url: URL, title: String?)
  case openSection(String)

  init?(url: URL) {
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
      let scheme = components.scheme?.lowercased()
    else { return nil }

    if scheme == "feed" {
      guard let feedURL = Self.validatedFeedSchemeURL(url, components: components) else {
        return nil
      }
      self = .subscribeRSSFeed(feedURL)
      return
    }

    guard scheme == "repopress", components.user == nil, components.password == nil,
      components.port == nil, components.fragment == nil,
      components.path.isEmpty || components.path == "/"
    else { return nil }
    let items = components.queryItems ?? []
    switch components.host {
    case "new-article" where items.isEmpty: self = .newArticle
    case "publish-current" where items.isEmpty: self = .publishCurrentArticle
    case "site-checks" where items.isEmpty: self = .siteChecks
    case "open-article" where items.count == 1 && items[0].name == "id":
      guard let value = items[0].value, let id = UUID(uuidString: value) else { return nil }
      self = .openArticle(id)
    case "subscribe" where items.count == 1 && items[0].name == "url":
      guard let value = items[0].value,
        let candidate = URL(string: value),
        let validated = Self.validatedFeedSubscriptionURL(candidate)
      else { return nil }
      self = .subscribeRSSFeed(validated)
    case "open-rss":
      guard let route = Self.parseOpenRSSParameters(items) else { return nil }
      self = .openRSSArticle(articleID: route.articleID, feedID: route.feedID)
    case "quick-note":
      guard let parsed = Self.parseQuickNoteParameters(items) else { return nil }
      self = .quickNote(text: parsed.text, title: parsed.title, isPrivate: parsed.isPrivate)
    case "search":
      guard items.count == 1, items[0].name == "q",
        let value = items[0].value?.trimmingCharacters(in: .whitespacesAndNewlines),
        !value.isEmpty, value.utf8.count <= 512
      else { return nil }
      self = .search(query: value)
    case "open-note" where items.count == 1 && items[0].name == "id":
      guard let value = items[0].value, let id = UUID(uuidString: value) else { return nil }
      self = .openNote(id)
    case "save-web":
      guard let parsed = Self.parseSaveWebParameters(items) else { return nil }
      self = .saveWeb(url: parsed.url, title: parsed.title)
    case "open-section":
      guard items.count == 1, items[0].name == "section",
        let rawSection = items[0].value?.trimmingCharacters(in: .whitespacesAndNewlines),
        Self.allowedSectionIdentifiers.contains(rawSection)
      else { return nil }
      self = .openSection(rawSection)
    default: return nil
    }
  }

  private static let allowedSectionIdentifiers: Set<String> = [
    "writing", "library", "rss", "sync", "images", "contentHealth", "content-health",
  ]

  static func validatedWebClipURL(_ url: URL) -> URL? {
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
      components.scheme?.lowercased() == "https",
      let host = components.host, !host.isEmpty,
      components.user == nil, components.password == nil,
      let normalized = components.url,
      normalized.absoluteString.lengthOfBytes(using: .utf8) <= 16_384
    else { return nil }
    return normalized
  }

  private static func parseQuickNoteParameters(
    _ items: [URLQueryItem]
  ) -> (text: String, title: String?, isPrivate: Bool)? {
    var text: String?
    var title: String?
    var isPrivate: Bool?
    for item in items {
      switch item.name {
      case "text", "body":
        guard text == nil, let value = item.value, value.utf8.count <= 65_536 else { return nil }
        text = value
      case "title":
        guard title == nil,
          let value = item.value?.trimmingCharacters(in: .whitespacesAndNewlines),
          value.count <= 300
        else { return nil }
        title = value.isEmpty ? nil : value
      case "private":
        guard isPrivate == nil, let raw = item.value?.lowercased() else { return nil }
        switch raw {
        case "true", "1": isPrivate = true
        case "false", "0": isPrivate = false
        default: return nil
        }
      default:
        return nil
      }
    }
    let resolvedText = text ?? ""
    guard !resolvedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || title != nil
    else { return nil }
    return (resolvedText, title, isPrivate ?? false)
  }

  private static func parseSaveWebParameters(
    _ items: [URLQueryItem]
  ) -> (url: URL, title: String?)? {
    var url: URL?
    var title: String?
    for item in items {
      switch item.name {
      case "url":
        guard url == nil,
          let value = item.value,
          let candidate = URL(string: value),
          let validated = validatedWebClipURL(candidate)
        else { return nil }
        url = validated
      case "title":
        guard title == nil,
          let value = item.value?.trimmingCharacters(in: .whitespacesAndNewlines),
          value.count <= 300
        else { return nil }
        title = value.isEmpty ? nil : value
      default:
        return nil
      }
    }
    guard let validatedURL = url else { return nil }
    return (validatedURL, title)
  }

  static func validatedFeedSubscriptionURL(_ url: URL) -> URL? {
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
      let scheme = components.scheme?.lowercased()
    else { return nil }
    if scheme == "feed" {
      return validatedFeedSchemeURL(url, components: components)
    }
    guard scheme == "http" || scheme == "https",
      let host = components.host, !host.isEmpty,
      components.user == nil, components.password == nil,
      let normalized = components.url,
      normalized.absoluteString.lengthOfBytes(using: .utf8) <= 16_384
    else { return nil }
    return normalized
  }

  private static func validatedFeedSchemeURL(_ url: URL, components: URLComponents) -> URL? {
    if components.host == nil,
      let nested = URL(string: components.path),
      let nestedScheme = nested.scheme?.lowercased(),
      nestedScheme == "http" || nestedScheme == "https"
    {
      return validatedFeedSubscriptionURL(nested)
    }
    guard components.user == nil, components.password == nil, components.fragment == nil,
      let host = components.host, !host.isEmpty
    else { return nil }
    var rewritten = components
    rewritten.scheme = "https"
    guard let candidate = rewritten.url else { return nil }
    return validatedFeedSubscriptionURL(candidate)
  }

  private static func parseOpenRSSParameters(
    _ items: [URLQueryItem]
  ) -> (articleID: String?, feedID: UUID?)? {
    var articleID: String?
    var feedID: UUID?
    for item in items {
      switch item.name {
      case "articleID":
        guard articleID == nil,
          let value = item.value?.trimmingCharacters(in: .whitespacesAndNewlines),
          !value.isEmpty
        else { return nil }
        articleID = value
      case "feedID":
        guard feedID == nil,
          let value = item.value,
          let parsed = UUID(uuidString: value)
        else { return nil }
        feedID = parsed
      default:
        return nil
      }
    }
    return (articleID, feedID)
  }
}

/// Cold-launch requests wait for a ready key window. Background windows never
/// consume a command intended for the window the person is using.
@MainActor
final class WorkbenchShortcutCoordinator {
  static let shared = WorkbenchShortcutCoordinator()
  private var pending: [WorkbenchShortcutRequest] = []
  private var handlers: [UUID: (WorkbenchShortcutRequest) -> Void] = [:]
  private var keyWindowID: UUID?
  private(set) var pendingCount = 0

  func enqueue(_ request: WorkbenchShortcutRequest) {
    guard pending.count < 16 else { return }
    pending.append(request)
    pendingCount = pending.count
    drain()
  }

  func register(
    windowID: UUID, isKeyWindow: Bool,
    handler: @escaping (WorkbenchShortcutRequest) -> Void
  ) {
    handlers[windowID] = handler
    if isKeyWindow { keyWindowID = windowID } else if keyWindowID == windowID { keyWindowID = nil }
    drain()
  }

  func unregister(windowID: UUID) {
    handlers.removeValue(forKey: windowID)
    if keyWindowID == windowID { keyWindowID = nil }
  }

  private func drain() {
    guard let keyWindowID, let handler = handlers[keyWindowID], !pending.isEmpty else { return }
    let requests = pending
    pending.removeAll()
    pendingCount = 0
    for request in requests { handler(request) }
  }
}
