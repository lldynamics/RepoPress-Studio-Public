import Foundation
import PublishingCoreSupport
import PublishingDomainContracts
import PublishingMarkdownCore
import RepoPressCore

public struct LocalContentImportService: Sendable {
  static let maximumMarkdownDocumentByteCount = 16 * 1024 * 1024

  let fileSystem: SendableFileManager
  let contentIndexStore: LocalContentImportIndexStore?
  let frontMatterParseObserver: (@Sendable () -> Void)?
  let imageReferenceScanObserver: (@Sendable () -> Void)?

  var fileManager: FileManager { fileSystem.value }

  public init(
    fileManager: FileManager = .default,
    contentIndexDirectoryURL: URL? = nil,
    isContentIndexEnabled: Bool = true
  ) {
    self.init(
      fileManager: fileManager,
      contentIndexDirectoryURL: contentIndexDirectoryURL,
      isContentIndexEnabled: isContentIndexEnabled,
      frontMatterParseObserver: nil,
      imageReferenceScanObserver: nil
    )
  }

  init(
    fileManager: FileManager,
    contentIndexDirectoryURL: URL?,
    isContentIndexEnabled: Bool,
    frontMatterParseObserver: (@Sendable () -> Void)?,
    imageReferenceScanObserver: (@Sendable () -> Void)?
  ) {
    self.fileSystem = SendableFileManager(fileManager)
    self.contentIndexStore =
      isContentIndexEnabled
      ? LocalContentImportIndexStore(
        fileManager: fileManager,
        directoryURL: contentIndexDirectoryURL
      )
      : nil
    self.frontMatterParseObserver = frontMatterParseObserver
    self.imageReferenceScanObserver = imageReferenceScanObserver
  }

  public func importDrafts(profile: SiteProfile) -> LocalContentImportResult {
    importDrafts(profile: profile, cancellationCheck: {})
  }

  public func importDrafts(
    profile: SiteProfile,
    repositoryPaths: [String]
  ) -> LocalContentImportResult {
    importDrafts(
      profile: profile,
      repositoryPaths: repositoryPaths,
      cancellationCheck: {}
    )
  }

  public func importDraftsAsync(profile: SiteProfile) async throws -> LocalContentImportResult {
    let service = self
    let task = Task.detached(priority: .userInitiated) {
      try service.importDrafts(
        profile: profile,
        excludingRepositoryPaths: [],
        cancellationCheck: { try Task.checkCancellation() }
      )
    }
    return try await withTaskCancellationHandler {
      try await task.value
    } onCancel: {
      task.cancel()
    }
  }

  public func importMissingDraftsAsync(
    profile: SiteProfile,
    excludingRepositoryPaths: Set<String>
  ) async throws -> LocalContentImportResult {
    let normalizedExcludedPaths = Set(
      excludingRepositoryPaths.map { $0.normalizedRelativePath() }
    )
    let service = self
    let task = Task.detached(priority: .utility) {
      try service.importDrafts(
        profile: profile,
        excludingRepositoryPaths: normalizedExcludedPaths,
        cancellationCheck: { try Task.checkCancellation() }
      )
    }
    return try await withTaskCancellationHandler {
      try await task.value
    } onCancel: {
      task.cancel()
    }
  }

  public func importDraftsAsync(
    profile: SiteProfile,
    repositoryPaths: [String]
  ) async throws -> LocalContentImportResult {
    let service = self
    let task = Task.detached(priority: .userInitiated) {
      try service.importDrafts(
        profile: profile,
        repositoryPaths: repositoryPaths,
        cancellationCheck: { try Task.checkCancellation() }
      )
    }
    return try await withTaskCancellationHandler {
      try await task.value
    } onCancel: {
      task.cancel()
    }
  }

  public func importDraft(profile: SiteProfile, repositoryPath: String) -> LocalContentImportResult
  {
    guard
      let result = profile.withLocalRepositoryRootAccess({ rootURL in
        importDraft(rootURL: rootURL, repositoryPath: repositoryPath, profile: profile)
      })
    else {
      return LocalContentImportResult(importedDrafts: [], skippedPaths: [repositoryPath])
    }

    return result
  }

  public func importDraft(
    document: String,
    repositoryPath: String,
    profile: SiteProfile,
    repositorySHA: String? = nil
  ) -> LocalContentImportResult {
    guard
      let result = profile.withLocalRepositoryRootAccess({ rootURL in
        importDraft(
          document: document,
          rootURL: rootURL,
          repositoryPath: repositoryPath,
          profile: profile,
          repositorySHA: repositorySHA
        )
      })
    else {
      return LocalContentImportResult(importedDrafts: [], skippedPaths: [repositoryPath])
    }

    return result
  }

  /// Parses one already-read local project document without repository reads/writes.
  /// It carries the original UTF-8 byte digest for CAS and the normalized
  /// draft-rendering digest for independent editor comparisons.
  public func parseProjectDocument(
    _ document: String,
    repositoryPath: String,
    rootURL: URL,
    profile: SiteProfile,
    preserveZolaLeafBundlePath: Bool = false
  ) throws -> ArticleDraft {
    let recoveryPath =
      preserveZolaLeafBundlePath && profile.siteKind == .zola
      && SiteProfile.isRecoverableZolaLeafBundlePath(repositoryPath)
    guard !preserveZolaLeafBundlePath || recoveryPath,
      let safePath = recoveryPath
        ? repositoryPath
        : safeMarkdownRepositoryPath(repositoryPath, profile: profile)
    else {
      throw LocalContentImportProjectDocumentError.invalidRepositoryPath(repositoryPath)
    }
    var importedDraft = draft(
      from: document,
      rootURL: rootURL,
      fileURL: rootURL.appendingPathComponent(safePath),
      repositoryPath: safePath,
      profile: profile
    )
    if recoveryPath { importedDraft.preservesZolaLeafBundlePath = true }
    guard isRoundTripConsistent(importedDraft, sourceRepositoryPath: safePath, profile: profile)
    else {
      throw LocalContentImportProjectDocumentError.roundTripPathMismatch(safePath)
    }
    return importedDraft
  }

  func importDrafts(rootURL: URL, profile: SiteProfile) -> LocalContentImportResult {
    importDrafts(rootURL: rootURL, profile: profile, cancellationCheck: {})
  }

  private func importDrafts(
    profile: SiteProfile,
    excludingRepositoryPaths: Set<String> = [],
    cancellationCheck: () throws -> Void
  ) rethrows -> LocalContentImportResult {
    guard
      let result = try profile.withLocalRepositoryRootAccess({ rootURL in
        try importDrafts(
          rootURL: rootURL,
          profile: profile,
          excludingRepositoryPaths: excludingRepositoryPaths,
          cancellationCheck: cancellationCheck
        )
      })
    else {
      return LocalContentImportResult(
        importedDrafts: [],
        skippedPaths: [],
        issues: [
          LocalContentImportIssue(
            path: profile.contentRoot,
            kind: .repositoryAccessUnavailable,
            message: "无法访问站点本地仓库。"
          )
        ]
      )
    }
    return result
  }

  private func importDrafts(
    rootURL: URL,
    profile: SiteProfile,
    excludingRepositoryPaths: Set<String> = [],
    cancellationCheck: () throws -> Void
  ) rethrows -> LocalContentImportResult {
    try cancellationCheck()
    var importedDrafts: [ArticleDraft] = []
    var skippedPaths: [String] = []
    var issues: [LocalContentImportIssue] = []
    var isDirectory: ObjCBool = false
    guard fileManager.fileExists(atPath: rootURL.path, isDirectory: &isDirectory),
      isDirectory.boolValue
    else {
      return LocalContentImportResult(
        importedDrafts: [],
        skippedPaths: [],
        issues: [
          LocalContentImportIssue(
            path: rootURL.path,
            kind: .repositoryAccessUnavailable,
            message: "无法访问站点本地仓库。"
          )
        ]
      )
    }
    let contentIndex = contentIndexStore?.snapshot(profile: profile, rootURL: rootURL)
    var refreshedIndexEntries: [String: LocalContentImportIndexEntry] = [:]

    let pathPolicy = ArticleRepositoryPathPolicy(profile: profile)
    let importRoots = pathPolicy.scanRoots

    for importRoot in importRoots {
      try cancellationCheck()
      let importRootURL =
        importRoot.isEmpty
        ? rootURL
        : rootURL.appendingPathComponent(importRoot, isDirectory: true)
      guard
        let enumerator = fileManager.enumerator(
          at: importRootURL,
          includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
          options: [.skipsHiddenFiles, .skipsPackageDescendants]
        )
      else {
        continue
      }

      for case let fileURL as URL in enumerator {
        try cancellationCheck()
        if importRoot.isEmpty,
          fileURL.lastPathComponent == "node_modules",
          (try? fileURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        {
          enumerator.skipDescendants()
          continue
        }
        guard ["md", "markdown", "mdx"].contains(fileURL.pathExtension.lowercased()) else {
          continue
        }

        guard let repositoryPath = repositoryRelativePath(rootURL: rootURL, fileURL: fileURL) else {
          skippedPaths.append(fileURL.path)
          issues.append(
            LocalContentImportIssue(
              path: fileURL.path,
              kind: .invalidPath,
              message: "文件无法转换为仓库内相对路径。"
            )
          )
          continue
        }

        // This must run before exclusion and cache handling. Otherwise an old
        // cache entry can resurrect a section page after the profile policy is
        // tightened.
        guard pathPolicy.accepts(repositoryPath) else {
          continue
        }

        guard !excludingRepositoryPaths.contains(repositoryPath.normalizedRelativePath()) else {
          if let cached = contentIndex?.entries[repositoryPath],
            cached.isCurrent(rootURL: rootURL, sourceURL: fileURL)
          {
            refreshedIndexEntries[repositoryPath] = cached
          }
          continue
        }

        guard canonicalRepositoryDescendant(candidateURL: fileURL, rootURL: rootURL) != nil,
          isRegularFile(at: fileURL)
        else {
          skippedPaths.append(repositoryPath)
          issues.append(
            LocalContentImportIssue(
              path: repositoryPath,
              kind: .inaccessibleFile,
              message: "文件不可访问、不是普通文件或超出仓库边界。"
            )
          )
          continue
        }

        if let cached = contentIndex?.entries[repositoryPath],
          cached.isCurrent(rootURL: rootURL, sourceURL: fileURL),
          isRoundTripConsistent(
            cached.draft, sourceRepositoryPath: repositoryPath, profile: profile)
        {
          importedDrafts.append(cached.draft)
          refreshedIndexEntries[repositoryPath] = cached
          continue
        }

        let sourceMetadataBeforeRead = LocalContentImportFileMetadata.read(
          from: fileURL,
          includingContentSample: true
        )
        do {
          let document = try BoundedFileReader.utf8String(
            relativePath: repositoryPath,
            under: rootURL,
            maximumByteCount: Self.maximumMarkdownDocumentByteCount
          )
          let parsedDocument = parseImportDocument(document)
          let importedDraft = draft(
            from: parsedDocument,
            rootURL: rootURL,
            fileURL: fileURL,
            repositoryPath: repositoryPath,
            profile: profile,
            projectFileContentDigest: ArticleDraft.repositoryDocumentDigest(document)
          )
          guard
            isRoundTripConsistent(
              importedDraft,
              sourceRepositoryPath: repositoryPath,
              profile: profile
            )
          else {
            skippedPaths.append(repositoryPath)
            issues.append(roundTripIssue(repositoryPath: repositoryPath, profile: profile))
            continue
          }
          importedDrafts.append(importedDraft)
          if isCacheableImportedDraft(importedDraft, parsedDocument: parsedDocument),
            let sourceMetadataBeforeRead,
            let entry = contentIndexStore?.entry(
              draft: importedDraft,
              sourceURL: fileURL,
              rootURL: rootURL,
              expectedSourceMetadata: sourceMetadataBeforeRead
            )
          {
            refreshedIndexEntries[repositoryPath] = entry
          }
        } catch {
          skippedPaths.append(repositoryPath)
          issues.append(
            LocalContentImportIssue(
              path: repositoryPath,
              kind: .unreadableDocument,
              message: error.localizedDescription
            )
          )
        }
      }
    }

    if var contentIndex, contentIndex.entries != refreshedIndexEntries {
      contentIndex.entries = refreshedIndexEntries
      contentIndexStore?.save(contentIndex)
    }

    return LocalContentImportResult(
      importedDrafts: importedDrafts.sorted {
        if $0.date == $1.date {
          return ($0.repositoryPath ?? "").localizedCaseInsensitiveCompare($1.repositoryPath ?? "")
            == .orderedAscending
        }
        return $0.date > $1.date
      },
      skippedPaths: skippedPaths.sorted(),
      issues: issues.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    )
  }

  private func importDrafts(
    profile: SiteProfile,
    repositoryPaths: [String],
    cancellationCheck: () throws -> Void
  ) rethrows -> LocalContentImportResult {
    guard
      let result = try profile.withLocalRepositoryRootAccess({ rootURL in
        try importDrafts(
          rootURL: rootURL,
          repositoryPaths: repositoryPaths,
          profile: profile,
          cancellationCheck: cancellationCheck
        )
      })
    else {
      return LocalContentImportResult(
        importedDrafts: [],
        skippedPaths: repositoryPaths,
        issues: repositoryPaths.map {
          LocalContentImportIssue(
            path: $0,
            kind: .repositoryAccessUnavailable,
            message: "无法访问站点本地仓库。"
          )
        }
      )
    }
    return result
  }

  func importDrafts(
    rootURL: URL,
    repositoryPaths: [String],
    profile: SiteProfile
  ) -> LocalContentImportResult {
    importDrafts(
      rootURL: rootURL,
      repositoryPaths: repositoryPaths,
      profile: profile,
      cancellationCheck: {}
    )
  }

  private func importDrafts(
    rootURL: URL,
    repositoryPaths: [String],
    profile: SiteProfile,
    cancellationCheck: () throws -> Void
  ) rethrows -> LocalContentImportResult {
    var importedDrafts: [ArticleDraft] = []
    var skippedPaths: [String] = []
    var issues: [LocalContentImportIssue] = []
    for path in repositoryPaths {
      try cancellationCheck()
      let result = importDraft(rootURL: rootURL, repositoryPath: path, profile: profile)
      importedDrafts.append(contentsOf: result.importedDrafts)
      skippedPaths.append(contentsOf: result.skippedPaths)
      issues.append(contentsOf: result.issues)
    }
    return LocalContentImportResult(
      importedDrafts: importedDrafts,
      skippedPaths: skippedPaths,
      issues: issues
    )
  }

  func importDraft(rootURL: URL, repositoryPath: String, profile: SiteProfile)
    -> LocalContentImportResult
  {
    guard let safePath = safeMarkdownRepositoryPath(repositoryPath, profile: profile) else {
      return LocalContentImportResult(
        importedDrafts: [],
        skippedPaths: [repositoryPath],
        issues: [
          LocalContentImportIssue(
            path: repositoryPath,
            kind: .invalidPath,
            message: "路径不是站点内容目录中的安全 Markdown 路径。"
          )
        ]
      )
    }

    let fileURL = rootURL.appendingPathComponent(safePath)
    guard canonicalRepositoryDescendant(candidateURL: fileURL, rootURL: rootURL) != nil,
      isRegularFile(at: fileURL)
    else {
      return LocalContentImportResult(
        importedDrafts: [],
        skippedPaths: [safePath],
        issues: [
          LocalContentImportIssue(
            path: safePath,
            kind: .inaccessibleFile,
            message: "文件不可访问、不是普通文件或超出仓库边界。"
          )
        ]
      )
    }

    do {
      let document = try BoundedFileReader.utf8String(
        relativePath: safePath,
        under: rootURL,
        maximumByteCount: Self.maximumMarkdownDocumentByteCount
      )
      let importedDraft = draft(
        from: document,
        rootURL: rootURL,
        fileURL: fileURL,
        repositoryPath: safePath,
        profile: profile
      )
      guard
        isRoundTripConsistent(
          importedDraft,
          sourceRepositoryPath: safePath,
          profile: profile
        )
      else {
        return LocalContentImportResult(
          importedDrafts: [],
          skippedPaths: [safePath],
          issues: [roundTripIssue(repositoryPath: safePath, profile: profile)]
        )
      }
      return LocalContentImportResult(importedDrafts: [importedDraft], skippedPaths: [])
    } catch {
      return LocalContentImportResult(
        importedDrafts: [],
        skippedPaths: [safePath],
        issues: [
          LocalContentImportIssue(
            path: safePath,
            kind: .unreadableDocument,
            message: error.localizedDescription
          )
        ]
      )
    }
  }

  func importDraft(
    document: String,
    rootURL: URL,
    repositoryPath: String,
    profile: SiteProfile,
    repositorySHA: String? = nil
  ) -> LocalContentImportResult {
    guard let safePath = safeMarkdownRepositoryPath(repositoryPath, profile: profile) else {
      return LocalContentImportResult(importedDrafts: [], skippedPaths: [repositoryPath])
    }

    let fileURL = rootURL.appendingPathComponent(safePath)
    let importedDraft = draft(
      from: document,
      rootURL: rootURL,
      fileURL: fileURL,
      repositoryPath: safePath,
      profile: profile,
      repositorySHA: repositorySHA
    )
    guard
      isRoundTripConsistent(
        importedDraft,
        sourceRepositoryPath: safePath,
        profile: profile
      )
    else {
      return LocalContentImportResult(
        importedDrafts: [],
        skippedPaths: [safePath],
        issues: [roundTripIssue(repositoryPath: safePath, profile: profile)]
      )
    }
    return LocalContentImportResult(importedDrafts: [importedDraft], skippedPaths: [])
  }

}
