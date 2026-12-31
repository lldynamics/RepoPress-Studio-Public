import Foundation

public enum RSSExternalSyncProtocol: String, CaseIterable, Codable, Identifiable, Sendable {
  case miniflux
  case googleReader

  public var id: String { rawValue }

  public var displayName: String {
    switch self {
    case .miniflux:
      return "Miniflux API v1"
    case .googleReader:
      return "FreshRSS / Google Reader API"
    }
  }

  public var localizedTitle: String { displayName }
}

public struct RSSExternalSyncConfiguration: Codable, Equatable, Sendable {
  public static let defaultsKey = "rss.externalSync.configuration.v1"

  public var isEnabled: Bool
  public var protocolKind: RSSExternalSyncProtocol
  public var serverURLString: String
  public var allowsLoopbackHTTP: Bool

  public init(
    isEnabled: Bool = false,
    protocolKind: RSSExternalSyncProtocol = .miniflux,
    serverURLString: String = "",
    allowsLoopbackHTTP: Bool = false
  ) {
    self.isEnabled = isEnabled
    self.protocolKind = protocolKind
    self.serverURLString = serverURLString
    self.allowsLoopbackHTTP = allowsLoopbackHTTP
  }

  public static func load(defaults: UserDefaults = .standard) -> Self {
    guard let data = defaults.data(forKey: defaultsKey) else { return Self() }
    do {
      return try JSONDecoder().decode(Self.self, from: data)
    } catch {
      return Self()
    }
  }

  public func save(defaults: UserDefaults = .standard) throws {
    let data = try JSONEncoder().encode(self)
    defaults.set(data, forKey: Self.defaultsKey)
  }
}
