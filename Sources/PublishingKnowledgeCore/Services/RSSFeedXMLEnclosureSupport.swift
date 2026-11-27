import Foundation
import PublishingCoreSupport

package enum RSSAudioEnclosureURLPolicy {
  package typealias AddressResolver = @Sendable (String) throws -> [KnowledgeResolvedAddress]

  package static func isSyntacticallyAllowedPlaybackURL(
    _ url: URL,
    allowsPrivateNetworkAccess: Bool = false,
    allowedLocalDirectoryURL: URL? = nil,
    enforcesManagedLocalDirectory: Bool = false
  ) -> Bool {
    syntacticallyValidatedPlaybackURL(
      url,
      allowsPrivateNetworkAccess: allowsPrivateNetworkAccess,
      allowedLocalDirectoryURL: allowedLocalDirectoryURL,
      enforcesManagedLocalDirectory: enforcesManagedLocalDirectory
    ) != nil
  }

  package static func syntacticallyValidatedPlaybackURL(
    _ url: URL,
    allowsPrivateNetworkAccess: Bool = false,
    allowedLocalDirectoryURL: URL? = nil,
    enforcesManagedLocalDirectory: Bool = false
  ) -> URL? {
    guard let scheme = url.scheme?.lowercased() else { return nil }
    if scheme == "file" {
      return validatedLocalFileURL(
        url,
        allowedLocalDirectoryURL: allowedLocalDirectoryURL,
        enforcesManagedLocalDirectory: enforcesManagedLocalDirectory
      )
    }
    guard scheme == "http" || scheme == "https" else { return nil }
    do {
      return try RSSNetworkURLPolicy.syntacticallyValidatedURL(
        url,
        allowsPrivateNetworkAccess: allowsPrivateNetworkAccess
      )
    } catch {
      return nil
    }
  }

  package static func validatedPlaybackURL(
    _ url: URL,
    allowsPrivateNetworkAccess: Bool = false,
    allowedLocalDirectoryURL: URL? = nil,
    enforcesManagedLocalDirectory: Bool = false,
    resolver: AddressResolver? = nil
  ) throws -> URL {
    guard let scheme = url.scheme?.lowercased() else {
      throw RSSReaderError.unsupportedFeedURL
    }
    if scheme == "file" {
      guard
        let localURL = validatedLocalFileURL(
          url,
          allowedLocalDirectoryURL: allowedLocalDirectoryURL,
          enforcesManagedLocalDirectory: enforcesManagedLocalDirectory
        )
      else {
        throw RSSReaderError.unsupportedFeedURL
      }
      return localURL
    }
    return try RSSNetworkURLPolicy.validatedURL(
      url,
      allowsPrivateNetworkAccess: allowsPrivateNetworkAccess,
      resolver: resolver ?? RSSNetworkURLPolicy.defaultResolver
    )
  }

  private static func validatedLocalFileURL(
    _ url: URL,
    allowedLocalDirectoryURL: URL?,
    enforcesManagedLocalDirectory: Bool
  ) -> URL? {
    guard url.isFileURL else { return nil }
    if let host = url.host, !host.isEmpty, host.lowercased() != "localhost" {
      return nil
    }
    let resolvedFile = url.resolvingSymlinksInPath().standardizedFileURL
    guard enforcesManagedLocalDirectory || allowedLocalDirectoryURL != nil else {
      return resolvedFile
    }
    guard let allowedLocalDirectoryURL, allowedLocalDirectoryURL.isFileURL else {
      return nil
    }
    let resolvedDirectory =
      allowedLocalDirectoryURL.resolvingSymlinksInPath().standardizedFileURL
    let directoryPrefix =
      resolvedDirectory.path.hasSuffix("/")
      ? resolvedDirectory.path
      : resolvedDirectory.path + "/"
    guard resolvedFile.path.hasPrefix(directoryPrefix) else {
      return nil
    }
    return resolvedFile
  }
}

enum RSSFeedXMLEnclosureSupport {
  static func isImageMediaType(_ rawType: String?, url: URL) -> Bool {
    let type =
      rawType?
      .lowercased()
      .split(separator: ";", maxSplits: 1)
      .first?
      .trimmingCharacters(in: .whitespacesAndNewlines)
    if type?.hasPrefix("image/") == true { return true }
    guard type == nil || type?.isEmpty == true else { return false }
    return ["avif", "bmp", "gif", "jpeg", "jpg", "png", "svg", "webp"]
      .contains(url.pathExtension.lowercased())
  }

  static func appendEnclosure(
    url: URL,
    mimeType: String?,
    byteLength: Int?,
    durationSeconds: TimeInterval? = nil,
    title: String? = nil,
    to enclosures: inout [RSSArticleEnclosure]
  ) {
    guard !enclosures.contains(where: { $0.url == url }) else { return }
    enclosures.append(
      RSSArticleEnclosure(
        url: url,
        mimeType: mimeType,
        byteLength: byteLength,
        durationSeconds: durationSeconds,
        title: title
      )
    )
  }

  static func applyingITunesDuration(
    _ duration: TimeInterval?,
    to enclosures: [RSSArticleEnclosure]
  ) -> [RSSArticleEnclosure] {
    guard let duration, duration > 0 else { return enclosures }
    return enclosures.map { enclosure in
      guard enclosure.durationSeconds == nil,
        enclosure.kind == .audio || enclosure.kind == .video
      else { return enclosure }
      var updated = enclosure
      updated.durationSeconds = duration
      return updated
    }
  }

  static func normalizedSummaryHTML(from plainOrHTML: String) -> String {
    let trimmed = plainOrHTML.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return "" }
    if trimmed.contains("<") && trimmed.contains(">") {
      return trimmed
    }
    return escapeHTMLText(trimmed)
  }

  static func paragraphsHTML(fromPlainText plainText: String) -> String {
    let trimmed = plainText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return "" }
    let normalized = trimmed.replacingOccurrences(of: "\r\n", with: "\n")
    let paragraphs =
      normalized
      .components(separatedBy: "\n\n")
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
    return paragraphs.map { paragraph in
      let escaped =
        escapeHTMLText(paragraph)
        .replacingOccurrences(of: "\n", with: "<br>")
      return "<p>\(escaped)</p>"
    }.joined(separator: "\n")
  }

  static func resolveHTTPURL(_ value: String?, relativeTo baseURL: URL) -> URL? {
    guard let raw = value?.trimmingCharacters(in: .whitespacesAndNewlines),
      !raw.isEmpty,
      let url = URL(string: raw, relativeTo: baseURL)?.absoluteURL,
      let scheme = url.scheme?.lowercased(),
      scheme == "http" || scheme == "https",
      url.user == nil,
      url.password == nil
    else { return nil }
    return url
  }

  static func escapeHTMLText(_ value: String) -> String {
    value
      .replacingOccurrences(of: "&", with: "&amp;")
      .replacingOccurrences(of: "<", with: "&lt;")
      .replacingOccurrences(of: ">", with: "&gt;")
  }

  static func escapeHTMLAttribute(_ value: String) -> String {
    escapeHTMLText(value)
      .replacingOccurrences(of: "\"", with: "&quot;")
  }

  static func serializedXHTMLAttributes(
    _ attributes: [String: String],
    allowedAttributes: Set<String>
  ) -> String {
    attributes.keys.sorted().compactMap { rawName -> String? in
      let localName =
        rawName.split(separator: ":").last.map(String.init)?.lowercased()
        ?? rawName.lowercased()
      guard allowedAttributes.contains(localName),
        let value = attributes[rawName]
      else { return nil }
      return " \(localName)=\"\(escapeHTMLAttribute(value))\""
    }.joined()
  }
}
