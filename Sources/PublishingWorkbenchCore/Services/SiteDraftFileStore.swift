import Foundation
import PublishingCoreSupport
import PublishingGitCore
import PublishingMarkdownCore
import os

public enum SiteDraftFileStoreError: LocalizedError, Equatable {
  case generalDraftCannotBeWritten
  case projectFileChangedExternally(String)
  case frontMatterRecoveryRequired

  public var errorDescription: String? {
    switch self {
    case .generalDraftCannotBeWritten:
      return CoreL10n.text("仅本地草稿只保存在软件中；请使用导出功能选择保存位置。")
    case .frontMatterRecoveryRequired:
      return CoreL10n.text("文章元数据需要恢复；已停止写入，请重新导入原始文章，以免丢失分类、标签或自定义字段。")
    case .projectFileChangedExternally(let path):
      return CoreL10n.format(
        "项目文件已被其他软件或 Git 修改，已停止自动保存以避免覆盖：%@",
        path
      )
    }
  }
}

public struct SiteDraftFileWriteResult: Equatable, Sendable {
  public var repositoryPath: String
  public var writtenPaths: [String]

  public init(repositoryPath: String, writtenPaths: [String]) {
    self.repositoryPath = repositoryPath
    self.writtenPaths = writtenPaths
  }
}

/// Serializes live draft writes so rapid edits cannot leave an older path
/// behind when a draft's slug or date changes.
public final class SiteDraftFileStore: Sendable {
  private struct DraftSiteKey: Hashable, Sendable {
    let draftID: UUID
    let profileID: UUID
  }

  private struct RepositoryFileBaseline: Sendable {
    let repositoryPath: String
    let contentDigest: String
  }

  private let packageBuilder: PublishPackageBuilder
  private let previewService: LocalPublishPreviewService
  private let moveJournalURL: URL?
  private let managedAttachmentRootURL: URL
  private let latestRepositoryBaselines = OSAllocatedUnfairLock<
    [DraftSiteKey: RepositoryFileBaseline]
  >(initialState: [:])

  public init(
    packageBuilder: PublishPackageBuilder = PublishPackageBuilder(),
    previewService: LocalPublishPreviewService = LocalPublishPreviewService(),
    moveJournalURL: URL? = nil,
    managedAttachmentRootURL: URL = ManagedAttachmentFileStore.defaultRootDirectoryURL()
  ) {
    self.packageBuilder = packageBuilder
    self.previewService = previewService
    self.moveJournalURL = moveJournalURL
    self.managedAttachmentRootURL = managedAttachmentRootURL
  }

  public func write(
    draft: ArticleDraft,
    profile: SiteProfile
  ) throws -> SiteDraftFileWriteResult {
    try write(draft: draft, profile: profile, restoring: nil)
  }

  func write(
    draft: ArticleDraft, profile: SiteProfile, restoring applied: AppliedDraftPromotion?
  ) throws -> SiteDraftFileWriteResult {
    guard !draft.isGeneralDraft else {
      throw SiteDraftFileStoreError.generalDraftCannotBeWritten
    }
    guard FrontMatterRenderer().preservationIssue(draft: draft, profile: profile) == nil else {
      throw SiteDraftFileStoreError.frontMatterRecoveryRequired
    }
    guard let repositoryRootURL = profile.localRepositoryRootURL else {
      throw LocalPublishPreviewError.missingRepositoryRoot
    }

    return try previewService.withRepositoryWriteLock(at: repositoryRootURL, profile: profile) {
      // An interrupted write can temporarily expose content that does not
      // match the draft binding. Recover it before comparing the baseline.
      try previewService.recoverInterruptedTransactionWhileLocked(at: repositoryRootURL)
      return try writeAfterRecovery(
        draft: draft, profile: profile, root: repositoryRootURL, restoring: applied)
    }
  }

  private func writeAfterRecovery(
    draft: ArticleDraft, profile: SiteProfile, root: URL, restoring applied: AppliedDraftPromotion?
  ) throws -> SiteDraftFileWriteResult {
    let key = DraftSiteKey(draftID: draft.id, profileID: profile.id)
    let draftBaseline = repositoryFileBaseline(for: draft, profile: profile)
    let expectedBaseline = draftBaseline ?? latestRepositoryBaselines.withLock { $0[key] }
    var preparedDraft = draft
    if draftBaseline == nil, let expectedBaseline {
      preparedDraft.recordProjectFile(
        profile: profile,
        repositoryPath: expectedBaseline.repositoryPath,
        renderedContentDigest: expectedBaseline.contentDigest
      )
    }

    var package = packageBuilder.build(draft: preparedDraft, profile: profile)
    if let applied {
      // Restore only this article through the same baseline check, repository
      // lock and atomic preview writer as a normal save. Do not replay assets.
      guard draft.id == applied.ready.id, draft.articleState == .draft,
        applied.binding.identity == DraftRepositoryIdentity(profile: profile),
        applied.binding.repositoryPath == package.markdownPath,
        applied.binding.projectFileContentDigest
          == ArticleDraft.repositoryDocumentDigest(applied.original),
        let draftBaseline, draftBaseline.repositoryPath == package.markdownPath,
        draftBaseline.contentDigest == applied.ready.repositoryBinding?.projectFileContentDigest,
        var article = package.markdownFile, article.operation == .upsert,
        article.repositoryPath == package.markdownPath
      else { throw SiteDraftFileStoreError.projectFileChangedExternally(package.markdownPath) }
      article.content = applied.original
      article.byteSize = Int64(applied.original.utf8.count)
      package.files = [article]
    } else {
      let autosaveImagePaths = try autosaveImageRepositoryPaths(
        draft: preparedDraft, profile: profile, root: root)
      package.files = package.files.filter {
        $0.kind == .markdown
          || ($0.kind == .image && autosaveImagePaths.contains($0.repositoryPath))
      }
    }
    guard
      let writtenDocument = package.files.first(where: {
        $0.operation == .upsert
          && $0.repositoryPath.normalizedRelativePath()
            == package.markdownPath.normalizedRelativePath()
      })?.content
    else {
      throw LocalPublishPreviewError.invalidPreview(package.markdownPath)
    }
    // Capture the destination baseline and carry it through to the actual
    // write.  The preview writer revalidates every target immediately before
    // mutation, so an external editor update between these operations fails
    // closed instead of being overwritten.  A moved draft's package includes
    // both the old deletion and new upsert, protecting both paths.
    let preview = previewService.preview(package: package, rootURL: root)
    try validateImageDestinations(in: preview)
    let markdownFiles = package.files.filter { $0.kind == .markdown }
    let isIdempotentWrite = try validateRepositoryBaseline(
      preview: preview,
      expectedBaseline: expectedBaseline,
      destinationPath: package.markdownPath,
      intendedDocument: writtenDocument,
      hasOnlyDestinationUpsert: markdownFiles.count == 1
        && markdownFiles.first?.operation == .upsert
        && markdownFiles.first?.repositoryPath.normalizedRelativePath()
          == package.markdownPath.normalizedRelativePath()
        && preview.fileDiffs.filter { $0.kind == .image }.allSatisfy { $0.status == .unchanged }
    )
    let finalPackage = package
    let writtenPaths: [String]
    if isIdempotentWrite || preview.fileDiffs.allSatisfy({ $0.status == .unchanged }) {
      writtenPaths = []
    } else {
      // Persist ownership before the disk transaction removes the old path.
      try latestRepositoryBaselines.withLock { _ in
        try recordMoves(package: finalPackage, profile: profile, root: root)
      }
      writtenPaths = try previewService.writeAfterRecoveryWhileLocked(
        package: finalPackage, rootURL: root, preview: preview, preservingUnchangedImages: true
      ).writtenPaths
    }
    latestRepositoryBaselines.withLock { baselines in
      baselines[key] = RepositoryFileBaseline(
        repositoryPath: finalPackage.markdownPath.normalizedRelativePath(),
        contentDigest: ArticleDraft.repositoryDocumentDigest(writtenDocument)
      )
    }
    return SiteDraftFileWriteResult(
      repositoryPath: package.markdownPath,
      writtenPaths: writtenPaths
    )
  }

  /// Only newly imported, app-owned images in this article's default Jinfang
  /// asset directory can join an autosave. Imported repository media, custom
  /// paths, videos, and attachments absent from the body retain the historical
  /// Markdown-only behavior.
  private func autosaveImageRepositoryPaths(
    draft: ArticleDraft, profile: SiteProfile, root: URL
  ) throws -> Set<String> {
    guard draft.siteProfileID == profile.id,
      profile.siteKind == .jinfang || profile.siteKind == .zola,
      profile.contentRoot == "content", profile.assetRoot == "static",
      profile.imagePathPattern == "static/images/{year}/{filename}",
      profile.publicImagePathPattern == "/images/{year}/{filename}",
      draft.repositoryBinding?.identity == nil
        || draft.repositoryBinding?.identity == DraftRepositoryIdentity(profile: profile)
    else { return [] }

    let managedRoot = managedAttachmentRootURL.standardizedFileURL
    let candidates = draft.attachments.filter { attachment in
      guard attachment.mediaKind == .image,
        ImageFileSupport.isSupportedImagePath(attachment.repositoryPath),
        attachment.repositorySHA?.trimmedForPublishing.nilIfEmpty == nil,
        attachment.remoteObjectKey == nil, attachment.remoteURL == nil,
        attachment.remoteETag == nil,
        let sourcePath = attachment.sourceFilePath,
        SiteProfile.jinfangArticleSections.contains(where: {
          attachment.repositoryPath.hasPrefix("static/" + $0 + "/")
        })
      else { return false }
      return URL(fileURLWithPath: sourcePath).standardizedFileURL.deletingLastPathComponent().path
        == managedRoot.appendingPathComponent(attachment.id.uuidString.lowercased()).path
    }
    // Most keystrokes have no newly managed site images. Do not scan body
    // references or probe the repository engine for those Markdown-only edits.
    guard !candidates.isEmpty, JinfangSiteRepository.matches(rootURL: root) else { return [] }
    let references = referencedImagePaths(in: draft.bodyMarkdown)
    return Set(
      try candidates.compactMap { attachment in
        guard let sourcePath = attachment.sourceFilePath,
          let planned = profile.jinfangDefaultImagePaths(
            filename: (attachment.repositoryPath as NSString).lastPathComponent, draft: draft),
          attachment.repositoryPath == planned.repositoryPath,
          attachment.relativePublishPath == planned.publicPath,
          references.contains(planned.publicPath)
        else { return nil }
        let source = URL(fileURLWithPath: sourcePath).standardizedFileURL
        let attachmentDirectory = managedRoot.appendingPathComponent(
          attachment.id.uuidString.lowercased(), isDirectory: true)
        // A replaced app-owned directory is an error, not permission to write
        // Markdown while silently dropping its image from the transaction.
        guard
          source.resolvingSymlinksInPath().deletingLastPathComponent().path
            == attachmentDirectory.resolvingSymlinksInPath().path,
          attachmentDirectory.resolvingSymlinksInPath().deletingLastPathComponent().path
            == managedRoot.resolvingSymlinksInPath().path
        else { throw LocalPublishPreviewError.unsafeSource(attachment.repositoryPath) }
        return attachment.repositoryPath
      })
  }

  private func referencedImagePaths(in markdown: String) -> Set<String> {
    var paths = Set(MarkdownImageSource.occurrences(in: markdown).map { $0.image.reference })
    // Keep inline images as well as the editor's standalone/layout images.
    // Code examples are not attachment references.
    if let regex = try? NSRegularExpression(pattern: MarkdownPatterns.complexImagePattern) {
      let text = markdown as NSString
      let codeRanges = MarkdownCodeRangeScanner.scan(markdown).allRanges
      for match in regex.matches(in: markdown, range: NSRange(location: 0, length: text.length))
      where !codeRanges.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) {
        if let image = MarkdownImageSource.parse(text.substring(with: match.range)) {
          paths.insert(image.reference)
        }
      }
    }
    return paths
  }

  /// Autosave may create an image or reuse identical bytes, but never replace
  /// a different file already present in the repository. The shared writer
  /// revalidates these preview baselines and sources before its transaction.
  private func validateImageDestinations(in preview: LocalPublishPreview) throws {
    for diff in preview.fileDiffs where diff.kind == .image {
      guard let baseline = diff.baselineState, let source = diff.sourceState else {
        throw LocalPublishPreviewError.invalidPreview(diff.path)
      }
      guard baseline == .missing || baseline == .fileDigest(source.sha256) else {
        throw SiteDraftFileStoreError.projectFileChangedExternally(diff.path)
      }
    }
  }

  public func writeAsync(
    draft: ArticleDraft,
    profile: SiteProfile
  ) async throws -> SiteDraftFileWriteResult {
    try await Task.detached(priority: .utility) {
      try self.write(draft: draft, profile: profile)
    }.value
  }

  private struct PendingMove: Codable {
    let draftID: UUID
    let identity: DraftRepositoryIdentity
    let rootPath: String
    let oldPath: String
    let head: String
    let treeEntry: String
  }

  private func moveGit(_ arguments: [String], root: URL) throws -> String {
    let result = GitCommandRunner().run(
      arguments, rootURL: root, preserveStandardOutputWhitespace: true)
    guard result.terminationStatus == 0, !result.didTimeOut, !result.wasOutputTruncated else {
      throw RepositoryWorktreePublishError.gitFailed(
        command: GitCommandRunner.redactedCommandDescription(arguments), output: result.output)
    }
    return result.standardOutput
  }

  private func recordMoves(
    package: PublishPackage, profile: SiteProfile, root: URL
  ) throws {
    guard let moveJournalURL else { return }
    let deletions = package.files.filter { $0.operation == .delete && $0.kind == .markdown }
    guard !deletions.isEmpty else { return }
    let headResult = GitCommandRunner().run(["rev-parse", "--verify", "HEAD"], rootURL: root)
    // A project without its first Git commit has no tracked old path to retire.
    guard !headResult.didTimeOut, !headResult.wasOutputTruncated else {
      throw RepositoryGitExecutionPolicyError.reviewedContentChanged
    }
    guard headResult.terminationStatus == 0 else { return }
    let head = headResult.standardOutput.trimmedForPublishing
    for file in deletions {
      let path = file.repositoryPath.normalizedRelativePath()
      let entry = try moveGit(["ls-tree", "-z", head, "--", ":(literal)\(path)"], root: root)
      guard !entry.isEmpty else { continue }
      let move = PendingMove(
        draftID: package.draftID, identity: DraftRepositoryIdentity(profile: profile),
        rootPath: root.standardizedFileURL.path, oldPath: path, head: head, treeEntry: entry)
      try FileManager.default.createDirectory(
        at: moveJournalURL, withIntermediateDirectories: true,
        attributes: [.posixPermissions: NSNumber(value: Int16(0o700))])
      try JSONEncoder().encode(move).write(
        to: moveJournalURL.appendingPathComponent(UUID().uuidString + ".json"), options: .atomic)
    }
  }

  func recordPendingMoves(package: PublishPackage, profile: SiteProfile) throws {
    try latestRepositoryBaselines.withLock { _ in
      guard let root = profile.localRepositoryRootURL else { return }
      try recordMoves(package: package, profile: profile, root: root)
    }
  }

  /// Includes only explicit, still-uncommitted deletions owned by this article.
  /// Recreated paths and changed Git baselines require a new whole-repository review.
  func pendingMovePaths(
    draft: ArticleDraft, profile: SiteProfile, otherArticlePaths: Set<String>,
    revision: String = "HEAD"
  ) throws -> [String] {
    guard let moveJournalURL, let root = profile.localRepositoryRootURL else { return [] }
    return try previewService.withRepositoryWriteLock(at: root) {
      try pendingMovePaths(
        draft: draft, profile: profile, otherArticlePaths: otherArticlePaths, revision: revision,
        root: root, moveJournalURL: moveJournalURL)
    }
  }

  private func pendingMovePaths(
    draft: ArticleDraft, profile: SiteProfile, otherArticlePaths: Set<String>,
    revision: String, root: URL, moveJournalURL: URL
  ) throws -> [String] {
    try latestRepositoryBaselines.withLock { _ in
      try pendingMovePathsLocked(
        draft: draft, profile: profile, otherArticlePaths: otherArticlePaths,
        revision: revision, root: root, moveJournalURL: moveJournalURL
      )
    }
  }

  private func pendingMovePathsLocked(
    draft: ArticleDraft, profile: SiteProfile, otherArticlePaths: Set<String>,
    revision: String, root: URL, moveJournalURL: URL
  ) throws -> [String] {
    guard FileManager.default.fileExists(atPath: moveJournalURL.path) else { return [] }
    var paths: Set<String> = []
    for url in try FileManager.default.contentsOfDirectory(
      at: moveJournalURL, includingPropertiesForKeys: nil)
    where url.pathExtension == "json" {
      let move = try JSONDecoder().decode(
        PendingMove.self, from: SafeFileReader.data(at: url, maximumByteCount: 1_048_576))
      guard move.draftID == draft.id, move.identity == DraftRepositoryIdentity(profile: profile),
        move.rootPath == root.standardizedFileURL.path
      else { continue }
      guard [40, 64].contains(move.head.count), move.head.allSatisfy(\.isHexDigit),
        !move.oldPath.hasPrefix("/"),
        !move.oldPath.split(separator: "/", omittingEmptySubsequences: false)
          .contains(where: { $0.isEmpty || $0 == "." || $0 == ".." })
      else { throw SiteDraftFileStoreError.projectFileChangedExternally(move.oldPath) }
      // A move back to the original filename no longer needs its deletion.
      if move.oldPath == profile.markdownPath(for: draft) {
        try FileManager.default.removeItem(at: url)
        continue
      }
      // The same blob on a rewound or unrelated branch is not evidence that
      // the original deletion still belongs to this history.
      let ancestry = GitCommandRunner().run(
        ["merge-base", "--is-ancestor", move.head, revision], rootURL: root)
      guard ancestry.terminationStatus == 0, !ancestry.didTimeOut,
        !ancestry.wasOutputTruncated
      else { throw SiteDraftFileStoreError.projectFileChangedExternally(move.oldPath) }
      let entry = try moveGit(
        ["ls-tree", "-z", revision, "--", ":(literal)\(move.oldPath)"], root: root)
      if entry.isEmpty {
        try FileManager.default.removeItem(at: url)
        continue
      }
      let history = try moveGit(
        ["log", "--format=%H", "\(move.head)..\(revision)", "--", ":(literal)\(move.oldPath)"],
        root: root)
      let oldURL = root.appendingPathComponent(move.oldPath)
      let oldPathExists: Bool
      do {
        _ = try FileManager.default.attributesOfItem(atPath: oldURL.path)
        oldPathExists = true
      } catch CocoaError.fileReadNoSuchFile {
        oldPathExists = false
      }
      guard entry == move.treeEntry, history.trimmedForPublishing.isEmpty,
        !otherArticlePaths.contains(move.oldPath), !oldPathExists
      else { throw SiteDraftFileStoreError.projectFileChangedExternally(move.oldPath) }
      paths.insert(move.oldPath)
    }
    return paths.sorted()
  }

  private func repositoryFileBaseline(
    for draft: ArticleDraft,
    profile: SiteProfile
  ) -> RepositoryFileBaseline? {
    guard let binding = draft.repositoryBinding,
      binding.identity == nil || binding.identity == DraftRepositoryIdentity(profile: profile),
      let contentDigest = binding.projectFileContentDigest?.trimmedForPublishing.nilIfEmpty,
      let repositoryPath = binding.repositoryPath.normalizedRelativePath().nilIfEmpty,
      draft.repositoryPath?.normalizedRelativePath().nilIfEmpty == repositoryPath
    else {
      return nil
    }
    return RepositoryFileBaseline(
      repositoryPath: repositoryPath,
      contentDigest: contentDigest
    )
  }

  /// The repository binding is the last disk state the app actually wrote or
  /// imported. Comparing it with the preview baseline closes the autosave
  /// debounce window: a file changed before preview generation is still
  /// recognized as external instead of becoming the baseline to overwrite.
  private func validateRepositoryBaseline(
    preview: LocalPublishPreview,
    expectedBaseline: RepositoryFileBaseline?,
    destinationPath: String,
    intendedDocument: String,
    hasOnlyDestinationUpsert: Bool
  ) throws -> Bool {
    let normalizedDestinationPath = destinationPath.normalizedRelativePath()
    if let expectedBaseline {
      let baselineState = try previewBaselineState(
        for: expectedBaseline.repositoryPath,
        in: preview
      )
      guard case .fileDigest(let digest) = baselineState else {
        throw SiteDraftFileStoreError.projectFileChangedExternally(
          expectedBaseline.repositoryPath
        )
      }

      let actualDigest = hexadecimalDigest(digest)
      if actualDigest != expectedBaseline.contentDigest.lowercased() {
        // A completed write can outlive its persisted baseline. Only accept
        // exact intended bytes at the unchanged path, and only for the one
        // upsert this store owns. Moves and multi-operation packages remain
        // protected by the normal conflict path.
        guard
          expectedBaseline.repositoryPath.normalizedRelativePath() == normalizedDestinationPath,
          hasOnlyDestinationUpsert,
          actualDigest == ArticleDraft.repositoryDocumentDigest(intendedDocument)
        else {
          throw SiteDraftFileStoreError.projectFileChangedExternally(
            expectedBaseline.repositoryPath
          )
        }
        return true
      }

      if expectedBaseline.repositoryPath.normalizedRelativePath()
        == normalizedDestinationPath
      {
        return false
      }
    }

    // A first materialization or a path move must never replace an unrelated
    // file that appeared at the destination. The user can coordinate or
    // import that file first, establishing a new trusted binding.
    let destinationState = try previewBaselineState(
      for: normalizedDestinationPath,
      in: preview
    )
    guard destinationState == .missing else {
      throw SiteDraftFileStoreError.projectFileChangedExternally(
        normalizedDestinationPath
      )
    }
    return false
  }

  private func previewBaselineState(
    for repositoryPath: String,
    in preview: LocalPublishPreview
  ) throws -> LocalPublishFileState {
    let normalizedPath = repositoryPath.normalizedRelativePath()
    guard
      let diff = preview.fileDiffs.first(where: {
        $0.path.normalizedRelativePath() == normalizedPath
      }),
      let baselineState = diff.baselineState
    else {
      throw LocalPublishPreviewError.invalidPreview(repositoryPath)
    }
    return baselineState
  }

  private func hexadecimalDigest(_ data: Data) -> String {
    data.map { String(format: "%02x", $0) }.joined()
  }
}
