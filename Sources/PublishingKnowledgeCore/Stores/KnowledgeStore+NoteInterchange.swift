import Foundation

public struct KnowledgeNotePackagePreview: Identifiable, Sendable {
  public let id = UUID()
  public let package: RPNotePackage
  public let newCount: Int
  public let identicalCount: Int
  public let conflictingTitles: [String]
  public let blockedTitles: [String]

  public var conflictCount: Int { conflictingTitles.count }
  public var blockedCount: Int { blockedTitles.count }
}

@MainActor
extension KnowledgeStore {
  /// An independent reader can load the complete active inventory before the main
  /// window has opened. The database omits recycled documents and archived notes.
  package func activeDocumentInventory(
    documentID: UUID? = nil, page: (updatedFirst: Bool, limit: Int, offset: Int)? = nil
  ) async throws -> [KnowledgeDocument] {
    let service = service
    return try await performKnowledgeLibraryIO {
      try service.database().documents(documentID: documentID, page: page)
    }
  }

  package func activeEditableNote(id: UUID) async throws -> KnowledgeNote? {
    let service = service
    return try await performKnowledgeLibraryIO {
      guard let current = try service.document(id: id), current.kind == .note, !current.isArchived,
        let note = try service.note(documentID: id), !note.isArchived,
        try service.document(id: id)?.isArchived == false
      else { return nil }
      return note
    }
  }

  public func noteEditRevision(_ note: KnowledgeNote) -> String {
    service.noteEditRevision(note)
  }

  public func note(documentID: UUID) async -> KnowledgeNote? {
    do {
      return try await service.noteAsync(documentID: documentID)
    } catch {
      lastError = error.localizedDescription
      statusMessage = "读取笔记失败：\(error.localizedDescription)"
      return nil
    }
  }

  package func acceptSharedNote(
    _ note: KnowledgeNote,
    folderID: UUID?,
    folderName: String?,
    annotation: KnowledgeAnnotation?
  ) async throws -> Bool {
    let busyOperationID = beginBusyOperation()
    defer { finishBusyOperation(busyOperationID) }
    do {
      let inserted = try await performQueuedKnowledgeMutation { [service] in
        try await service.acceptSharedNote(
          note, folderID: folderID, folderName: folderName, annotation: annotation)
      }
      await waitAfterAcceptedMutationBeforeProjection()
      await reloadAfterAcceptedMutation(selecting: inserted ? note.id : nil)
      Task { await refreshNoteCloudSync() }
      statusMessage = inserted ? "已新建本地笔记。" : "笔记已保存。"
      lastError = nil
      return inserted
    } catch {
      lastError = error.localizedDescription
      statusMessage = "新建笔记失败：\(error.localizedDescription)"
      throw error
    }
  }

  /// Provides the distinct note archive without involving the document
  /// recycle bin. Archive entries can be restored or exported from the UI.
  public func archivedNotes() async -> [KnowledgeNote] {
    do {
      return try await service.notesAsync(includeArchived: true).filter(\.isArchived)
    } catch {
      lastError = error.localizedDescription
      statusMessage = "读取归档笔记失败：\(error.localizedDescription)"
      return []
    }
  }

  /// Schedules an opt-in, throttled iCloud note snapshot from the library's
  /// current locally committed state.
  public func createAutomaticNoteSnapshotIfDue() async throws -> URL? {
    try await KnowledgeNoteAutomaticSnapshotBackup.shared.createSnapshotIfDue(service: service)
  }

  public func exportNotePackage(selectedIDs: Set<UUID>) async throws -> RPNotePackage {
    let allNotes = try await service.notesAsync()
    let chosen =
      selectedIDs.isEmpty
      ? allNotes
      : allNotes.filter { selectedIDs.contains($0.id) }
    return RPNotePackage(notes: chosen.map(Self.portableNote))
  }

  public func previewNotePackage(_ package: RPNotePackage) async throws
    -> KnowledgeNotePackagePreview
  {
    try await service.validateNotesForImportAsync(package.notes.map(Self.knowledgeNote))
    var newCount = 0
    var identicalCount = 0
    var conflictingTitles: [String] = []
    var blockedTitles: [String] = []
    for incoming in package.notes {
      guard let existing = try await service.noteAsync(documentID: incoming.id) else {
        if let existingDocument = try service.document(id: incoming.id) {
          blockedTitles.append(
            existingDocument.title.isEmpty ? incoming.id.uuidString : existingDocument.title)
        } else {
          newCount += 1
        }
        continue
      }
      if Self.equivalent(Self.portableNote(existing), incoming) {
        identicalCount += 1
      } else {
        conflictingTitles.append(incoming.title.isEmpty ? "未命名笔记" : incoming.title)
      }
    }
    return KnowledgeNotePackagePreview(
      package: package,
      newCount: newCount,
      identicalCount: identicalCount,
      conflictingTitles: conflictingTitles,
      blockedTitles: blockedTitles
    )
  }

  /// Applies one validated package through the library's all-or-nothing import path.
  public func importNotePackage(
    _ package: RPNotePackage,
    keepConflictingCopies: Bool
  ) async throws -> [KnowledgeNoteImportDisposition] {
    let notes = package.notes.map(Self.knowledgeNote)
    let mode: KnowledgeNoteImportMode = keepConflictingCopies ? .copyWithNewID : .rejectConflict
    let busyOperationID = beginBusyOperation()
    defer { finishBusyOperation(busyOperationID) }
    do {
      let dispositions = try await performQueuedKnowledgeMutation { [service] in
        try await service.importNotesAsync(notes, mode: mode)
      }
      await waitAfterAcceptedMutationBeforeProjection()
      await reloadAfterAcceptedMutation()
      statusMessage = "笔记包已导入。"
      lastError = nil
      return dispositions
    } catch {
      lastError = error.localizedDescription
      statusMessage = "导入笔记包失败：\(error.localizedDescription)"
      throw error
    }
  }

  private static func portableNote(_ note: KnowledgeNote) -> RPNote {
    RPNote(
      id: note.id,
      title: note.title,
      tags: note.tags,
      createdAt: note.createdAt,
      updatedAt: note.updatedAt,
      isArchived: note.isArchived,
      sourceURL: note.sourceURL,
      markdown: note.markdown,
      attachments: note.attachments.map {
        RPNoteAttachment(
          id: $0.id,
          fileName: $0.fileName,
          mimeType: $0.mimeType ?? "application/octet-stream",
          data: $0.data
        )
      }
    )
  }

  private static func knowledgeNote(_ note: RPNote) -> KnowledgeNote {
    KnowledgeNote(
      id: note.id,
      title: note.title,
      tags: note.tags,
      createdAt: note.createdAt,
      updatedAt: note.updatedAt,
      isArchived: note.isArchived,
      sourceURL: note.sourceURL,
      markdown: note.markdown,
      attachments: note.attachments.map {
        KnowledgeNoteAttachment(
          id: $0.id,
          fileName: $0.fileName,
          mimeType: $0.mimeType,
          data: $0.data
        )
      }
    )
  }

  private static func equivalent(_ lhs: RPNote, _ rhs: RPNote) -> Bool {
    var left = lhs
    var right = rhs
    left.attachments.sort { $0.id.uuidString < $1.id.uuidString }
    right.attachments.sort { $0.id.uuidString < $1.id.uuidString }
    return left == right
  }
}

extension KnowledgeLibraryService {
  /// The inbox ID is also the note ID. A retry can finish the metadata for a
  /// matching note without rewriting its content or creating another revision.
  func acceptSharedNote(
    _ note: KnowledgeNote,
    folderID: UUID?,
    folderName: String?,
    annotation: KnowledgeAnnotation?
  ) async throws -> Bool {
    try await performKnowledgeLibraryIO(priority: .userInitiated) { [self] in
      try storageMutationLock.withLock {
        let database = try database()
        let existing = try database.document(id: note.id)
        if let existing {
          guard existing.kind == .note, !existing.isArchived,
            try normalizedText(revisionID: existing.currentRevisionID).utf8
              .elementsEqual(note.markdown.utf8)
          else { throw KnowledgeLibraryError.staleNoteRevision }
        } else {
          _ = try writeNotesAlreadyLocked([note], mode: .localEdit(expectedContentRevision: nil))
        }

        // Keep a folder assigned by an earlier attempt or a manual move.
        if existing?.folderID == nil, folderID != nil || folderName != nil {
          let folders = try database.folders()
          let target =
            folders.first { $0.id == folderID }
            ?? folderName.flatMap { name in
              folders.first { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }
            }
          guard let target else { throw KnowledgeLibraryError.missingFolder }
          try database.setFolder(target.id, documentID: note.id)
        }

        if var annotation {
          annotation.revisionID =
            try existing?.currentRevisionID ?? database.currentRevision(documentID: note.id)?.id
          // Older clients assigned random IDs to the same staged annotation.
          let alreadySaved = try database.annotations(documentID: note.id).contains {
            $0.id == annotation.id
              || ($0.revisionID == annotation.revisionID && $0.chunkID == nil
                && $0.locator == annotation.locator
                && $0.highlightedText == annotation.highlightedText
                && $0.note == annotation.note)
          }
          if !alreadySaved {
            try saveAnnotation(annotation)
          }
        }
        return existing == nil
      }
    }
  }
}
