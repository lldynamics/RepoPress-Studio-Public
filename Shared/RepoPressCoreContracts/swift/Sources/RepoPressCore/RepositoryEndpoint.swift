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
      url.fragment == nil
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
    guard Self.isValidPercentEncodedPath(encodedPath) else {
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

  private static func isHexDigit(_ byte: UInt8) -> Bool {
    switch byte {
    case 48...57, 65...70, 97...102: true
    default: false
    }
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
