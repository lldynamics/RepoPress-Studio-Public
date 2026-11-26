import CryptoKit
import Foundation
import PublishingCoreSupport
import PublishingDomainContracts

/// A page is bound to its existing source file; editing its title never renames it.
public struct JinfangSitePage: Identifiable, Hashable, Sendable {
  public enum Kind: String, Hashable, Sendable {
    case home, standalone, section, year
  }

  public let relativePath: String
  public let route: String
  public let title: String
  public let kind: Kind
  public let isDraft: Bool
  public var id: String { relativePath }

  fileprivate let rootPath: String
  fileprivate let rootIdentity: LocalPublishRepositoryIdentity
}

/// Edits site pages as raw UTF-8, separately from the article importer/renderer.
public struct JinfangSitePageService: Sendable {
  private static let maximumBytes = 16 * 1_024 * 1_024
  public let configuration: SitePageServiceConfiguration

  public init(configuration: SitePageServiceConfiguration = .jinfangDefault) {
    self.configuration = configuration
  }

  private var contentRoot: String { configuration.contentRoot }
  private var sectionNames: Set<String> { configuration.sectionNames }

  /// Matches the engine's root-level Markdown routing without creating a file.
  public func newPageRoute(filename: String) throws -> String {
    let stem = try newPageStem(filename)
    return "/" + Self.encodedRouteComponent(stem) + "/"
  }

  /// Creates only a new root-level draft; existing files and route owners are never replaced.
  public func create(title: String, filename: String, in root: URL) throws -> JinfangSitePage {
    let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !title.isEmpty else { throw JinfangSitePageCreationError.emptyTitle }
    let stem = try newPageStem(filename)
    let root = try validatedRoot(root)
    let identity = try LocalPublishRepositoryIdentity(rootURL: root, fileManager: .default)
    let content = root.appendingPathComponent(contentRoot, isDirectory: true)
    guard try isDirectory(content) else {
      throw LocalPublishPreviewError.unsafePath(contentRoot)
    }
    let contentIdentity = try LocalPublishRepositoryIdentity(
      rootURL: content, fileManager: .default)
    let path = contentRoot + "/" + filename
    let page = JinfangSitePage(
      relativePath: path, route: try newPageRoute(filename: filename), title: title,
      kind: .standalone, isDraft: true, rootPath: root.path, rootIdentity: identity)
    let text = configuration.initialDraftFrontMatter(title: title)
    guard text.utf8.count <= Self.maximumBytes else {
      throw BoundedFileReadError.exceedsByteLimit(path, Self.maximumBytes)
    }

    func validateCreation() throws {
      _ = try validate(page, root: root)
      guard try isDirectory(content),
        try LocalPublishRepositoryIdentity(rootURL: content, fileManager: .default)
          == contentIdentity,
        try metadataIfPresent(contentRoot + "/_index.md", root: root)?.isPrivate != true
      else { throw LocalPublishPreviewError.unsafePath(path) }
      try validateNewPageCollision(filename: filename, stem: stem, root: root)
    }

    let writer = LocalPublishPreviewService()
    try writer.withRepositoryWriteLock(at: root) {
      _ = try validate(page, root: root)
      try writer.recoverInterruptedTransactionWhileLocked(at: root)
      try validateCreation()
      let file = PublishPackageFile(kind: .markdown, repositoryPath: path, content: text)
      let package = PublishPackage(
        draftID: UUID(), title: title, markdownPath: path, files: [file], commitMessage: "",
        reviewBranchName: "", reviewTitle: "", reviewChecklist: [])
      let preview = LocalPublishPreview(
        package: package,
        fileDiffs: [
          PublishFileDiff(path: path, kind: .markdown, status: .added, baselineState: .missing)
        ],
        issues: [])
      _ = try writer.writeAfterRecoveryWhileLocked(
        package: package, rootURL: root, preview: preview,
        beforeDestinationIsolation: { _ in try validateCreation() })
    }
    return page
  }

  private func newPageStem(_ filename: String) throws -> String {
    guard !filename.isEmpty, filename == filename.trimmingCharacters(in: .whitespacesAndNewlines),
      filename.hasSuffix(".md"), !filename.hasPrefix("."),
      !filename.contains("/"), !filename.contains("\\"), !filename.contains(":"),
      !filename.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
    else { throw JinfangSitePageCreationError.invalidFilename }
    let stem = String(filename.dropLast(3))
    guard !stem.isEmpty, stem != ".", stem != "..", stem.lowercased() != "_index" else {
      throw JinfangSitePageCreationError.invalidFilename
    }
    return stem
  }

  private func validateNewPageCollision(filename: String, stem: String, root: URL) throws {
    let key = Self.collisionKey(stem)
    if configuration.enforcesJinfangReservedRoutes {
      // Generated output has owners even when their source content is absent or private.
      let reserved: Set<String> = sectionNames.union([
        "private", "all", "search", "tags", "prefs", "random", "on-this-day", "graph", "pgp",
        "capsules", "card", "card.txt",
        "topics", "categories", "subscribe", "updates",
        "colophon", "og", "index.html", "index.txt", "404.html", "search-index.json",
        "site-meta.json",
        "speculation.json", "feed.xsl", "rss.xml", "atom.xml", "sitemap.xml", "robots.txt",
        "humans.txt", "plan.txt", "llms.txt", "llms-full.txt", "merkle.json", "provenance.txt",
        "_headers", "_redirects",
      ])
      guard !reserved.contains(key),
        key.range(
          of: #"^style(?:\.(?:gallery-entry|search))?\.[0-9a-f]+\.css$"#,
          options: .regularExpression) == nil
      else { throw JinfangSitePageCreationError.routeCollision(stem) }
    }
    // Enumerate names, including hidden entries and dangling symlinks, without importing content.
    let directoriesToScan =
      configuration.enforcesJinfangReservedRoutes
      ? [contentRoot, "static", "functions"] : [contentRoot]
    for directory in directoriesToScan {
      let url = root.appendingPathComponent(directory, isDirectory: true)
      // A symlinked asset/function tree cannot establish that a route is available.
      if (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil {
        throw LocalPublishPreviewError.unsafePath(directory)
      }
      guard try isDirectory(url) else { continue }
      for name in try FileManager.default.contentsOfDirectory(atPath: url.path) {
        let sibling = Self.collisionKey(name)
        if directory == "functions" {
          let entry = url.appendingPathComponent(name)
          let suffix = entry.pathExtension.lowercased()
          if suffix == "js" || suffix == "ts" {
            if Self.collisionKey(entry.deletingPathExtension().lastPathComponent) == key {
              throw JinfangSitePageCreationError.routeCollision(stem)
            }
          } else if sibling == key,
            try isDirectory(entry)
              || (try? FileManager.default.destinationOfSymbolicLink(atPath: entry.path)) != nil
          {
            throw JinfangSitePageCreationError.routeCollision(stem)
          }
          continue
        }
        if sibling == key || (directory == contentRoot && sibling == Self.collisionKey(filename)) {
          throw JinfangSitePageCreationError.routeCollision(stem)
        }
      }
    }
  }

  private static func collisionKey(_ value: String) -> String {
    value.precomposedStringWithCanonicalMapping.lowercased()
  }

  private static func encodedRouteComponent(_ value: String) -> String {
    let allowed = CharacterSet(
      charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()")
    return value.precomposedStringWithCanonicalMapping.addingPercentEncoding(
      withAllowedCharacters: allowed)!
  }

  public func discover(in root: URL) throws -> [JinfangSitePage] {
    let root = try validatedRoot(root)
    let identity = try LocalPublishRepositoryIdentity(rootURL: root, fileManager: .default)
    let content = root.appendingPathComponent(contentRoot, isDirectory: true)
    guard try isDirectory(content) else { return [] }
    let homePath = contentRoot + "/_index.md"
    let home = try metadataIfPresent(homePath, root: root)
    guard home?.isPrivate != true else { return [] }
    let rootPrefixSegments = contentRoot.split(separator: "/").count
    var pages: [JinfangSitePage] = []

    func append(_ path: String, kind: JinfangSitePage.Kind, inheritedDraft: Bool) throws {
      guard let metadata = try metadataIfPresent(path, root: root), !metadata.isPrivate else {
        return
      }
      let segments = path.split(separator: "/").dropFirst(rootPrefixSegments).map(String.init)
      var routeSegments = Array(segments.dropLast())
      if let filename = segments.last, filename != "_index.md", filename != "index.md" {
        routeSegments.append(String(filename.dropLast(3)))
      } else if kind == .standalone, segments.count == 1 {
        // At the content root, index.md is an ordinary page at /index/.
        routeSegments.append("index")
      }
      let encoded = routeSegments.map(Self.encodedRouteComponent)
      let fallback = kind == .home ? "首页" : (routeSegments.last ?? "首页")
      pages.append(
        JinfangSitePage(
          relativePath: path,
          route: encoded.isEmpty ? "/" : "/" + encoded.joined(separator: "/") + "/",
          title: metadata.title.isEmpty ? fallback : metadata.title, kind: kind,
          isDraft: inheritedDraft || metadata.isDraft,
          rootPath: root.path, rootIdentity: identity))
    }

    let inheritedDraft = home?.isDraft ?? false
    try append(homePath, kind: .home, inheritedDraft: false)
    for entry in try visibleEntries(content) {
      let name = entry.lastPathComponent
      if try isRegularFile(entry), name.hasSuffix(".md"), name != "_index.md" {
        try append(contentRoot + "/" + name, kind: .standalone, inheritedDraft: inheritedDraft)
      } else if try isDirectory(entry) {
        let sectionPath = contentRoot + "/" + name
        let isLeaf = try isRegularFile(entry.appendingPathComponent("index.md"))
        guard isLeaf || sectionNames.contains(name) else { continue }
        let metadata = try metadataIfPresent(sectionPath + "/_index.md", root: root)
        guard metadata?.isPrivate != true else { continue }
        if isLeaf {
          try append(sectionPath + "/index.md", kind: .standalone, inheritedDraft: inheritedDraft)
          continue
        }
        guard sectionNames.contains(name) else { continue }
        try append(sectionPath + "/_index.md", kind: .section, inheritedDraft: inheritedDraft)
        guard name == "posts" else { continue }
        for year in try visibleEntries(entry) where Self.isYear(year.lastPathComponent) {
          guard try isDirectory(year),
            try !isRegularFile(year.appendingPathComponent("index.md"))
          else { continue }
          try append(
            sectionPath + "/" + year.lastPathComponent + "/_index.md", kind: .year,
            inheritedDraft: inheritedDraft || (metadata?.isDraft ?? false))
        }
      }
    }
    guard try LocalPublishRepositoryIdentity(rootURL: root, fileManager: .default) == identity
    else {
      throw LocalPublishPreviewError.unsafePath(root.path)
    }
    return pages.sorted {
      if $0.kind == .home || $1.kind == .home { return $0.kind == .home && $1.kind != .home }
      return $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending
    }
  }

  public func read(_ page: JinfangSitePage, in root: URL) throws -> String {
    let root = try validate(page, root: root)
    var ancestor = ""
    for component in page.relativePath.split(separator: "/").dropLast() {
      ancestor += (ancestor.isEmpty ? "" : "/") + component
      let sectionPath = ancestor + "/_index.md"
      if sectionPath != page.relativePath,
        try metadataIfPresent(sectionPath, root: root)?.isPrivate == true
      {
        throw LocalPublishPreviewError.unsafePath(page.relativePath)
      }
    }
    let text = try source(page.relativePath, root: root)
    guard !JinfangPageMetadata(text).isPrivate else {
      throw LocalPublishPreviewError.unsafePath(page.relativePath)
    }
    _ = try validate(page, root: root)
    return text
  }

  public func save(
    _ text: String, for page: JinfangSitePage, in root: URL, original: String
  ) throws {
    let root = try validate(page, root: root)
    guard text.utf8.count <= Self.maximumBytes else {
      throw BoundedFileReadError.exceedsByteLimit(page.relativePath, Self.maximumBytes)
    }
    let writer = LocalPublishPreviewService()
    try writer.withRepositoryWriteLock(at: root) {
      _ = try validate(page, root: root)
      try writer.recoverInterruptedTransactionWhileLocked(at: root)
      let disk = try read(page, in: root)
      guard Data(disk.utf8) == Data(original.utf8) else {
        throw SiteDraftFileStoreError.projectFileChangedExternally(page.relativePath)
      }
      guard Data(text.utf8) != Data(original.utf8) else { return }
      let file = PublishPackageFile(
        kind: .markdown, repositoryPath: page.relativePath, content: text)
      let package = PublishPackage(
        draftID: UUID(), title: page.title, markdownPath: page.relativePath,
        files: [file], commitMessage: "", reviewBranchName: "", reviewTitle: "", reviewChecklist: []
      )
      let preview = LocalPublishPreview(
        package: package,
        fileDiffs: [
          PublishFileDiff(
            path: page.relativePath, kind: .markdown, status: .modified,
            baselineState: .fileDigest(Data(SHA256.hash(data: Data(original.utf8)))))
        ], issues: [])
      _ = try validate(page, root: root)
      _ = try writer.writeAfterRecoveryWhileLocked(
        package: package, rootURL: root, preview: preview,
        beforeDestinationIsolation: { _ in _ = try validate(page, root: root) })
    }
  }

  private func validatedRoot(_ root: URL) throws -> URL {
    let root = root.standardizedFileURL
    guard try isDirectory(root) else { throw LocalPublishPreviewError.unsafePath(root.path) }
    return root.resolvingSymlinksInPath()
  }

  private func validate(_ page: JinfangSitePage, root: URL) throws -> URL {
    let root = try validatedRoot(root)
    guard root.path == page.rootPath,
      try LocalPublishRepositoryIdentity(rootURL: root, fileManager: .default) == page.rootIdentity,
      LocalPublishPreviewService().destinationURL(rootURL: root, repositoryPath: page.relativePath)
        != nil
    else { throw LocalPublishPreviewError.unsafePath(page.relativePath) }
    return root
  }

  private func source(_ path: String, root: URL) throws -> String {
    let data = try BoundedFileReader.data(
      relativePath: path, under: root, maximumByteCount: Self.maximumBytes)
    // Decode without stripping the BOM; a round trip also rejects invalid UTF-8.
    let text = String(decoding: data, as: UTF8.self)
    guard Data(text.utf8) == data else { throw BoundedFileReadError.invalidUTF8(path) }
    return text
  }

  private func metadataIfPresent(_ path: String, root: URL) throws -> JinfangPageMetadata? {
    guard try isRegularFile(root.appendingPathComponent(path)) else { return nil }
    return JinfangPageMetadata(try source(path, root: root))
  }

  private func visibleEntries(_ directory: URL) throws -> [URL] {
    try FileManager.default.contentsOfDirectory(
      at: directory,
      includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
    ).filter {
      !$0.lastPathComponent.hasPrefix(".") && $0.lastPathComponent != "private"
    }.sorted { $0.lastPathComponent < $1.lastPathComponent }
  }

  private func isRegularFile(_ url: URL) throws -> Bool {
    try values(url)?.isRegularFile == true
  }

  private func isDirectory(_ url: URL) throws -> Bool {
    try values(url)?.isDirectory == true
  }

  private func values(_ url: URL) throws -> URLResourceValues? {
    do {
      let values = try url.resourceValues(forKeys: [
        .isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey,
      ])
      return values.isSymbolicLink == true ? nil : values
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
      return nil
    }
  }

  private static func isYear(_ value: String) -> Bool {
    value.utf8.count == 4 && value.utf8.allSatisfy { $0 >= 48 && $0 <= 57 }
  }
}

public enum JinfangSitePageCreationError: LocalizedError, Equatable {
  case emptyTitle
  case invalidFilename
  case routeCollision(String)

  public var errorDescription: String? {
    switch self {
    case .emptyTitle: return CoreL10n.text("请输入页面标题。")
    case .invalidFilename:
      return CoreL10n.text("请输入以 .md 结尾的单个文件名；不能使用隐藏文件名、_index.md 或路径分隔符。")
    case .routeCollision(let name): return CoreL10n.format("页面文件或站点路径已被占用：%@", name)
    }
  }
}

/// Only display/visibility metadata is interpreted; saving never serializes it.
private struct JinfangPageMetadata {
  var title = ""
  var isDraft = false
  var isPrivate = false

  init(_ text: String) {
    var text = text
    if text.first == "\u{FEFF}" { text.removeFirst() }
    let lines = text.trimmingCharacters(in: .whitespacesAndNewlines)
      .components(separatedBy: .newlines)
    guard let firstLine = lines.first?.trimmingCharacters(in: .whitespaces) else { return }
    if firstLine == "---", let yaml = SitePageServiceConfiguration.parseYAMLMetadata(from: text) {
      title = yaml.title
      isDraft = yaml.isDraft
      isPrivate = yaml.isPrivate
      return
    }
    guard firstLine == "+++" else { return }
    var table = ""
    var index = 1
    while index < lines.count {
      let line = Self.withoutComment(lines[index]).trimmingCharacters(in: .whitespaces)
      index += 1
      if line == "+++" { break }
      if line.hasPrefix("["), line.hasSuffix("]") {
        table = Self.key(String(line.dropFirst().dropLast()))
        continue
      }
      guard let separator = line.firstIndex(of: "=") else { continue }
      let key = Self.key(String(line[..<separator]))
      var raw = String(line[line.index(after: separator)...]).trimmingCharacters(in: .whitespaces)
      let fullKey = table.isEmpty ? key : table + "." + key
      if raw.hasPrefix("\"\"\"") || raw.hasPrefix("'''") {
        let delimiter = String(raw.prefix(3))
        while !raw.dropFirst(3).contains(delimiter), index < lines.count {
          raw += "\n" + lines[index]
          index += 1
        }
        if let closing = raw.dropFirst(3).range(of: delimiter) {
          raw = String(raw[..<closing.upperBound])
        }
      }
      let value = Self.scalar(raw)
      if fullKey == "title" { title = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
      if fullKey == "draft" { isDraft = raw == "true" }
      if ["private", "extra.private", "visibility", "extra.visibility"].contains(fullKey) {
        let normalized = value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if raw == "true" || normalized == "private"
          || (fullKey.hasSuffix("visibility") && normalized == "unlisted")
        {
          isPrivate = true
        }
      }
      if fullKey == "extra", raw.hasPrefix("{") {
        // Conservative handling of inline extra tables, including quoted keys.
        let pattern =
          #"(?:[\"']?(?:private|visibility)[\"']?)\s*=\s*(true\b|\"(?:\\.|[^\"\\])*\"|'[^']*')"#
        if let expression = try? NSRegularExpression(pattern: pattern) {
          let source = raw as NSString
          for match in expression.matches(
            in: raw, range: NSRange(location: 0, length: source.length))
          {
            let value = source.substring(with: match.range(at: 1))
            if value == "true"
              || ["private", "unlisted"].contains(
                Self.scalar(value)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                  ?? "")
            {
              isPrivate = true
            }
          }
        }
      }
    }
  }

  private static func key(_ text: String) -> String {
    text.split(separator: ".").map {
      let part = String($0).trimmingCharacters(in: .whitespaces)
      return scalar(part) ?? part
    }.joined(separator: ".")
  }

  private static func scalar(_ raw: String) -> String? {
    if raw.hasPrefix("\"\"\""), raw.hasSuffix("\"\"\""), raw.count >= 6 {
      var inner = String(raw.dropFirst(3).dropLast(3))
      if inner.hasPrefix("\n") { inner.removeFirst() }
      inner = inner.replacingOccurrences(
        of: #"\\[ \t]*\n\s*"#, with: "", options: .regularExpression
      )
      return basicString(inner)
    }
    if raw.hasPrefix("'''"), raw.hasSuffix("'''"), raw.count >= 6 {
      let inner = String(raw.dropFirst(3).dropLast(3))
      return inner.hasPrefix("\n") ? String(inner.dropFirst()) : inner
    }
    if raw.hasPrefix("\""), raw.hasSuffix("\""), !raw.hasPrefix("\"\"\"") {
      return basicString(String(raw.dropFirst().dropLast()))
    }
    if raw.hasPrefix("'"), raw.hasSuffix("'"), !raw.hasPrefix("'''") {
      return String(raw.dropFirst().dropLast())
    }
    return nil
  }

  private static func basicString(_ raw: String) -> String? {
    var iterator = raw.makeIterator()
    var result = ""
    while let character = iterator.next() {
      guard character == "\\" else {
        result.append(character)
        continue
      }
      guard let escape = iterator.next() else { return nil }
      switch escape {
      case "b": result.append("\u{08}")
      case "t": result.append("\t")
      case "n": result.append("\n")
      case "f": result.append("\u{0C}")
      case "r": result.append("\r")
      case "\"": result.append("\"")
      case "\\": result.append("\\")
      case "u", "U":
        var hex = ""
        for _ in 0..<(escape == "u" ? 4 : 8) {
          guard let digit = iterator.next(), digit.isHexDigit else { return nil }
          hex.append(digit)
        }
        guard let value = UInt32(hex, radix: 16), let scalar = UnicodeScalar(value) else {
          return nil
        }
        result.unicodeScalars.append(scalar)
      default: return nil
      }
    }
    return result
  }

  private static func withoutComment(_ text: String) -> String {
    var quote: Character?
    var escaped = false
    for index in text.indices {
      let character = text[index]
      if escaped {
        escaped = false
        continue
      }
      if quote == "\"", character == "\\" {
        escaped = true
        continue
      }
      if let current = quote {
        if character == current { quote = nil }
      } else if character == "\"" || character == "'" {
        quote = character
      } else if character == "#" {
        return String(text[..<index])
      }
    }
    return text
  }
}
