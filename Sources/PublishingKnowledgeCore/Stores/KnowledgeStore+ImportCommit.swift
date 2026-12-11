import Foundation
import PublishingCoreSupport

@MainActor
extension KnowledgeStore {
  public func makeWebImportPreview(url: URL) async throws -> KnowledgeImportPreview {
    statusMessage = "正在读取网页…"
    do {
      let preview = try await service.makeWebImportPreview(url: url)
      statusMessage = "网页预览已生成。"
      return preview
    } catch {
      lastError = error.localizedDescription
      statusMessage = "网页读取失败：\(error.localizedDescription)"
      throw error
    }
  }

  public func makeRSSImportPreview(article: RSSArticle) async throws -> KnowledgeImportPreview {
    statusMessage = CoreL10n.text("正在读取本机 RSS 缓存…")
    do {
      let preview = try await service.makeRSSImportPreview(article: article)
      statusMessage = CoreL10n.text("RSS 缓存预览已生成。")
      return preview
    } catch {
      lastError = error.localizedDescription
      statusMessage = CoreL10n.format("RSS 缓存读取失败：%@", error.localizedDescription)
      throw error
    }
  }

  public func commit(
    _ preview: KnowledgeImportPreview,
    destination: KnowledgeImportDestination = .preserveExisting
  ) async throws -> KnowledgeImportResult {
    try await commit(preview, destination: destination, sharedIdentity: nil)
  }

  public func commitReviewedImport(
    _ preview: KnowledgeImportPreview,
    destination: KnowledgeImportDestination = .preserveExisting,
    beforeWrite: @escaping @MainActor () throws -> Void
  ) async throws -> KnowledgeImportResult {
    let result = try await performQueuedKnowledgeMutation { [service] in
      try beforeWrite()
      return try await service.commit(preview, destination: destination, sharedIdentity: nil)
    }
    await reloadAfterAcceptedMutation()
    recordKnowledgeImportEvent(outcome: knowledgeImportOutcome(for: result), result: result)
    return result
  }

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
