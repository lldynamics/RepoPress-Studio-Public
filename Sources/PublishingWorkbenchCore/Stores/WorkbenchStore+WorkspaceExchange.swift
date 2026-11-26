import Foundation
import PublishingBackupCore

@MainActor
extension WorkbenchStore {
  public func makeWorkspaceExchangeData(allowOmittingFrontMatter: Bool = false) async throws
    -> Data
  {
    guard !isPersistenceRecoveryWriteProtected else {
      throw WorkspaceExchangeError.unavailable
    }
    guard flushPendingChanges() else { throw WorkspaceExchangeError.unavailable }
    try flushWorkspaceExchangeBuffers()
    let sourceProfiles = profiles
    let sourceDrafts = drafts
    let attachmentRoot = managedAttachmentFileStore.rootDirectoryURL
    return try await WorkspaceExchangeTransferService.perform {
      try WorkspaceExchangeTransferService.makeData(
        profiles: sourceProfiles,
        drafts: sourceDrafts,
        attachmentRootURL: attachmentRoot,
        allowOmittingFrontMatter: allowOmittingFrontMatter
      )
    }
  }

  public func previewWorkspaceExchange(data: Data) async throws -> WorkspaceExchangePreview {
    guard !isPersistenceRecoveryWriteProtected else {
      throw WorkspaceExchangeError.unavailable
    }
    try flushWorkspaceExchangeBuffers()
    let localProfiles = profiles
    let localDrafts = drafts
    let localPrivacySettings = privacySettings
    let attachmentRoot = managedAttachmentFileStore.rootDirectoryURL
    let preview = try await WorkspaceExchangeTransferService.perform {
      var preview = try WorkspaceExchangeCodec.preview(data, existingProfiles: localProfiles)
      preview.comparisonRows = try WorkspaceExchangeComparisonService.rows(
        package: preview.package, existingProfiles: localProfiles,
        existingDrafts: localDrafts, attachmentRootURL: attachmentRoot,
        masksPrivateContent: localPrivacySettings.masksPrivateContent)
      return preview
    }
    try flushWorkspaceExchangeBuffers()
    guard
      drafts.map(WorkspaceExchangeComparisonService.evidenceDraft)
        == localDrafts.map(WorkspaceExchangeComparisonService.evidenceDraft),
      profiles == localProfiles,
      privacySettings == localPrivacySettings
    else {
      throw WorkspaceExchangeError.previewChanged
    }
    return preview
  }

  @discardableResult
  public func importWorkspaceExchange(
    _ preview: WorkspaceExchangePreview,
    profileMappings: [UUID: WorkspaceExchangeProfileMapping],
    slugOverrides: [UUID: String] = [:],
    skippedDraftIDs: Set<UUID> = []
  ) async throws -> Int {
    guard !isPersistenceRecoveryWriteProtected else {
      throw WorkspaceExchangeError.unavailable
    }
    try flushWorkspaceExchangeBuffers()
    let sourceData = preview.sourceData
    var verifiedPackage = try await WorkspaceExchangeTransferService.perform {
      try WorkspaceExchangeCodec.decode(sourceData)
    }
    // Verification can be expensive for large packages. Re-enter against the
    // current workspace before resolving destinations or preparing any files.
    guard !isPersistenceRecoveryWriteProtected else {
      throw WorkspaceExchangeError.unavailable
    }
    try flushWorkspaceExchangeBuffers()
    guard verifiedPackage.manifest == preview.package.manifest else {
      throw WorkspaceExchangeError.invalidPayloadHash
    }
    guard skippedDraftIDs.isSubset(of: Set(verifiedPackage.payload.drafts.map(\.id))) else {
      throw WorkspaceExchangeError.invalidReference("跳过列表包含包外草稿")
    }
    let originalPackage = verifiedPackage
    verifiedPackage.payload.drafts.removeAll { skippedDraftIDs.contains($0.id) }
    let effectiveSlugOverrides = slugOverrides.filter { !skippedDraftIDs.contains($0.key) }
    let sourceProfileIDs = Set(verifiedPackage.payload.profiles.map(\.id))
    let requiredProfileIDs = Set(
      verifiedPackage.payload.drafts.compactMap { draft in
        draft.scope == "site" ? draft.sourceProfileID : nil
      })
    guard sourceProfileIDs.allSatisfy({ profileMappings[$0] != nil }),
      requiredProfileIDs.allSatisfy({ profileMappings[$0] != nil })
    else {
      throw WorkspaceExchangeError.invalidReference("站点草稿必须映射到现有或新站点配置")
    }
    let currentProfileIDs = Set(profiles.map(\.id))
    for (sourceID, mapping) in profileMappings {
      switch mapping {
      case .existing(let destinationID):
        guard currentProfileIDs.contains(destinationID) else {
          throw WorkspaceExchangeError.invalidReference("目标站点配置已不存在")
        }
      case .importAsNewProfile:
        guard sourceProfileIDs.contains(sourceID) else {
          throw WorkspaceExchangeError.invalidReference("包外的来源配置不能被重建")
        }
      }
    }
    guard
      profileMappings.keys.allSatisfy({
        sourceProfileIDs.contains($0) || requiredProfileIDs.contains($0)
      })
    else {
      throw WorkspaceExchangeError.invalidReference("存在无关的站点配置映射")
    }

    let initialConflicts = try WorkspaceExchangePathConflictService.conflicts(
      package: verifiedPackage,
      profileMappings: profileMappings,
      slugOverrides: effectiveSlugOverrides,
      existingProfiles: profiles,
      existingDrafts: drafts
    )
    if let conflict = initialConflicts.first {
      throw WorkspaceExchangeError.duplicatePublishPath(conflict.path)
    }

    let activeProfile = activeProfileID
    let targetProfiles = profiles
    let attachmentStore = ManagedAttachmentFileStore(
      rootDirectoryURL: managedAttachmentFileStore.rootDirectoryURL,
      sanitizesSensitiveImageMetadata: false
    )
    let packageToImport = verifiedPackage
    let prepared = try await WorkspaceExchangeTransferService.perform(
      onDiscard: {
        WorkspaceExchangeTransferService.discardPreparedImport($0, attachmentStore: attachmentStore)
      },
      {
        try WorkspaceExchangeTransferService.prepareImport(
          package: packageToImport,
          profileMappings: profileMappings,
          slugOverrides: effectiveSlugOverrides,
          activeProfileID: activeProfile,
          existingProfiles: targetProfiles,
          attachmentStore: attachmentStore
        )
      })
    defer { try? FileManager.default.removeItem(at: prepared.stagingURL) }
    do {
      try Task.checkCancellation()
      try flushWorkspaceExchangeBuffers()
      guard profiles == targetProfiles, activeProfileID == activeProfile else {
        throw WorkspaceExchangeError.previewChanged
      }
      try await validateWorkspaceExchangeSkippedDrafts(
        skippedDraftIDs, package: originalPackage, preview: preview)
      guard profiles == targetProfiles, activeProfileID == activeProfile else {
        throw WorkspaceExchangeError.previewChanged
      }
      let currentConflicts = try WorkspaceExchangePathConflictService.conflicts(
        package: verifiedPackage,
        profileMappings: profileMappings,
        slugOverrides: effectiveSlugOverrides,
        existingProfiles: profiles,
        existingDrafts: drafts
      )
      if let conflict = currentConflicts.first {
        throw WorkspaceExchangeError.duplicatePublishPath(conflict.path)
      }
      guard !isPersistenceRecoveryWriteProtected,
        prepared.drafts.allSatisfy({ incoming in
          !drafts.contains(where: { $0.id == incoming.id })
        }),
        prepared.profiles.allSatisfy({ incoming in
          !profiles.contains(where: { $0.id == incoming.id })
        })
      else { throw WorkspaceExchangeError.unavailable }

      // Editor buffers are committed before taking the rollback baseline, so
      // a failed import never erases text typed while the preview was open.
      try flushWorkspaceExchangeBuffers()
      try publishingStore.validateEditingActivityForAppending(prepared.drafts)
      let previousDrafts = publishingStore.drafts
      let previousProfiles = publishingStore.profiles
      publishingStore.profiles.append(contentsOf: prepared.profiles)
      publishingStore.drafts.append(contentsOf: prepared.drafts)
      invalidateDraftDerivedCaches()
      persistenceStore.markUnsavedChanges()
      let persisted = persistenceStore.flush(
        input: persistenceStore.persistence.snapshotInput(from: self)
      )
      guard persisted, !persistenceStore.isRecoveryWriteProtected else {
        publishingStore.drafts = previousDrafts
        publishingStore.profiles = previousProfiles
        invalidateDraftDerivedCaches()
        persistenceStore.markUnsavedChanges()
        // A save may have reached disk before reporting an error. Preserve
        // promoted attachment files and protect follow-up writes on uncertainty.
        persistenceStore.protectWritesForUnrecoverableSnapshot(
          message: persistenceStore.lastSaveError ?? persistenceStore.status
        )
        throw WorkspaceExchangeError.persistenceFailed
      }
      return prepared.drafts.count
    } catch {
      if !(error is WorkspaceExchangeError
        && error as? WorkspaceExchangeError == .persistenceFailed)
      {
        for url in prepared.promotedAttachmentURLs {
          try? attachmentStore.discardStoredFile(at: url)
        }
      }
      throw error
    }
  }

  private func flushWorkspaceExchangeBuffers() throws {
    let pending = publishingStore.draftBodyEditorBuffers.filter { $0.value.isDirty }
    flushDraftBodyEditorBuffers()
    guard !publishingStore.draftBodyEditorBuffers.values.contains(where: \.isDirty),
      pending.allSatisfy({ id, buffer in
        drafts.first(where: { $0.id == id })?.bodyMarkdown == buffer.bodyMarkdown
      })
    else { throw WorkspaceExchangeError.previewChanged }
  }

  private func validateWorkspaceExchangeSkippedDrafts(
    _ skipped: Set<UUID>, package: WorkspaceExchangePackage, preview: WorkspaceExchangePreview
  ) async throws {
    guard !skipped.isEmpty else { return }
    try flushWorkspaceExchangeBuffers()
    let currentDrafts = drafts
    let currentProfiles = profiles
    let currentPrivacySettings = privacySettings
    let attachmentRoot = managedAttachmentFileStore.rootDirectoryURL
    var selected = package
    selected.payload.drafts.removeAll { !skipped.contains($0.id) }
    let comparisonPackage = selected
    let rows = try await WorkspaceExchangeTransferService.perform {
      try WorkspaceExchangeComparisonService.rows(
        package: comparisonPackage, existingProfiles: currentProfiles,
        existingDrafts: currentDrafts, attachmentRootURL: attachmentRoot,
        masksPrivateContent: currentPrivacySettings.masksPrivateContent)
    }
    try flushWorkspaceExchangeBuffers()
    guard
      currentDrafts.map(WorkspaceExchangeComparisonService.evidenceDraft)
        == drafts.map(WorkspaceExchangeComparisonService.evidenceDraft),
      currentProfiles == profiles,
      currentPrivacySettings == privacySettings
    else {
      throw WorkspaceExchangeError.previewChanged
    }
    let previous = Dictionary(uniqueKeysWithValues: preview.comparisonRows.map { ($0.id, $0) })
    guard rows.count == skipped.count,
      rows.allSatisfy({ row in
        guard let original = previous[row.id], let evidence = original.localEvidenceSHA256 else {
          return false
        }
        return row.localEvidenceSHA256 == evidence && row.match == original.match
          && row.match != .unknown
      })
    else { throw WorkspaceExchangeError.previewChanged }
  }

}
