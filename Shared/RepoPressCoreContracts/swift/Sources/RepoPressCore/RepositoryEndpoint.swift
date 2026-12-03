import Foundation

public enum RepositoryEndpointError: String, Error, Equatable, Sendable {
  case invalidURL = "repository_endpoint.invalid_url"
}

/// Provider-neutral repository API endpoint that preserves self-hosted base
/// paths such as `/api/v3` instead of silently falling back to a public host.
public struct RepositoryEndpoint: Hashable, Sendable {
  public let baseURL: URL

  public static let github = RepositoryEndpoint(
    baseURL: URL(string: "https://api.github.com")!
  )

  public init(baseURL: URL) {
    self.baseURL = baseURL
  }

  public static func validated(baseURL: String) throws -> RepositoryEndpoint {
    guard
      let url = URL(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines)),
      url.scheme?.lowercased() == "https",
      url.host != nil,
      url.user == nil,
      url.password == nil,
      url.query == nil,
      url.fragment == nil,
      let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
      Self.isValidPercentEncodedPath(components.percentEncodedPath),
      !Self.hasDotPathSegment(components.percentEncodedPath)
    else {
      throw RepositoryEndpointError.invalidURL
    }
    return RepositoryEndpoint(baseURL: url)
  }

  /// Builds a URL from an already percent-encoded path, preserving valid escapes.
  /// Malformed escapes and unencoded path characters throw `invalidURL`.
  public func url(path: String, queryItems: [URLQueryItem] = []) throws -> URL {
    guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
      throw RepositoryEndpointError.invalidURL
    }
    let slashSet = CharacterSet(charactersIn: "/")
    let basePath = components.percentEncodedPath.trimmingCharacters(in: slashSet)
    let requestPath = path.trimmingCharacters(in: slashSet)
    let encodedPath =
      "/"
      + [basePath, requestPath]
      .filter { !$0.isEmpty }
      .joined(separator: "/")
    guard Self.isValidPercentEncodedPath(encodedPath),
      !Self.hasDotPathSegment(encodedPath)
    else {
      throw RepositoryEndpointError.invalidURL
    }
    components.percentEncodedPath = encodedPath
    components.queryItems = queryItems.isEmpty ? nil : queryItems
    guard let url = components.url else {
      throw RepositoryEndpointError.invalidURL
    }
    return url
  }

  private static func isValidPercentEncodedPath(_ path: String) -> Bool {
    var bytes = path.utf8.makeIterator()
    while let byte = bytes.next() {
      switch byte {
      case 37:  // A percent escape must contain exactly two ASCII hex digits.
        guard let high = bytes.next(), let low = bytes.next(),
          isHexDigit(high), isHexDigit(low)
        else { return false }
      case 65...90, 97...122, 48...57,
        45, 46, 95, 126,  // Unreserved: - . _ ~
        33, 36, 38, 39, 40, 41, 42, 43, 44, 59, 61,  // Sub-delimiters: !$&'()*+,;=
        58, 64, 47:  // Path characters: : @ /
        continue
      default:
        return false
      }
    }
    return true
  }

  private static func hasDotPathSegment(_ path: String) -> Bool {
    var dotCount = 0
    var hasOtherBytes = false
    var bytes = path.utf8.makeIterator()
    while let byte = bytes.next() {
      if byte == 47 {
        if !hasOtherBytes && (dotCount == 1 || dotCount == 2) {
          return true
        }
        dotCount = 0
        hasOtherBytes = false
      } else if byte == 37 {
        guard let high = bytes.next(), let low = bytes.next(),
          let decoded = decodedHexByte(high: high, low: low)
        else {
          return true
        }
        if decoded == 47 {
          if !hasOtherBytes && (dotCount == 1 || dotCount == 2) {
            return true
          }
          dotCount = 0
          hasOtherBytes = false
        } else if decoded == 46 {
          dotCount += 1
        } else {
          hasOtherBytes = true
        }
      } else if byte == 46 {
        dotCount += 1
      } else {
        hasOtherBytes = true
      }
    }
    return !hasOtherBytes && (dotCount == 1 || dotCount == 2)
  }

  private static func decodedHexByte(high: UInt8, low: UInt8) -> UInt8? {
    guard let highNibble = hexNibble(high), let lowNibble = hexNibble(low) else {
      return nil
    }
    return (highNibble << 4) | lowNibble
  }

  private static func hexNibble(_ byte: UInt8) -> UInt8? {
    switch byte {
    case 48...57: byte - 48
    case 65...70: byte - 55
    case 97...102: byte - 87
    default: nil
    }
  }

  private static func isHexDigit(_ byte: UInt8) -> Bool {
    hexNibble(byte) != nil
  }
}

public enum RepositoryAuthentication: Sendable {
  case githubBearer(String)
  case gitLabPrivateToken(String)

  public func apply(to request: inout URLRequest) {
    switch self {
    case .githubBearer(let token):
      request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
      request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
      request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
    case .gitLabPrivateToken(let token):
      request.setValue(token, forHTTPHeaderField: "PRIVATE-TOKEN")
      request.setValue("application/json", forHTTPHeaderField: "Accept")
    }
    request.setValue("RepoPress", forHTTPHeaderField: "User-Agent")
  }
}
