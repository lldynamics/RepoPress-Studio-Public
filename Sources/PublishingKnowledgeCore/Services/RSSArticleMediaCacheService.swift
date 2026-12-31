import CryptoKit
import Foundation
import PublishingCoreSupport

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

public enum RSSArticleMediaCacheService {
  public typealias DownloadOperation =
    @Sendable (
      _ request: URLRequest,
      _ maximumByteCount: Int,
      _ allowsPrivateNetworkAccess: Bool
    ) async throws -> (Data, HTTPURLResponse)

  public struct DownloadedInlineImage: Sendable {
    public let articleID: String
    public let remoteURL: URL
    public let relativePath: String
    public let contentType: String?
    public let data: Data
  }

  public struct DownloadedFavicon: Sendable {
    public let data: Data
    public let fileExtension: String
  }

  public static let maximumInlineImageCount = 16
  public static let maximumImageByteCount = 5 * 1_024 * 1_024
  public static let maximumFaviconByteCount = 512 * 1_024

  private static let imgTagRegex = try? NSRegularExpression(pattern: #"(?is)<img\b[^>]*>"#)
  private static let imgAttributeRegex = try? NSRegularExpression(
    pattern: #"(?i)\b(?:src|data-src)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))"#
  )

  public static func extractImageURLs(
    fromHTML html: String,
    baseURL: URL?,
    allowsPrivateNetworkAccess: Bool = false,
    maximumCount: Int = RSSArticleMediaCacheService.maximumInlineImageCount
  ) -> [URL] {
    guard !html.isEmpty,
      maximumCount > 0,
      let imgRegex = Self.imgTagRegex,
      let attrRegex = Self.imgAttributeRegex
    else { return [] }

    var urls: [URL] = []
    var seen = Set<String>()
    let fullRange = NSRange(html.startIndex..<html.endIndex, in: html)

    for tagMatch in imgRegex.matches(in: html, range: fullRange) {
      guard urls.count < maximumCount,
        let tagRange = Range(tagMatch.range, in: html)
      else { break }
      let tag = String(html[tagRange])
      let tagNSRange = NSRange(tag.startIndex..<tag.endIndex, in: tag)
      var candidateRawURL: String?
      for attrMatch in attrRegex.matches(in: tag, range: tagNSRange) {
        let lowerAttr =
          Range(attrMatch.range, in: tag).map { String(tag[$0]).lowercased() } ?? ""
        for group in 1...3 {
          if let valueRange = Range(attrMatch.range(at: group), in: tag) {
            let value = String(tag[valueRange])
            if lowerAttr.hasPrefix("src=") || candidateRawURL == nil {
              candidateRawURL = value
            }
            break
          }
        }
      }
      guard let rawURL = candidateRawURL else { continue }
      let cleaned =
        rawURL
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .replacingOccurrences(of: "&amp;", with: "&")
      guard !cleaned.isEmpty,
        !cleaned.lowercased().hasPrefix("data:"),
        let resolved = URL(string: cleaned, relativeTo: baseURL)?.absoluteURL
      else { continue }

      let validated: URL
      do {
        validated = try RSSNetworkURLPolicy.syntacticallyValidatedURL(
          resolved,
          allowsPrivateNetworkAccess: allowsPrivateNetworkAccess
        )
      } catch {
        continue
      }
      if seen.insert(validated.absoluteString).inserted {
        urls.append(validated)
      }
    }
    return urls
  }

  public static func pendingInlineImageURLs(
    for article: RSSArticle,
    existingAssets: [RSSMediaAsset],
    cacheDirectoryURL: URL,
    allowsPrivateNetworkAccess: Bool,
    fileManager: FileManager = .default
  ) -> [URL] {
    let imageURLs = extractImageURLs(
      fromHTML: inlineImageHTML(for: article),
      baseURL: article.link,
      allowsPrivateNetworkAccess: allowsPrivateNetworkAccess
    )
    guard !imageURLs.isEmpty else { return [] }

    let existingByRemoteURL = Dictionary(
      existingAssets.filter { $0.articleID == article.id }.map { ($0.remoteURL, $0) },
      uniquingKeysWith: { first, _ in first }
    )
    return imageURLs.filter { url in
      guard let existing = existingByRemoteURL[url] else { return true }
      return !isUsableCachedImage(
        at: existing.localURL(in: cacheDirectoryURL), contentType: existing.contentType,
        fileManager: fileManager
      )
    }
  }

  static func hasSameInlineImageSource(_ current: RSSArticle, as requested: RSSArticle) -> Bool {
    current.feedID == requested.feedID
      && current.link?.absoluteString == requested.link?.absoluteString
      && inlineImageHTML(for: current) == inlineImageHTML(for: requested)
  }

  private static func inlineImageHTML(for article: RSSArticle) -> String {
    article.contentHTML.isEmpty ? article.summaryHTML : article.contentHTML
  }

  public static func downloadInlineImages(
    urls: [URL],
    articleID: String,
    allowsPrivateNetworkAccess: Bool,
    downloadOperation: DownloadOperation? = nil
  ) async -> [DownloadedInlineImage] {
    guard !urls.isEmpty else { return [] }
    let loader = downloadOperation ?? defaultDownloadOperation
    var downloads: [DownloadedInlineImage] = []
    for imageURL in urls {
      if Task.isCancelled { break }
      do {
        downloads.append(
          try await downloadImage(
            url: imageURL,
            articleID: articleID,
            allowsPrivateNetworkAccess: allowsPrivateNetworkAccess,
            downloadOperation: loader
          )
        )
      } catch {
        continue
      }
    }
    return downloads
  }

  public static func persistDownloadedImages(
    _ downloads: [DownloadedInlineImage],
    cacheDirectoryURL: URL,
    fileManager: FileManager = .default
  ) -> [RSSMediaAsset] {
    persistDownloadedImages(
      downloads, cacheDirectoryURL: cacheDirectoryURL, fileManager: fileManager, writeID: nil
    )
  }

  static func persistDownloadedImages(
    _ downloads: [DownloadedInlineImage],
    cacheDirectoryURL: URL,
    fileManager: FileManager,
    writeID: UUID?
  ) -> [RSSMediaAsset] {
    var saved: [RSSMediaAsset] = []
    for item in downloads {
      do {
        let relativePath: String
        if let writeID {
          let path = item.relativePath as NSString
          relativePath = "\(path.deletingPathExtension)-\(writeID.uuidString).\(path.pathExtension)"
        } else {
          relativePath = item.relativePath
        }
        let destinationURL = cacheDirectoryURL.appendingPathComponent(relativePath)
        try fileManager.createDirectory(
          at: destinationURL.deletingLastPathComponent(),
          withIntermediateDirectories: true
        )
        try item.data.write(to: destinationURL, options: .atomic)
        saved.append(
          RSSMediaAsset(
            articleID: item.articleID,
            remoteURL: item.remoteURL,
            relativePath: relativePath,
            contentType: item.contentType,
            byteCount: item.data.count
          )
        )
      } catch {
        continue
      }
    }
    return saved
  }

  public static func cacheInlineImages(
    for article: RSSArticle,
    existingAssets: [RSSMediaAsset],
    cacheDirectoryURL: URL,
    allowsPrivateNetworkAccess: Bool,
    downloadOperation: DownloadOperation? = nil
  ) async -> [RSSMediaAsset] {
    let pendingURLs = pendingInlineImageURLs(
      for: article,
      existingAssets: existingAssets,
      cacheDirectoryURL: cacheDirectoryURL,
      allowsPrivateNetworkAccess: allowsPrivateNetworkAccess,
      fileManager: .default
    )
    let downloads = await downloadInlineImages(
      urls: pendingURLs,
      articleID: article.id,
      allowsPrivateNetworkAccess: allowsPrivateNetworkAccess,
      downloadOperation: downloadOperation
    )
    return persistDownloadedImages(
      downloads,
      cacheDirectoryURL: cacheDirectoryURL,
      fileManager: .default
    )
  }

  public static func cachedFaviconURL(
    for feedID: UUID,
    cacheDirectoryURL: URL,
    fileManager: FileManager = .default
  ) -> URL? {
    let faviconsDir = cacheDirectoryURL.appendingPathComponent("favicons", isDirectory: true)
    let extensions = ["png", "ico", "jpg", "webp", "svg", "gif", "avif"]
    for ext in extensions {
      let fileURL = faviconsDir.appendingPathComponent(
        "\(feedID.uuidString).\(ext)",
        isDirectory: false
      )
      if isUsableCachedImage(at: fileURL, fileManager: fileManager) {
        return fileURL
      }
    }
    return nil
  }

  /// Revalidate SVGs from older caches before exposing them to a reader or icon consumer.
  /// A rejection leaves the original cache file untouched.
  public static func isUsableCachedImage(
    at url: URL, contentType: String? = nil, fileManager: FileManager = .default
  ) -> Bool {
    guard fileManager.fileExists(atPath: url.path) else { return false }
    guard
      url.pathExtension.lowercased() == "svg"
        || contentType?.lowercased().hasPrefix("image/svg+xml") == true
    else { return true }
    return validatedCachedSVG(at: url) != nil
  }

  /// Reuse the validated bytes for rendering. Never reopen a cache path
  /// between the size and markup checks and the image decoder.
  package static func validatedCachedSVG(at url: URL) -> Data? {
    guard url.isFileURL else { return nil }
    do {
      let handle = try FileHandle(forReadingFrom: url)
      let data = try handle.read(upToCount: maximumImageByteCount + 1) ?? Data()
      try handle.close()
      return RSSStaticSVGPolicy.accepts(data) ? data : nil
    } catch {
      // FileHandle also closes on deallocation after a failed read.
      return nil
    }
  }

  public static func faviconCandidates(
    for feed: RSSFeed,
    allowsPrivateNetworkAccess: Bool
  ) -> [URL] {
    var candidates: [URL] = []
    if let explicitIcon = feed.iconURL {
      candidates.append(explicitIcon)
    }
    if let fallbackURL = fallbackFaviconURL(for: feed),
      !candidates.contains(fallbackURL)
    {
      candidates.append(fallbackURL)
    }
    return candidates.filter { candidate in
      do {
        _ = try RSSNetworkURLPolicy.syntacticallyValidatedURL(
          candidate,
          allowsPrivateNetworkAccess: allowsPrivateNetworkAccess
        )
        return true
      } catch {
        return false
      }
    }
  }

  public static func downloadFavicon(
    candidates: [URL],
    allowsPrivateNetworkAccess: Bool,
    downloadOperation: DownloadOperation? = nil
  ) async -> DownloadedFavicon? {
    guard !candidates.isEmpty else { return nil }
    let loader = downloadOperation ?? defaultDownloadOperation
    for candidate in candidates {
      if Task.isCancelled { return nil }
      do {
        let validated = try RSSNetworkURLPolicy.syntacticallyValidatedURL(
          candidate,
          allowsPrivateNetworkAccess: allowsPrivateNetworkAccess
        )
        var request = URLRequest(url: validated)
        request.httpMethod = "GET"
        request.cachePolicy = .returnCacheDataElseLoad
        request.timeoutInterval = 10
        request.setValue(
          "image/png,image/x-icon,image/vnd.microsoft.icon,image/webp,image/svg+xml,image/*;q=0.9",
          forHTTPHeaderField: "Accept"
        )
        request.setValue("RepoPress Studio RSS Favicon", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await loader(
          request,
          maximumFaviconByteCount,
          allowsPrivateNetworkAccess
        )
        guard (200..<300).contains(response.statusCode),
          !data.isEmpty,
          data.count <= maximumFaviconByteCount,
          let ext = validatedImageExtension(
            contentType: response.mimeType,
            url: validated,
            data: data,
            allowICO: true
          )
        else { continue }
        return DownloadedFavicon(data: data, fileExtension: ext)
      } catch {
        continue
      }
    }
    return nil
  }

  public static func persistFavicon(
    _ favicon: DownloadedFavicon,
    for feedID: UUID,
    cacheDirectoryURL: URL,
    fileManager: FileManager = .default
  ) -> URL? {
    let faviconsDir = cacheDirectoryURL.appendingPathComponent("favicons", isDirectory: true)
    let destination = faviconsDir.appendingPathComponent(
      "\(feedID.uuidString).\(favicon.fileExtension)",
      isDirectory: false
    )
    do {
      try fileManager.createDirectory(at: faviconsDir, withIntermediateDirectories: true)
      try favicon.data.write(to: destination, options: .atomic)
      return destination
    } catch {
      return nil
    }
  }

  public static func cacheFaviconIfNeeded(
    for feed: RSSFeed,
    cacheDirectoryURL: URL,
    allowsPrivateNetworkAccess: Bool,
    downloadOperation: DownloadOperation? = nil
  ) async -> URL? {
    if let existing = cachedFaviconURL(
      for: feed.id,
      cacheDirectoryURL: cacheDirectoryURL,
      fileManager: .default
    ) {
      return existing
    }
    let candidates = faviconCandidates(
      for: feed,
      allowsPrivateNetworkAccess: allowsPrivateNetworkAccess
    )
    guard
      let downloaded = await downloadFavicon(
        candidates: candidates,
        allowsPrivateNetworkAccess: allowsPrivateNetworkAccess,
        downloadOperation: downloadOperation
      )
    else { return nil }
    return persistFavicon(
      downloaded,
      for: feed.id,
      cacheDirectoryURL: cacheDirectoryURL,
      fileManager: .default
    )
  }

  public static func removeCachedMedia(
    forArticleIDs articleIDs: Set<String>,
    cacheDirectoryURL: URL,
    fileManager: FileManager = .default
  ) {
    for articleID in articleIDs {
      let articleDir =
        cacheDirectoryURL
        .appendingPathComponent("articles", isDirectory: true)
        .appendingPathComponent(sha256Prefix(articleID, length: 16), isDirectory: true)
      if fileManager.fileExists(atPath: articleDir.path) {
        try? fileManager.removeItem(at: articleDir)
      }
    }
  }

  private static let defaultDownloadOperation: DownloadOperation = {
    request, maximumByteCount, allowsPrivateNetworkAccess in
    try await RSSNetworkHTTPClient.data(
      for: request,
      maximumByteCount: maximumByteCount,
      allowsPrivateNetworkAccess: allowsPrivateNetworkAccess
    )
  }

  private static func downloadImage(
    url: URL,
    articleID: String,
    allowsPrivateNetworkAccess: Bool,
    downloadOperation: DownloadOperation
  ) async throws -> DownloadedInlineImage {
    let validated = try RSSNetworkURLPolicy.syntacticallyValidatedURL(
      url,
      allowsPrivateNetworkAccess: allowsPrivateNetworkAccess
    )
    var request = URLRequest(url: validated)
    request.httpMethod = "GET"
    request.cachePolicy = .returnCacheDataElseLoad
    request.timeoutInterval = 15
    request.setValue(
      "image/avif,image/webp,image/png,image/jpeg,image/gif,image/svg+xml,image/*;q=0.9",
      forHTTPHeaderField: "Accept"
    )
    request.setValue("RepoPress Studio RSS Media", forHTTPHeaderField: "User-Agent")

    let (data, response) = try await downloadOperation(
      request,
      maximumImageByteCount,
      allowsPrivateNetworkAccess
    )
    guard (200..<300).contains(response.statusCode),
      !data.isEmpty,
      data.count <= maximumImageByteCount,
      let ext = validatedImageExtension(
        contentType: response.mimeType,
        url: validated,
        data: data,
        allowICO: false
      )
    else {
      throw RSSReaderError.network(CoreL10n.text("文章图片内容无效或不是支持的图片格式"))
    }

    let articleHash = sha256Prefix(articleID, length: 16)
    let urlHash = sha256Prefix(validated.absoluteString, length: 24)
    return DownloadedInlineImage(
      articleID: articleID,
      remoteURL: url,
      relativePath: "articles/\(articleHash)/\(urlHash).\(ext)",
      contentType: response.mimeType,
      data: data
    )
  }

  private static func fallbackFaviconURL(for feed: RSSFeed) -> URL? {
    let anchorURL = feed.siteURL ?? feed.url
    guard var components = URLComponents(url: anchorURL, resolvingAgainstBaseURL: true),
      let scheme = components.scheme?.lowercased(),
      scheme == "http" || scheme == "https",
      components.host?.isEmpty == false
    else { return nil }
    components.path = "/favicon.ico"
    components.query = nil
    components.fragment = nil
    return components.url
  }

  private static func validatedImageExtension(
    contentType: String?,
    url: URL,
    data: Data,
    allowICO: Bool
  ) -> String? {
    let mime =
      contentType?
      .split(separator: ";", maxSplits: 1)
      .first?
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased() ?? ""

    if mime == "image/svg+xml" || url.pathExtension.lowercased() == "svg" {
      return RSSStaticSVGPolicy.accepts(data) ? "svg" : nil
    }

    let allowedMIME: [String: String] = [
      "image/png": "png",
      "image/jpeg": "jpg",
      "image/jpg": "jpg",
      "image/gif": "gif",
      "image/webp": "webp",
      "image/avif": "avif",
      "image/bmp": "bmp",
      "image/x-icon": "ico",
      "image/vnd.microsoft.icon": "ico",
    ]
    if let mapped = allowedMIME[mime] {
      return mapped
    }
    if allowICO, data.starts(with: [0x00, 0x00, 0x01, 0x00]) {
      return "ico"
    }
    if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "png" }
    if data.starts(with: [0xFF, 0xD8, 0xFF]) { return "jpg" }
    if data.starts(with: [0x47, 0x49, 0x46, 0x38]) { return "gif" }

    guard mime.isEmpty || mime.hasPrefix("image/") else { return nil }
    let pathExt = url.pathExtension.lowercased()
    let allowedExt: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "avif", "bmp", "ico"]
    if allowedExt.contains(pathExt) {
      return pathExt == "jpeg" ? "jpg" : pathExt
    }
    return mime.hasPrefix("image/") ? "img" : nil
  }

  private static func sha256Prefix(_ value: String, length: Int) -> String {
    let hex = SHA256.hash(data: Data(value.utf8))
      .map { String(format: "%02x", $0) }
      .joined()
    return String(hex.prefix(max(4, length)))
  }
}
