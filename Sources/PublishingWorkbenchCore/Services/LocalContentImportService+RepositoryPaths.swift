import Foundation
import PublishingCoreSupport
import PublishingDomainContracts
import PublishingMarkdownCore
import RepoPressCore

extension LocalContentImportService {
  func repositoryRelativePath(rootURL: URL, fileURL: URL) -> String? {
    let rootPath = rootURL.standardizedFileURL.path
    let filePath = fileURL.standardizedFileURL.path
    guard filePath.hasPrefix(rootPath + "/") else {
      return nil
    }
    return String(filePath.dropFirst(rootPath.count + 1)).normalizedRelativePath()
  }

  func safeMarkdownRepositoryPath(_ repositoryPath: String, profile: SiteProfile) -> String? {
    let literalPath = repositoryPath.trimmedForPublishing
    guard !literalPath.isEmpty,
      !literalPath.hasPrefix("/"),
      !literalPath.contains("\\"),
      !literalPath.contains("://")
    else {
      return nil
    }

    let normalizedPath = literalPath.normalizedRelativePath()
    let pathComponents = normalizedPath.split(separator: "/")
    let pathExtension = (normalizedPath as NSString).pathExtension.lowercased()
    guard !normalizedPath.isEmpty,
      !pathComponents.contains(".."),
      ["md", "markdown", "mdx"].contains(pathExtension)
    else {
      return nil
    }

    return isImportableArticleRepositoryPath(normalizedPath, profile: profile)
      ? normalizedPath : nil
  }

  public func isImportableArticleRepositoryPath(
    _ repositoryPath: String,
    profile: SiteProfile
  ) -> Bool {
    let normalizedPath = repositoryPath.normalizedRelativePath()
    let pathExtension = (normalizedPath as NSString).pathExtension.lowercased()
    guard ["md", "markdown", "mdx"].contains(pathExtension) else {
      return false
    }

    return ArticleRepositoryPathPolicy(profile: profile).accepts(normalizedPath)
  }

  func isRoundTripConsistent(
    _ draft: ArticleDraft,
    sourceRepositoryPath: String,
    profile: SiteProfile
  ) -> Bool {
    profile.markdownPath(for: draft).normalizedRelativePath()
      == sourceRepositoryPath.normalizedRelativePath()
  }

  func roundTripIssue(
    repositoryPath: String,
    profile: SiteProfile
  ) -> LocalContentImportIssue {
    LocalContentImportIssue(
      path: repositoryPath,
      kind: .invalidPath,
      message: "文章路径与当前站点发布规则不一致，已跳过以避免覆盖 \(profile.markdownPathPattern)。"
    )
  }

  func isRegularFile(at url: URL) -> Bool {
    (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
  }

  struct ImportedMarkdownImageReference {
    var altText: String
    var path: String
  }

  struct ParsedImportDocument {
    var values: [String: [String]]
    var body: String
    var imageReferences: [ImportedMarkdownImageReference]
    var frontMatter: ImportedFrontMatter?
  }

  func markdownImageReferences(in markdown: String) -> [ImportedMarkdownImageReference] {
    imageReferenceScanObserver?()
    let pattern = MarkdownPatterns.imagePattern
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }

    let range = NSRange(markdown.startIndex..<markdown.endIndex, in: markdown)
    let references: [ImportedMarkdownImageReference] = regex.matches(in: markdown, range: range)
      .compactMap { match in
        guard
          let altRange = Range(match.range(at: 1), in: markdown),
          let pathRange = Range(match.range(at: 2), in: markdown),
          let imagePath = markdownImagePath(String(markdown[pathRange]))
        else {
          return nil
        }

        return ImportedMarkdownImageReference(
          altText: cleanScalar(String(markdown[altRange])),
          path: imagePath
        )
      }
    return references
      + MarkdownImageSource.occurrences(in: markdown).compactMap { occurrence in
        guard occurrence.image.widthPercent != nil,
          let path = markdownImagePath("<\(occurrence.image.reference)>")
        else { return nil }
        return ImportedMarkdownImageReference(altText: occurrence.image.altText, path: path)
      }
  }

  func importedCoverPath(_ values: [String: [String]]) -> String? {
    values["cover"]?.first?.nilIfEmpty
      ?? values["image"]?.first?.nilIfEmpty
      ?? values["socialimage"]?.first?.nilIfEmpty
      ?? values["og_preview_img"]?.first?.nilIfEmpty
  }

  func attachmentMetadata(
    imagePath: String,
    altText: String,
    rootURL: URL,
    articleRepositoryPath: String,
    profile: SiteProfile
  ) -> DraftAttachment? {
    let publishPath = imagePath.trimmedForPublishing
    guard !publishPath.isEmpty else {
      return nil
    }

    guard
      let repositoryPath = imageRepositoryPath(
        publishPath: publishPath,
        rootURL: rootURL,
        articleRepositoryPath: articleRepositoryPath,
        profile: profile
      )
    else {
      return nil
    }
    let sourceURL = rootURL.appendingPathComponent(repositoryPath)
    let sourceFilePath: String?
    if fileManager.fileExists(atPath: sourceURL.path) {
      guard
        let safeSourceURL = canonicalRepositoryDescendant(
          candidateURL: sourceURL,
          rootURL: rootURL
        ), isRegularFile(at: safeSourceURL)
      else {
        return nil
      }
      sourceFilePath = safeSourceURL.path
    } else {
      sourceFilePath = nil
    }
    let byteSize = sourceFilePath.map { fileByteSize(at: URL(fileURLWithPath: $0)) } ?? 0
    let filename =
      filenameFromImagePath(repositoryPath) ?? filenameFromImagePath(publishPath) ?? "image"

    return DraftAttachment(
      originalFilename: filename,
      relativePublishPath: publishPath,
      repositoryPath: repositoryPath,
      altText: altText,
      byteSize: byteSize,
      sourceFilePath: sourceFilePath
    )
  }

  func imageRepositoryPath(
    publishPath: String,
    rootURL: URL,
    articleRepositoryPath: String,
    profile: SiteProfile
  ) -> String? {
    let filePath = imageFilePathComponent(publishPath)
    let assetRoot = profile.assetRoot.normalizedRelativePath()
    var candidates: [String] = []

    if publishPath.hasPrefix("/") {
      let absolutePath = filePath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        .normalizedRelativePath()
      if !assetRoot.isEmpty, absolutePath == assetRoot || absolutePath.hasPrefix(assetRoot + "/") {
        candidates.append(absolutePath)
      } else if !assetRoot.isEmpty {
        candidates.append((assetRoot + "/" + absolutePath).normalizedRelativePath())
      }
      if profile.isPrivateContentPath(articleRepositoryPath), !absolutePath.isEmpty {
        candidates.append(
          (SiteProfile.privateContentRoot + "/" + absolutePath).normalizedRelativePath()
        )
      }
      candidates.append(absolutePath)
    } else {
      let normalized = filePath.normalizedRelativePath()
      candidates.append(normalized)

      let articleDirectory =
        articleRepositoryPath
        .normalizedRelativePath()
        .split(separator: "/")
        .dropLast()
        .map(String.init)
        .joined(separator: "/")
      if !articleDirectory.isEmpty {
        if let resolved = resolvedRepositoryRelativePath(
          baseDirectory: articleDirectory,
          relativePath: filePath
        ) {
          candidates.append(resolved)
        } else {
          candidates.append((articleDirectory + "/" + normalized).normalizedRelativePath())
        }
      }
    }

    let safeCandidates = candidates.compactMap(safeImageRepositoryPath)
    return safeCandidates.first { candidate in
      let candidateURL = rootURL.appendingPathComponent(candidate)
      guard fileManager.fileExists(atPath: candidateURL.path) else { return false }
      return canonicalRepositoryDescendant(candidateURL: candidateURL, rootURL: rootURL) != nil
    } ?? safeCandidates.first
  }

  func resolvedRepositoryRelativePath(baseDirectory: String, relativePath: String) -> String? {
    let trimmed = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty,
      !trimmed.hasPrefix("/"),
      !trimmed.contains("\\"),
      !trimmed.contains("\0")
    else {
      return nil
    }
    var stack =
      baseDirectory
      .split(separator: "/", omittingEmptySubsequences: true)
      .map(String.init)
    guard !stack.contains(".."), !stack.contains(".") else { return nil }
    for rawSegment in trimmed.split(separator: "/", omittingEmptySubsequences: true) {
      let segment = String(rawSegment)
      if segment == "." {
        continue
      }
      if segment == ".." {
        guard !stack.isEmpty else { return nil }
        stack.removeLast()
        continue
      }
      stack.append(segment)
    }
    guard !stack.isEmpty else { return nil }
    return stack.joined(separator: "/")
  }

  func safeImageRepositoryPath(_ rawValue: String) -> String? {
    let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !value.isEmpty,
      !value.hasPrefix("/"),
      !value.contains("\\"),
      !value.contains("\0")
    else {
      return nil
    }
    let components = value.split(separator: "/", omittingEmptySubsequences: false)
    guard !components.contains(where: { $0 == ".." }) else {
      return nil
    }
    let normalized = value.normalizedRelativePath()
    let normalizedComponents = normalized.split(separator: "/", omittingEmptySubsequences: false)
    guard !normalized.isEmpty,
      !normalized.hasPrefix("/"),
      !normalizedComponents.contains(where: { $0 == ".." })
    else {
      return nil
    }
    return normalized
  }

  func canonicalRepositoryDescendant(candidateURL: URL, rootURL: URL) -> URL? {
    let canonicalRoot = rootURL.standardizedFileURL.resolvingSymlinksInPath()
    let canonicalCandidate = candidateURL.standardizedFileURL.resolvingSymlinksInPath()
    let rootPath = canonicalRoot.path.hasSuffix("/") ? canonicalRoot.path : canonicalRoot.path + "/"
    guard canonicalCandidate.path.hasPrefix(rootPath) else {
      return nil
    }
    return canonicalCandidate
  }

  func imageFilePathComponent(_ path: String) -> String {
    let withoutFragment =
      path.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(
        String.init) ?? path
    return withoutFragment.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
      .first.map(String.init) ?? withoutFragment
  }

  func filenameFromImagePath(_ path: String) -> String? {
    URL(fileURLWithPath: imageFilePathComponent(path)).lastPathComponent.nilIfEmpty
  }

  func fileByteSize(at url: URL) -> Int64 {
    let attributes = try? fileManager.attributesOfItem(atPath: url.path)
    return (attributes?[.size] as? NSNumber)?.int64Value ?? 0
  }

  func slugFromPath(_ path: String) -> String? {
    let stem = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
    let pattern = #"^\d{4}-\d{2}-\d{2}-(.+)$"#
    if let regex = try? NSRegularExpression(pattern: pattern),
      let match = regex.firstMatch(
        in: stem, range: NSRange(stem.startIndex..<stem.endIndex, in: stem)),
      let range = Range(match.range(at: 1), in: stem)
    {
      return String(stem[range]).nilIfEmpty
    }
    return stem.nilIfEmpty
  }

  func dateFromPath(_ path: String) -> Date? {
    let stem = URL(fileURLWithPath: path).lastPathComponent
    let pattern = #"^(\d{4})-(\d{2})-(\d{2})-"#
    guard let regex = try? NSRegularExpression(pattern: pattern),
      let match = regex.firstMatch(
        in: stem, range: NSRange(stem.startIndex..<stem.endIndex, in: stem)),
      match.numberOfRanges == 4,
      let yearRange = Range(match.range(at: 1), in: stem),
      let monthRange = Range(match.range(at: 2), in: stem),
      let dayRange = Range(match.range(at: 3), in: stem)
    else {
      return nil
    }

    var components = DateComponents()
    components.calendar = Calendar(identifier: .gregorian)
    components.timeZone = TimeZone(secondsFromGMT: 0)
    components.year = Int(stem[yearRange])
    components.month = Int(stem[monthRange])
    components.day = Int(stem[dayRange])
    return components.date
  }

  func humanizedTitle(from path: String) -> String {
    let stem = slugFromPath(path) ?? "未命名文章"
    return
      stem
      .replacingOccurrences(of: "-", with: " ")
      .replacingOccurrences(of: "_", with: " ")
      .nilIfEmpty ?? "未命名文章"
  }
}
