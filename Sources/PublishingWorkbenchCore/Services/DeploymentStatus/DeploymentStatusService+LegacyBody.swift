import Foundation

extension DeploymentStatusService {
  static func hasExactLegacyDeploymentAttribution(
    _ signal: DeploymentStatusSignal, record: ReleaseRecord
  ) -> Bool {
    guard signal.attributionVerified == true,
      let expected = record.commitSHA?.lowercased(),
      expected.count == 40 || expected.count == 64,
      expected.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
      let observed = signal.observedCommitSHA?.lowercased()
    else { return false }
    return observed == expected
  }

  /// Independent rendered-body evidence. Never claims that HTML carries the
  /// source digest: the exact source comes from the verified remote Git blob.
  func legacyBodySignal(html: String, profile: SiteProfile, record: ReleaseRecord, urlText: String)
    async -> DeploymentStatusSignal?
  {
    guard let digest = record.sourceDocumentDigest, let path = record.markdownPath,
      let commit = record.commitSHA, record.siteProfileID == profile.id,
      record.repositoryProvider == profile.repositoryProvider,
      record.repositoryBaseURL == profile.repositoryBaseURL,
      record.repoOwner == profile.repoOwner, record.repoName == profile.repoName,
      record.deploymentBranchName == profile.branch
    else { return nil }
    let matches = await Task.detached(priority: .utility) {
      let service = RepositoryRemotePublicationEvidenceService()
      guard let evidence = try? await service.verifyAvailableRemote(profile: profile),
        evidence.remoteSHA == commit,
        let blob = try? service.readUTF8Blob(path: path, from: evidence),
        ArticleDraft.repositoryDocumentDigest(blob.utf8) == digest
      else { return false }
      let imported = LocalContentImportService().importDraft(
        document: blob.utf8, repositoryPath: path, profile: profile)
      guard imported.issues.isEmpty, imported.importedDrafts.count == 1,
        let draft = imported.importedDrafts.first, !draft.draft, draft.visibility == .public
      else { return false }
      return LegacyArticleBodyEvidence.verifies(html: html, markdownBody: draft.bodyMarkdown)
    }.value
    guard matches else { return nil }
    return DeploymentStatusSignal(
      level: .success, title: CoreL10n.text("文章正文版本"),
      message: CoreL10n.text("已核对远端源文件及完整正文；部署提交一致。"),
      urlText: urlText, verifiedRenderedSourceDocumentDigest: digest)
  }
}
