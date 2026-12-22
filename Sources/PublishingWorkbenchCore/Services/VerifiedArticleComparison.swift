import Foundation
import PublishingGitCore
import RepoPressCore

/// Compare source, never a scraped web page. A successful deployment without
/// proof of this exact article is not a baseline.
public struct VerifiedArticleComparison: Sendable {
  public let recordDate: Date
  public let path: String
  public let currentPath: String
  public let changes: DraftVersionComparison
  public let metadata: DraftVersionComparison
  public let addedReferences: [String]
  public let removedReferences: [String]

  public static func load(
    draft: ArticleDraft, profile: SiteProfile, records: [ReleaseRecord],
    snapshots: [UUID: DeploymentStatusSnapshot], versions: [DraftVersionSnapshot]
  ) async -> Self? {
    guard !draft.isGeneralDraft, !draft.isPrivate, draft.siteProfileID == profile.id else {
      return nil
    }
    let verified = records.filter { record in
      guard
        let snapshot = record.articlePublishTrackingRequest?.completedSnapshot
          ?? snapshots[record.id],
        let target = record.articleVerificationTargets.first(where: { $0.draftID == draft.id }),
        let digest = target.sourceDocumentDigest, !digest.isEmpty,
        snapshot.verifiesArticle(target, in: record),
        ArticlePublishProgress.make(
          record: record, snapshot: snapshot, profile: profile, now: Date())?.phase == .online
      else { return false }
      return true
    }
    guard
      let record = ArticlePublicationStatusPresentation.latestRecord(
        draftID: draft.id, profile: profile, records: verified),
      let target = record.articleVerificationTargets.first(where: { $0.draftID == draft.id }),
      let digest = target.sourceDocumentDigest
    else { return nil }
    let path = target.markdownPath
    let current = FrontMatterRenderer().renderDocument(draft: draft, profile: profile)
    var original: String?
    if ArticleDraft.repositoryDocumentDigest(current) == digest {
      original = current
    } else if let root = profile.localRepositoryRootURL, let sha = record.deploymentCommitSHA,
      [40, 64].contains(sha.count), sha.allSatisfy(\.isHexDigit),
      !path.hasPrefix("/"), !path.contains("\0"), !path.split(separator: "/").contains("..")
    {
      let result = await GitCommandRunner(timeout: 6, maximumOutputBytes: 4_194_304).runAsync(
        ["--no-lazy-fetch", "cat-file", "blob", "\(sha):\(path)"], rootURL: root,
        preserveStandardOutputWhitespace: true)
      if result.terminationStatus == 0, !result.didTimeOut, !result.wasOutputTruncated,
        ArticleDraft.repositoryDocumentDigest(result.standardOutput) == digest
      {
        original = result.standardOutput
      }
    }
    if original == nil {
      for version in versions
      where version.draft.id == draft.id && version.draft.siteProfileID == profile.id {
        guard !Task.isCancelled else { return nil }
        let source = FrontMatterRenderer().renderDocument(draft: version.draft, profile: profile)
        if ArticleDraft.repositoryDocumentDigest(source) == digest {
          original = source
          break
        }
      }
    }
    guard let original, !Task.isCancelled else { return nil }
    return compare(
      original: original, current: current, draft: draft, profile: profile,
      date: record.createdAt, path: path)
  }

  static func compare(
    original: String, current: String, draft: ArticleDraft, profile: SiteProfile,
    date: Date, path: String
  ) -> Self {
    var before = draft
    var after = draft
    let oldSource = ImportedFrontMatter.split(original)
    let newSource = ImportedFrontMatter.split(current)
    before.bodyMarkdown = oldSource.frontMatter?.rawBlock ?? ""
    after.bodyMarkdown = newSource.frontMatter?.rawBlock ?? ""
    let metadata = DraftVersionComparisonService().compare(previous: before, current: after)
    before.bodyMarkdown = oldSource.body
    after.bodyMarkdown = newSource.body
    func references(_ source: String) -> Set<String> {
      let pattern = #"\]\(([^)\r\n]+)\)"#
      guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
      return Set(
        regex.matches(in: source, range: NSRange(source.startIndex..., in: source))
          .compactMap { Range($0.range(at: 1), in: source).map { String(source[$0]) } })
    }
    let oldLinks = references(oldSource.body)
    let newLinks = references(newSource.body)
    return Self(
      recordDate: date, path: path, currentPath: profile.markdownPath(for: draft),
      changes: DraftVersionComparisonService().compare(previous: before, current: after),
      metadata: metadata,
      addedReferences: newLinks.subtracting(oldLinks).sorted(),
      removedReferences: oldLinks.subtracting(newLinks).sorted())
  }
}
