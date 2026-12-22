import Foundation

extension ArticleDraft {
  public mutating func recordPendingSlugRedirectPath(_ path: String) {
    let normalized = Self.normalizedRedirectPath(path)
    guard normalized != "/", !pendingSlugRedirectPaths.contains(normalized) else { return }
    pendingSlugRedirectPaths.append(normalized)
  }

  public mutating func clearPendingSlugRedirectPaths() {
    pendingSlugRedirectPaths = []
  }

  private static func normalizedRedirectPath(_ value: String) -> String {
    var path = value.trimmedForPublishing
    path = String(path.split(separator: "#", maxSplits: 1).first ?? "")
    path = String(path.split(separator: "?", maxSplits: 1).first ?? "")
    guard !path.isEmpty,
      !path.contains("://"),
      !path.hasPrefix("//"),
      !path.contains("\\")
    else { return "/" }
    let components = path.split(separator: "/").map(String.init)
    guard !components.contains("..") else { return "/" }
    return "/" + components.joined(separator: "/") + "/"
  }
}
