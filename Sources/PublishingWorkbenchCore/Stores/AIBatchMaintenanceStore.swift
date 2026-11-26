import Foundation
import Observation
import PublishingAICore

/// One retained queue per site, with one network request in flight per workspace.
@MainActor
@Observable
public final class AIBatchMaintenanceStore {
  public private(set) var queues: [UUID: AIBatchMaintenanceQueue] = [:]
  public private(set) var message: String?
  public private(set) var runningSiteID: UUID?
  @ObservationIgnored
  private weak var store: WorkbenchStore?
  @ObservationIgnored
  private let fileURL: URL
  @ObservationIgnored
  private let service = AIBatchMaintenanceService()
  @ObservationIgnored
  private var task: Task<Void, Never>?
  @ObservationIgnored
  private var loadFailed = false
  @ObservationIgnored
  private let persistence = AIBatchMaintenancePersistence()
  @ObservationIgnored
  private let generate:
    (@MainActor (AIBatchMaintenanceOperation, ArticleDraft, SiteProfile) async throws -> String)?
  @ObservationIgnored
  private let appleFoundationGenerator: any AppleFoundationTextGenerating

  private static let onDeviceFingerprintConfig = AIProviderConfig(
    preset: .local,
    baseURL: "apple-foundation://on-device",
    model: AppleFoundationModelService.modelIdentifier,
    requiresAPIKey: false
  )

  init(
    store: WorkbenchStore,
    appleFoundationGenerator: any AppleFoundationTextGenerating = AppleFoundationModelService(),
    generate: (
      @MainActor (AIBatchMaintenanceOperation, ArticleDraft, SiteProfile) async throws -> String
    )? = nil
  ) {
    self.store = store
    self.appleFoundationGenerator = appleFoundationGenerator
    self.generate = generate
    fileURL = store.persistenceStore.persistence.fileURL
      .appendingPathExtension("ai-maintenance.json")
    load()
  }

  public func queue(for siteID: UUID) -> AIBatchMaintenanceQueue? { queues[siteID] }

  @discardableResult
  public func create(
    draftIDs: Set<UUID>,
    operation: AIBatchMaintenanceOperation,
    siteProfileID: UUID,
    executionBackend: AIBatchMaintenanceExecutionBackend = .configuredProvider
  ) -> Bool {
    guard let store, !loadFailed, runningSiteID == nil,
      let profile = store.profiles.first(where: { $0.id == siteProfileID })
    else { return false }
    guard store.flushPendingChanges() else {
      message = CoreL10n.text("文章尚未保存成功，请先处理保存问题。")
      return false
    }
    let isOnDevice = executionBackend == .appleFoundationModels
    if isOnDevice {
      guard operation.supportsAppleFoundationModels else {
        message = AIBatchMaintenanceError.unsupportedOnDeviceOperation.localizedDescription
        return false
      }
      let availability = appleFoundationGenerator.availability()
      guard availability.isAvailable else {
        message = availability.localizedSummary
        return false
      }
    }
    let config = isOnDevice ? Self.onDeviceFingerprintConfig : store.aiProviderConfig(for: profile)
    let drafts = store.drafts.filter {
      draftIDs.contains($0.id) && (isOnDevice || !$0.isPrivate)
        && $0.scope == .site(siteProfileID)
        && !$0.bodyMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }.prefix(AIBatchMaintenanceQueue.maximumItemCount)
    guard !drafts.isEmpty else {
      message =
        isOnDevice
        ? CoreL10n.text("请选择当前站点有正文的文章。")
        : CoreL10n.text("请选择当前站点有正文的非私密文章。")
      return false
    }
    let modelName =
      isOnDevice ? AppleFoundationModelService.modelIdentifier : config.normalizedModel
    let items = drafts.map {
      AIBatchMaintenanceItem(
        draftID: $0.id, draftTitle: $0.title,
        sourceFingerprint: service.fingerprint(draft: $0, profile: profile, config: config),
        modelName: modelName)
    }
    queues[siteProfileID] = AIBatchMaintenanceQueue(
      siteProfileID: siteProfileID,
      operation: operation,
      executionBackend: executionBackend,
      modelName: modelName,
      items: items)
    message =
      isOnDevice
      ? CoreL10n.format("已准备 %lld 篇文章（Apple 本机模型离线运行）。点击开始后才执行生成。", items.count)
      : CoreL10n.format("已准备 %lld 篇文章。点击开始后才发送 AI 请求。", items.count)
    return persist()
  }

  public func start(siteProfileID: UUID, retryFailed: Bool = false) {
    guard task == nil, !loadFailed, store != nil,
      var queue = queues[siteProfileID]
    else { return }
    let retryIDs = retryFailed ? Set(queue.items.filter { $0.status == .failed }.map(\.id)) : nil
    if retryFailed { queue.retryFailed() }
    queue.resume()
    queues[siteProfileID] = queue
    guard persist() else { return }
    beginRun(siteProfileID: siteProfileID, eligibleItemIDs: retryIDs)
  }

  /// A pause completes the current request, then stops before the next article.
  public func pause(siteProfileID: UUID) {
    guard queues[siteProfileID] != nil else { return }
    queues[siteProfileID]?.pause()
    _ = persist()
  }

  public func isCurrent(item: AIBatchMaintenanceItem, siteProfileID: UUID) -> Bool {
    let isOnDevice = queues[siteProfileID]?.executionBackend == .appleFoundationModels
    guard let store,
      let draft = store.draft(for: item.draftID), isOnDevice || !draft.isPrivate,
      draft.scope == .site(siteProfileID),
      let profile = store.profiles.first(where: { $0.id == siteProfileID }),
      !store.draftBodyEditorBuffer(for: item.draftID).isDirty
    else { return false }
    let config = isOnDevice ? Self.onDeviceFingerprintConfig : store.aiProviderConfig(for: profile)
    return !item.sourceFingerprint.isEmpty
      && service.fingerprint(draft: draft, profile: profile, config: config)
        == item.sourceFingerprint
  }

  @discardableResult
  public func apply(itemID: UUID, siteProfileID: UUID) -> Bool {
    guard let store, let queue = queues[siteProfileID],
      let item = queue.items.first(where: { $0.id == itemID }), item.status == .ready,
      let text = item.resultText,
      let suggestion = service.suggestion(operation: queue.operation, text: text)
    else { return false }
    guard store.flushPendingChanges() else {
      message = CoreL10n.text("当前修改未保存成功，AI 建议尚未应用。")
      return false
    }
    guard isCurrent(item: item, siteProfileID: siteProfileID),
      var draft = store.draft(for: item.draftID)
    else {
      message = AIBatchMaintenanceError.changed.localizedDescription
      return false
    }
    let oldDraft = draft
    if let summary = suggestion.summary { draft.summary = summary }
    if !suggestion.tags.isEmpty { draft.tags = suggestion.tags }
    guard draft.summary != oldDraft.summary || draft.tags != oldDraft.tags else {
      queues[siteProfileID]?.markApplied(id: itemID)
      message = CoreL10n.text("建议与当前内容一致，无需修改。")
      return persist()
    }
    guard store.prepareRetainedBatchRecoveryVersions(for: [draft.id]) != nil,
      store.flushPendingChanges()
    else {
      message = CoreL10n.text("未能保存修改前版本，AI 建议尚未应用。")
      return false
    }
    // No suspension between final comparison and mutation. Never replace a
    // draft captured before the network request or a dirty editor buffer.
    guard isCurrent(item: item, siteProfileID: siteProfileID) else {
      message = AIBatchMaintenanceError.changed.localizedDescription
      return false
    }
    draft.markUpdated(replacing: oldDraft)
    store.updateDraft(draft)
    store.save()
    guard store.flushPendingChanges() else {
      // Keep visible content and the retained version; disk may be partially
      // updated, so a rollback here would lose repository state.
      message = CoreL10n.text("建议已进入编辑器，但保存失败。请处理保存问题；修改前版本已保留。")
      return false
    }
    queues[siteProfileID]?.markApplied(id: itemID)
    message = CoreL10n.text("已应用并保存建议，修改前版本已保留。")
    return persist()
  }

  public func markReviewed(itemID: UUID, siteProfileID: UUID) {
    guard let queue = queues[siteProfileID],
      queue.operation == .terminologyReview || queue.operation == .internalLinksReview,
      let item = queue.items.first(where: { $0.id == itemID }),
      isCurrent(item: item, siteProfileID: siteProfileID)
    else { return }
    queues[siteProfileID]?.markApplied(id: itemID)
    _ = persist()
  }

  /// Skipping is local only. A running item is deliberately excluded because
  /// its request already owns the one shared batch lane.
  @discardableResult
  public func skip(itemID: UUID, siteProfileID: UUID) -> Bool {
    guard task == nil, var queue = queues[siteProfileID],
      let item = queue.items.first(where: { $0.id == itemID }), item.status != .running
    else { return false }
    queue.skip(id: itemID)
    queues[siteProfileID] = queue
    return persist()
  }

  /// Removes a ready preview only after it has become stale. The item becomes
  /// skipped until the user explicitly asks to regenerate it.
  @discardableResult
  public func discardStaleResult(itemID: UUID, siteProfileID: UUID) -> Bool {
    guard let queue = queues[siteProfileID],
      let item = queue.items.first(where: { $0.id == itemID }),
      item.status == .ready, !isCurrent(item: item, siteProfileID: siteProfileID)
    else { return false }
    return skip(itemID: itemID, siteProfileID: siteProfileID)
  }

  /// Rebuilds one legal item from its current same-site, non-private source
  /// and runs only that item. Existing results in the queue are retained.
  @discardableResult
  public func regenerate(itemID: UUID, siteProfileID: UUID) -> Bool {
    guard task == nil, !loadFailed, let store,
      var queue = queues[siteProfileID],
      let item = queue.items.first(where: { $0.id == itemID }), item.status != .running
    else { return false }
    let isOnDevice = queue.executionBackend == .appleFoundationModels
    guard let draft = store.draft(for: item.draftID), isOnDevice || !draft.isPrivate,
      draft.scope == .site(siteProfileID),
      let profile = store.profiles.first(where: { $0.id == siteProfileID }),
      !store.draftBodyEditorBuffer(for: draft.id).isDirty
    else { return false }
    let config = isOnDevice ? Self.onDeviceFingerprintConfig : store.aiProviderConfig(for: profile)
    let modelName =
      isOnDevice ? AppleFoundationModelService.modelIdentifier : config.normalizedModel
    queue.requeue(
      id: itemID,
      draftTitle: draft.title,
      sourceFingerprint: service.fingerprint(draft: draft, profile: profile, config: config),
      modelName: modelName
    )
    guard queue.items.first(where: { $0.id == itemID })?.status == .pending else { return false }
    queue.resume()
    queues[siteProfileID] = queue
    guard persist() else { return false }
    beginRun(siteProfileID: siteProfileID, eligibleItemIDs: [itemID])
    return true
  }

  private func beginRun(siteProfileID: UUID, eligibleItemIDs: Set<UUID>? = nil) {
    runningSiteID = siteProfileID
    message = nil
    task = Task { [weak self] in
      await self?.run(siteProfileID: siteProfileID, eligibleItemIDs: eligibleItemIDs)
    }
  }

  private func run(siteProfileID: UUID, eligibleItemIDs: Set<UUID>? = nil) async {
    defer {
      runningSiteID = nil
      task = nil
    }
    while !Task.isCancelled, var queue = queues[siteProfileID],
      let item = queue.beginNext(eligibleItemIDs: eligibleItemIDs)
    {
      queues[siteProfileID] = queue
      guard await persistInBackground() else {
        queues[siteProfileID]?.recoverInterrupted()
        break
      }
      if Task.isCancelled || queues[siteProfileID]?.isPaused != false {
        queues[siteProfileID]?.recoverInterrupted()
        _ = await persistInBackground()
        break
      }
      do {
        guard let store,
          let draft = store.draft(for: item.draftID),
          let profile = store.profiles.first(where: { $0.id == siteProfileID })
        else { throw AIBatchMaintenanceError.unavailable }
        guard isCurrent(item: item, siteProfileID: siteProfileID) else {
          throw AIBatchMaintenanceError.changed
        }
        // Legacy items are upgraded at their first actual dispatch. New items
        // already carry this frozen model, so a later single-item redo cannot
        // relabel retained ready results.
        let isOnDevice = queue.executionBackend == .appleFoundationModels
        let modelName =
          isOnDevice
          ? AppleFoundationModelService.modelIdentifier
          : store.aiProviderConfig(for: profile).normalizedModel
        if queues[siteProfileID]?.items.first(where: { $0.id == item.id })?.modelName == nil {
          queues[siteProfileID]?.setModelName(id: item.id, modelName: modelName)
        }
        let result: AIChatCompletionResult
        if let generate {
          result = AIChatCompletionResult(
            content: try await generate(queue.operation, draft, profile))
        } else if isOnDevice {
          result = try await store.aiStore.generateBatchMaintenanceWithAppleFoundationModel(
            operation: queue.operation,
            draft: draft,
            profile: profile,
            generator: appleFoundationGenerator
          )
        } else {
          result = try await store.aiStore.generateBatchMaintenance(
            operation: queue.operation, draft: draft, profile: profile)
        }
        guard isCurrent(item: item, siteProfileID: siteProfileID) else {
          throw AIBatchMaintenanceError.changed
        }
        let trimmed = result.content.trimmingCharacters(in: .whitespacesAndNewlines)
        if result.isTruncated {
          queues[siteProfileID]?.fail(
            id: item.id,
            message: AIPublishingTruncationNotice.blockedEdit,
            partialResult: trimmed.utf8.count <= 128_000 ? trimmed.nilIfEmpty : nil
          )
        } else {
          guard !trimmed.isEmpty, trimmed.utf8.count <= 128_000 else {
            throw AIBatchMaintenanceError.invalidResult
          }
          if queue.operation != .terminologyReview && queue.operation != .internalLinksReview,
            service.suggestion(operation: queue.operation, text: trimmed) == nil
          {
            throw AIBatchMaintenanceError.invalidResult
          }
          queues[siteProfileID]?.complete(id: item.id, resultText: trimmed)
        }
      } catch {
        queues[siteProfileID]?.fail(id: item.id, message: error.localizedDescription)
        // An invalidated generation is terminal for this run, not permission
        // to start sending the remaining articles with a new credential.
        if store == nil || error is CancellationError { queues[siteProfileID]?.pause() }
        if let authorizationError = error as? AIPublishingAssistantError {
          switch authorizationError {
          case .missingAPIKey, .dataSharingConsentRequired:
            queues[siteProfileID]?.pause()
          default: break
          }
        }
        if case .unavailable = error as? AppleFoundationModelError {
          queues[siteProfileID]?.pause()
        }
      }
      guard await persistInBackground() else { break }
    }
  }

  private func load() {
    guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
    do {
      let data = try Data(contentsOf: fileURL)
      guard data.count <= 32 * 1_024 * 1_024 else { throw AIBatchMaintenanceError.invalidResult }
      let loaded = try JSONDecoder().decode([AIBatchMaintenanceQueue].self, from: data)
      for var queue in loaded
      where store?.profiles.contains(where: { $0.id == queue.siteProfileID }) == true {
        queue.recoverInterrupted()
        queues[queue.siteProfileID] = queue
      }
    } catch {
      loadFailed = true
      message = CoreL10n.format("无法读取 AI 批次记录：%@。%@", fileURL.path, error.localizedDescription)
    }
  }

  /// A request starts only after its running state reaches disk; the next request
  /// waits for the preceding result. No fire-and-forget writes or reordered snapshots.
  private func persistInBackground() async -> Bool {
    guard !loadFailed else { return false }
    let snapshot = Array(queues.values)
    do {
      try await persistence.saveInBackground(snapshot, to: fileURL)
      return true
    } catch {
      for key in Array(queues.keys) { queues[key]?.pause() }
      message = CoreL10n.format("AI 批次进度尚未保存：%@。%@", fileURL.path, error.localizedDescription)
      return false
    }
  }

  @discardableResult
  private func persist() -> Bool {
    guard !loadFailed else { return false }
    do {
      try persistence.save(Array(queues.values), to: fileURL)
      return true
    } catch {
      for key in Array(queues.keys) { queues[key]?.pause() }
      message = CoreL10n.format("AI 批次进度尚未保存：%@。%@", fileURL.path, error.localizedDescription)
      return false
    }
  }
}
