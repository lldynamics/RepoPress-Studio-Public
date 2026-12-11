import Foundation

extension KnowledgeStore {
  package func pinnedDocumentInventory() async throws -> Set<UUID> {
    try await service.pinnedDocumentIDsAsync()
  }

  package func createFolderFromBrowser(
    name: String,
    parentID: UUID?,
    defaultCorpusRole: KnowledgeCorpusRole?,
    beforeWrite: @escaping @MainActor () throws -> Void
  ) async throws -> KnowledgeFolder {
    var outcome: Result<KnowledgeFolder, Error>?
    await performQueuedKnowledgeMutation { [weak self] in
      guard let self else {
        outcome = .failure(CancellationError())
        return
      }
      do {
        try beforeWrite()
        let folder = try await self.service.createFolderAsync(
          name: name,
          parentID: parentID,
          defaultCorpusRole: defaultCorpusRole
        )
        self.folders = try await self.service.foldersAsync()
        self.ensureVisibleSelection()
        outcome = .success(folder)
      } catch {
        outcome = .failure(error)
      }
    }
    guard let outcome else { throw CancellationError() }
    return try outcome.get()
  }

  package func updateFolderFromBrowser(
    id: UUID,
    name: String?,
    parentID: UUID?,
    updateParent: Bool,
    defaultCorpusRole: KnowledgeCorpusRole?,
    updateDefaultCorpusRole: Bool,
    applyRoleToExisting: Bool,
    beforeWrite: @escaping @MainActor () throws -> Void
  ) async throws -> KnowledgeFolder {
    var outcome: Result<KnowledgeFolder, Error>?
    await performQueuedKnowledgeMutation { [weak self] in
      guard let self else {
        outcome = .failure(CancellationError())
        return
      }
      do {
        try beforeWrite()
        var currentFolders = try await self.service.foldersAsync()
        guard var folder = currentFolders.first(where: { $0.id == id }) else {
          throw KnowledgeLibraryError.missingFolder
        }
        if let name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          name.trimmingCharacters(in: .whitespacesAndNewlines) != folder.name
        {
          folder = try await self.service.renameFolderAsync(id: id, name: name)
        }
        if updateParent {
          folder = try await self.service.moveFolderAsync(id: id, parentID: parentID)
        }
        if updateDefaultCorpusRole {
          folder = try await self.service.setFolderDefaultCorpusRoleAsync(
            defaultCorpusRole,
            folderID: id
          )
        }
        currentFolders = try await self.service.foldersAsync()
        self.folders = currentFolders
        if applyRoleToExisting, let role = folder.defaultCorpusRole {
          let descendantIDs = KnowledgeFolder.descendantFolderIDs(of: id, in: currentFolders)
          let activeDocs = try await self.service.documentsAsync()
          let targetIDs = Set(
            activeDocs.compactMap { document -> UUID? in
              guard let docFolder = document.folderID, descendantIDs.contains(docFolder) else {
                return nil
              }
              return document.id
            }
          )
          if !targetIDs.isEmpty {
            try await self.service.setCorpusRoleAsync(role, documentIDs: targetIDs)
            self.applyCorpusRoleInMemory(role, documentIDs: targetIDs)
          }
        }
        self.ensureVisibleSelection()
        outcome = .success(folder)
      } catch {
        outcome = .failure(error)
      }
    }
    guard let outcome else { throw CancellationError() }
    return try outcome.get()
  }

  package func deleteFolderFromBrowser(
    id: UUID,
    beforeWrite: @escaping @MainActor () throws -> Void
  ) async throws {
    var outcome: Result<Void, Error>?
    await performQueuedKnowledgeMutation { [weak self] in
      guard let self else {
        outcome = .failure(CancellationError())
        return
      }
      do {
        try beforeWrite()
        let currentFolders = try await self.service.foldersAsync()
        guard let existing = currentFolders.first(where: { $0.id == id }) else {
          throw KnowledgeLibraryError.missingFolder
        }
        try await self.service.deleteFolderAsync(id: id)
        self.folders = try await self.service.foldersAsync()
        self.documents = self.documents.map { document in
          guard document.folderID == id else { return document }
          var updated = document
          updated.folderID = existing.parentID
          return updated
        }
        if self.folderScope == .folder(id) {
          self.folderScope = existing.parentID.map(KnowledgeFolderScope.folder) ?? .unfiled
        }
        self.ensureVisibleSelection()
        outcome = .success(())
      } catch {
        outcome = .failure(error)
      }
    }
    guard let outcome else { throw CancellationError() }
    try outcome.get()
  }

  package func updateDocumentsFromBrowser(
    documentIDs: Set<UUID>,
    folderID: UUID?,
    updateFolder: Bool,
    corpusRole: KnowledgeCorpusRole?,
    title: String?,
    summary: String?,
    tags: [String]?,
    addTags: [String]? = nil,
    removeTags: [String]? = nil,
    beforeWrite: @escaping @MainActor () throws -> Void
  ) async throws -> Int {
    guard !documentIDs.isEmpty else { return 0 }
    var outcome: Result<Int, Error>?
    await performQueuedKnowledgeMutation { [weak self] in
      guard let self else {
        outcome = .failure(CancellationError())
        return
      }
      do {
        try beforeWrite()
        let activeDocs = try await self.service.documentsAsync()
        let activeByID = Dictionary(uniqueKeysWithValues: activeDocs.map { ($0.id, $0) })
        let targets = documentIDs.compactMap { activeByID[$0] }
        guard targets.count == documentIDs.count else {
          throw KnowledgeLibraryError.missingDocument
        }
        if updateFolder {
          try await self.service.setFolderAsync(folderID, documentIDs: documentIDs)
          let now = Date()
          self.documents = self.documents.map { document in
            guard documentIDs.contains(document.id) else { return document }
            var updated = document
            updated.folderID = folderID
            updated.updatedAt = now
            return updated
          }
        }
        if let corpusRole {
          try await self.service.setCorpusRoleAsync(corpusRole, documentIDs: documentIDs)
          self.applyCorpusRoleInMemory(corpusRole, documentIDs: documentIDs)
        }
        if let addTags, !addTags.isEmpty {
          let cleaned = addTags.map(\.trimmedForPublishing).filter { !$0.isEmpty }
          if !cleaned.isEmpty {
            try await self.service.addTagsAsync(cleaned, documentIDs: documentIDs)
            let now = Date()
            self.documents = self.documents.map { document in
              guard documentIDs.contains(document.id) else { return document }
              var updated = document
              for tag in cleaned
              where !updated.tags.contains(where: {
                $0.compare(tag, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
              }) {
                updated.tags.append(tag)
              }
              updated.updatedAt = now
              return updated
            }
          }
        }
        if let removeTags, !removeTags.isEmpty {
          let cleaned = removeTags.map(\.trimmedForPublishing).filter { !$0.isEmpty }
          if !cleaned.isEmpty {
            try await self.service.removeTagsAsync(cleaned, documentIDs: documentIDs)
            let now = Date()
            self.documents = self.documents.map { document in
              guard documentIDs.contains(document.id) else { return document }
              var updated = document
              updated.tags = updated.tags.filter { existing in
                !cleaned.contains { removed in
                  existing.compare(removed, options: [.caseInsensitive, .diacriticInsensitive])
                    == .orderedSame
                }
              }
              updated.updatedAt = now
              return updated
            }
          }
        }
        if targets.count == 1, let target = targets.first,
          title != nil || summary != nil || tags != nil
        {
          let cleanTitle = (title ?? target.title).trimmingCharacters(in: .whitespacesAndNewlines)
          guard !cleanTitle.isEmpty, cleanTitle.count <= 300 else {
            throw KnowledgeLibraryError.invalidMetadata("标题不能为空，且最多 300 字。")
          }
          let cleanSummary = (summary ?? target.summary).trimmingCharacters(
            in: .whitespacesAndNewlines)
          let cleanTags = (tags ?? target.tags).map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
          }.filter { !$0.isEmpty }
          let metadata = KnowledgeDocumentMetadata(
            kind: target.kind,
            title: cleanTitle,
            authors: target.authors,
            language: target.language,
            summary: cleanSummary,
            tags: cleanTags
          )
          _ = try await self.service.updateMetadataAsync(documentID: target.id, metadata: metadata)
          let now = Date()
          self.documents = self.documents.map { document in
            guard document.id == target.id else { return document }
            var updated = document
            updated.title = metadata.title
            updated.summary = metadata.summary
            updated.tags = metadata.tags
            updated.updatedAt = now
            return updated
          }
        }
        self.ensureVisibleSelection()
        outcome = .success(targets.count)
      } catch {
        outcome = .failure(error)
      }
    }
    guard let outcome else { throw CancellationError() }
    return try outcome.get()
  }

  private func applyCorpusRoleInMemory(_ role: KnowledgeCorpusRole, documentIDs: Set<UUID>) {
    let now = Date()
    documents = documents.map { document in
      guard documentIDs.contains(document.id) else { return document }
      var updated = document
      updated.allowsRemoteAIUse = role.allowsRemoteAIUse
      if role.allowsRemoteAIUse { updated.allowsLocalSemanticIndex = true }
      updated.updatedAt = now
      return updated
    }
    var updatedPins = pinnedDocumentIDs
    if role.isPinnedToAI {
      updatedPins.formUnion(documentIDs)
    } else {
      updatedPins.subtract(documentIDs)
    }
    pinnedDocumentIDs = updatedPins
  }

  public func removeTags(_ tags: [String], from documentIDs: Set<UUID>) async {
    guard !documentIDs.isEmpty else { return }
    await enqueueKnowledgeIO { [weak self] in
      guard let self else { return }
      do {
        try await self.service.removeTagsAsync(tags, documentIDs: documentIDs)
        let now = Date()
        let normalizedTags = tags.map(\.trimmedForPublishing).filter { !$0.isEmpty }
        var updatedDocuments = self.documents
        for index in updatedDocuments.indices where documentIDs.contains(updatedDocuments[index].id)
        {
          let filtered = updatedDocuments[index].tags.filter { existing in
            !normalizedTags.contains { removed in
              existing.compare(removed, options: [.caseInsensitive, .diacriticInsensitive])
                == .orderedSame
            }
          }
          if filtered != updatedDocuments[index].tags {
            updatedDocuments[index].tags = filtered
            updatedDocuments[index].updatedAt = now
          }
        }
        self.documents = updatedDocuments
        self.searchResults = []
        if !self.searchText.trimmedForPublishing.isEmpty { self.updateSearchText(self.searchText) }
        self.ensureVisibleSelection()
        self.statusMessage = "已从 \(documentIDs.count) 条资料移除标签。"
        self.lastError = nil
      } catch {
        self.lastError = error.localizedDescription
        self.statusMessage = "批量移除标签失败：\(error.localizedDescription)"
      }
    }
  }

  package func relatedChaptersForBrowser(
    documentID: UUID,
    limit: Int = 6
  ) async throws -> [KnowledgeRelatedChapter] {
    let service = self.service
    return try await performKnowledgeLibraryIO {
      try service.relatedChapters(documentID: documentID, limit: limit)
    }
  }

  package func imagePreviewDataURLForBrowser(documentID: UUID) async -> String? {
    guard let fileURL = await originalFileURL(documentID: documentID) else { return nil }
    let ext = fileURL.pathExtension.lowercased()
    let mime: String
    switch ext {
    case "png": mime = "image/png"
    case "jpg", "jpeg": mime = "image/jpeg"
    case "webp": mime = "image/webp"
    case "gif": mime = "image/gif"
    default: return nil
    }
    return await Task.detached(priority: .utility) {
      do {
        let values = try fileURL.resourceValues(forKeys: [.fileSizeKey])
        guard let size = values.fileSize, size > 0, size <= 4 * 1_024 * 1_024 else { return nil }
        let data = try Data(contentsOf: fileURL)
        guard !data.isEmpty, data.count <= 4 * 1_024 * 1_024 else { return nil }
        return "data:\(mime);base64,\(data.base64EncodedString())"
      } catch {
        return nil
      }
    }.value
  }
}
