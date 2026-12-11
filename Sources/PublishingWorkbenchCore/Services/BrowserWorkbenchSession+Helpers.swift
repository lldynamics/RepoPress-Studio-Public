import CoreFoundation
import Foundation
import PublishingDomainContracts
import PublishingKnowledgeCore
import PublishingMarkdownCore

extension BrowserWorkbenchSession {
  func replaceInDrafts(
    _ payload: [String: Any], store: WorkbenchStore, confirm: Bool, includeLocal: Bool = false
  ) async throws -> [String: Any] {
    guard let targets = payload["targets"] as? [[String: String]],
      (1...Self.maximumReplaceTargets).contains(targets.count),
      let query = payload["query"] as? String, !query.isEmpty, query.utf8.count <= 1024,
      let replacement = payload["replacement"] as? String, replacement.utf8.count <= 2048
    else { throw Self.invalid }
    var documents: [MarkdownBatchReplaceDocument] = []
    var versions: [UUID: String] = [:]
    var totalBytes = 0
    for target in targets {
      let draft = try currentDraft(id(target), store: store, includeLocal: includeLocal)
      let token = version(draft, store: store)
      guard versions[draft.id] == nil, !confirm || target["version"] == token else {
        throw Self.conflict
      }
      let body = store.draftBodyEditorBuffer(for: draft.id).bodyMarkdown
      try checkBodySize(body)
      totalBytes += body.utf8.count
      guard totalBytes <= 4 * Self.bodyLimit else { throw Self.invalid }
      versions[draft.id] = token
      documents.append(.init(id: draft.id, title: draft.title, markdown: body))
    }
    let plan = try await Task.detached(priority: .userInitiated) {
      // Limit expansion before the native planner constructs replacement strings.
      for doc in documents {
        let occurrences = doc.markdown.components(separatedBy: query).count - 1
        let size =
          doc.markdown.utf8.count + occurrences * (replacement.utf8.count - query.utf8.count)
        guard size <= Self.bodyLimit, occurrences <= 32768 else {
          throw BrowserWorkbenchFailure(status: 413, message: "替换范围过大，请缩小所选文章或查找范围。")
        }
      }
      return try MarkdownBatchFindReplacePlanningService().plan(
        documents: documents, query: query,
        replacement: replacement, options: .init(caseSensitive: true))
    }.value
    try requireActiveSite(store)
    var updates: [UUID: ArticleDraft] = [:]
    var rows: [[String: Any]] = []
    for preview in plan.applicablePreviews {
      var draft = try currentDraft(preview.documentID, store: store, includeLocal: includeLocal)
      guard let token = versions[draft.id], token == version(draft, store: store) else {
        throw Self.conflict
      }
      try checkBodySize(preview.proposedMarkdown)
      draft.bodyMarkdown = preview.proposedMarkdown
      updates[draft.id] = draft
      rows.append([
        "id": draft.id.uuidString, "version": token, "title": draft.title,
        "count": preview.matchCount,
      ])
    }
    if confirm {
      try requireWritable(store)
      guard updates.count == targets.count, store.applyReviewedDraftBatch(updates) else {
        throw Self.conflict
      }
      for draft in updates.values {
        guard await store.saveDraft(draftID: draft.id) else {
          throw BrowserWorkbenchFailure(status: 409, message: "替换已应用，部分文章的磁盘写入尚未确认。请在 Mac 检查保存状态。")
        }
      }
    }
    return ["items": rows]
  }

  func requireEnabled(_ area: String) throws {
    guard enabledAreas.contains(area) else {
      throw BrowserWorkbenchFailure(status: 403, message: "这个工作区已在 Mac 设置中关闭。")
    }
  }

  static var invalid: BrowserWorkbenchFailure {
    BrowserWorkbenchFailure(status: 400, message: "请求内容无效。")
  }

  static var conflict: BrowserWorkbenchFailure {
    BrowserWorkbenchFailure(status: 409, message: "文章已有新版本。请保留当前文字，重新打开文章并核对修改。")
  }

  func id(_ payload: [String: Any]) throws -> UUID {
    guard let raw = payload["id"] as? String, let id = UUID(uuidString: raw) else {
      throw Self.invalid
    }
    return id
  }

  func optionalBoolean(_ value: Any?) -> Bool? {
    guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
      return nil
    }
    return number.boolValue
  }

  func optionalTitle(_ payload: [String: Any]) throws -> String? {
    guard let value = payload["title"] else { return nil }
    guard let title = value as? String, title.utf8.count <= 2048 else { throw Self.invalid }
    return title
  }

  func isPrivate(_ draft: ArticleDraft, profile: SiteProfile) -> Bool {
    draft.isPrivate || draft.workspaceExchangeMetadata?.editingActivity?.privateHistory == true
      || [
        draft.repositoryPath, draft.repositoryBinding?.repositoryPath,
        draft.reusedFromSourceSnapshot?.repositoryPath,
      ]
      .compactMap { $0 }.contains { profile.isPrivateContentPath($0.lowercased()) }
  }

  func isVisible(_ draft: ArticleDraft, store: WorkbenchStore, includeLocal: Bool = false) -> Bool {
    let inScope =
      draft.belongs(toSiteProfileID: store.activeProfileID)
      || (includeLocal && draft.isGeneralDraft)
    return inScope
      && !isPrivate(draft, profile: store.activeProfile)
      && !store.activeProfile.isPrivateContentPath(
        store.activeProfile.markdownPath(for: draft).lowercased())
  }

  func visibleWritingDrafts(_ store: WorkbenchStore, includeLocal: Bool = false) -> [ArticleDraft] {
    let privateIDs = Set(
      store.draftVersions.compactMap { snapshot -> UUID? in
        isPrivate(snapshot.draft, profile: store.activeProfile) ? snapshot.draftID : nil
      })
    return store.drafts.filter {
      isVisible($0, store: store, includeLocal: includeLocal) && !privateIDs.contains($0.id)
    }
  }

  func currentDraft(_ id: UUID, store: WorkbenchStore, includeLocal: Bool = false) throws
    -> ArticleDraft
  {
    guard let draft = accessibleDraft(id, store: store, includeLocal: includeLocal) else {
      throw BrowserWorkbenchFailure(status: 404, message: "当前站点没有可访问的这篇文章。")
    }
    return draft
  }

  func accessibleDraft(_ id: UUID, store: WorkbenchStore, includeLocal: Bool = false)
    -> ArticleDraft?
  {
    guard let draft = store.draft(for: id),
      isVisible(draft, store: store, includeLocal: includeLocal),
      !store.draftVersions.contains(where: {
        $0.draftID == id && isPrivate($0.draft, profile: store.activeProfile)
      })
    else { return nil }
    return draft
  }

  func version(_ draft: ArticleDraft, store: WorkbenchStore) -> String {
    // The editor's numeric body revision starts over at launch. Include the actual live
    // body, all repository-visible metadata and the target identity in the durable token.
    var live = draft
    live.bodyMarkdown = store.draftBodyEditorBuffer(for: draft.id).bodyMarkdown
    return ArticleDraft.repositoryDocumentDigest(
      [
        draft.siteProfileID.uuidString, draft.id.uuidString, String(draft.editorMetadataRevision),
        live.repositoryContentFingerprint,
      ].joined(separator: "|"))
  }

  func matchingDraft(_ payload: [String: Any], store: WorkbenchStore, includeLocal: Bool = false)
    throws -> ArticleDraft
  {
    let draft = try currentDraft(id(payload), store: store, includeLocal: includeLocal)
    guard let expected = payload["version"] as? String else { throw Self.invalid }
    guard expected == version(draft, store: store) else { throw Self.conflict }
    return draft
  }

  func requireWritable(_ store: WorkbenchStore) throws {
    try Task.checkCancellation()
    guard store.acceptsDraftEditorWrites else {
      throw BrowserWorkbenchFailure(status: 409, message: "工作区当前无法写入，请在 Mac 上检查保存状态。")
    }
  }

  func checkBodySize(_ body: String) throws {
    guard body.utf8.count <= Self.bodyLimit else {
      throw BrowserWorkbenchFailure(status: 413, message: "网页编辑支持最多 1 MiB 正文。")
    }
  }

  func persist(_ id: UUID, store: WorkbenchStore, includeLocal: Bool = false) async throws
    -> [String: Any]
  {
    let expected = version(
      try currentDraft(id, store: store, includeLocal: includeLocal), store: store)
    guard await store.saveDraft(draftID: id) else {
      throw BrowserWorkbenchFailure(status: 503, message: "Mac 尚未确认写入，请保留修改，并在主窗口检查文件冲突或保存状态。")
    }
    let saved = try currentDraft(id, store: store, includeLocal: includeLocal)
    guard version(saved, store: store) == expected else { throw Self.conflict }
    return try openedDraftResponse(saved, includeLocal: includeLocal, store: store)
  }
}
