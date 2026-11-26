import Foundation
import PublishingCoreSupport

struct MarkdownPastedURLSanitizer {
  struct Result: Equatable {
    let value: String
    let scheme: String?
    let removedTrackingParameterCount: Int
  }

  private static let trackingQueryNames: Set<String> = [
    "dclid",
    "fbclid",
    "gclid",
    "igshid",
    "mc_cid",
    "mc_eid",
    "msclkid",
    "vero_conv",
    "vero_id",
    "_hsenc",
    "_hsmi",
  ]

  static func webURL(from value: String) -> String? {
    guard let result = sanitize(value),
      ["http", "https"].contains(result.scheme)
    else {
      return nil
    }
    return result.value
  }

  static func sanitize(
    _ value: String,
    baseURL: URL? = nil
  ) -> Result? {
    let candidate =
      value
      .replacingOccurrences(of: "&amp;", with: "&")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !candidate.isEmpty,
      !candidate.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
    else {
      return nil
    }

    if candidate.hasPrefix("#") {
      return Result(
        value: candidate,
        scheme: nil,
        removedTrackingParameterCount: 0
      )
    }

    let resolvedURL: URL?
    if let directURL = URL(string: candidate), directURL.scheme != nil {
      resolvedURL = directURL
    } else if let baseURL {
      resolvedURL = URL(string: candidate, relativeTo: baseURL)?.absoluteURL
    } else {
      resolvedURL = nil
    }

    guard let resolvedURL else {
      guard
        !candidate.unicodeScalars.contains(where: {
          CharacterSet.whitespacesAndNewlines.contains($0)
        }),
        !candidate.lowercased().hasPrefix("javascript:")
      else {
        return nil
      }
      return Result(
        value: candidate,
        scheme: nil,
        removedTrackingParameterCount: 0
      )
    }

    let scheme = resolvedURL.scheme?.lowercased()
    guard let scheme, ["http", "https", "mailto"].contains(scheme) else {
      return nil
    }
    guard scheme != "http" && scheme != "https" || resolvedURL.host?.nilIfEmpty != nil else {
      return nil
    }

    guard var components = URLComponents(url: resolvedURL, resolvingAgainstBaseURL: true) else {
      return nil
    }
    let originalQueryItems = components.queryItems ?? []
    let filteredQueryItems = originalQueryItems.filter { item in
      let name = item.name.lowercased()
      return !name.hasPrefix("utm_") && !trackingQueryNames.contains(name)
    }
    components.queryItems = filteredQueryItems.isEmpty ? nil : filteredQueryItems
    guard let sanitizedURL = components.url else { return nil }
    return Result(
      value: sanitizedURL.absoluteString,
      scheme: scheme,
      removedTrackingParameterCount: originalQueryItems.count - filteredQueryItems.count
    )
  }

  static func markdownDestination(_ value: String) -> String {
    if value.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) })
      || value.contains("(")
      || value.contains(")")
    {
      return "<\(value.replacingOccurrences(of: ">", with: "%3E"))>"
    }
    return value
  }
}
