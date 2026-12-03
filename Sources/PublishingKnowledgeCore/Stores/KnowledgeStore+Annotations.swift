import Foundation

@MainActor
extension KnowledgeStore {
  public func annotations(for documentID: UUID) async throws -> [KnowledgeAnnotation] {
    try await service.annotationsAsync(documentID: documentID)
  }

  @discardableResult
  public func saveAnnotation(
    _ annotation: KnowledgeAnnotation, requiringCurrentRevision: Bool = false,
    beforeWrite: (@MainActor () throws -> Void)? = nil
  ) async -> Bool {
    var succeeded = false
    await enqueueKnowledgeIO { [weak self] in
      guard let self else { return }
      succeeded = await self.saveAnnotationAsync(
        annotation, requiringCurrentRevision: requiringCurrentRevision, beforeWrite: beforeWrite)
    }
    return succeeded
  }

  private func saveAnnotationAsync(
    _ annotation: KnowledgeAnnotation,
    requiringCurrentRevision: Bool,
    beforeWrite: (@MainActor () throws -> Void)?
  ) async -> Bool {
    do {
      try beforeWrite?()
      let saved = try await service.saveAnnotationAsync(
        annotation, requiringCurrentRevision: requiringCurrentRevision)
      // Saving a note for a background document must not replace the
      // inspector projection for the document the user is reading now.
      if selectedDocumentID == saved.documentID {
        annotations.removeAll { $0.id == saved.id }
        annotations.insert(saved, at: 0)
      }
      statusMessage = "资料标注已保存。"
      lastError = nil
      return true
    } catch {
      lastError = error.localizedDescription
      statusMessage = "标注保存失败：\(error.localizedDescription)"
      return false
    }
  }

  public func deleteAnnotation(
    _ annotationID: UUID, beforeWrite: (@MainActor () throws -> Void)? = nil
  ) async {
    await enqueueKnowledgeIO { [weak self] in
      await self?.deleteAnnotationAsync(annotationID, beforeWrite: beforeWrite)
    }
  }

  private func deleteAnnotationAsync(
    _ annotationID: UUID,
    beforeWrite: (@MainActor () throws -> Void)?
  ) async {
    do {
      try beforeWrite?()
      try await service.deleteAnnotationAsync(id: annotationID)
      annotations.removeAll { $0.id == annotationID }
      statusMessage = "资料标注已删除。"
      lastError = nil
    } catch {
      lastError = error.localizedDescription
      statusMessage = "标注删除失败：\(error.localizedDescription)"
    }
  }
}
