import Foundation

extension KnowledgeLibraryService {
  public func recordDocumentBacklink(
    documentID: UUID, revisionID: UUID, quotedExcerpt: String?, target: KnowledgeBacklinkTarget
  ) throws {
    try validateBacklinkTarget(target)
    try database().recordDocumentBacklink(
      documentID: documentID, revisionID: revisionID, quotedExcerpt: quotedExcerpt, target: target)
  }

  public func recordDocumentBacklinkAsync(
    documentID: UUID, revisionID: UUID, quotedExcerpt: String?, target: KnowledgeBacklinkTarget
  ) async throws {
    let service = self
    try await performKnowledgeLibraryIO {
      try service.recordDocumentBacklink(
        documentID: documentID, revisionID: revisionID, quotedExcerpt: quotedExcerpt, target: target
      )
    }
  }

  public func backlinks(documentID: UUID) throws -> [KnowledgeBacklink] {
    try database().backlinks(documentID: documentID)
  }

  public func backlinksAsync(documentID: UUID) async throws -> [KnowledgeBacklink] {
    let service = self
    return try await performKnowledgeLibraryIO {
      try service.backlinks(documentID: documentID)
    }
  }

  public func backlinks(
    targetKind: KnowledgeBacklinkTargetKind,
    targetID: String
  ) throws -> [KnowledgeBacklink] {
    let normalizedTargetID = targetID.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !normalizedTargetID.isEmpty else { return [] }
    return try database().backlinks(
      targetKind: targetKind,
      targetID: normalizedTargetID
    )
  }

  public func backlinksAsync(
    targetKind: KnowledgeBacklinkTargetKind,
    targetID: String
  ) async throws -> [KnowledgeBacklink] {
    let service = self
    return try await performKnowledgeLibraryIO {
      try service.backlinks(targetKind: targetKind, targetID: targetID)
    }
  }

  public func recordBacklinks(
    citations: [KnowledgeCitation],
    target: KnowledgeBacklinkTarget
  ) throws {
    try validateBacklinkTarget(target)
    try database().recordBacklinks(citations: citations, target: target)
  }

  public func recordBacklinksAsync(
    citations: [KnowledgeCitation],
    target: KnowledgeBacklinkTarget
  ) async throws {
    let service = self
    try await performKnowledgeLibraryIO {
      try service.recordBacklinks(citations: citations, target: target)
    }
  }

  private func validateBacklinkTarget(_ target: KnowledgeBacklinkTarget) throws {
    guard !target.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      !target.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else {
      throw KnowledgeLibraryError.invalidMetadata("反向链接目标缺少标题或标识。")
    }
  }
}
