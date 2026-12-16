import Foundation
import PublishingCoreSupport

extension KnowledgeLibraryService {
  public func makeSourceRefreshPreview(
    documentID: UUID, replacement: KnowledgeImportPreview? = nil
  ) async throws -> KnowledgeSourceRefreshPreview {
    guard let document = try document(id: documentID),
      let currentRevision = try database().currentRevision(documentID: documentID),
      let sourceURL = document.sourceURL
    else {
      throw KnowledgeLibraryError.sourceRefreshUnavailable
    }

    var importPreview: KnowledgeImportPreview
    if let replacement {
      guard sourceURL.isFileURL, replacement.candidates.count == 1,
        replacement.candidates.first?.kind == document.kind
      else { throw KnowledgeLibraryError.sourceRefreshUnavailable }
      importPreview = replacement
    } else if sourceURL.isFileURL {
      importPreview = try await makeImportPreview(sourceURL: sourceURL)
    } else if ["http", "https"].contains(sourceURL.scheme?.lowercased() ?? "") {
      importPreview = try await makeWebImportPreview(url: sourceURL)
    } else {
      throw KnowledgeLibraryError.sourceRefreshUnavailable
    }
    guard importPreview.candidates.count == 1 else {
      throw KnowledgeLibraryError.sourceRefreshUnavailable
    }

    var candidate = importPreview.candidates[0]
    candidate.sourceURL = sourceURL
    candidate.existingDocumentID = documentID
    candidate.expectedCurrentRevisionID = currentRevision.id
    candidate.disposition =
      candidate.normalizedContentHash == currentRevision.normalizedContentHash
      ? .duplicate
      : .update
    candidate.kind = document.kind
    candidate.title = document.title
    candidate.authors = document.authors
    candidate.language = document.language
    candidate.summary = document.summary
    candidate.tags = document.tags
    importPreview.candidates = [candidate]
    let previousText = try normalizedText(revisionID: currentRevision.id)
    return KnowledgeSourceRefreshPreview(
      documentID: documentID,
      currentRevision: currentRevision,
      importPreview: importPreview,
      difference: revisionDifferenceService.difference(
        previousText: previousText,
        currentText: candidate.normalizedText
      )
    )
  }

  public func applySourceRefresh(
    _ preview: KnowledgeSourceRefreshPreview
  ) async throws -> KnowledgeImportResult {
    guard
      preview.importPreview.candidates.allSatisfy({ candidate in
        candidate.existingDocumentID == preview.documentID
      })
    else {
      throw KnowledgeLibraryError.sourceRefreshUnavailable
    }
    return try await commit(preview.importPreview, destination: .preserveExisting)
  }

  public func commit(
    _ preview: KnowledgeImportPreview,
    destination: KnowledgeImportDestination = .preserveExisting
  ) async throws -> KnowledgeImportResult {
    try await commit(preview, destination: destination, sharedIdentity: nil)
  }

  func commit(
    _ preview: KnowledgeImportPreview,
    destination: KnowledgeImportDestination,
    sharedIdentity: KnowledgeSharedImportIdentity?
  ) async throws -> KnowledgeImportResult {
    try Task.checkCancellation()
    let service = self
    let task = Task.detached(priority: .userInitiated) {
      try Task.checkCancellation()
      return try service.commitSynchronously(
        preview, destination: destination, sharedIdentity: sharedIdentity)
    }
    return try await withTaskCancellationHandler {
      try await task.value
    } onCancel: {
      task.cancel()
    }
  }

  func commitSynchronously(
    _ preview: KnowledgeImportPreview,
    destination: KnowledgeImportDestination,
    sharedIdentity: KnowledgeSharedImportIdentity? = nil
  ) throws -> KnowledgeImportResult {
    storageMutationLock.lock()
    defer { storageMutationLock.unlock() }
    try fileManager.createDirectory(at: rootURL, withIntermediateDirectories: true)
    let database = try database()
    if let sharedIdentity,
      let receipt = try validatedSharedImportReceipt(sharedIdentity, database: database)
    {
      return receipt.result
    }
    let destinationDefaultCorpusRole: KnowledgeCorpusRole?
    if case .folder(let folderID) = destination {
      let allFolders = try database.folders()
      guard allFolders.contains(where: { $0.id == folderID }) else {
        throw KnowledgeLibraryError.missingFolder
      }
      destinationDefaultCorpusRole = KnowledgeFolder.effectiveDefaultCorpusRole(
        for: folderID,
        in: allFolders
      )
    } else {
      destinationDefaultCorpusRole = nil
    }
    var newlyPinnedDocumentIDs: [UUID] = []
    var insertedCount = 0
    var updatedCount = 0
    var skippedCount = 0
    var documentIDs: [UUID] = []
    var records: [KnowledgeDatabaseImportRecord] = []
    var capturedTextAssignments: [KnowledgeDatabaseCapturedTextAssignment] = []
    var folderAssignments: [KnowledgeDatabaseFolderAssignment] = []
    var storageArtifacts: [String: Data] = [:]
    var plannedCandidates: [KnowledgeImportCandidate] = []
    var sharedTargets: [KnowledgeSharedImportReceipt.Target] = []

    func registerStorageArtifact(reference: String?, data: Data?) throws {
      guard let reference, let data else { return }
      if let existingData = storageArtifacts[reference] {
        guard existingData == data else {
          throw KnowledgeLibraryError.database("内容地址冲突：\(reference)")
        }
        return
      }
      storageArtifacts[reference] = data
    }

    for previewCandidate in preview.candidates {
      try Task.checkCancellation()
      var candidate = previewCandidate
      let existingDocument: KnowledgeDocument?
      // This is the single preview/commit decision boundary. Keep it inside
      // storageMutationLock and before staging or installing any content files.
      switch candidate.disposition {
      case .new:
        guard candidate.existingDocumentID == nil else {
          throw KnowledgeLibraryError.staleImportPreview(candidate.sourceName)
        }
        let match = try database.existingDocument(
          sourceURL: candidate.sourceURL,
          originalHash: candidate.originalContentHash,
          normalizedHash: candidate.normalizedContentHash,
          parserVersion: Self.parserVersion,
          kind: candidate.kind
        )
        existingDocument = match?.document
        if let match {
          guard match.identical else {
            throw KnowledgeLibraryError.staleImportPreview(candidate.sourceName)
          }
          candidate.existingDocumentID = match.document.id
          candidate.disposition = .duplicate
        }
      case .update, .duplicate:
        guard let documentID = candidate.existingDocumentID,
          let document = try database.document(id: documentID)
        else {
          throw KnowledgeLibraryError.staleImportPreview(candidate.sourceName)
        }
        existingDocument = document
        if candidate.preservesPDFMetadata {
          guard document.kind == .pdf, !document.isArchived else {
            throw KnowledgeLibraryError.staleImportPreview(candidate.sourceName)
          }
          candidate.title = document.title
          candidate.authors = document.authors
          candidate.language = document.language
          candidate.summary = document.summary
          candidate.tags = document.tags
          candidate.sourceURL = document.sourceURL
          candidate.sourceName = document.sourceName
        }
        if let expectedRevisionID = candidate.expectedCurrentRevisionID {
          guard document.currentRevisionID == expectedRevisionID else {
            throw KnowledgeLibraryError.staleImportPreview(candidate.sourceName)
          }
        } else {
          // Legacy updates cannot safely infer the version the caller observed.
          // Legacy duplicates only repair bytes when current content still matches.
          guard candidate.disposition == .duplicate,
            let revision = try database.currentRevision(documentID: documentID),
            revision.parserVersion == Self.parserVersion,
            revision.originalContentHash == candidate.originalContentHash
              || (candidate.kind != .image
                && revision.normalizedContentHash == candidate.normalizedContentHash)
          else {
            throw KnowledgeLibraryError.staleImportPreview(candidate.sourceName)
          }
        }
      }

      // SQLite cannot see this batch's pending records yet. Collapse identical
      // selections, including duplicate repairs, and reject competing versions.
      if let prior = plannedCandidates.first(where: { prior in
        if let id = candidate.existingDocumentID, let priorID = prior.existingDocumentID {
          return id == priorID
        }
        return candidate.originalContentHash == prior.originalContentHash
          || (candidate.kind != .image && prior.kind != .image
            && ((candidate.sourceURL != nil && candidate.sourceURL == prior.sourceURL)
              || candidate.normalizedContentHash == prior.normalizedContentHash))
      }) {
        guard
          candidate.originalContentHash == prior.originalContentHash
            || (candidate.kind != .image && prior.kind != .image
              && candidate.normalizedContentHash == prior.normalizedContentHash)
        else {
          throw KnowledgeLibraryError.staleImportPreview(candidate.sourceName)
        }
        skippedCount += 1
        continue
      }
      plannedCandidates.append(candidate)
      guard candidate.disposition != .duplicate else {
        // A duplicate import is also a cheap integrity opportunity. Rewriting
        // only when bytes differ repairs truncated or externally damaged
        // content-addressed files without creating a redundant revision.
        try registerStorageArtifact(
          reference: originalStorageReference(for: candidate),
          data: candidate.originalData
        )
        try registerStorageArtifact(
          reference: normalizedStorageReference(for: candidate),
          data: Data(candidate.normalizedText.utf8)
        )
        if let documentID = candidate.existingDocumentID {
          if let revision = try database.currentRevision(documentID: documentID) {
            sharedTargets.append(
              .init(documentID: documentID, revisionID: revision.id))
            if let existingReference = revision.capturedTextStorageReference?.nilIfEmpty {
              if existingReference == capturedTextStorageReference(for: candidate) {
                try registerStorageArtifact(
                  reference: existingReference,
                  data: candidate.capturedText?.nilIfEmpty.map { Data($0.utf8) }
                )
              }
            } else if let capturedReference = capturedTextStorageReference(for: candidate),
              let capturedText = candidate.capturedText?.nilIfEmpty
            {
              try registerStorageArtifact(
                reference: capturedReference,
                data: Data(capturedText.utf8)
              )
              capturedTextAssignments.append(
                KnowledgeDatabaseCapturedTextAssignment(
                  revisionID: revision.id,
                  storageReference: capturedReference
                )
              )
            }
          }
          if !documentIDs.contains(documentID) {
            documentIDs.append(documentID)
          }
          switch destination {
          case .preserveExisting:
            break
          case .unfiled:
            folderAssignments.append(
              KnowledgeDatabaseFolderAssignment(documentID: documentID, folderID: nil)
            )
          case .folder(let folderID):
            folderAssignments.append(
              KnowledgeDatabaseFolderAssignment(documentID: documentID, folderID: folderID)
            )
          }
        }
        skippedCount += 1
        continue
      }

      let documentID = existingDocument?.id ?? UUID()
      if !documentIDs.contains(documentID) {
        documentIDs.append(documentID)
      }
      let revisionID = UUID()
      sharedTargets.append(
        .init(documentID: documentID, revisionID: revisionID))
      let now = Date()
      let originalReference = originalStorageReference(for: candidate)
      let capturedTextReference = capturedTextStorageReference(for: candidate)
      let normalizedReference = normalizedStorageReference(for: candidate)
      try registerStorageArtifact(reference: originalReference, data: candidate.originalData)
      try registerStorageArtifact(
        reference: capturedTextReference,
        data: candidate.capturedText?.nilIfEmpty.map { Data($0.utf8) }
      )
      try registerStorageArtifact(
        reference: normalizedReference,
        data: Data(candidate.normalizedText.utf8)
      )

      let document = KnowledgeDocument(
        id: documentID,
        kind: candidate.kind,
        title: candidate.title,
        authors: candidate.authors,
        language: candidate.language,
        summary: candidate.summary,
        tags: candidate.tags,
        sourceURL: candidate.sourceURL,
        sourceName: candidate.sourceName,
        folderID: {
          switch destination {
          case .preserveExisting: existingDocument?.folderID
          case .unfiled: nil
          case .folder(let folderID): folderID
          }
        }(),
        sourceByteCount: Int64(
          candidate.originalData?.count ?? candidate.normalizedText.utf8.count),
        allowsLocalSemanticIndex: candidate.allowsLocalSemanticIndex
          ?? existingDocument?.allowsLocalSemanticIndex
          ?? true,
        allowsRemoteAIUse: candidate.allowsRemoteAIUse
          ?? existingDocument?.allowsRemoteAIUse
          ?? (destinationDefaultCorpusRole?.allowsRemoteAIUse ?? false),
        isArchived: existingDocument?.isArchived ?? false,
        importedAt: existingDocument?.importedAt ?? now,
        updatedAt: now,
        currentRevisionID: revisionID
      )
      let revision = KnowledgeDocumentRevision(
        id: revisionID,
        documentID: documentID,
        originalContentHash: candidate.originalContentHash,
        normalizedContentHash: candidate.normalizedContentHash,
        parserVersion: Self.parserVersion,
        importedAt: now,
        sourceModifiedAt: candidate.sourceModifiedAt,
        originalStorageReference: originalReference,
        capturedTextStorageReference: capturedTextReference,
        normalizedStorageReference: normalizedReference
      )
      let chunks = chunkingService.chunks(
        documentID: documentID,
        revisionID: revisionID,
        sections: candidate.sections
      )
      guard !chunks.isEmpty else {
        throw KnowledgeLibraryError.emptyContent(candidate.sourceName)
      }

      let embeddings =
        document.allowsLocalSemanticIndex
        ? chunks.flatMap { chunk in
          let record = KnowledgeSemanticIndexRecord(document: document, chunk: chunk)
          return semanticEmbeddingService.vectors(
            for: record.searchableText,
            role: .passage
          ).map { vector in
            KnowledgeChunkEmbedding(
              chunkID: chunk.id,
              revisionID: chunk.revisionID,
              vector: vector,
              inputHash: record.searchableTextHash
            )
          }
        } : []

      records.append(
        KnowledgeDatabaseImportRecord(
          document: document,
          revision: revision,
          chunks: chunks,
          embeddings: embeddings
        )
      )
      if existingDocument == nil, destinationDefaultCorpusRole == .core {
        newlyPinnedDocumentIDs.append(documentID)
      }
      if candidate.disposition == .update {
        updatedCount += 1
      } else {
        insertedCount += 1
      }
    }

    if sharedIdentity != nil, sharedTargets.isEmpty {
      throw KnowledgeLibraryError.emptyContent(preview.sourceName)
    }
    let stagingRootURL = rootURL.appendingPathComponent(
      ".import-staging-\(UUID().uuidString)",
      isDirectory: true
    )
    var installedArtifacts: [KnowledgeImportInstalledArtifact] = []
    defer { try? fileManager.removeItem(at: stagingRootURL) }

    do {
      try stageImportArtifacts(storageArtifacts, at: stagingRootURL)
      installedArtifacts = try installImportArtifacts(
        storageArtifacts,
        from: stagingRootURL
      )
      try Task.checkCancellation()
      try database.commitImportBatch(
        records: records,
        capturedTextAssignments: capturedTextAssignments,
        folderAssignments: folderAssignments,
        pinnedDocumentIDs: newlyPinnedDocumentIDs,
        sharedReceipt: sharedIdentity.map {
          KnowledgeSharedImportReceipt(
            identity: $0, targets: sharedTargets, insertedCount: insertedCount,
            updatedCount: updatedCount, skippedCount: skippedCount)
        }
      )
    } catch {
      try throwAfterRollingBackImportArtifacts(
        installedArtifacts,
        primaryError: error
      )
    }

    return KnowledgeImportResult(
      insertedCount: insertedCount,
      updatedCount: updatedCount,
      skippedCount: skippedCount,
      documentIDs: documentIDs
    )
  }

  func originalStorageReference(for candidate: KnowledgeImportCandidate) -> String? {
    guard candidate.originalData != nil else { return nil }
    let suffix = candidate.originalFilenameExtension?.nilIfEmpty.map { ".\($0)" } ?? ""
    return
      "blobs/sha256/\(String(candidate.originalContentHash.prefix(2)))/\(candidate.originalContentHash)\(suffix)"
  }

  func normalizedStorageReference(for candidate: KnowledgeImportCandidate) -> String {
    "normalized/sha256/\(String(candidate.normalizedContentHash.prefix(2)))/\(candidate.normalizedContentHash).md"
  }

  func capturedTextStorageReference(
    for candidate: KnowledgeImportCandidate
  ) -> String? {
    guard let capturedText = candidate.capturedText?.nilIfEmpty else { return nil }
    let hash = KnowledgeChunkingService.contentHash(for: capturedText)
    return "captured/sha256/\(String(hash.prefix(2)))/\(hash).txt"
  }

  func stageImportArtifacts(
    _ artifacts: [String: Data],
    at stagingRootURL: URL
  ) throws {
    for reference in artifacts.keys.sorted() {
      try Task.checkCancellation()
      guard safeStorageFileURL(for: reference) != nil,
        let data = artifacts[reference]
      else {
        throw KnowledgeLibraryError.unsafeStorageReference(reference)
      }
      let stagedURL = stagingRootURL.appendingPathComponent(reference)
      try fileManager.createDirectory(
        at: stagedURL.deletingLastPathComponent(),
        withIntermediateDirectories: true
      )
      try data.write(to: stagedURL, options: .atomic)
    }
  }

  func installImportArtifacts(
    _ artifacts: [String: Data],
    from stagingRootURL: URL
  ) throws -> [KnowledgeImportInstalledArtifact] {
    var installed: [KnowledgeImportInstalledArtifact] = []
    do {
      for reference in artifacts.keys.sorted() {
        try Task.checkCancellation()
        guard let data = artifacts[reference],
          let destinationURL = safeStorageFileURL(for: reference)
        else {
          throw KnowledgeLibraryError.unsafeStorageReference(reference)
        }
        if fileManager.fileExists(atPath: destinationURL.path),
          (try? BoundedFileReader.data(
            at: destinationURL,
            maximumByteCount: KnowledgeLibraryFileReadLimits.binaryDocumentByteCount
          )) == data
        {
          continue
        }

        try fileManager.createDirectory(
          at: destinationURL.deletingLastPathComponent(),
          withIntermediateDirectories: true
        )
        if fileManager.fileExists(atPath: destinationURL.path) {
          let backupURL =
            stagingRootURL
            .appendingPathComponent("rollback", isDirectory: true)
            .appendingPathComponent(reference)
          try fileManager.createDirectory(
            at: backupURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
          )
          try fileManager.moveItem(at: destinationURL, to: backupURL)
          installed.append(
            .replaced(destinationURL: destinationURL, backupURL: backupURL)
          )
        } else {
          installed.append(.created(destinationURL: destinationURL))
        }

        let stagedURL = stagingRootURL.appendingPathComponent(reference)
        try fileManager.moveItem(at: stagedURL, to: destinationURL)
      }
      return installed
    } catch {
      try throwAfterRollingBackImportArtifacts(
        installed,
        primaryError: error
      )
    }
  }

  func throwAfterRollingBackImportArtifacts(
    _ installed: [KnowledgeImportInstalledArtifact],
    primaryError: Error
  ) throws -> Never {
    do {
      try rollbackImportArtifacts(installed)
    } catch let rollbackError {
      throw KnowledgeLibraryError.database(
        "导入失败：\(primaryError.localizedDescription)；自动回滚也失败：\(rollbackError.localizedDescription)"
      )
    }
    throw primaryError
  }

  func rollbackImportArtifacts(
    _ installed: [KnowledgeImportInstalledArtifact]
  ) throws {
    var rollbackFailures: [String] = []
    for artifact in installed.reversed() {
      do {
        switch artifact {
        case .created(let destinationURL):
          if fileManager.fileExists(atPath: destinationURL.path) {
            try fileManager.removeItem(at: destinationURL)
          }
        case .replaced(let destinationURL, let backupURL):
          if fileManager.fileExists(atPath: destinationURL.path) {
            try fileManager.removeItem(at: destinationURL)
          }
          guard fileManager.fileExists(atPath: backupURL.path) else {
            throw KnowledgeLibraryError.database(
              "回滚副本缺失：\(backupURL.lastPathComponent)"
            )
          }
          try fileManager.createDirectory(
            at: destinationURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
          )
          try fileManager.moveItem(at: backupURL, to: destinationURL)
        }
      } catch {
        rollbackFailures.append(error.localizedDescription)
      }
    }
    guard rollbackFailures.isEmpty else {
      throw KnowledgeLibraryError.database(
        rollbackFailures.joined(separator: "；")
      )
    }
  }

  func clipped(_ text: String, maximumCharacters: Int) -> String {
    guard text.count > maximumCharacters else { return text }
    let end = text.index(text.startIndex, offsetBy: maximumCharacters)
    return String(text[..<end]).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
  }
}
