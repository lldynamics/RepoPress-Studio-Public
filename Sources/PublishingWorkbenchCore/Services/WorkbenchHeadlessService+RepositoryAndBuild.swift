import Foundation
import PublishingCoreSupport

extension WorkbenchHeadlessService {
  static let maximumRepositoryWriteDrafts = 20

  func writeDraftsToRepository(
    arguments: WorkbenchHeadlessArguments,
    snapshot: WorkbenchSnapshot,
    persistence: WorkbenchPersistence,
    layout: WorkbenchDataRootLayout,
    revision: String
  ) throws -> WorkbenchHeadlessJSON {
    try arguments.allowing(["profileID", "draftIDs", "expectedWorkspaceRevision", "dryRun"])
    try requireWorkspaceRevision(arguments, expected: revision)
    let dryRun = try arguments.bool("dryRun")
    let profile = try findProfile(arguments, in: snapshot)
    guard profile.purpose != .generalDraftBackup else {
      throw WorkbenchHeadlessFailure.invalid(
        "General-draft backup profiles do not write to a site repository.")
    }
    guard let repositoryRootURL = profile.localRepositoryRootURL else {
      throw WorkbenchHeadlessFailure(
        code: "invalid_repository", message: "Site profile has no local repository root configured."
      )
    }

    let previewService = LocalPublishPreviewService()
    do {
      try previewService.validateRepositoryRoot(profile: profile, rootURL: repositoryRootURL)
    } catch {
      throw WorkbenchHeadlessFailure(
        code: "invalid_repository", message: error.localizedDescription)
    }

    let draftIDs = try parseDraftIDArray(
      arguments,
      key: "draftIDs",
      minCount: 1,
      maxCount: Self.maximumRepositoryWriteDrafts
    )
    let visible = visibleDrafts(in: snapshot)
    let visibleByID = Dictionary(uniqueKeysWithValues: visible.map { ($0.id, $0) })
    let allSiteDrafts = snapshot.drafts.filter {
      !$0.isGeneralDraft && $0.siteProfileID == profile.id
    }
    let visibleSiteDrafts = visible.filter {
      !$0.isGeneralDraft && $0.siteProfileID == profile.id
    }
    let linkAudit = SiteLinkAuditService().report(drafts: visibleSiteDrafts, profile: profile)
    let packageBuilder = PublishPackageBuilder()

    struct PreparedWrite {
      let draft: ArticleDraft
      let package: PublishPackage
      let preview: LocalPublishPreview
      let renderedDigest: String
    }

    var preparedWrites: [PreparedWrite] = []
    for draftID in draftIDs {
      guard let draft = visibleByID[draftID],
        !draft.isGeneralDraft,
        draft.siteProfileID == profile.id
      else {
        throw WorkbenchHeadlessFailure(
          code: "not_found",
          message: "Site draft not found in requested profile: \(draftID.uuidString).")
      }
      let baseIssues = PreflightCheckService().run(
        draft: draft, allDrafts: allSiteDrafts, profile: profile, includeRepositoryReadiness: false)
      let mergedIssues = linkAudit.mergingPreflightIssues(baseIssues, for: draft)
      let blocking = mergedIssues.filter { $0.severity == .error }
      guard blocking.isEmpty else {
        let titles = blocking.map(\.title).joined(separator: "; ")
        throw WorkbenchHeadlessFailure(
          code: "preflight_blocked",
          message: "Blocking preflight issues on \(draft.id.uuidString): \(titles)")
      }

      let package = packageBuilder.build(draft: draft, profile: profile)
      guard
        let markdownContent = package.files.first(where: {
          $0.kind == .markdown
            && $0.operation == .upsert
            && $0.repositoryPath.normalizedRelativePath()
              == package.markdownPath.normalizedRelativePath()
        })?.content
      else {
        throw WorkbenchHeadlessFailure(
          code: "invalid_package",
          message: "Cannot render Markdown package for \(draft.id.uuidString).")
      }
      let renderedDigest = ArticleDraft.repositoryDocumentDigest(markdownContent)
      try verifyNoExternalMarkdownConflict(
        draft: draft,
        markdownPath: package.markdownPath,
        renderedDigest: renderedDigest,
        repositoryRootURL: repositoryRootURL
      )
      let preview = previewService.preview(package: package, profile: profile)
      preparedWrites.append(
        PreparedWrite(
          draft: draft,
          package: package,
          preview: preview,
          renderedDigest: renderedDigest
        ))
    }

    if dryRun {
      return .object([
        "dryRun": .bool(true),
        "profileID": .string(profile.id.uuidString),
        "draftCount": .number(Double(preparedWrites.count)),
        "items": .array(
          preparedWrites.map { item in
            .object([
              "draftID": .string(item.draft.id.uuidString),
              "markdownPath": .string(item.package.markdownPath),
              "changedPaths": .array(
                item.preview.changedFileDiffs.map { .string($0.path) }),
            ])
          }),
        "workspaceRevision": .string(revision),
        "savedLocally": .bool(false),
        "repositoryFilesWritten": .bool(false),
        "published": .bool(false),
      ])
    }

    var updatedSnapshot = snapshot
    var allWrittenPaths: [String] = []
    var itemResults: [WorkbenchHeadlessJSON] = []

    for item in preparedWrites {
      let writtenPaths: [String]
      do {
        writtenPaths = try previewService.write(preview: item.preview, profile: profile)
      } catch {
        throw WorkbenchHeadlessFailure(
          code: "repository_write_failed", message: error.localizedDescription)
      }
      allWrittenPaths.append(contentsOf: writtenPaths)
      var updatedDraft = item.draft
      updatedDraft.recordProjectFile(
        profile: profile,
        repositoryPath: item.package.markdownPath,
        renderedContentDigest: item.renderedDigest
      )
      updatedSnapshot.drafts = updatedSnapshot.drafts.map {
        $0.id == updatedDraft.id ? updatedDraft : $0
      }
      itemResults.append(
        .object([
          "draftID": .string(item.draft.id.uuidString),
          "markdownPath": .string(item.package.markdownPath),
          "writtenPaths": .array(writtenPaths.map(WorkbenchHeadlessJSON.string)),
        ]))
    }

    let committed = try commitUpdatedSnapshot(updatedSnapshot, persistence: persistence)
    var result: [String: WorkbenchHeadlessJSON] = [
      "dryRun": .bool(false),
      "profileID": .string(profile.id.uuidString),
      "writtenDraftCount": .number(Double(preparedWrites.count)),
      "writtenPaths": .array(allWrittenPaths.map(WorkbenchHeadlessJSON.string)),
      "items": .array(itemResults),
      "workspaceRevision": committed.savedRevision.map(WorkbenchHeadlessJSON.string) ?? .null,
      "savedLocally": .bool(true),
      "repositoryFilesWritten": .bool(true),
      "published": .bool(false),
    ]
    if let warning = committed.warning { result["warning"] = .string(warning) }
    return .object(result)
  }

  func runLocalBuildCheck(
    arguments: WorkbenchHeadlessArguments,
    snapshot: WorkbenchSnapshot,
    layout: WorkbenchDataRootLayout,
    revision: String
  ) throws -> WorkbenchHeadlessJSON {
    try arguments.allowing(["profileID", "draftIDs"])
    let profile = try findProfile(arguments, in: snapshot)
    guard profile.purpose != .generalDraftBackup,
      let repositoryRootURL = profile.localRepositoryRootURL
    else {
      throw WorkbenchHeadlessFailure(
        code: "invalid_repository", message: "Site profile has no local repository root configured."
      )
    }
    let resolvedRoot = repositoryRootURL.standardizedFileURL.resolvingSymlinksInPath()
    let fileManager = FileManager.default
    guard fileManager.fileExists(atPath: resolvedRoot.path) else {
      throw WorkbenchHeadlessFailure(
        code: "invalid_repository", message: "Local repository directory does not exist.")
    }

    let overlayDraftIDs =
      arguments.values["draftIDs"] != nil
      ? try parseDraftIDArray(
        arguments,
        key: "draftIDs",
        minCount: 0,
        maxCount: Self.maximumRepositoryWriteDrafts
      )
      : []

    let visibleByID = Dictionary(
      uniqueKeysWithValues: visibleDrafts(in: snapshot).map { ($0.id, $0) })
    var overlayDrafts: [ArticleDraft] = []
    for draftID in overlayDraftIDs {
      guard let draft = visibleByID[draftID],
        !draft.isGeneralDraft,
        draft.siteProfileID == profile.id
      else {
        throw WorkbenchHeadlessFailure(
          code: "not_found",
          message: "Site draft not found in requested profile: \(draftID.uuidString).")
      }
      overlayDrafts.append(draft)
    }

    let tempRoot = fileManager.temporaryDirectory.appendingPathComponent(
      "RepoPress-Headless-Build-\(UUID().uuidString)", isDirectory: true)
    let stagedSource = tempRoot.appendingPathComponent("source", isDirectory: true)
    try fileManager.createDirectory(
      at: tempRoot,
      withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700]
    )
    defer {
      do {
        try fileManager.removeItem(at: tempRoot)
      } catch {
        // Best-effort temporary build directory cleanup.
      }
    }

    do {
      _ = try RepositoryPublishBuildSnapshot.copy(from: resolvedRoot, to: stagedSource)
      if [.astro, .vitePress, .hexo, .quartz, .docusaurus].contains(profile.siteKind) {
        let dependencies = resolvedRoot.appendingPathComponent("node_modules", isDirectory: true)
        let destination = stagedSource.appendingPathComponent("node_modules", isDirectory: true)
        if fileManager.fileExists(atPath: dependencies.path),
          !fileManager.fileExists(atPath: destination.path)
        {
          _ = try RepositoryPublishBuildSnapshot.copy(
            from: dependencies, to: destination, allowedLinkRoot: stagedSource)
        }
      }
    } catch {
      throw WorkbenchHeadlessFailure(
        code: "invalid_repository",
        message: "Cannot safely snapshot local repository for isolated build check.")
    }

    let packageBuilder = PublishPackageBuilder()
    let previewService = LocalPublishPreviewService()
    for draft in overlayDrafts {
      let package = packageBuilder.build(draft: draft, profile: profile)
      do {
        _ = try previewService.write(package: package, rootURL: stagedSource)
      } catch {
        throw WorkbenchHeadlessFailure(
          code: "invalid_package",
          message:
            "Cannot stage draft \(draft.id.uuidString) into build snapshot: \(error.localizedDescription)"
        )
      }
    }

    var stagedProfile = profile
    stagedProfile.localRepositoryRootPath = stagedSource.path
    let buildResult = preflightServiceFactory().run(
      profile: stagedProfile,
      authorization: nil,
      originalRepositoryPath: resolvedRoot.path
    )
    let status: String
    switch buildResult.outcome {
    case .passed: status = "passed"
    case .skipped: status = "skipped"
    case .failed: status = "failed"
    }
    return .object([
      "workspaceRevision": .string(revision),
      "profileID": .string(profile.id.uuidString),
      "passed": .bool(!buildResult.blocksPublication),
      "status": .string(status),
      "message": .string(buildResult.message),
      "diagnostics": .array(buildResult.diagnostics.map(WorkbenchHeadlessJSON.string)),
      "stagedDraftCount": .number(Double(overlayDrafts.count)),
    ])
  }

  private func verifyNoExternalMarkdownConflict(
    draft: ArticleDraft,
    markdownPath: String,
    renderedDigest: String,
    repositoryRootURL: URL
  ) throws {
    let normalizedPath = markdownPath.normalizedRelativePath()
    let targetURL = repositoryRootURL.appendingPathComponent(normalizedPath, isDirectory: false)
    guard FileManager.default.fileExists(atPath: targetURL.path) else { return }
    let existingData: Data
    do {
      existingData = try BoundedFileReader.data(
        relativePath: normalizedPath,
        under: repositoryRootURL,
        maximumByteCount: LocalContentImportService.maximumMarkdownDocumentByteCount
      )
    } catch {
      throw WorkbenchHeadlessFailure(
        code: "external_conflict",
        message: "Cannot verify existing repository file at \(normalizedPath).")
    }
    guard let existingText = String(data: existingData, encoding: .utf8) else {
      throw WorkbenchHeadlessFailure(
        code: "external_conflict",
        message: "Cannot verify existing repository file at \(normalizedPath).")
    }
    let onDiskDigest = ArticleDraft.repositoryDocumentDigest(existingText)
    if onDiskDigest == renderedDigest { return }
    if let binding = draft.repositoryBinding,
      binding.repositoryPath.normalizedRelativePath() == normalizedPath,
      onDiskDigest == binding.projectFileContentDigest
        || onDiskDigest == binding.renderedContentDigest
    {
      return
    }
    throw WorkbenchHeadlessFailure(
      code: "external_conflict",
      message:
        "Repository file was modified externally (\(normalizedPath)). Open the app to reconcile before overwriting."
    )
  }

  private func parseDraftIDArray(
    _ arguments: WorkbenchHeadlessArguments,
    key: String,
    minCount: Int,
    maxCount: Int
  ) throws -> [UUID] {
    guard let raw = arguments.values[key], case .array(let items) = raw,
      items.count >= minCount, items.count <= maxCount
    else {
      throw WorkbenchHeadlessFailure.invalid(
        "\(key) must be an array containing \(minCount) to \(maxCount) UUID strings.")
    }
    var seen = Set<UUID>()
    var ids: [UUID] = []
    for entry in items {
      guard case .string(let text) = entry, let id = UUID(uuidString: text) else {
        throw WorkbenchHeadlessFailure.invalid("Every entry in \(key) must be a valid UUID.")
      }
      guard seen.insert(id).inserted else {
        throw WorkbenchHeadlessFailure.invalid("Duplicate UUID in \(key): \(id.uuidString).")
      }
      ids.append(id)
    }
    return ids
  }
}
