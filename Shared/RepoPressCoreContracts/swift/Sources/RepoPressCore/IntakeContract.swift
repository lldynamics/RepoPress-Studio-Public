import Foundation

public enum IntakeContract {
  public static let appGroupIdentifier = "3H8UVVUCP3.com.jinfang.repopress.intake"
  public static let maximumFileBytes = 50 * 1024 * 1024
  public static let maximumImageBytes = 25 * 1024 * 1024
  public static let maximumTextBytes = 1024 * 1024
  public static let maximumURLBytes = 16_384

  public static func isWebURL(_ url: URL) -> Bool {
    url.scheme?.lowercased() == "https" && url.host?.isEmpty == false
      && url.user == nil && url.password == nil && url.absoluteString.utf8.count <= maximumURLBytes
  }

  public static func subscription(_ url: URL) -> URL? {
    guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
      parts.fragment == nil, url.absoluteString.utf8.count <= maximumURLBytes
    else { return nil }
    if parts.scheme?.lowercased() == "feed" {
      if parts.host == nil {
        // Use the original spelling to preserve signed queries and escaped path separators.
        guard let nested = URL(string: String(url.absoluteString.dropFirst(5))),
          nested.fragment == nil, isWebURL(nested)
        else { return nil }
        return nested
      }
      parts.scheme = "https"
    }
    guard let candidate = parts.url, candidate.host?.isEmpty == false,
      candidate.user == nil, candidate.password == nil,
      ["http", "https"].contains(candidate.scheme?.lowercased() ?? ""),
      candidate.absoluteString.utf8.count <= maximumURLBytes
    else { return nil }
    return candidate
  }
}

public struct SharedIntakeManifest: Codable, Sendable {
  public enum Kind: String, Codable, Sendable {
    case webURL
    case rssSubscription
    case file
    case note
  }

  public let version: Int
  public let kind: Kind
  public let url: String?
  public let title: String?
  public let text: String?
  public let fileName: String?
  public let storedFileName: String?
  public let tags: [String]?
  public let folderID: String?
  public let folderName: String?
  public let unfiled: Bool?
  public let annotation: String?
  public let createdAt: Date?

  public init(
    kind: Kind,
    url: String? = nil,
    title: String? = nil,
    text: String? = nil,
    fileName: String? = nil,
    storedFileName: String? = nil,
    tags: [String]? = nil,
    folderID: String? = nil,
    folderName: String? = nil,
    unfiled: Bool? = nil,
    annotation: String? = nil,
    createdAt: Date = Date()
  ) {
    self.version = 1
    self.kind = kind
    self.url = url
    self.title = title
    self.text = text
    self.fileName = fileName
    self.storedFileName = storedFileName
    self.tags = tags
    self.folderID = folderID
    self.folderName = folderName
    self.unfiled = unfiled
    self.annotation = annotation
    self.createdAt = createdAt
  }
}
