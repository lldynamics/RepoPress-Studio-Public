import Foundation
import PublishingCoreSupport
import PublishingGitCore

/// Only the identity of the draft reviewed by the user survives preparation.
/// The editor, workspace snapshot and real project all keep the draft flag.
struct RepositoryDraftPromotion: Hashable, Sendable {
  let profile: SiteProfile
  let draftID: UUID
  let fingerprint: String
  let metadataRevision: UInt64
  let binding: DraftRepositoryBinding

  @discardableResult
  func validateOriginal(at root: URL) throws -> String {
    try Self.validateFile(binding, at: root)
  }

  @discardableResult
  static func validateFile(_ binding: DraftRepositoryBinding, at root: URL) throws -> String {
    let contents = try BoundedFileReader.utf8String(
      relativePath: binding.repositoryPath, under: root,
      maximumByteCount: WorkbenchContentFileReadLimits.textDocumentByteCount)
    guard ArticleDraft.repositoryDocumentDigest(contents) == binding.projectFileContentDigest else {
      throw SiteDraftFileStoreError.projectFileChangedExternally(binding.repositoryPath)
    }
    return contents
  }
}

/// A single alternative Markdown file. Git still reads the branch, index,
/// remote and every other path from the selected repository. The temporary
/// worktree is used only by read-only commands scoped to this exact path.
struct RepositoryDraftPublishOverlay {
  let root: URL
  let path: String
  let readyDraft: ArticleDraft
  let promotion: RepositoryDraftPromotion

  var gitOptions: [String] { ["--no-optional-locks", "--work-tree=\(root.path)"] }

  init(profile: SiteProfile, draft: ArticleDraft?, scope: [String]?) throws {
    guard var draft, draft.articleState == .draft,
      draft.belongs(toSiteProfileID: profile.id),
      let binding = draft.repositoryBinding,
      binding.identity == DraftRepositoryIdentity(profile: profile),
      let path = draft.repositoryPath, path == binding.repositoryPath,
      path == profile.markdownPath(for: draft), scope?.contains(path) == true,
      let originalRoot = profile.localRepositoryRootURL
    else { throw RepositoryWorktreePublishError.snapshotDrift }
    let promotion = RepositoryDraftPromotion(
      profile: profile, draftID: draft.id, fingerprint: draft.repositoryContentFingerprint,
      metadataRevision: draft.editorMetadataRevision, binding: binding)
    try promotion.validateOriginal(at: originalRoot)
    draft.setArticleState(.ready)
    let renderer = FrontMatterRenderer()
    guard renderer.preservationIssue(draft: draft, profile: profile) == nil else {
      throw SiteDraftFileStoreError.frontMatterRecoveryRequired
    }
    let document = renderer.renderDocument(draft: draft, profile: profile)
    let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(
      "RepoPress-ArticleReview-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(
      at: temporary, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    do {
      let target = temporary.appendingPathComponent(path)
      try FileManager.default.createDirectory(
        at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
      try document.write(to: target, atomically: true, encoding: .utf8)
    } catch {
      Self.cleanUp(temporary)
      throw error
    }
    self.root = temporary
    self.path = path
    self.promotion = promotion
    self.readyDraft = draft
  }

  func remove() { Self.cleanUp(root) }

  private static func cleanUp(_ root: URL) {
    do { try FileManager.default.removeItem(at: root) } catch {
      // Private temporary data only. A cleanup error cannot change Git state.
    }
  }
}

extension RepositoryWorktreePublishService {
  func canUndoPromotion(for snapshot: RepositoryWorktreePublishSnapshot) -> Bool {
    let root = URL(fileURLWithPath: snapshot.repositoryRoot, isDirectory: true)
    do {
      let branch = try output(["symbolic-ref", "--quiet", "--short", "HEAD"], root: root)
      let head = try output(["rev-parse", "--verify", "HEAD"], root: root)
      return branch.trimmedForPublishing == snapshot.branch
        && head.trimmedForPublishing == snapshot.headSHA
    } catch {
      return false
    }
  }

  func scopedRecords(
    _ records: [GitPorcelainStatusRecord], scope: [String], root: URL,
    overlay: RepositoryDraftPublishOverlay?
  ) throws -> [GitPorcelainStatusRecord] {
    let paths = Set(scope)
    var scoped = records.filter { paths.contains($0.path) }
    if let overlay {
      try overlay.promotion.validateOriginal(at: root)
      let status = try output(
        overlay.gitOptions + [
          "--literal-pathspecs", "status", "--porcelain=v1", "-z", "--untracked-files=all",
          "--", overlay.path,
        ], root: root)
      let projected = try GitPorcelainStatusRecord.parseChanges(
        status, invalidRepository: RepositoryWorktreePublishError.invalidRepository)
      guard projected.count == 1, let record = projected.first,
        record.path == overlay.path, record.status == " M" || record.status == "??"
      else { throw RepositoryWorktreePublishError.snapshotDrift }
      scoped.removeAll { $0.path == overlay.path }
      scoped.append(record)
    }
    // The projected path may become tracked or untracked independently of
    // the others. Compare the same deterministic ordering on both passes.
    return scoped.sorted { $0.path < $1.path }
  }
}
