import Foundation
import PublishingDomainContracts
import PublishingKnowledgeCore

extension BrowserWorkbenchSession {
  func handleLibrary(path: String, payload: [String: Any], store: WorkbenchStore) async throws
    -> [String: Any]
  {
    do {
      return try await performLibrary(path: path, payload: payload, store: store)
    } catch let failure as BrowserWorkbenchFailure {
      throw failure
    } catch is CancellationError {
      throw CancellationError()
    } catch let error as KnowledgeLibraryError {
      throw Self.mapKnowledgeLibraryError(error)
    } catch let error as RSSReaderError {
      throw Self.mapRSSReaderError(error)
    } catch let error as KnowledgeWebDownloadError {
      throw Self.mapWebDownloadError(error)
    }
  }

  private func performLibrary(path: String, payload: [String: Any], store: WorkbenchStore)
    async throws -> [String: Any]
  {
    let library = store.knowledge
    switch path {
    case "/api/library/recycle-bin", "/api/library/recycle", "/api/library/recycle-restore",
      "/api/library/recycle-delete":
      return try await browserRecycleBin(path, payload, store)
    case "/api/library/collections", "/api/library/collection-save",
      "/api/library/collection-remove":
      return try await browserCollections(path, payload, store)
    case "/api/library/folder-create", "/api/library/folder-update",
      "/api/library/folder-delete", "/api/library/document-update":
      return try await browserFolderMutation(path, payload, store)
    case "/api/library/related":
      return try await browserLibraryRelated(payload, store: store)
    case "/api/library/convert-to-draft":
      return try await browserConvertLibraryToDraft(payload, store: store)
    case "/api/library/annotation-edit", "/api/library/annotation-remove":
      let documentID = try id(payload)
      guard let snap = try await library.referenceDocumentSnapshot(documentID: documentID),
        !snap.document.isArchived,
        snap.document.currentRevisionID.uuidString == payload["version"] as? String,
        var mark = try await library.annotations(for: documentID).first(where: {
          $0.id.uuidString == payload["mark"] as? String
        }),
        mark.note == payload["previous"] as? String
      else { throw Self.conflict }
      let verify: @MainActor () throws -> Void = {
        try self.requireActiveSite(store)
        try self.requireEnabled("library")
        try self.requireWritable(store)
      }
      try verify()
      if path.hasSuffix("-remove") {
        await library.deleteAnnotation(mark.id, beforeWrite: verify)
        guard try await !library.annotations(for: documentID).contains(where: { $0.id == mark.id })
        else { throw Self.conflict }
      } else {
        guard let note = payload["note"] as? String,
          !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !mark.highlightedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          note.utf8.count <= 16384
        else {
          throw Self.invalid
        }
        mark.note = note
        guard await library.saveAnnotation(mark, beforeWrite: verify) else { throw Self.conflict }
      }
      return ["saved": true]
    case "/api/library/cite":
      let documentID = try id(payload)
      guard let snap = try await library.referenceDocumentSnapshot(documentID: documentID),
        !snap.document.isArchived,
        snap.document.currentRevisionID.uuidString == payload["version"] as? String
      else { throw Self.conflict }
      let selection = try Self.annotationSelection(payload, text: snap.normalizedText)
      try requireActiveSite(store)
      try requireEnabled("library")
      let target = try await appendQuotation(
        payload, text: selection.quote, title: snap.document.title, store: store)
      try requireActiveSite(store)
      try requireEnabled("library")
      _ = try currentDraft(target.id, store: store)
      let recorded = await library.recordDocumentBacklink(
        documentID: documentID, revisionID: snap.document.currentRevisionID,
        quotedExcerpt: selection.quote,
        target: .init(kind: .articleDraft, id: target.id.uuidString, title: target.title))
      return ["saved": true, "backlink": recorded == .recorded]
    case "/api/library/annotation":
      let documentID = try id(payload)
      guard let snap = try await library.referenceDocumentSnapshot(documentID: documentID),
        !snap.document.isArchived,
        snap.document.currentRevisionID.uuidString == payload["version"] as? String
      else { throw Self.conflict }
      let selection = try Self.annotationSelection(payload, text: snap.normalizedText)
      let annotation = KnowledgeAnnotation(
        documentID: documentID, revisionID: snap.document.currentRevisionID,
        locator: "UTF-16 " + String(selection.offset) + "+" + String(selection.quote.utf16.count),
        highlightedText: selection.quote,
        note: selection.note.trimmingCharacters(in: .whitespacesAndNewlines))
      guard
        await library.saveAnnotation(
          annotation, requiringCurrentRevision: true,
          beforeWrite: {
            try self.requireActiveSite(store)
            try self.requireEnabled("library")
            try self.requireWritable(store)
          })
      else { throw Self.conflict }
      return ["saved": true]
    case "/api/library/list":
      return try await browserLibraryList(payload, store: store)

    case "/api/library/import-preview":
      try requireWritable(store)
      let preview: KnowledgeImportPreview
      let fromReader = payload["rssArticleID"] != nil
      if fromReader {
        try requireEnabled("reading")
        guard let rssStore, let id = payload["rssArticleID"] as? String, !id.isEmpty,
          id.utf8.count <= 4096, let version = payload["version"] as? String
        else { throw Self.invalid }
        let (article, source) = try await readingSource(id, in: rssStore)
        guard ArticleDraft.repositoryDocumentDigest(source) == version else {
          throw BrowserWorkbenchFailure(status: 409, message: "订阅文章已更新，请重新打开后再转存。")
        }
        preview = try await library.makeRSSImportPreview(article: article)
      } else if let address = payload["url"] as? String {
        guard address.utf8.count <= 4096, let url = URL(string: address),
          url.scheme?.lowercased() == "https", url.host != nil, url.user == nil, url.password == nil
        else { throw Self.invalid }
        preview = try await library.makeWebImportPreview(url: url)
      } else {
        preview = try await uploadedSourcePreview(payload, library: library)
      }
      try requireActiveSite(store)
      try requireEnabled("library")
      if fromReader { try requireEnabled("reading") }
      libraryImports = libraryImports.filter { $0.value.expires > Date() }
      if libraryImports.count >= 4,
        let oldest = libraryImports.min(by: { $0.value.expires < $1.value.expires })
      {
        libraryImports.removeValue(forKey: oldest.key)
      }
      let ticket = UUID()
      if preview.importableCount > 0 {
        libraryImports[ticket] = (Date().addingTimeInterval(300), preview, fromReader)
      }
      return [
        "ticket": ticket.uuidString, "new": preview.newCount, "updated": preview.updateCount,
        "duplicates": preview.duplicateCount, "titles": preview.candidates.map(\.title),
      ]
    case "/api/library/import-confirm":
      try requireWritable(store)
      let importFolderID = try parseOptionalUUID(payload["folderID"])
      guard let ticket = payload["ticket"] as? String, let key = UUID(uuidString: ticket),
        let pending = libraryImports.removeValue(forKey: key), pending.expires > Date()
      else { throw BrowserWorkbenchFailure(status: 409, message: "导入预览已失效，请重新选择来源。") }
      let destination: KnowledgeImportDestination =
        importFolderID.map(KnowledgeImportDestination.folder) ?? .preserveExisting
      let result = try await library.commitReviewedImport(
        pending.preview, destination: destination
      ) {
        try self.requireActiveSite(store)
        try self.requireEnabled("library")
        if pending.fromReader { try self.requireEnabled("reading") }
        try self.requireWritable(store)
      }
      return [
        "inserted": result.insertedCount, "updated": result.updatedCount,
        "skipped": result.skippedCount,
      ]
    case "/api/library/source-check", "/api/library/source-apply":
      let documentID = try id(payload)
      guard let doc = try await library.referenceDocumentSnapshot(documentID: documentID),
        !doc.document.isArchived, let url = doc.document.sourceURL,
        (doc.document.kind == .webpage && url.scheme?.lowercased() == "https")
          || (url.isFileURL && [.pdf, .text, .markdown].contains(doc.document.kind)),
        doc.document.currentRevisionID.uuidString == payload["version"] as? String
      else { throw Self.conflict }
      if path.hasSuffix("/source-check") {
        let replacement =
          url.isFileURL ? try await uploadedSourcePreview(payload, library: library) : nil
        let preview = try await library.makeSourceRefreshPreview(
          documentID: documentID, replacement: replacement)
        try requireActiveSite(store)
        try requireEnabled("library")
        guard preview.currentRevision.id.uuidString == payload["version"] as? String else {
          throw Self.conflict
        }
        let ticket = UUID()
        sourceRefresh = (ticket, preview)
        return [
          "ticket": ticket.uuidString, "changed": preview.difference.hasChanges,
          "previous": preview.difference.previousExcerpt,
          "current": preview.difference.currentExcerpt,
        ]
      }
      try requireActiveSite(store)
      try requireEnabled("library")
      try requireWritable(store)
      guard let pending = sourceRefresh, pending.preview.documentID == documentID,
        pending.ticket.uuidString == payload["ticket"] as? String,
        optionalBoolean(payload["confirmed"]) == true
      else { throw Self.conflict }
      sourceRefresh = nil
      guard await library.applySourceRefresh(pending.preview) else { throw Self.conflict }
      return ["ok": true]
    case "/api/library/history", "/api/library/compare", "/api/library/restore":
      let documentID = try id(payload)
      guard let doc = try await library.referenceDocumentSnapshot(documentID: documentID),
        !doc.document.isArchived
      else { throw Self.missingLibraryDocument }
      let revisions = try await library.revisionsForHistory(documentID: documentID)
      let current = doc.document.currentRevisionID.uuidString
      if path.hasSuffix("/history") {
        return [
          "version": current,
          "items": revisions.map {
            ["id": $0.id.uuidString, "date": $0.importedAt.ISO8601Format()]
          },
        ]
      }
      guard let raw = payload["revision"] as? String, let revision = UUID(uuidString: raw),
        revisions.contains(where: { $0.id == revision && $0.documentID == documentID }),
        payload["version"] as? String == current
      else { throw Self.conflict }
      if path.hasSuffix("/compare") {
        let diff = try await library.revisionDifference(
          documentID: documentID, revisionID: revision)
        return [
          "previous": diff.previousExcerpt, "current": diff.currentExcerpt,
          "added": diff.addedLineCount, "removed": diff.removedLineCount,
        ]
      }
      try requireActiveSite(store)
      try requireEnabled("library")
      try requireWritable(store)
      guard optionalBoolean(payload["confirmed"]) == true,
        await library.restoreRevision(
          revision, documentID: documentID, expectedCurrent: doc.document.currentRevisionID,
          beforeWrite: {
            try self.requireActiveSite(store)
            try self.requireEnabled("library")
            try self.requireWritable(store)
          })
      else { throw Self.conflict }
      return ["ok": true]
    case "/api/library/open", "/api/library/reference":
      let documentID = try id(payload)
      let folders = try await library.folderInventory()
      let pinnedIDs = try await library.pinnedDocumentInventory()
      if path.hasSuffix("/open"), let note = try await library.activeEditableNote(id: documentID) {
        var notePayload = browserNote(note, in: library, offset: try Self.readingOffset(payload))
        if let doc = try await library.activeDocumentInventory().first(where: {
          $0.id == documentID
        }) {
          notePayload.merge(
            browserDocumentMetadataFields(for: doc, folders: folders, pinnedIDs: pinnedIDs)
          ) { _, new in new }
        }
        return notePayload
      }
      guard let snapshot = try await library.referenceDocumentSnapshot(documentID: documentID),
        !snapshot.document.isArchived,
        path.hasSuffix("/reference") || snapshot.document.kind != .note
      else { throw Self.missingLibraryDocument }
      let reading = Self.readingText(
        snapshot.normalizedText, offset: try Self.readingOffset(payload))
      var response: [String: Any] = [
        "id": documentID.uuidString, "title": snapshot.document.title,
        "kind": snapshot.document.kind.rawValue, "kindName": snapshot.document.kind.displayName,
        "backlinks": try await library.backlinks(for: documentID).compactMap {
          link -> [String: String]? in
          guard link.targetKind == .articleDraft, let id = UUID(uuidString: link.targetID),
            let draft = accessibleDraft(id, store: store)
          else { return nil }
          return ["id": id.uuidString, "title": draft.title]
        },
        "annotations": try await library.annotations(for: documentID).map {
          [
            "id": $0.id.uuidString, "quote": $0.highlightedText, "note": $0.note,
            "locator": $0.locator ?? "",
            "version": $0.revisionID?.uuidString ?? "",
          ]
        },
        "body": reading.text, "next": reading.next as Any,
        "version": snapshot.document.currentRevisionID.uuidString,
      ]
      response.merge(
        browserDocumentMetadataFields(
          for: snapshot.document, folders: folders, pinnedIDs: pinnedIDs)
      ) { _, new in new }
      if snapshot.document.kind == .image,
        let imageDataURL = await library.imagePreviewDataURLForBrowser(documentID: documentID)
      {
        response["imageDataURL"] = imageDataURL
      }
      return response

    case "/api/library/create", "/api/library/save":
      try requireWritable(store)
      guard let title = payload["title"] as? String, title.count <= 300,
        let body = payload["body"] as? String
      else { throw Self.invalid }
      try checkBodySize(body)
      // A browser write may wait behind a native import. Recheck scope at the
      // beginning of the accepted mutation, not just when the HTTP request arrived.
      let beforeWrite: @MainActor () throws -> Void = {
        try self.requireActiveSite(store)
        try self.requireEnabled("library")
        try self.requireWritable(store)
      }
      if path == "/api/library/create" {
        let targetFolderID = try parseOptionalUUID(payload["folderID"])
        let initialTags = (payload["tags"] as? [String]) ?? []
        guard
          let created = await library.createNote(
            KnowledgeNote(title: title, tags: initialTags, markdown: body), selectSavedNote: false,
            beforeWrite: beforeWrite)
        else {
          try beforeWrite()
          throw Self.noteWriteFailed
        }
        if let targetFolderID {
          let folders = try await library.folderInventory()
          let inheritedRole = KnowledgeFolder.effectiveDefaultCorpusRole(
            for: targetFolderID, in: folders)
          _ = try await library.updateDocumentsFromBrowser(
            documentIDs: [created.id],
            folderID: targetFolderID,
            updateFolder: true,
            corpusRole: inheritedRole,
            title: nil, summary: nil, tags: nil,
            beforeWrite: beforeWrite
          )
        }
        var notePayload = browserNote(created, in: library)
        let folders = try await library.folderInventory()
        let pinnedIDs = try await library.pinnedDocumentInventory()
        if let doc = try await library.activeDocumentInventory().first(where: {
          $0.id == created.id
        }) {
          notePayload.merge(
            browserDocumentMetadataFields(for: doc, folders: folders, pinnedIDs: pinnedIDs)
          ) { _, new in new }
        }
        return notePayload
      }
      guard let expected = payload["version"] as? String else { throw Self.invalid }
      guard var note = try await library.activeEditableNote(id: id(payload)) else {
        throw Self.missingLibraryDocument
      }
      try beforeWrite()
      try checkBodySize(note.markdown)
      note.title = title
      note.markdown = body
      switch await library.saveNoteEditorDraft(
        note, expectedContentRevision: expected, selectSavedNote: false, beforeWrite: beforeWrite)
      {
      case .saved(let saved): return browserNote(saved, in: library)
      case .staleRevision:
        throw BrowserWorkbenchFailure(status: 409, message: "笔记已在另一端更改。你的编辑仍在这里。")
      case .failure:
        try beforeWrite()
        throw Self.noteWriteFailed
      }
    default: throw BrowserWorkbenchFailure(status: 404, message: "没有这项资料库操作。")
    }
  }

  func appendQuotation(_ payload: [String: Any], text: String, title: String, store: WorkbenchStore)
    async throws -> ArticleDraft
  {
    try requireWritable(store)
    guard let id = payload["target"] as? String, let version = payload["targetVersion"] as? String
    else { throw Self.invalid }
    let draft = try matchingDraft(["id": id, "version": version], store: store)
    let quote = text.components(separatedBy: .newlines).map { "> " + $0 }.joined(separator: "\n")
    let source = title.components(separatedBy: .newlines).joined(separator: " ")
    let body =
      store.draftBodyEditorBuffer(for: draft.id).bodyMarkdown + "\n\n" + quote + "\n\n— " + source
      + "\n"
    try checkBodySize(body)
    try applyEdit(draft, body: body, store: store) { _ in }
    _ = try await persist(draft.id, store: store)
    return draft
  }

  private func uploadedSourcePreview(_ payload: [String: Any], library: KnowledgeStore) async throws
    -> KnowledgeImportPreview
  {
    guard let name = payload["name"] as? String, !name.hasPrefix("."),
      name.utf8.count <= 240, !name.contains("/"), !name.contains("\\"),
      [
        "pdf", "txt", "md", "markdown", "html", "htm", "mhtml", "mht",
        "docx", "epub", "rtf", "png", "jpg", "jpeg", "webp", "heic",
      ].contains((name as NSString).pathExtension.lowercased()),
      let encoded = payload["data"] as? String, encoded.utf8.count <= 8 * 1024 * 1024,
      let data = Data(base64Encoded: encoded), !data.isEmpty
    else { throw Self.invalid }
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString)
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent(name)
    try data.write(to: file, options: .withoutOverwriting)
    return try await library.makeImportPreview(sourceURL: file)
  }

  private func browserNote(_ note: KnowledgeNote, in library: KnowledgeStore, offset: Int = 0)
    -> [String: Any]
  {
    let editable = note.markdown.utf8.count <= Self.bodyLimit
    let text =
      editable
      ? (text: note.markdown, next: Optional<Int>.none)
      : Self.readingText(note.markdown, offset: offset)
    return [
      "id": note.id.uuidString, "title": note.title, "kind": "note", "kindName": "笔记",
      "version": library.noteEditRevision(note), "body": text.text, "editable": editable,
      "next": text.next as Any,
    ]
  }

  static var missingLibraryDocument: BrowserWorkbenchFailure {
    BrowserWorkbenchFailure(status: 404, message: "找不到这条资料，或它已经归档。")
  }

  private static var noteWriteFailed: BrowserWorkbenchFailure {
    BrowserWorkbenchFailure(status: 503, message: "Mac 未确认笔记已保存，请检查资料库后重试。")
  }

  static func annotationSelection(_ payload: [String: Any], text: String) throws -> (
    offset: Int, quote: String, note: String
  ) {
    guard let offset = payload["start"] as? Int, offset >= 0,
      let quote = payload["quote"] as? String, !quote.isEmpty, quote.utf8.count <= 16384,
      let note = payload["note"] as? String, note.utf8.count <= 16384,
      offset <= text.utf16.count - quote.utf16.count,
      let range = Range(NSRange(location: offset, length: quote.utf16.count), in: text),
      text[range] == quote
    else { throw invalid }
    let trimmed = quote.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { throw invalid }
    return (offset + (quote as NSString).range(of: trimmed).location, trimmed, note)
  }

  func savedCollections() throws -> [KnowledgeSavedCollection] {
    let json = collectionDefaults.string(forKey: "knowledgeSavedCollectionsV1") ?? "[]"
    return try JSONDecoder().decode([KnowledgeSavedCollection].self, from: Data(json.utf8))
  }

  private func browserCollections(_ path: String, _ payload: [String: Any], _ store: WorkbenchStore)
    async throws -> [String: Any]
  {
    let documents = try await store.knowledge.activeDocumentInventory()
    let folders = try await store.knowledge.folderInventory()
    let rules = KnowledgeSmartCollectionService().collections(for: documents)
    var saved = try savedCollections()
    if path != "/api/library/collections" {
      try requireActiveSite(store)
      try requireEnabled("library")
      try requireWritable(store)
      if path.hasSuffix("-remove") {
        let key = try id(payload)
        guard saved.contains(where: { $0.id == key }) else { throw Self.conflict }
        saved.removeAll { $0.id == key }
        for preference in [
          "knowledgeFavoriteCollectionIDsV1", "knowledgeFavoriteCollectionOrderV1",
        ] {
          if let value = collectionDefaults.string(forKey: preference),
            var ids = try? JSONDecoder().decode([String].self, from: Data(value.utf8))
          {
            ids.removeAll { $0 == "saved:" + key.uuidString }
            collectionDefaults.set(
              String(decoding: try JSONEncoder().encode(ids), as: UTF8.self), forKey: preference)
          }
        }
      } else {
        guard let name = payload["name"] as? String,
          !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          name.count <= 80, let ids = payload["rules"] as? [String], (1...20).contains(ids.count),
          let mode = KnowledgeSmartCollectionMatchMode(rawValue: payload["mode"] as? String ?? "")
        else { throw Self.invalid }
        let selected = rules.filter { ids.contains($0.id) }.map(\.rule)
        guard selected.count == ids.count else { throw Self.conflict }
        saved.append(.init(name: name, rules: selected, matchMode: mode))
      }
      collectionDefaults.set(
        String(decoding: try JSONEncoder().encode(saved), as: UTF8.self),
        forKey: "knowledgeSavedCollectionsV1")
    }
    let pinnedIDs = try await store.knowledge.pinnedDocumentInventory()
    return [
      "rules": rules.map { ["id": $0.id, "count": $0.documentCount] as [String: Any] },
      "collections": saved.map { ["id": $0.id.uuidString, "name": $0.name] },
      "folders": browserEnrichedFolderRows(folders: folders, documents: documents),
      "counts": browserCorpusRoleCounts(documents: documents, pinnedIDs: pinnedIDs),
    ]
  }

  nonisolated static var areaPageSize: Int { 80 }

  static func areaListArguments(_ payload: [String: Any]) throws -> (query: String, offset: Int) {
    let query = payload["query"] as? String ?? ""
    guard query.utf8.count <= 1024 else { throw invalid }
    return (query.trimmingCharacters(in: .whitespacesAndNewlines), try readingOffset(payload))
  }

  static func readingOffset(_ payload: [String: Any]) throws -> Int {
    guard let raw = payload["offset"] else { return 0 }
    guard let offset = raw as? Int, (0...100_000_000).contains(offset) else { throw invalid }
    return offset
  }

  /// Page on Unicode scalar boundaries so even a long source can be read on a phone.
  static func readingText(_ text: String, offset: Int) -> (text: String, next: Int?) {
    let scalars = text.unicodeScalars
    guard
      let from = scalars.index(scalars.startIndex, offsetBy: offset, limitedBy: scalars.endIndex)
    else {
      return ("", nil)
    }
    let length = 48 * 1024
    let end = scalars.index(from, offsetBy: length, limitedBy: scalars.endIndex) ?? scalars.endIndex
    return (String(scalars[from..<end]), end == scalars.endIndex ? nil : offset + length)
  }

  private static func mapKnowledgeLibraryError(_ error: KnowledgeLibraryError)
    -> BrowserWorkbenchFailure
  {
    switch error {
    case .unsupportedSource:
      return BrowserWorkbenchFailure(status: 400, message: "暂不支持这种资料格式。")
    case .noImportableSources:
      return BrowserWorkbenchFailure(status: 400, message: "所选内容中没有可导入的资料。")
    case .unreadableSource:
      return BrowserWorkbenchFailure(status: 400, message: "无法读取所选资料来源。")
    case .emptyContent:
      return BrowserWorkbenchFailure(status: 400, message: "没有从资料中提取到可检索文本。")
    case .sourceLimitExceeded:
      return BrowserWorkbenchFailure(status: 400, message: "资料大小或数量超出安全限制。")
    case .invalidWebURL:
      return BrowserWorkbenchFailure(status: 400, message: "请输入有效的 HTTPS 网页地址。")
    case .invalidFolderName:
      return BrowserWorkbenchFailure(status: 400, message: "文件夹名称不能为空，且最多使用 80 个字符。")
    case .invalidFolderHierarchy:
      return BrowserWorkbenchFailure(status: 400, message: "不能将文件夹移动到自身或其子文件夹下。")
    case .invalidMetadata:
      return BrowserWorkbenchFailure(status: 400, message: "资料元数据无效。")
    case .invalidNoteSourceURL:
      return BrowserWorkbenchFailure(status: 400, message: "笔记来源地址无效。")
    case .networkFailure:
      return BrowserWorkbenchFailure(status: 409, message: "网页读取失败，请检查地址后重试。")
    case .duplicateFolderName:
      return BrowserWorkbenchFailure(status: 409, message: "已经存在同名资料文件夹。")
    case .missingDocument, .missingFolder, .missingRevision:
      return BrowserWorkbenchFailure(status: 409, message: "找不到目标资料，或它已被修改。")
    case .staleNoteRevision:
      return BrowserWorkbenchFailure(status: 409, message: "笔记已在另一端更改。你的编辑仍在这里。")
    case .staleImportPreview:
      return BrowserWorkbenchFailure(status: 409, message: "导入预览已失效，请重新选择来源。")
    case .database, .unsafeStorageReference, .databaseIntegrity, .unsupportedDatabaseVersion,
      .sourceRefreshUnavailable, .contentRepairUnavailable, .exportFailure:
      return BrowserWorkbenchFailure(status: 409, message: "资料库当前无法完成操作，请在 Mac 上检查资料库状态。")
    }
  }
}
