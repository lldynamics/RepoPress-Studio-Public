import CryptoKit
import Foundation
import PublishingBackupCore
import PublishingCoreSupport
import PublishingDomainContracts
import UniformTypeIdentifiers

struct PreparedWorkspaceExchangeImport: Sendable {
  let profiles: [SiteProfile]
  let drafts: [ArticleDraft]
  let stagingURL: URL
  let promotedAttachmentURLs: [URL]
}

public enum WorkspaceExchangeExportSafetyError: LocalizedError, Equatable {
  case frontMatterOmissionRequiresConfirmation

  public var errorDescription: String? {
    switch self {
    case .frontMatterOmissionRequiresConfirmation:
      return CoreL10n.text(
        "跨端交换文件不包含文章的原始或自定义 Front Matter。请确认后继续导出，或使用完整工作区备份。")
    }
  }
}

enum WorkspaceExchangeTransferService {
  static func perform<Value: Sendable>(
    onDiscard: (@Sendable (Value) -> Void)? = nil,
    _ operation: @escaping @Sendable () throws -> Value
  ) async throws -> Value {
    try Task.checkCancellation()
    let worker = Task.detached(priority: .utility) {
      try Task.checkCancellation()
      let result = try operation()
      do { try Task.checkCancellation() } catch {
        onDiscard?(result)
        throw error
      }
      return result
    }
    return try await withTaskCancellationHandler {
      do {
        let result = try await worker.value
        do { try Task.checkCancellation() } catch {
          onDiscard?(result)
          throw error
        }
        return result
      } catch {
        try Task.checkCancellation()
        throw error
      }
    } onCancel: {
      worker.cancel()
    }
  }

  /// A prepared result has not reached persistence. These are exclusively the
  /// fresh URLs owned by this operation; existing workspace files are never inputs.
  static func discardPreparedImport(
    _ prepared: PreparedWorkspaceExchangeImport, attachmentStore: ManagedAttachmentFileStore
  ) {
    for url in prepared.promotedAttachmentURLs {
      do { try attachmentStore.discardStoredFile(at: url) } catch { continue }
    }
    do { try FileManager.default.removeItem(at: prepared.stagingURL) } catch { return }
  }

  static func omitsFrontMatter(in drafts: [ArticleDraft]) -> Bool {
    drafts.contains {
      $0.importedFrontMatter != nil || !($0.customFrontMatterPresetFields ?? [:]).isEmpty
    }
  }

  static func makeData(
    profiles: [SiteProfile],
    drafts: [ArticleDraft],
    attachmentRootURL: URL,
    allowOmittingFrontMatter: Bool = false,
    formatVersion requestedVersion: Int? = nil,
    attachmentReadByteLimit: Int? = nil,
    didReadAttachmentBytes: ((Int) throws -> Void)? = nil
  ) throws -> Data {
    let formatVersion =
      requestedVersion
      ?? (drafts.contains {
        $0.writingActivity?.isEmpty == false || $0.workspaceExchangeMetadata?.editingActivity != nil
      } ? 3 : 2)
    guard formatVersion >= 2 || allowOmittingFrontMatter || !omitsFrontMatter(in: drafts) else {
      throw WorkspaceExchangeExportSafetyError.frontMatterOmissionRequiresConfirmation
    }
    if formatVersion < 3 {
      for draft in drafts {
        guard try DraftEditingActivityTransport.exported(draft) == nil else {
          throw WorkspaceExchangeError.invalidFormat
        }
      }
    }
    var totalAttachmentBytes = 0
    let portableProfiles = profiles.map {
      WorkspaceExchangeProfile(
        id: $0.id,
        name: $0.name,
        siteKind: $0.siteKind.rawValue,
        repoOwner: $0.repoOwner,
        repoName: $0.repoName,
        branch: $0.branch
      )
    }
    let portableDrafts = try drafts.map { draft -> WorkspaceExchangeDraft in
      try Task.checkCancellation()
      let draftProfile = profiles.first { $0.id == draft.siteProfileID }
      let attachmentValues = try draft.attachments.map {
        attachment -> WorkspaceExchangeAttachment in
        try Task.checkCancellation()
        guard
          let location = resolvedAttachmentReadLocation(
            for: attachment,
            attachmentRootURL: attachmentRootURL,
            profile: draftProfile
          ),
          let fileSize = regularFileSize(at: location.fileURL),
          fileSize >= 0,
          fileSize <= WorkspaceExchangeCodec.maximumAttachmentByteCount
        else { throw WorkspaceExchangeError.attachmentDataUnavailable(attachment.originalFilename) }
        let maximumReadBytes: Int
        if let attachmentReadByteLimit {
          let remaining = max(0, attachmentReadByteLimit - totalAttachmentBytes)
          guard fileSize <= remaining else { throw WorkspaceExchangeError.payloadTooLarge }
          maximumReadBytes = max(
            1, min(WorkspaceExchangeCodec.maximumAttachmentByteCount, remaining))
        } else {
          maximumReadBytes = WorkspaceExchangeCodec.maximumAttachmentByteCount
        }
        let bytes: Data
        do {
          bytes = try SafeFileReader.data(
            relativePath: location.relativePath,
            under: location.rootURL,
            maximumByteCount: maximumReadBytes
          )
        } catch is CancellationError { throw CancellationError() } catch {
          // A failed bounded read may have consumed its entire allowance. Charge
          // conservatively so later candidates cannot repeat unaccounted I/O.
          try didReadAttachmentBytes?(maximumReadBytes)
          throw WorkspaceExchangeError.attachmentDataUnavailable(attachment.originalFilename)
        }
        try didReadAttachmentBytes?(bytes.count)
        try Task.checkCancellation()
        guard bytes.count == fileSize else {
          throw WorkspaceExchangeError.attachmentDataUnavailable(attachment.originalFilename)
        }
        totalAttachmentBytes += bytes.count
        guard totalAttachmentBytes <= WorkspaceExchangeCodec.maximumAttachmentByteCount else {
          throw WorkspaceExchangeError.payloadTooLarge
        }
        let ext = URL(fileURLWithPath: attachment.originalFilename).pathExtension
        let mimeType =
          UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let normalizedPublishPath = String(
          attachment.relativePublishPath.drop(while: { $0 == "/" }))
        return WorkspaceExchangeAttachment(
          id: attachment.id,
          originalFilename: attachment.originalFilename,
          mimeType: mimeType,
          relativePublishPath: normalizedPublishPath,
          role: draft.coverAttachmentID == attachment.id ? "cover" : "inline",
          altText: attachment.altText.isEmpty ? nil : attachment.altText,
          caption: attachment.caption.isEmpty ? nil : attachment.caption,
          bytes: bytes,
          sha256: digest
        )
      }
      let scope: String
      let sourceProfileID: UUID?
      switch draft.scope {
      case .general:
        scope = "general"
        sourceProfileID = nil
      case .site(let id):
        scope = "site"
        sourceProfileID = id
      }
      return WorkspaceExchangeDraft(
        id: draft.id,
        scope: scope,
        sourceProfileID: sourceProfileID,
        title: draft.title,
        date: draft.date,
        slug: draft.slug,
        tags: draft.tags,
        categories: draft.categories,
        authors: draft.authors,
        visibility: draft.visibility.rawValue,
        summary: draft.summary,
        bodyMarkdown: draft.bodyMarkdown,
        sourceDraft: formatVersion >= 2 ? draft.draft : nil,
        origin: formatVersion >= 2
          ? draft.workspaceExchangeMetadata?.origin
            ?? WorkspaceExchangeOrigin(platform: "macos", draftID: draft.id) : nil,
        frontMatter: formatVersion >= 2
          ? try WorkspaceExchangeFrontMatterAdapter.exported(
            draft, profile: profiles.first { $0.id == draft.siteProfileID }) : nil,
        customFrontMatterPresetFields: formatVersion >= 2
          ? draft.customFrontMatterPresetFields : nil,
        targetWordCount: formatVersion >= 2 ? draft.targetWordCount : nil,
        editingActivity: formatVersion >= 3
          ? try DraftEditingActivityTransport.exported(draft) : nil,
        coverAttachmentID: draft.coverAttachmentID,
        createdAt: draft.createdAt,
        updatedAt: draft.updatedAt,
        attachments: attachmentValues
      )
    }
    return try WorkspaceExchangeCodec.encode(
      WorkspaceExchangePayload(profiles: portableProfiles, drafts: portableDrafts),
      version: formatVersion
    )
  }

  static func prepareImport(
    package: WorkspaceExchangePackage,
    profileMappings: [UUID: WorkspaceExchangeProfileMapping],
    slugOverrides: [UUID: String] = [:],
    activeProfileID: UUID,
    existingProfiles: [SiteProfile] = [],
    attachmentStore: ManagedAttachmentFileStore,
    temporaryDirectory: URL = FileManager.default.temporaryDirectory
  ) throws -> PreparedWorkspaceExchangeImport {
    let sourceProfileIDs = Set(package.payload.profiles.map(\.id))
    let requiredProfileIDs = Set(
      package.payload.drafts.compactMap { draft in
        draft.scope == "site" ? draft.sourceProfileID : nil
      })
    guard sourceProfileIDs.allSatisfy({ profileMappings[$0] != nil }),
      requiredProfileIDs.allSatisfy({ profileMappings[$0] != nil })
    else { throw WorkspaceExchangeError.invalidReference("站点草稿必须映射到现有或新站点配置") }

    let newProfilesBySourceID = Dictionary(
      uniqueKeysWithValues: package.payload.profiles.compactMap { source -> (UUID, SiteProfile)? in
        guard profileMappings[source.id] == .importAsNewProfile,
          let siteKind = SiteKind(rawValue: source.siteKind)
        else { return nil }
        return (
          source.id,
          SiteProfile(
            name: source.name,
            siteKind: siteKind,
            repoOwner: source.repoOwner,
            repoName: source.repoName,
            branch: source.branch
          )
        )
      })
    var destinationProfileIDs: [UUID: UUID] = [:]
    for sourceID in sourceProfileIDs {
      switch profileMappings[sourceID] {
      case .existing(let id): destinationProfileIDs[sourceID] = id
      case .importAsNewProfile:
        destinationProfileIDs[sourceID] = newProfilesBySourceID[sourceID]?.id
      case nil: break
      }
    }
    for sourceID in requiredProfileIDs where destinationProfileIDs[sourceID] == nil {
      guard case .existing(let destinationID)? = profileMappings[sourceID] else {
        throw WorkspaceExchangeError.invalidReference("来源站点配置未映射")
      }
      destinationProfileIDs[sourceID] = destinationID
    }

    let operationID = UUID().uuidString.lowercased()
    let stagingURL =
      temporaryDirectory
      .appendingPathComponent("WorkspaceExchangeImport-\(operationID)", isDirectory: true)
    try FileManager.default.createDirectory(at: stagingURL, withIntermediateDirectories: false)
    var promotedAttachmentURLs: [URL] = []
    var importedDrafts: [ArticleDraft] = []
    do {
      for sourceDraft in package.payload.drafts {
        try Task.checkCancellation()
        let scope: ArticleDraftScope
        let siteProfileID: UUID
        if sourceDraft.scope == "site" {
          guard let sourceID = sourceDraft.sourceProfileID,
            let destinationID = destinationProfileIDs[sourceID]
          else { throw WorkspaceExchangeError.invalidReference("站点草稿缺少有效配置映射") }
          scope = .site(destinationID)
          siteProfileID = destinationID
        } else {
          scope = .general
          siteProfileID = activeProfileID
        }
        let targetProfile =
          existingProfiles.first { $0.id == siteProfileID }
          ?? newProfilesBySourceID.values.first { $0.id == siteProfileID }
        guard sourceDraft.frontMatter == nil || targetProfile != nil else {
          throw WorkspaceExchangeError.unsafeFrontMatter(CoreL10n.text("缺少完整的目标配置"))
        }
        let profile = targetProfile ?? SiteProfile(id: siteProfileID, name: "", siteKind: .zola)
        let importedDraftID = UUID()
        let draftForPath = ArticleDraft(
          id: importedDraftID,
          siteProfileID: profile.id,
          scope: scope,
          title: sourceDraft.title,
          date: sourceDraft.date,
          slug: slugOverrides[sourceDraft.id] ?? sourceDraft.slug,
          bodyMarkdown: sourceDraft.bodyMarkdown
        )

        var attachmentIDMap: [UUID: UUID] = [:]
        var importedAttachments: [DraftAttachment] = []
        for sourceAttachment in sourceDraft.attachments {
          let newID = UUID()
          attachmentIDMap[sourceAttachment.id] = newID
          let stagingFile = stagingURL.appendingPathComponent(
            stagedAttachmentFilename(for: sourceAttachment, attachmentID: newID))
          try sourceAttachment.bytes.write(to: stagingFile, options: .atomic)
          let managedURL = try attachmentStore.storeFile(at: stagingFile, attachmentID: newID)
          promotedAttachmentURLs.append(managedURL)
          let storedByteSize =
            regularFileSize(at: managedURL).map(Int64.init)
            ?? Int64(sourceAttachment.bytes.count)
          let repositoryFilename =
            URL(fileURLWithPath: sourceAttachment.relativePublishPath).lastPathComponent.nilIfEmpty
            ?? URL(fileURLWithPath: sourceAttachment.originalFilename).lastPathComponent.nilIfEmpty
            ?? managedURL.lastPathComponent
          let repositoryPath =
            scope == .general
            ? ""
            : profile.imageRepositoryPath(filename: repositoryFilename, draft: draftForPath)
          importedAttachments.append(
            DraftAttachment(
              id: newID,
              originalFilename: sourceAttachment.originalFilename,
              relativePublishPath: sourceAttachment.relativePublishPath,
              repositoryPath: repositoryPath,
              altText: sourceAttachment.altText ?? "",
              caption: sourceAttachment.caption ?? "",
              byteSize: storedByteSize,
              sourceFilePath: managedURL.path
            ))
        }
        let coverID = sourceDraft.coverAttachmentID.flatMap { attachmentIDMap[$0] }
        importedDrafts.append(
          try WorkspaceExchangeFrontMatterAdapter.draft(
            from: sourceDraft, profile: profile, scope: scope, id: importedDraftID,
            attachments: importedAttachments, coverID: coverID,
            slugOverride: slugOverrides[sourceDraft.id]))
      }
      try Task.checkCancellation()
      let newProfiles = package.payload.profiles.compactMap { newProfilesBySourceID[$0.id] }
      return PreparedWorkspaceExchangeImport(
        profiles: newProfiles,
        drafts: importedDrafts,
        stagingURL: stagingURL,
        promotedAttachmentURLs: promotedAttachmentURLs
      )
    } catch {
      for url in promotedAttachmentURLs { try? attachmentStore.discardStoredFile(at: url) }
      try? FileManager.default.removeItem(at: stagingURL)
      throw error
    }
  }

  private static func stagedAttachmentFilename(
    for sourceAttachment: WorkspaceExchangeAttachment,
    attachmentID: UUID
  ) -> String {
    let rawExt = URL(fileURLWithPath: sourceAttachment.originalFilename).pathExtension
    let fallbackExt = UTType(mimeType: sourceAttachment.mimeType)?.preferredFilenameExtension ?? ""
    let candidate = (rawExt.isEmpty ? fallbackExt : rawExt).filter {
      $0.isASCII && ($0.isLetter || $0.isNumber)
    }
    let stem = attachmentID.uuidString.lowercased()
    return candidate.isEmpty ? "\(stem).payload" : "\(stem).\(candidate.lowercased())"
  }

  private static func resolvedAttachmentReadLocation(
    for attachment: DraftAttachment,
    attachmentRootURL: URL,
    profile: SiteProfile?
  ) -> (rootURL: URL, relativePath: String, fileURL: URL)? {
    let standardizedAttachmentRoot =
      attachmentRootURL.standardizedFileURL.resolvingSymlinksInPath()
    let optimizedImagesRoot =
      standardizedAttachmentRoot
      .deletingLastPathComponent()
      .appendingPathComponent("OptimizedImages", isDirectory: true)
    let repoRoot = profile?.localRepositoryRootURL?.standardizedFileURL.resolvingSymlinksInPath()

    if let sourcePath = attachment.sourceFilePath, !sourcePath.isEmpty {
      let sourceURL = URL(fileURLWithPath: sourcePath).standardizedFileURL
      let resolvedSourceURL = sourceURL.resolvingSymlinksInPath()
      if let rel = relativePath(of: resolvedSourceURL, under: standardizedAttachmentRoot) {
        return (standardizedAttachmentRoot, rel, sourceURL)
      }
      if let rel = relativePath(of: resolvedSourceURL, under: optimizedImagesRoot) {
        return (optimizedImagesRoot, rel, sourceURL)
      }
      if let repoRoot,
        let rel = relativePath(of: resolvedSourceURL, under: repoRoot),
        isBoundedRepositoryAttachmentPath(rel, declaredPath: attachment.repositoryPath)
      {
        return (repoRoot, rel, sourceURL)
      }
    }

    let normalizedRepoPath = attachment.repositoryPath.normalizedRelativePath()
    if let repoRoot,
      !normalizedRepoPath.isEmpty,
      isBoundedRepositoryAttachmentPath(normalizedRepoPath, declaredPath: normalizedRepoPath)
    {
      let candidate = repoRoot.appendingPathComponent(normalizedRepoPath).standardizedFileURL
      if let rel = relativePath(of: candidate.resolvingSymlinksInPath(), under: repoRoot) {
        return (repoRoot, rel, candidate)
      }
    }

    let safeFilename = URL(fileURLWithPath: attachment.originalFilename).lastPathComponent
    if !safeFilename.isEmpty, safeFilename != ".", safeFilename != ".." {
      let byID =
        optimizedImagesRoot
        .appendingPathComponent(attachment.id.uuidString.lowercased(), isDirectory: true)
        .appendingPathComponent(safeFilename, isDirectory: false)
      if let rel = relativePath(of: byID.resolvingSymlinksInPath(), under: optimizedImagesRoot),
        FileManager.default.fileExists(atPath: byID.path)
      {
        return (optimizedImagesRoot, rel, byID)
      }
      let direct = optimizedImagesRoot.appendingPathComponent(safeFilename, isDirectory: false)
      if let rel = relativePath(of: direct.resolvingSymlinksInPath(), under: optimizedImagesRoot),
        FileManager.default.fileExists(atPath: direct.path)
      {
        return (optimizedImagesRoot, rel, direct)
      }
    }
    return nil
  }

  private static func regularFileSize(at url: URL) -> Int? {
    do {
      let values = try url.resourceValues(forKeys: [
        .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
      ])
      guard values.isRegularFile == true, values.isSymbolicLink != true else { return nil }
      return values.fileSize
    } catch {
      return nil
    }
  }

  private static func relativePath(of fileURL: URL, under rootURL: URL) -> String? {
    let rootPrefix = rootURL.path.hasSuffix("/") ? rootURL.path : rootURL.path + "/"
    guard fileURL.path.hasPrefix(rootPrefix) else { return nil }
    let rel = String(fileURL.path.dropFirst(rootPrefix.count))
    return rel.isEmpty ? nil : rel
  }

  private static func isBoundedRepositoryAttachmentPath(
    _ candidateRelativePath: String,
    declaredPath: String
  ) -> Bool {
    let components = candidateRelativePath.split(separator: "/", omittingEmptySubsequences: false)
    guard !components.isEmpty,
      components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." })
    else { return false }
    let normalizedDeclared = declaredPath.normalizedRelativePath()
    return normalizedDeclared.isEmpty || normalizedDeclared == candidateRelativePath
  }
}
