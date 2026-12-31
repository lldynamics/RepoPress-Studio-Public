import CryptoKit
import Foundation
import PublishingBackupCore
import PublishingDomainContracts

extension WorkspaceBackupService {
  public func inspectSelectiveRestore(
    at backupURL: URL,
    currentApplicationVersion: String? = nil
  ) throws -> WorkspaceBackupSelectiveRestorePreview {
    let validated = try validatedBackup(
      at: normalizedPackageURL(backupURL),
      currentApplicationVersion: currentApplicationVersion)
    let available = validated.preview.verifiedCategories
    return WorkspaceBackupSelectiveRestorePreview(
      manifest: validated.manifest,
      backupPreview: validated.preview,
      availableCategories: available,
      selectedCategories: Set(available),
      replacementCategories: Set(available),
      categorySummaries: validated.manifest.categorySummaries
        ?? categorySummaries(for: validated.manifest.files, selectedCategories: Set(available))
    )
  }

  /// Produces a separately validated, isolated package containing only the
  /// chosen categories. It does not mutate live stores.
  public func stageSelectiveRestore(
    from backupURL: URL,
    categories: Set<WorkspaceBackupCategory>,
    to stagingURL: URL,
    currentApplicationVersion: String? = nil,
    expectedManifest: WorkspaceBackupManifest? = nil
  ) throws -> WorkspaceBackupSelectiveRestoreStaging {
    try Task.checkCancellation()
    let sourceURL = normalizedPackageURL(backupURL)
    let validated = try validatedBackup(
      at: sourceURL,
      currentApplicationVersion: currentApplicationVersion)
    if let expectedManifest, validated.manifest != expectedManifest {
      throw WorkspaceBackupError.previewChanged
    }
    let available = Set(availableCategories(in: validated.manifest))
    guard !categories.isEmpty, categories.isSubset(of: available) else {
      throw WorkspaceBackupError.invalidManifest(CoreL10n.text("所选恢复类别不在备份中"))
    }
    let chosenRecords = validated.manifest.files.filter { record in
      switch record.component {
      case .workbenchState, .draftAttachments: return categories.contains(.workbench)
      case .knowledgeLibrary: return categories.contains(.knowledgeLibrary)
      case .rssReader: return categories.contains(.rssReader)
      case .operationHistory: return categories.contains(.operationHistory)
      }
    }
    var manifest = validated.manifest
    let includesRetiredFeatureArchives = chosenRecords.contains {
      $0.relativePath.hasPrefix(Self.retiredFeatureArchivesRelativePrefix + "/")
    }
    manifest.formatVersion =
      categories.contains(.workbench) && validated.manifest.formatVersion >= 6
      ? WorkspaceBackupManifest.currentFormatVersion
      : (includesRetiredFeatureArchives
        ? WorkspaceBackupManifest.retiredArchivesFormatVersion
        : WorkspaceBackupManifest.categorySelectionFormatVersion)
    manifest.selectedCategories = WorkspaceBackupCategory.allCases.filter {
      categories.contains($0)
    }
    manifest.files = chosenRecords
    manifest.fileCount = chosenRecords.count
    manifest.totalByteCount = try validateFileLimits(chosenRecords)
    manifest.components = componentSummaries(
      for: chosenRecords, formatVersion: manifest.formatVersion)
    manifest.categorySummaries = categorySummaries(
      for: chosenRecords, selectedCategories: categories)
    if !categories.contains(.workbench) {
      manifest.profileCount = 0
      manifest.draftCount = 0
      manifest.draftVersionCount = 0
      manifest.releaseRecordCount = 0
      manifest.attachmentReferenceCount = 0
      manifest.unresolvedAttachmentCount = 0
      manifest.attachmentReferences = []
    }
    let destinationURL = normalizedPackageURL(stagingURL)
    guard !fileManager.fileExists(atPath: destinationURL.path) else {
      throw WorkspaceBackupError.stagingFailed(CoreL10n.text("恢复暂存目录已存在"))
    }
    let parentURL = destinationURL.deletingLastPathComponent()
    try fileManager.createDirectory(at: parentURL, withIntermediateDirectories: true)
    let temporaryURL = parentURL.appendingPathComponent(
      ".selective-restore-\(UUID().uuidString)",
      isDirectory: true)
    let restoreFS = try WorkspaceRestoreFileSystem(
      rootURL: parentURL, additionalRoots: [sourceURL])
    try restoreFS.createDirectory(at: temporaryURL, exclusive: true)
    defer { try? restoreFS.remove(temporaryURL) }
    for record in chosenRecords {
      try Task.checkCancellation()
      let copied = try copyRegularFile(
        from: sourceURL.appendingPathComponent(record.relativePath),
        to: temporaryURL.appendingPathComponent(record.relativePath),
        relativePath: record.relativePath,
        component: record.component, restoreFileSystem: restoreFS
      )
      guard copied == record else {
        throw WorkspaceBackupError.checksumMismatch(record.relativePath)
      }
    }
    try encodeManifest(
      manifest, to: temporaryURL.appendingPathComponent(Self.manifestFileName),
      restoreFileSystem: restoreFS)
    _ = try validatedBackup(at: temporaryURL, currentApplicationVersion: currentApplicationVersion)
    try Task.checkCancellation()
    try restoreFS.move(from: temporaryURL, to: destinationURL)
    let preview = WorkspaceBackupSelectiveRestorePreview(
      manifest: validated.manifest,
      backupPreview: validated.preview,
      availableCategories: available.sorted { $0.rawValue < $1.rawValue },
      selectedCategories: categories,
      replacementCategories: categories,
      categorySummaries: manifest.categorySummaries ?? []
    )
    return WorkspaceBackupSelectiveRestoreStaging(
      preview: preview, stagedPackageURL: destinationURL)
  }

  func availableCategories(in manifest: WorkspaceBackupManifest) -> [WorkspaceBackupCategory] {
    if let declared = manifest.selectedCategories { return declared }
    var result = [WorkspaceBackupCategory]()
    let paths = Set(manifest.files.map(\.relativePath))
    if paths.contains(Self.workbenchRelativePath) { result.append(.workbench) }
    if paths.contains(where: { $0.hasPrefix(Self.knowledgePackageName + "/") }) {
      result.append(.knowledgeLibrary)
    }
    if paths.contains(Self.rssDatabaseRelativePath) { result.append(.rssReader) }
    if paths.contains(Self.operationHistoryRelativePath) { result.append(.operationHistory) }
    return result
  }

  /// A remaining journal owns the live files until rollback completes. Check
  /// attributes rather than fileExists so an unreadable journal fails closed.
  public static func hasUnfinishedRestoreTransaction(persistenceFileURL: URL) throws -> Bool {
    let url = WorkspaceBackupService().restoreTransactionURL(for: persistenceFileURL)
    do {
      _ = try FileManager.default.attributesOfItem(atPath: url.path)
      return true
    } catch let error as CocoaError
      where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile
    {
      return false
    }
  }

  /// Stages a merged archive tree before a restore transaction can replace the
  /// live directory. Any live/backup name collision with different bytes
  /// fails while the live directory is still untouched.
  func prepareMergedRetiredFeatureArchives(
    records: [WorkspaceBackupFileRecord],
    backupURL: URL,
    existingDirectoryURL: URL,
    stagingDirectoryURL: URL,
    restoreFileSystem: WorkspaceRestoreFileSystem? = nil
  ) throws {
    var recordByRelativePath: [String: WorkspaceBackupFileRecord] = [:]
    for record in records {
      guard recordByRelativePath.updateValue(record, forKey: record.relativePath) == nil else {
        throw WorkspaceBackupError.invalidManifest(CoreL10n.text("退役归档路径重复"))
      }
    }

    var mergedRecords = [WorkspaceBackupFileRecord]()
    for existingURL in try regularFileURLs(in: existingDirectoryURL) {
      try Task.checkCancellation()
      let relativePath = try relativePath(of: existingURL, under: existingDirectoryURL)
      let archiveRelativePath = Self.retiredFeatureArchivesRelativePrefix + "/" + relativePath
      let existingRecord = WorkspaceBackupFileRecord(
        relativePath: archiveRelativePath,
        component: .workbenchState,
        byteCount: try fileSize(of: existingURL, relativePath: archiveRelativePath),
        sha256: try sha256(of: existingURL, relativePath: archiveRelativePath)
      )
      if let backupRecord = recordByRelativePath[archiveRelativePath],
        backupRecord != existingRecord
      {
        throw WorkspaceBackupError.restoreFailed(
          CoreL10n.format("退役归档文件冲突，已保留原文件：%@", archiveRelativePath)
        )
      }
      let copied = try copyRegularFile(
        from: existingURL,
        to: stagingDirectoryURL.appendingPathComponent(relativePath),
        relativePath: archiveRelativePath,
        component: .workbenchState, restoreFileSystem: restoreFileSystem
      )
      guard copied == existingRecord else {
        throw WorkspaceBackupError.checksumMismatch(archiveRelativePath)
      }
      mergedRecords.append(existingRecord)
    }

    for record in records
    where !fileManager.fileExists(
      atPath: stagingDirectoryURL.appendingPathComponent(
        String(record.relativePath.dropFirst(Self.retiredFeatureArchivesRelativePrefix.count + 1))
      ).path
    ) {
      try Task.checkCancellation()
      let relativePath = String(
        record.relativePath.dropFirst(
          Self.retiredFeatureArchivesRelativePrefix.count + 1
        ))
      let copied = try copyRegularFile(
        from: backupURL.appendingPathComponent(record.relativePath),
        to: stagingDirectoryURL.appendingPathComponent(relativePath),
        relativePath: record.relativePath,
        component: .workbenchState, restoreFileSystem: restoreFileSystem
      )
      guard copied == record else {
        throw WorkspaceBackupError.checksumMismatch(record.relativePath)
      }
      mergedRecords.append(record)
    }
    _ = try validateFileLimits(mergedRecords)
  }

  struct PreparedAttachmentReference {
    var reference: WorkspaceBackupAttachmentReference
    var sourceURL: URL
  }

  struct PreparedAttachmentSnapshot {
    var snapshot: WorkbenchSnapshot
    var references: [PreparedAttachmentReference]
    var unresolvedAttachmentCount: Int
  }

  struct ValidatedBackup {
    var manifest: WorkspaceBackupManifest
    let filesByPath: [String: WorkspaceBackupFileRecord]
    var snapshot: WorkbenchSnapshot?
    var preview: WorkspaceBackupPreview

    func requireWorkbenchSnapshot() throws -> WorkbenchSnapshot {
      guard let snapshot else {
        throw WorkspaceBackupError.missingFile(WorkspaceBackupService.workbenchRelativePath)
      }
      return snapshot
    }
  }

  func prepareAttachmentSnapshot(
    _ originalSnapshot: WorkbenchSnapshot,
    allowsMissingSources: Bool = false
  ) throws -> PreparedAttachmentSnapshot {
    var sourceURLsByPath: [String: URL] = [:]
    var missingSourcePaths = Set<String>()
    var unresolvedAttachmentCount = 0
    for attachment in allAttachments(in: originalSnapshot) {
      try Task.checkCancellation()
      guard
        let sourcePath = attachment.sourceFilePath?.trimmingCharacters(in: .whitespacesAndNewlines),
        !sourcePath.isEmpty
      else {
        unresolvedAttachmentCount += 1
        continue
      }
      guard !sourcePath.hasPrefix(Self.attachmentMarkerPrefix) else {
        throw WorkspaceBackupError.invalidAttachmentReference(sourcePath)
      }
      let sourceURL = URL(fileURLWithPath: sourcePath).standardizedFileURL
      if missingSourcePaths.contains(sourceURL.path) {
        unresolvedAttachmentCount += 1
        continue
      }
      guard sourceURLsByPath[sourceURL.path] == nil else { continue }
      do {
        let values = try sourceURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        if values.isRegularFile == true, values.isSymbolicLink != true,
          fileManager.isReadableFile(atPath: sourceURL.path)
        {
          sourceURLsByPath[sourceURL.path] = sourceURL
          continue
        }
      } catch {
        // Collect every unavailable local source before reporting the failure.
      }
      missingSourcePaths.insert(sourceURL.path)
      unresolvedAttachmentCount += 1
    }
    if !allowsMissingSources && !missingSourcePaths.isEmpty {
      throw WorkspaceBackupError.attachmentSourceUnavailable(
        missingAttachmentSummary(in: originalSnapshot, paths: missingSourcePaths))
    }

    var references: [PreparedAttachmentReference] = []
    var referenceByPath: [String: WorkspaceBackupAttachmentReference] = [:]
    for sourceURL in sourceURLsByPath.values.sorted(by: { $0.path < $1.path }) {
      let digest = SHA256.hash(data: Data(sourceURL.path.utf8))
        .map { String(format: "%02x", $0) }
        .joined()
      let identifier = String(digest.prefix(32))
      let filename = safeFilename(sourceURL.lastPathComponent, fallback: "attachment")
      let reference = WorkspaceBackupAttachmentReference(
        marker: Self.attachmentMarkerPrefix + identifier,
        archiveRelativePath: "\(Self.attachmentsDirectoryName)/\(identifier)-\(filename)",
        restoredRelativePath: "WorkspaceBackup/\(identifier)-\(filename)"
      )
      references.append(
        PreparedAttachmentReference(reference: reference, sourceURL: sourceURL)
      )
      referenceByPath[sourceURL.path] = reference
    }

    var sanitizedSnapshot = originalSnapshot
    sanitizedSnapshot.drafts = try sanitizedSnapshot.drafts.map {
      try sanitizedDraft(
        $0, referenceByPath: referenceByPath, missingSourcePaths: missingSourcePaths)
    }
    sanitizedSnapshot.recycledDrafts = try sanitizedSnapshot.recycledDrafts.map { recycled in
      var copy = recycled
      copy.draft = try sanitizedDraft(
        copy.draft, referenceByPath: referenceByPath, missingSourcePaths: missingSourcePaths)
      return copy
    }
    sanitizedSnapshot.draftVersions = try sanitizedSnapshot.draftVersions.map { version in
      var copy = version
      copy.draft = try sanitizedDraft(
        copy.draft, referenceByPath: referenceByPath, missingSourcePaths: missingSourcePaths)
      return copy
    }
    return PreparedAttachmentSnapshot(
      snapshot: sanitizedSnapshot,
      references: references,
      unresolvedAttachmentCount: unresolvedAttachmentCount
    )
  }

  private func missingAttachmentSummary(in snapshot: WorkbenchSnapshot, paths: Set<String>)
    -> String
  {
    var details = [String]()
    var seen = Set<String>()
    let drafts =
      snapshot.drafts + snapshot.recycledDrafts.map(\.draft)
      + snapshot.draftVersions.map(\.draft)
    for draft in drafts {
      for attachment in draft.attachments {
        guard let path = attachment.sourceFilePath?.trimmedForPublishing, !path.isEmpty else {
          continue
        }
        let source = URL(fileURLWithPath: path).standardizedFileURL.path
        guard paths.contains(source), seen.insert(draft.id.uuidString + source).inserted else {
          continue
        }
        let title = draft.title.trimmedForPublishing.nilIfEmpty ?? CoreL10n.text("未命名文章")
        let displayPath =
          draft.isPrivate && snapshot.privacySettings.masksPrivateContent
          ? CoreL10n.text("内容已遮挡") : source
        details.append("\(title.prefix(120)) — \(displayPath)")
        if details.count > 12 { break }
      }
      if details.count > 12 { break }
    }
    if details.count > 12 { details[12] = "…" }
    let summary = CoreL10n.format("%d 个本地文件不可用，原备份已保留。请恢复文件后重试。", paths.count)
    return ([summary] + details).joined(separator: "\n")
  }

  func sanitizedDraft(
    _ draft: ArticleDraft,
    referenceByPath: [String: WorkspaceBackupAttachmentReference],
    missingSourcePaths: Set<String> = []
  ) throws -> ArticleDraft {
    var copy = draft
    for index in copy.attachments.indices {
      guard
        let sourcePath = copy.attachments[index].sourceFilePath?
          .trimmingCharacters(in: .whitespacesAndNewlines),
        !sourcePath.isEmpty
      else {
        continue
      }
      let key = URL(fileURLWithPath: sourcePath).standardizedFileURL.path
      if missingSourcePaths.contains(key) {
        copy.attachments[index].sourceFilePath = nil
        continue
      }
      guard let reference = referenceByPath[key] else {
        throw WorkspaceBackupError.invalidAttachmentReference(sourcePath)
      }
      copy.attachments[index].sourceFilePath = reference.marker
    }
    return copy
  }

  func restoredSnapshot(
    _ originalSnapshot: WorkbenchSnapshot,
    references: [WorkspaceBackupAttachmentReference],
    attachmentRootURL: URL
  ) throws -> WorkbenchSnapshot {
    let referencesByMarker = Dictionary(uniqueKeysWithValues: references.map { ($0.marker, $0) })
    var snapshot = originalSnapshot
    snapshot.clearTransientRepositoryAccessChecks()
    snapshot.drafts = try snapshot.drafts.map {
      try restoredDraft(
        $0, referencesByMarker: referencesByMarker, attachmentRootURL: attachmentRootURL)
    }
    snapshot.recycledDrafts = try snapshot.recycledDrafts.map { recycled in
      var copy = recycled
      copy.draft = try restoredDraft(
        copy.draft,
        referencesByMarker: referencesByMarker,
        attachmentRootURL: attachmentRootURL
      )
      return copy
    }
    snapshot.draftVersions = try snapshot.draftVersions.map { version in
      var copy = version
      copy.draft = try restoredDraft(
        copy.draft,
        referencesByMarker: referencesByMarker,
        attachmentRootURL: attachmentRootURL
      )
      return copy
    }
    return snapshot
  }

  func restoredDraft(
    _ draft: ArticleDraft,
    referencesByMarker: [String: WorkspaceBackupAttachmentReference],
    attachmentRootURL: URL
  ) throws -> ArticleDraft {
    var copy = draft
    for index in copy.attachments.indices {
      guard let sourcePath = copy.attachments[index].sourceFilePath,
        !sourcePath.isEmpty
      else {
        continue
      }
      guard let reference = referencesByMarker[sourcePath] else {
        throw WorkspaceBackupError.invalidAttachmentReference(sourcePath)
      }
      copy.attachments[index].sourceFilePath =
        attachmentRootURL
        .appendingPathComponent(reference.restoredRelativePath)
        .standardizedFileURL
        .path
    }
    return copy
  }

  func allAttachments(in snapshot: WorkbenchSnapshot) -> [DraftAttachment] {
    snapshot.drafts.flatMap(\.attachments)
      + snapshot.recycledDrafts.flatMap { $0.draft.attachments }
      + snapshot.draftVersions.flatMap { $0.draft.attachments }
  }

  func restoreTransactionURL(for persistenceFileURL: URL) -> URL {
    persistenceFileURL.deletingLastPathComponent().appendingPathComponent(
      Self.restoreTransactionFileName,
      isDirectory: false
    )
  }

  func restoreStagingURL(transactionID: UUID, parentURL: URL) -> URL {
    parentURL.appendingPathComponent(
      ".WorkspaceBackupApplying-\(transactionID.uuidString.lowercased())",
      isDirectory: true
    )
  }

  func restoreRecoveryRootURL(transactionID: UUID, parentURL: URL) -> URL {
    parentURL
      .appendingPathComponent("WorkspaceBackupRecovery", isDirectory: true)
      .appendingPathComponent(
        "BeforeRestore-\(transactionID.uuidString.lowercased())",
        isDirectory: true
      )
  }

  func restorePendingRecoveryURL(recoveryRoot: URL) -> URL {
    recoveryRoot.appendingPathComponent(
      "source.psworkspacebackup",
      isDirectory: true
    )
  }

}
