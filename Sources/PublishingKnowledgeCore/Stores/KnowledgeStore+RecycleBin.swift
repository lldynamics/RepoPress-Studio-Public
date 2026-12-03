import Foundation
import PublishingCoreSupport

@MainActor
extension KnowledgeStore {
  package func recycledDocumentInventory() async throws -> [KnowledgeRecycledDocument] {
    try await service.recycledDocumentsAsync()
  }

  @discardableResult
  public func moveToRecycleBin(
    _ documentIDs: Set<UUID>,
    beforeWrite: @escaping @MainActor () throws -> Void = {}
  ) async -> Bool {
    guard !documentIDs.isEmpty else { return false }
    var succeeded = false
    await enqueueKnowledgeIO { [weak self] in
      guard let self else { return }
      succeeded = await self.moveToRecycleBinAsync(documentIDs, beforeWrite: beforeWrite)
    }
    return succeeded
  }

  private func moveToRecycleBinAsync(
    _ documentIDs: Set<UUID>, beforeWrite: @MainActor () throws -> Void
  ) async -> Bool {
    do {
      try beforeWrite()
      var movingDocuments = documents.filter { documentIDs.contains($0.id) }
      if movingDocuments.count != documentIDs.count {
        movingDocuments = try await activeDocumentInventory().filter { documentIDs.contains($0.id) }
        guard movingDocuments.count == documentIDs.count else {
          throw KnowledgeLibraryError.missingDocument
        }
        try beforeWrite()
      }
      let service = self.service
      let deletedAt = try await noteCloudSyncAdapter.performLocalDeletion(ids: documentIDs) {
        try await service.moveToRecycleBinAndGetDeletedAt(documentIDs: documentIDs)
      }
      documents.removeAll { documentIDs.contains($0.id) }
      searchResults.removeAll { documentIDs.contains($0.document.id) }
      recycledDocuments.insert(
        contentsOf: movingDocuments.map { document in
          var archived = document
          archived.isArchived = true
          archived.updatedAt = deletedAt
          return KnowledgeRecycledDocument(document: archived, deletedAt: deletedAt)
        }, at: 0)
      ensureVisibleSelection()
      statusMessage = "已将 \(documentIDs.count) 条资料移到回收站，可随时恢复。"
      lastError = nil
      Task { await refreshNoteCloudSync() }
      return true
    } catch {
      lastError = error.localizedDescription
      statusMessage = "移到回收站失败：\(error.localizedDescription)"
      return false
    }
  }

  @discardableResult
  public func restoreFromRecycleBin(
    _ documentIDs: Set<UUID>, deletedAt: [UUID: Date] = [:], selectRestored: Bool = true,
    beforeWrite: @escaping @MainActor () throws -> Void = {}
  ) async -> Bool {
    guard !documentIDs.isEmpty else { return false }
    var succeeded = false
    await enqueueKnowledgeIO { [weak self] in
      guard let self else { return }
      succeeded = await self.restoreFromRecycleBinAsync(
        documentIDs, deletedAt: deletedAt, selectRestored: selectRestored, beforeWrite: beforeWrite)
    }
    return succeeded
  }

  private func restoreFromRecycleBinAsync(
    _ documentIDs: Set<UUID>, deletedAt: [UUID: Date], selectRestored: Bool,
    beforeWrite: @MainActor () throws -> Void
  ) async -> Bool {
    do {
      try beforeWrite()
      let now = Date()
      var restoring = recycledDocuments.filter { documentIDs.contains($0.id) }
      if restoring.count != documentIDs.count {
        restoring = try await recycledDocumentInventory().filter { documentIDs.contains($0.id) }
        try beforeWrite()
      }
      try await service.restoreFromRecycleBinAsync(documentIDs: documentIDs, deletedAt: deletedAt)
      recycledDocuments.removeAll { documentIDs.contains($0.id) }
      documents.append(
        contentsOf: restoring.map { recycled in
          var document = recycled.document
          document.isArchived = false
          document.updatedAt = now
          return document
        })
      statusMessage = "已从回收站恢复 \(documentIDs.count) 条资料。"
      Task { await refreshNoteCloudSync() }
      lastError = nil
      if selectRestored, let firstID = documentIDs.first { selectDocument(firstID) }
      return true
    } catch {
      lastError = error.localizedDescription
      statusMessage = "恢复资料失败：\(error.localizedDescription)"
      return false
    }
  }

  @discardableResult
  public func deleteDocument(
    _ documentID: UUID, ifRecycledAt date: Date? = nil,
    beforeWrite: @escaping @MainActor () throws -> Void = {}
  ) async -> Bool {
    var succeeded = false
    await enqueueKnowledgeIO { [weak self] in
      guard let self else { return }
      succeeded = await self.deleteDocumentAsync(
        documentID, ifRecycledAt: date, beforeWrite: beforeWrite)
    }
    return succeeded
  }

  private func deleteDocumentAsync(
    _ documentID: UUID, ifRecycledAt date: Date?, beforeWrite: @MainActor () throws -> Void
  ) async -> Bool {
    do {
      try beforeWrite()
      let service = self.service
      if let date {
        let entry = try await performKnowledgeLibraryIO {
          try service.database().recycledDocuments(documentID: documentID).first
        }
        guard entry?.deletedAt == date else { throw KnowledgeLibraryError.missingDocument }
        try beforeWrite()
      }
      let report = try await noteCloudSyncAdapter.performLocalDeletion(
        ids: [documentID], expectedRecycledAt: date.map { [documentID: $0] }
      ) {
        try await service.deleteDocumentAsync(id: documentID, ifRecycledAt: date)
      }
      documents.removeAll { $0.id == documentID }
      recycledDocuments.removeAll { $0.id == documentID }
      searchResults.removeAll { $0.document.id == documentID }
      pinnedDocumentIDs.remove(documentID)
      ensureVisibleSelection()
      if report.failedStoredFileCount == 0 {
        statusMessage = "资料已永久删除，本地副本和检索索引已清理。"
      } else {
        statusMessage = "资料和检索索引已删除；有 \(report.failedStoredFileCount) 个本地副本因文件权限未能清理。"
      }
      lastError = nil
      Task { await refreshNoteCloudSync() }
      return true
    } catch {
      lastError = error.localizedDescription
      statusMessage = "删除失败：\(error.localizedDescription)"
      return false
    }
  }

  public func emptyRecycleBin() async -> KnowledgeRecycleBinCleanupSummary {
    await permanentlyDeleteRecycledDocuments(
      confirmed: Dictionary(uniqueKeysWithValues: recycledDocuments.map { ($0.id, $0.deletedAt) }))
  }

  /// Permanently deletes only the recycle-bin generations the user confirmed.
  public func permanentlyDeleteRecycledDocuments(confirmed: [UUID: Date]) async
    -> KnowledgeRecycleBinCleanupSummary
  {
    let count = confirmed.count
    guard count > 0, !isBusy else {
      return KnowledgeRecycleBinCleanupSummary(
        requestedDocumentCount: count,
        removedDocumentCount: 0,
        failedDocumentCount: count,
        removedStoredFileCount: 0,
        failedStoredFileCount: 0
      )
    }
    let busyOperationID = beginBusyOperation()
    defer { finishBusyOperation(busyOperationID) }
    do {
      return try await performQueuedKnowledgeMutation { [weak self] in
        guard let self else {
          return KnowledgeRecycleBinCleanupSummary(
            requestedDocumentCount: count,
            removedDocumentCount: 0,
            failedDocumentCount: count,
            removedStoredFileCount: 0,
            failedStoredFileCount: 0
          )
        }
        return await self.permanentlyDeleteRecycledDocumentsMutation(confirmed: confirmed)
      }
    } catch {
      return KnowledgeRecycleBinCleanupSummary(
        requestedDocumentCount: count,
        removedDocumentCount: 0,
        failedDocumentCount: count,
        removedStoredFileCount: 0,
        failedStoredFileCount: 0
      )
    }
  }

  private func permanentlyDeleteRecycledDocumentsMutation(
    confirmed: [UUID: Date]
  ) async -> KnowledgeRecycleBinCleanupSummary {
    let count = confirmed.count
    let result: KnowledgeRecycleBinDeletionResult
    do {
      let service = self.service
      result = try await noteCloudSyncAdapter.performLocalDeletion(
        ids: Set(confirmed.keys), expectedRecycledAt: confirmed
      ) {
        try await service.deleteRecycledDocumentsAsync(expectedDeletedAt: confirmed)
      }
    } catch is CancellationError {
      return KnowledgeRecycleBinCleanupSummary(
        requestedDocumentCount: count,
        removedDocumentCount: 0,
        failedDocumentCount: 0,
        removedStoredFileCount: 0,
        failedStoredFileCount: 0
      )
    } catch {
      lastError = error.localizedDescription
      statusMessage = "清空回收站失败：\(error.localizedDescription)"
      return KnowledgeRecycleBinCleanupSummary(
        requestedDocumentCount: count,
        removedDocumentCount: 0,
        failedDocumentCount: count,
        removedStoredFileCount: 0,
        failedStoredFileCount: 0
      )
    }

    let removedIDSet = Set(result.removedIDs)
    documents.removeAll { removedIDSet.contains($0.id) }
    recycledDocuments.removeAll { removedIDSet.contains($0.id) }
    searchResults.removeAll { removedIDSet.contains($0.document.id) }
    pinnedDocumentIDs.subtract(removedIDSet)
    ensureVisibleSelection()

    let summary = KnowledgeRecycleBinCleanupSummary(
      requestedDocumentCount: count,
      removedDocumentCount: removedIDSet.count,
      failedDocumentCount: result.failedDocumentCount,
      removedStoredFileCount: result.removedStoredFileCount,
      failedStoredFileCount: result.failedStoredFileCount
    )
    if result.wasCancelled {
      statusMessage = CoreL10n.format(
        "回收站清理已取消：已永久删除 %d 条资料，剩余项目保持不变。",
        summary.removedDocumentCount
      )
      lastError = nil
    } else if summary.failedDocumentCount == 0, summary.failedStoredFileCount == 0 {
      statusMessage = CoreL10n.format(
        "资料库回收站已清空：永久删除 %d 条资料。",
        summary.removedDocumentCount
      )
      lastError = nil
    } else {
      statusMessage = CoreL10n.format(
        "资料库回收站已清理：删除 %d 条，%d 条未能删除，%d 个本地文件未能移除。",
        summary.removedDocumentCount,
        summary.failedDocumentCount,
        summary.failedStoredFileCount
      )
      lastError = statusMessage
    }
    return summary
  }
}
