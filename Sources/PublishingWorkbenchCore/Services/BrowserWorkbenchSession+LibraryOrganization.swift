import Foundation
import PublishingKnowledgeCore

extension BrowserWorkbenchSession {
  func browserLibraryList(
    _ payload: [String: Any],
    store: WorkbenchStore
  ) async throws -> [String: Any] {
    let library = store.knowledge
    let (query, offset) = try Self.areaListArguments(payload)
    let filter = payload["collection"] as? String ?? ""
    let collection = try savedCollections().first { $0.id.uuidString == filter }
    guard filter.isEmpty || collection != nil else { throw Self.conflict }
    let folderScope = payload["scope"] as? String ?? "all"
    let kindFilter = (payload["kind"] as? String ?? "").trimmingCharacters(in: .whitespaces)
    let sortMode = payload["sort"] as? String ?? "updatedDesc"
    let folders = try await library.folderInventory()
    let pinnedIDs = try await library.pinnedDocumentInventory()
    if folderScope != "all", folderScope != "unfiled" {
      if folderScope.hasPrefix("role:") {
        let rawRole = String(folderScope.dropFirst("role:".count))
        guard KnowledgeCorpusRole(rawValue: rawRole) != nil else { throw Self.invalid }
      } else if UUID(uuidString: folderScope) == nil {
        throw Self.invalid
      }
    }
    func included(_ document: KnowledgeDocument) throws -> Bool {
      guard
        try browserMatchesScope(
          document, scope: folderScope, folders: folders, pinnedIDs: pinnedIDs)
      else { return false }
      if !kindFilter.isEmpty, kindFilter != "all", document.kind.rawValue != kindFilter {
        return false
      }
      guard let collection else { return true }
      return KnowledgeSmartCollectionService().matches(
        document, rules: collection.rules, matchMode: collection.matchMode)
    }
    let results: [KnowledgeDocument]
    var relatedMetaByID: [UUID: (snippet: String, signals: [String])] = [:]
    if payload["mode"] as? String == "related", !query.isEmpty {
      var documentIDs: Set<UUID>?
      if collection != nil || folderScope != "all" || (!kindFilter.isEmpty && kindFilter != "all") {
        let filtered = try await library.activeDocumentInventory().filter { try included($0) }
        documentIDs = Set(filtered.map(\.id))
      }
      if documentIDs?.isEmpty == true {
        results = []
      } else {
        var seenDocumentIDs = Set<UUID>()
        let rawHits = try await library.hybridRelatedSearch(
          query: query, limit: (offset + Self.areaPageSize + 1) * 3,
          documentIDs: documentIDs
        )
        results = rawHits.compactMap { hit in
          guard !hit.document.isArchived, seenDocumentIDs.insert(hit.document.id).inserted else {
            return nil
          }
          let snippet = String(
            hit.chunk.content
              .replacingOccurrences(of: "\n", with: " ")
              .trimmingCharacters(in: .whitespacesAndNewlines)
              .prefix(180)
          )
          let signals = hit.signals.map(\.rawValue).sorted()
          relatedMetaByID[hit.document.id] = (snippet: snippet, signals: signals)
          return hit.document
        }
      }
    } else {
      let inventory = try await library.activeDocumentInventory().filter { try included($0) }
      var matched = inventory.filter { document in
        query.isEmpty
          || ([document.title, document.summary] + document.tags).contains {
            $0.localizedCaseInsensitiveContains(query)
          }
      }
      switch sortMode {
      case "importedDesc":
        matched.sort { $0.importedAt > $1.importedAt }
      case "titleAsc":
        matched.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
      default:
        matched.sort { $0.updatedAt > $1.updatedAt }
      }
      results = matched
    }
    let rows = results.dropFirst(offset).prefix(Self.areaPageSize).map {
      document -> [String: String] in
      let role = KnowledgeCorpusRole.resolve(
        allowsRemoteAIUse: document.allowsRemoteAIUse,
        isPinned: pinnedIDs.contains(document.id)
      )
      let folderPath =
        document.folderID.flatMap { KnowledgeFolder.displayPath(for: $0, in: folders) } ?? ""
      var row: [String: String] = [
        "id": document.id.uuidString,
        "title": document.title,
        "kind": document.kind.rawValue,
        "kindName": document.kind.displayName,
        "summary": String(document.summary.prefix(160)),
        "folderID": document.folderID?.uuidString ?? "",
        "folderPath": folderPath,
        "corpusRole": role.rawValue,
        "tags": document.tags.joined(separator: ","),
        "updatedAt": document.updatedAt.ISO8601Format(),
      ]
      if let meta = relatedMetaByID[document.id] {
        row["snippet"] = meta.snippet
        row["signals"] = meta.signals.joined(separator: ",")
      }
      return row
    }
    return [
      "items": rows, "pageSize": Self.areaPageSize, "more": results.count > offset + rows.count,
    ]
  }

  func browserFolderMutation(
    _ path: String,
    _ payload: [String: Any],
    _ store: WorkbenchStore
  ) async throws -> [String: Any] {
    let verify: @MainActor () throws -> Void = {
      try self.requireActiveSite(store)
      try self.requireEnabled("library")
      try self.requireWritable(store)
    }
    try verify()
    let library = store.knowledge

    switch path {
    case "/api/library/folder-create":
      guard let name = payload["name"] as? String else { throw Self.invalid }
      let parentID = try parseOptionalUUID(payload["parentID"])
      let defaultRole = try parseOptionalCorpusRole(payload["defaultCorpusRole"])
      let folder = try await library.createFolderFromBrowser(
        name: name,
        parentID: parentID,
        defaultCorpusRole: defaultRole,
        beforeWrite: verify
      )
      return ["folder": Self.serializedFolder(folder)]

    case "/api/library/folder-update":
      let folderID = try id(payload)
      let name = payload["name"] as? String
      let updateParent =
        payload.keys.contains("parentID") || optionalBoolean(payload["updateParent"]) == true
      let parentID = updateParent ? try parseOptionalUUID(payload["parentID"]) : nil
      let updateRole =
        payload.keys.contains("defaultCorpusRole")
        || optionalBoolean(payload["updateDefaultCorpusRole"]) == true
      let defaultRole = updateRole ? try parseOptionalCorpusRole(payload["defaultCorpusRole"]) : nil
      let applyToExisting = optionalBoolean(payload["applyRoleToExisting"]) == true
      let folder = try await library.updateFolderFromBrowser(
        id: folderID,
        name: name,
        parentID: parentID,
        updateParent: updateParent,
        defaultCorpusRole: defaultRole,
        updateDefaultCorpusRole: updateRole,
        applyRoleToExisting: applyToExisting,
        beforeWrite: verify
      )
      return ["folder": Self.serializedFolder(folder)]

    case "/api/library/folder-delete":
      let folderID = try id(payload)
      guard optionalBoolean(payload["confirmed"]) == true else { throw Self.invalid }
      try await library.deleteFolderFromBrowser(id: folderID, beforeWrite: verify)
      return ["ok": true]

    case "/api/library/document-update":
      var targetIDs = Set<UUID>()
      if let rawIDs = payload["ids"] as? [String], !rawIDs.isEmpty {
        guard rawIDs.count <= 500 else { throw Self.invalid }
        for raw in rawIDs {
          guard let parsed = UUID(uuidString: raw) else { throw Self.invalid }
          targetIDs.insert(parsed)
        }
      } else {
        targetIDs.insert(try id(payload))
      }
      let updateFolder =
        payload.keys.contains("folderID") || optionalBoolean(payload["updateFolder"]) == true
      let folderID = updateFolder ? try parseOptionalUUID(payload["folderID"]) : nil
      let corpusRole: KnowledgeCorpusRole?
      if let rawRole = payload["corpusRole"] as? String, !rawRole.isEmpty {
        guard let parsed = KnowledgeCorpusRole(rawValue: rawRole) else { throw Self.invalid }
        corpusRole = parsed
      } else {
        corpusRole = nil
      }
      let title = payload["title"] as? String
      let summary = payload["summary"] as? String
      let tags = payload["tags"] as? [String]
      let addTags = payload["addTags"] as? [String]
      let removeTags = payload["removeTags"] as? [String]
      guard
        updateFolder || corpusRole != nil || title != nil || summary != nil || tags != nil
          || (addTags?.isEmpty == false) || (removeTags?.isEmpty == false)
      else {
        throw Self.invalid
      }
      let updatedCount = try await library.updateDocumentsFromBrowser(
        documentIDs: targetIDs,
        folderID: folderID,
        updateFolder: updateFolder,
        corpusRole: corpusRole,
        title: title,
        summary: summary,
        tags: tags,
        addTags: addTags,
        removeTags: removeTags,
        beforeWrite: verify
      )
      return ["updated": updatedCount]

    default:
      throw BrowserWorkbenchFailure(status: 404, message: "没有这项资料库操作。")
    }
  }

  func browserLibraryRelated(
    _ payload: [String: Any],
    store: WorkbenchStore
  ) async throws -> [String: Any] {
    try requireEnabled("library")
    let documentID = try id(payload)
    let library = store.knowledge
    let folders = try await library.folderInventory()
    let related = try await library.relatedChaptersForBrowser(documentID: documentID, limit: 6)
    var seen = Set<UUID>([documentID])
    var items: [[String: String]] = []
    for entry in related {
      let doc = entry.document
      guard !doc.isArchived, seen.insert(doc.id).inserted else { continue }
      let folderPath =
        doc.folderID.flatMap { KnowledgeFolder.displayPath(for: $0, in: folders) } ?? ""
      let snippet = String(
        entry.chunk.content
          .replacingOccurrences(of: "\n", with: " ")
          .trimmingCharacters(in: .whitespacesAndNewlines)
          .prefix(140)
      )
      items.append([
        "id": doc.id.uuidString,
        "title": doc.title,
        "kind": doc.kind.rawValue,
        "kindName": doc.kind.displayName,
        "folderPath": folderPath,
        "snippet": snippet,
      ])
    }
    return ["items": items]
  }

  func browserConvertLibraryToDraft(
    _ payload: [String: Any],
    store: WorkbenchStore
  ) async throws -> [String: Any] {
    try requireActiveSite(store)
    try requireEnabled("library")
    try requireEnabled("writing")
    try requireWritable(store)
    let documentID = try id(payload)
    let library = store.knowledge
    guard let snapshot = try await library.referenceDocumentSnapshot(documentID: documentID),
      !snapshot.document.isArchived
    else { throw Self.missingLibraryDocument }

    let draftID = store.createDraftWithoutChangingSelection()
    var draft = try currentDraft(draftID, store: store)
    draft.title = snapshot.document.title.trimmedForPublishing.nilIfEmpty ?? "未命名文章"
    draft.tags = snapshot.document.tags
    draft.summary = snapshot.document.summary
    draft.bodyMarkdown = String(snapshot.normalizedText.prefix(120_000))
    guard store.updateDraftFromEditor(draft) else { throw Self.conflict }
    let saved = try await persist(draftID, store: store)
    _ = await library.recordDocumentBacklink(
      documentID: documentID,
      revisionID: snapshot.document.currentRevisionID,
      quotedExcerpt: String(snapshot.normalizedText.prefix(240)),
      target: .init(kind: .articleDraft, id: draftID.uuidString, title: draft.title)
    )
    return [
      "id": draftID.uuidString,
      "title": draft.title,
      "version": saved["version"] as? String ?? "",
    ]
  }

  func browserEnrichedFolderRows(
    folders: [KnowledgeFolder],
    documents: [KnowledgeDocument]
  ) -> [[String: Any]] {
    let directCounts = Dictionary(grouping: documents.compactMap(\.folderID), by: { $0 })
      .mapValues(\.count)
    return KnowledgeFolder.flattenedTree(from: folders).map { item in
      let descendantIDs = KnowledgeFolder.descendantFolderIDs(of: item.folder.id, in: folders)
      let totalCount = descendantIDs.reduce(0) { $0 + (directCounts[$1] ?? 0) }
      let displayPath =
        KnowledgeFolder.displayPath(for: item.folder.id, in: folders) ?? item.folder.name
      return [
        "id": item.folder.id.uuidString,
        "name": item.folder.name,
        "parentID": item.folder.parentID?.uuidString ?? "",
        "depth": item.depth,
        "displayPath": displayPath,
        "defaultCorpusRole": item.folder.defaultCorpusRole?.rawValue ?? "",
        "documentCount": totalCount,
      ]
    }
  }

  func browserCorpusRoleCounts(
    documents: [KnowledgeDocument],
    pinnedIDs: Set<UUID>
  ) -> [String: Int] {
    var unfiled = 0
    var core = 0
    var aiSearchable = 0
    var personal = 0
    for document in documents {
      if document.folderID == nil { unfiled += 1 }
      switch KnowledgeCorpusRole.resolve(
        allowsRemoteAIUse: document.allowsRemoteAIUse,
        isPinned: pinnedIDs.contains(document.id)
      ) {
      case .core: core += 1
      case .aiSearchable: aiSearchable += 1
      case .personal: personal += 1
      }
    }
    return [
      "all": documents.count,
      "unfiled": unfiled,
      "core": core,
      "aiSearchable": aiSearchable,
      "personal": personal,
    ]
  }

  func browserDocumentMetadataFields(
    for document: KnowledgeDocument,
    folders: [KnowledgeFolder],
    pinnedIDs: Set<UUID>
  ) -> [String: Any] {
    let pinned = pinnedIDs.contains(document.id)
    let role = KnowledgeCorpusRole.resolve(
      allowsRemoteAIUse: document.allowsRemoteAIUse,
      isPinned: pinned
    )
    let folderPath =
      document.folderID.flatMap { KnowledgeFolder.displayPath(for: $0, in: folders) } ?? ""
    var fields: [String: Any] = [
      "folderID": document.folderID?.uuidString ?? "",
      "folderPath": folderPath,
      "corpusRole": role.rawValue,
      "pinned": pinned,
      "allowsRemoteAI": document.allowsRemoteAIUse,
      "tags": document.tags,
      "summary": document.summary,
      "authors": document.authors,
      "updatedAt": document.updatedAt.ISO8601Format(),
    ]
    if let url = document.sourceURL,
      let scheme = url.scheme?.lowercased(),
      scheme == "http" || scheme == "https"
    {
      fields["sourceURL"] = url.absoluteString
    }
    return fields
  }

  func browserMatchesScope(
    _ document: KnowledgeDocument,
    scope: String,
    folders: [KnowledgeFolder],
    pinnedIDs: Set<UUID>
  ) throws -> Bool {
    if scope == "all" { return true }
    if scope == "unfiled" { return document.folderID == nil }
    if scope.hasPrefix("role:") {
      let rawRole = String(scope.dropFirst("role:".count))
      guard let expected = KnowledgeCorpusRole(rawValue: rawRole) else { throw Self.invalid }
      let actual = KnowledgeCorpusRole.resolve(
        allowsRemoteAIUse: document.allowsRemoteAIUse,
        isPinned: pinnedIDs.contains(document.id)
      )
      return actual == expected
    }
    guard let folderID = UUID(uuidString: scope) else { throw Self.invalid }
    guard let docFolderID = document.folderID else { return false }
    let allowedIDs = KnowledgeFolder.descendantFolderIDs(of: folderID, in: folders)
    return allowedIDs.contains(docFolderID)
  }

  func parseOptionalUUID(_ raw: Any?) throws -> UUID? {
    guard let raw, !(raw is NSNull) else { return nil }
    guard let string = raw as? String else { throw Self.invalid }
    let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { return nil }
    guard let parsed = UUID(uuidString: trimmed) else { throw Self.invalid }
    return parsed
  }

  private func parseOptionalCorpusRole(_ raw: Any?) throws -> KnowledgeCorpusRole? {
    guard let raw, !(raw is NSNull) else { return nil }
    guard let string = raw as? String else { throw Self.invalid }
    let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { return nil }
    guard let parsed = KnowledgeCorpusRole(rawValue: trimmed) else { throw Self.invalid }
    return parsed
  }

  private static func serializedFolder(_ folder: KnowledgeFolder) -> [String: Any] {
    [
      "id": folder.id.uuidString,
      "name": folder.name,
      "parentID": folder.parentID?.uuidString ?? "",
      "defaultCorpusRole": folder.defaultCorpusRole?.rawValue ?? "",
    ]
  }
}
