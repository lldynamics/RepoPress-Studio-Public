import Combine
import Foundation
import PublishingCoreSupport

@MainActor
extension KnowledgeStore {
  /// Creates a local-only blank note and selects it for immediate writing.
  @discardableResult
  public func createQuickNote() async -> KnowledgeNote? {
    await createNote(KnowledgeNote())
  }

  @discardableResult
  public func createNote(
    _ note: KnowledgeNote, selectSavedNote: Bool = true,
    beforeWrite: @escaping @MainActor () throws -> Void = {}
  ) async -> KnowledgeNote? {
    let busyOperationID = beginBusyOperation()
    defer { finishBusyOperation(busyOperationID) }
    do {
      let saved = try await performQueuedKnowledgeMutation { [service] in
        try beforeWrite()
        return try await service.createNoteAsync(note)
      }
      await waitAfterAcceptedMutationBeforeProjection()
      await reloadAfterAcceptedMutation(
        selecting: selectSavedNote ? saved.id : nil, selectFirstWhenEmpty: selectSavedNote)
      Task { await refreshNoteCloudSync() }
      statusMessage = "已新建本地笔记。"
      lastError = nil
      return saved
    } catch {
      lastError = error.localizedDescription
      statusMessage = "新建笔记失败：\(error.localizedDescription)"
      return nil
    }
  }

  @discardableResult
  public func updateNote(_ note: KnowledgeNote, expectedContentRevision: String? = nil) async
    -> KnowledgeNote?
  {
    let result = await saveNoteEditorDraft(note, expectedContentRevision: expectedContentRevision)
    guard case .saved(let saved) = result else { return nil }
    return saved
  }

  /// Saves an editor draft and preserves a stale revision as a typed result so
  /// the caller can make a durable conflict copy only for that condition.
  public func saveNoteEditorDraft(
    _ note: KnowledgeNote,
    expectedContentRevision: String?, selectSavedNote: Bool = true,
    beforeWrite: @escaping @MainActor () throws -> Void = {}
  ) async -> KnowledgeNoteEditorSaveResult {
    let busyOperationID = beginBusyOperation()
    defer { finishBusyOperation(busyOperationID) }
    do {
      let saved = try await performQueuedKnowledgeMutation { [service] in
        try beforeWrite()
        if let expectedContentRevision {
          return try await service.updateNoteAsync(
            note, expectedContentRevision: expectedContentRevision)
        }
        return try await service.updateNoteAsync(note)
      }
      await waitAfterAcceptedMutationBeforeProjection()
      await reloadAfterAcceptedMutation(
        selecting: selectSavedNote ? saved.id : nil, selectFirstWhenEmpty: selectSavedNote)
      Task { await refreshNoteCloudSync() }
      statusMessage = saved.isArchived ? "笔记已归档。" : "笔记已保存。"
      lastError = nil
      return .saved(saved)
    } catch {
      let message = error.localizedDescription
      lastError = message
      statusMessage = "笔记保存失败：\(message)"
      if let libraryError = error as? KnowledgeLibraryError,
        case .staleNoteRevision = libraryError
      {
        return .staleRevision
      }
      return .failure(message)
    }
  }

  /// Keeps legacy synchronous UI actions responsive while their persistence
  /// work awaits the cancellable service boundary. The lease belongs to the
  /// scheduled operation, so another completion cannot clear busy state.
  func enqueueKnowledgeIO(_ operation: @escaping @MainActor () async -> Void) async {
    let busyOperationID = beginBusyOperation()
    await performQueuedKnowledgeMutation { [weak self] in
      guard let self else { return }
      defer { finishBusyOperation(busyOperationID) }
      await operation()
    }
  }

  public func createFolder(name: String) async {
    await enqueueKnowledgeIO { [weak self] in
      await self?.createFolderAsync(name: name)
    }
  }

  private func createFolderAsync(name: String) async {
    do {
      let folder = try await service.createFolderAsync(name: name)
      folders.append(folder)
      folders.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
      folderScope = .folder(folder.id)
      ensureVisibleSelection()
      statusMessage = "已创建资料文件夹“\(folder.name)”。"
      lastError = nil
    } catch {
      lastError = error.localizedDescription
      statusMessage = "新建文件夹失败：\(error.localizedDescription)"
    }
  }

  public func renameFolder(id: UUID, name: String) async {
    await enqueueKnowledgeIO { [weak self] in
      await self?.renameFolderAsync(id: id, name: name)
    }
  }

  private func renameFolderAsync(id: UUID, name: String) async {
    do {
      _ = try await service.renameFolderAsync(id: id, name: name)
      folders = try await service.foldersAsync()
      statusMessage = "资料文件夹已重命名。"
      lastError = nil
    } catch {
      lastError = error.localizedDescription
      statusMessage = "重命名失败：\(error.localizedDescription)"
    }
  }

  public func deleteFolder(id: UUID) async {
    let name = folder(id: id)?.name ?? "文件夹"
    await enqueueKnowledgeIO { [weak self] in
      await self?.deleteFolderAsync(id: id, name: name)
    }
  }

  private func deleteFolderAsync(id: UUID, name: String) async {
    do {
      try await service.deleteFolderAsync(id: id)
      folders.removeAll { $0.id == id }
      for index in documents.indices where documents[index].folderID == id {
        documents[index].folderID = nil
      }
      searchResults = searchResults.map { result in
        guard result.document.folderID == id else { return result }
        var updated = result
        updated.document.folderID = nil
        return updated
      }
      if folderScope == .folder(id) {
        folderScope = .unfiled
      }
      ensureVisibleSelection()
      statusMessage = "已删除“\(name)”，其中资料已移到未分类。"
      lastError = nil
    } catch {
      lastError = error.localizedDescription
      statusMessage = "删除文件夹失败：\(error.localizedDescription)"
    }
  }

  public func moveDocument(_ documentID: UUID, to folderID: UUID?) async {
    await enqueueKnowledgeIO { [weak self] in
      await self?.moveDocumentAsync(documentID, to: folderID)
    }
  }

  private func moveDocumentAsync(_ documentID: UUID, to folderID: UUID?) async {
    do {
      try await service.setFolderAsync(folderID, documentID: documentID)
      let now = Date()
      if let index = documents.firstIndex(where: { $0.id == documentID }) {
        documents[index].folderID = folderID
        documents[index].updatedAt = now
      }
      searchResults = searchResults.map { result in
        guard result.document.id == documentID else { return result }
        var updated = result
        updated.document.folderID = folderID
        updated.document.updatedAt = now
        return updated
      }
      ensureVisibleSelection()
      let destination = folder(id: folderID)?.name ?? "未分类"
      statusMessage = "资料已移到“\(destination)”。"
      lastError = nil
    } catch {
      lastError = error.localizedDescription
      statusMessage = "移动资料失败：\(error.localizedDescription)"
    }
  }

  public func moveDocuments(_ documentIDs: Set<UUID>, to folderID: UUID?) async {
    guard !documentIDs.isEmpty else { return }
    await enqueueKnowledgeIO { [weak self] in
      await self?.moveDocumentsAsync(documentIDs, to: folderID)
    }
  }

  private func moveDocumentsAsync(_ documentIDs: Set<UUID>, to folderID: UUID?) async {
    do {
      try await service.setFolderAsync(folderID, documentIDs: documentIDs)
      let now = Date()
      for index in documents.indices where documentIDs.contains(documents[index].id) {
        documents[index].folderID = folderID
        documents[index].updatedAt = now
      }
      searchResults = searchResults.map { result in
        guard documentIDs.contains(result.document.id) else { return result }
        var updated = result
        updated.document.folderID = folderID
        updated.document.updatedAt = now
        return updated
      }
      ensureVisibleSelection()
      let destination = folder(id: folderID)?.name ?? "未分类"
      statusMessage = "已将 \(documentIDs.count) 条资料移到“\(destination)”。"
      lastError = nil
    } catch {
      lastError = error.localizedDescription
      statusMessage = "批量移动失败：\(error.localizedDescription)"
    }
  }

  public func addTags(_ tags: [String], to documentIDs: Set<UUID>) async {
    guard !documentIDs.isEmpty else { return }
    await enqueueKnowledgeIO { [weak self] in
      await self?.addTagsAsync(tags, to: documentIDs)
    }
  }

  private func addTagsAsync(_ tags: [String], to documentIDs: Set<UUID>) async {
    do {
      try await service.addTagsAsync(tags, documentIDs: documentIDs)
      let now = Date()
      for index in documents.indices where documentIDs.contains(documents[index].id) {
        for tag in tags.map({ $0.trimmedForPublishing }).filter({ !$0.isEmpty })
        where
          !documents[index].tags.contains(where: {
            $0.compare(tag, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
          })
        {
          documents[index].tags.append(tag)
        }
        documents[index].updatedAt = now
      }
      searchResults = []
      if !searchText.trimmedForPublishing.isEmpty { updateSearchText(searchText) }
      ensureVisibleSelection()
      statusMessage = "已为 \(documentIDs.count) 条资料添加标签。"
      lastError = nil
    } catch {
      lastError = error.localizedDescription
      statusMessage = "批量添加标签失败：\(error.localizedDescription)"
    }
  }

  @discardableResult
  public func updateMetadata(
    documentID: UUID,
    metadata: KnowledgeDocumentMetadata
  ) async -> Bool {
    var succeeded = false
    await enqueueKnowledgeIO { [weak self] in
      guard let self else { return }
      succeeded = await self.updateMetadataAsync(documentID: documentID, metadata: metadata)
    }
    return succeeded
  }

  private func updateMetadataAsync(
    documentID: UUID,
    metadata: KnowledgeDocumentMetadata
  ) async -> Bool {
    do {
      let updatedDocument = try await service.updateMetadataAsync(
        documentID: documentID,
        metadata: metadata
      )
      if let index = documents.firstIndex(where: { $0.id == documentID }) {
        documents[index] = updatedDocument
      }
      searchResults = searchResults.map { result in
        guard result.document.id == documentID else { return result }
        var updated = result
        updated.document = updatedDocument
        return updated
      }
      ensureVisibleSelection()
      statusMessage = "资料元数据已保存，并已更新全文与语义索引。"
      lastError = nil
      return true
    } catch {
      lastError = error.localizedDescription
      statusMessage = "元数据保存失败：\(error.localizedDescription)"
      return false
    }
  }

  public func makeImportPreview(
    sourceURL: URL,
    options: KnowledgeImportOptions = KnowledgeImportOptions(),
    progress: (@Sendable (KnowledgeImportProgress) -> Void)? = nil
  ) async throws -> KnowledgeImportPreview {
    statusMessage = "正在分析资料…"
    do {
      let preview = try await service.makeImportPreview(
        sourceURL: sourceURL, options: options, progress: progress
      )
      try Task.checkCancellation()
      lastError = nil
      statusMessage = "资料预览已生成。"
      return preview
    } catch is CancellationError {
      lastError = nil
      statusMessage = CoreL10n.text("资料分析已取消。")
      throw CancellationError()
    } catch {
      lastError = error.localizedDescription
      statusMessage = "资料分析失败：\(error.localizedDescription)"
      throw error
    }
  }

  public func makeImportPreview(
    sourceURLs: [URL],
    options: KnowledgeImportOptions = KnowledgeImportOptions(),
    progress: (@Sendable (KnowledgeImportProgress) -> Void)? = nil
  ) async throws -> KnowledgeImportPreview {
    statusMessage = "正在分析拖入的资料…"
    do {
      let preview = try await service.makeImportPreview(
        sourceURLs: sourceURLs,
        options: options,
        progress: progress
      )
      try Task.checkCancellation()
      lastError = nil
      statusMessage = "拖放资料预览已生成。"
      return preview
    } catch is CancellationError {
      lastError = nil
      statusMessage = CoreL10n.text("资料分析已取消。")
      throw CancellationError()
    } catch {
      lastError = error.localizedDescription
      statusMessage = "拖放资料分析失败：\(error.localizedDescription)"
      throw error
    }
  }

  public func setAllowsLocalSemanticIndex(_ allowsLocalSemanticIndex: Bool, documentID: UUID) async
  {
    await enqueueKnowledgeIO { [weak self] in
      await self?.setAllowsLocalSemanticIndexAsync(
        allowsLocalSemanticIndex,
        documentID: documentID
      )
    }
  }

  private func setAllowsLocalSemanticIndexAsync(
    _ allowsLocalSemanticIndex: Bool,
    documentID: UUID
  ) async {
    do {
      try await service.setAllowsLocalSemanticIndexAsync(
        allowsLocalSemanticIndex,
        documentID: documentID
      )
      if let index = documents.firstIndex(where: { $0.id == documentID }) {
        documents[index].allowsLocalSemanticIndex = allowsLocalSemanticIndex
        documents[index].updatedAt = Date()
      }
      searchResults = searchResults.map { result in
        guard result.document.id == documentID else { return result }
        var updated = result
        updated.document.allowsLocalSemanticIndex = allowsLocalSemanticIndex
        return updated
      }
      ensureVisibleSelection()
      statusMessage =
        allowsLocalSemanticIndex
        ? "这条资料已建立本地语义索引。"
        : "这条资料已关闭本地语义索引。"
      lastError = nil
    } catch {
      lastError = error.localizedDescription
      statusMessage = "资料设置保存失败：\(error.localizedDescription)"
    }
  }

  public func setAllowsLocalSemanticIndex(_ allowsLocalSemanticIndex: Bool, documentIDs: Set<UUID>)
    async
  {
    guard !documentIDs.isEmpty else { return }
    await enqueueKnowledgeIO { [weak self] in
      await self?.setAllowsLocalSemanticIndexAsync(
        allowsLocalSemanticIndex,
        documentIDs: documentIDs
      )
    }
  }

  private func setAllowsLocalSemanticIndexAsync(
    _ allowsLocalSemanticIndex: Bool,
    documentIDs: Set<UUID>
  ) async {
    do {
      try await service.setAllowsLocalSemanticIndexAsync(
        allowsLocalSemanticIndex,
        documentIDs: documentIDs
      )
      let now = Date()
      for index in documents.indices where documentIDs.contains(documents[index].id) {
        documents[index].allowsLocalSemanticIndex = allowsLocalSemanticIndex
        documents[index].updatedAt = now
      }
      searchResults = searchResults.map { result in
        guard documentIDs.contains(result.document.id) else { return result }
        var updated = result
        updated.document.allowsLocalSemanticIndex = allowsLocalSemanticIndex
        updated.document.updatedAt = now
        return updated
      }
      ensureVisibleSelection()
      statusMessage =
        allowsLocalSemanticIndex
        ? "已为 \(documentIDs.count) 条资料建立本地语义索引。"
        : "已关闭 \(documentIDs.count) 条资料的本地语义索引。"
      lastError = nil
    } catch {
      lastError = error.localizedDescription
      statusMessage = "批量本地语义索引设置失败：\(error.localizedDescription)"
    }
  }

  public func setAllowsRemoteAIUse(_ allowsRemoteAIUse: Bool, documentID: UUID) async {
    await enqueueKnowledgeIO { [weak self] in
      await self?.setAllowsRemoteAIUseAsync(allowsRemoteAIUse, documentID: documentID)
    }
  }

  private func setAllowsRemoteAIUseAsync(
    _ allowsRemoteAIUse: Bool,
    documentID: UUID
  ) async {
    do {
      try await service.setAllowsRemoteAIUseAsync(allowsRemoteAIUse, documentID: documentID)
      if let index = documents.firstIndex(where: { $0.id == documentID }) {
        documents[index].allowsRemoteAIUse = allowsRemoteAIUse
        documents[index].updatedAt = Date()
      }
      searchResults = searchResults.map { result in
        guard result.document.id == documentID else { return result }
        var updated = result
        updated.document.allowsRemoteAIUse = allowsRemoteAIUse
        return updated
      }
      ensureVisibleSelection()
      statusMessage =
        allowsRemoteAIUse
        ? "这条资料已允许发送给远程 AI。"
        : "这条资料已禁止发送给远程 AI。"
      lastError = nil
    } catch {
      lastError = error.localizedDescription
      statusMessage = "资料远程 AI 权限保存失败：\(error.localizedDescription)"
    }
  }

  public func setAllowsRemoteAIUse(_ allowsRemoteAIUse: Bool, documentIDs: Set<UUID>) async {
    guard !documentIDs.isEmpty else { return }
    await enqueueKnowledgeIO { [weak self] in
      await self?.setAllowsRemoteAIUseAsync(allowsRemoteAIUse, documentIDs: documentIDs)
    }
  }

  private func setAllowsRemoteAIUseAsync(
    _ allowsRemoteAIUse: Bool,
    documentIDs: Set<UUID>
  ) async {
    do {
      try await service.setAllowsRemoteAIUseAsync(allowsRemoteAIUse, documentIDs: documentIDs)
      let now = Date()
      for index in documents.indices where documentIDs.contains(documents[index].id) {
        documents[index].allowsRemoteAIUse = allowsRemoteAIUse
        documents[index].updatedAt = now
      }
      searchResults = searchResults.map { result in
        guard documentIDs.contains(result.document.id) else { return result }
        var updated = result
        updated.document.allowsRemoteAIUse = allowsRemoteAIUse
        updated.document.updatedAt = now
        return updated
      }
      ensureVisibleSelection()
      statusMessage =
        allowsRemoteAIUse
        ? "已允许发送给远程 AI 的资料：\(documentIDs.count) 条。"
        : "已禁止发送给远程 AI 的资料：\(documentIDs.count) 条。"
      lastError = nil
    } catch {
      lastError = error.localizedDescription
      statusMessage = "批量远程 AI 权限设置失败：\(error.localizedDescription)"
    }
  }

  @available(*, deprecated, message: "请使用 setAllowsRemoteAIUse")
  public func setAllowsAIUse(_ allowsAIUse: Bool, documentID: UUID) async {
    await setAllowsRemoteAIUse(allowsAIUse, documentID: documentID)
  }

  @available(*, deprecated, message: "请使用 setAllowsRemoteAIUse")
  public func setAllowsAIUse(_ allowsAIUse: Bool, documentIDs: Set<UUID>) async {
    await setAllowsRemoteAIUse(allowsAIUse, documentIDs: documentIDs)
  }

  public func makeSourceRefreshPreview(
    documentID: UUID, replacement: KnowledgeImportPreview? = nil
  ) async throws -> KnowledgeSourceRefreshPreview {
    statusMessage = "正在检查资料来源更新…"
    do {
      let preview = try await service.makeSourceRefreshPreview(
        documentID: documentID, replacement: replacement)
      statusMessage =
        preview.difference.hasChanges
        ? "已发现来源内容变化，可预览后更新。"
        : "来源内容与当前版本一致。"
      lastError = nil
      return preview
    } catch {
      lastError = error.localizedDescription
      statusMessage = "来源检查失败：\(error.localizedDescription)"
      throw error
    }
  }

  public func revisionDifference(
    documentID: UUID,
    revisionID: UUID
  ) async throws -> KnowledgeRevisionDifference {
    try await service.revisionDifferenceAsync(documentID: documentID, revisionID: revisionID)
  }

  @discardableResult
  public func applySourceRefresh(_ preview: KnowledgeSourceRefreshPreview) async -> Bool {
    let busyOperationID = beginBusyOperation()
    defer { finishBusyOperation(busyOperationID) }
    do {
      let result = try await performQueuedKnowledgeMutation { [service] in
        try await service.applySourceRefresh(preview)
      }
      await waitAfterAcceptedMutationBeforeProjection()
      await reloadAfterAcceptedMutation()
      statusMessage =
        result.updatedCount > 0
        ? "来源更新已保存为新版本，可在版本历史中恢复旧内容。"
        : "来源内容未变化，没有创建重复版本。"
      lastError = nil
      return true
    } catch {
      lastError = error.localizedDescription
      statusMessage = "来源更新失败：\(error.localizedDescription)"
      return false
    }
  }

  @discardableResult
  public func restoreRevision(
    _ revisionID: UUID, documentID: UUID, expectedCurrent: UUID? = nil,
    beforeWrite: (@MainActor () throws -> Void)? = nil
  ) async -> Bool {
    var succeeded = false
    await enqueueKnowledgeIO { [weak self] in
      guard let self else { return }
      do { try beforeWrite?() } catch { return }
      succeeded = await self.restoreRevisionAsync(
        revisionID, documentID: documentID, expectedCurrent: expectedCurrent)
    }
    return succeeded
  }

  private func restoreRevisionAsync(_ revisionID: UUID, documentID: UUID, expectedCurrent: UUID?)
    async -> Bool
  {
    do {
      let restored = try await service.restoreRevisionAsync(
        documentID: documentID,
        revisionID: revisionID, expectedCurrent: expectedCurrent
      )
      if let index = documents.firstIndex(where: { $0.id == documentID }) {
        documents[index] = restored
      }
      if selectedDocumentID == documentID {
        loadDocument(documentID)
        loadDocumentInsights(documentID: documentID)
        loadRelatedChapters(documentID: documentID, anchorChunkID: nil)
      }
      statusMessage = "已恢复所选资料版本，全文与语义检索已切换。"
      lastError = nil
      return true
    } catch {
      lastError = error.localizedDescription
      statusMessage = "版本恢复失败：\(error.localizedDescription)"
      return false
    }
  }

  public func setPinned(_ pinned: Bool, documentID: UUID) async {
    await enqueueKnowledgeIO { [weak self] in
      await self?.setPinnedAsync(pinned, documentID: documentID)
    }
  }

  private func setPinnedAsync(_ pinned: Bool, documentID: UUID) async {
    do {
      try await service.setPinnedAsync(pinned, documentID: documentID)
      if pinned {
        pinnedDocumentIDs.insert(documentID)
      } else {
        pinnedDocumentIDs.remove(documentID)
      }
      statusMessage = pinned ? "资料已固定到 AI 对话。" : "资料已取消固定。"
      lastError = nil
    } catch {
      lastError = error.localizedDescription
      statusMessage = "固定状态保存失败：\(error.localizedDescription)"
    }
  }

  public func isPinned(_ documentID: UUID) -> Bool {
    pinnedDocumentIDs.contains(documentID)
  }
}
