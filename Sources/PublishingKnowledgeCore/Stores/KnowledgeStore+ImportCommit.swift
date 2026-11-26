import Foundation
import PublishingCoreSupport

@MainActor
extension KnowledgeStore {
  func commit(
    _ preview: KnowledgeImportPreview,
    destination: KnowledgeImportDestination,
    sharedIdentity: KnowledgeSharedImportIdentity?
  ) async throws -> KnowledgeImportResult {
    beginImport(title: "保存并建立索引") { [weak self] in
      guard let self else { return }
      do {
        _ = try await self.commit(
          preview, destination: destination, sharedIdentity: sharedIdentity)
      } catch {
        // `commit` records the failure on the store; the retry task must not
        // silently turn a failed save into a successful-looking background job.
      }
    }
    let busyOperationID = beginBusyOperation()
    statusMessage = "正在保存并建立索引…"
    defer { finishBusyOperation(busyOperationID) }
    do {
      importProgress = 0.35
      let result = try await performQueuedKnowledgeMutation { [service] in
        try await service.commit(
          preview, destination: destination, sharedIdentity: sharedIdentity)
      }
      importProgress = 0.72
      await waitAfterAcceptedMutationBeforeProjection()
      await reloadAfterAcceptedMutation()
      finishImport()
      statusMessage =
        "资料导入完成：新增 \(result.insertedCount)，更新 \(result.updatedCount)，跳过 \(result.skippedCount)。"
      lastError = nil
      recordKnowledgeImportEvent(
        outcome: knowledgeImportOutcome(for: result),
        result: result
      )
      return result
    } catch {
      let recoveryMessage: String?
      if case .unsafeStorageReference = error as? KnowledgeLibraryError {
        recoveryMessage = CoreL10n.text("资料保存失败。请检查资料库位置和访问权限后，在资料库重新导入。")
      } else {
        recoveryMessage = nil
      }
      finishImport(failure: error.localizedDescription, recoveryMessage: recoveryMessage)
      lastError = error.localizedDescription
      statusMessage = "资料导入失败：\(error.localizedDescription)"
      recordKnowledgeImportEvent(
        outcome: error is CancellationError ? .cancelled : .failed
      )
      throw error
    }
  }

}
