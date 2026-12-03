import Foundation

protocol RSSExternalSyncPolicyAwareTransport: RSSExternalSyncTransport {
  func data(for request: URLRequest, allowsLoopback: Bool) async throws -> (Data, URLResponse)
}

extension RSSExternalSyncService {
  static func isLoopbackHost(_ rawHost: String) -> Bool {
    let normalized =
      rawHost
      .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
      .trimmingCharacters(in: CharacterSet(charactersIn: "."))
      .lowercased()
    return normalized == "localhost"
      || normalized == "127.0.0.1"
      || normalized == "::1"
      || normalized == "0:0:0:0:0:0:0:1"
  }

  static func isLoopbackURL(_ url: URL) -> Bool {
    guard let host = URLComponents(url: url, resolvingAgainstBaseURL: false)?.host else {
      return false
    }
    return isLoopbackHost(host)
  }

  static func validatedSyncURL(_ url: URL, allowsLoopbackHTTP: Bool) -> URL? {
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
      let scheme = components.scheme?.lowercased(),
      let host = components.host, !host.isEmpty,
      components.user == nil, components.password == nil
    else { return nil }

    let loopback = isLoopbackHost(host)
    guard scheme == "https" || (scheme == "http" && allowsLoopbackHTTP && loopback) else {
      return nil
    }
    do {
      return try RSSNetworkURLPolicy.syntacticallyValidatedURL(
        url,
        allowsPrivateNetworkAccess: allowsLoopbackHTTP && loopback
      )
    } catch {
      return nil
    }
  }
}
