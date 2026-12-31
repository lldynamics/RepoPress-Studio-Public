import Foundation
import PublishingDomainContracts
import PublishingKnowledgeCore
import PublishingMarkdownCore

extension BrowserWorkbenchSession {
  func handleEditorSupport(path: String, payload: [String: Any], store: WorkbenchStore)
    async throws -> [String: Any]
  {
    switch path {
    case "/api/editor/writing-preferences":
      return try handleWritingPreferences(payload, store: store)
    case "/api/editor/completions":
      return try await editorCompletions(payload: payload, store: store)
    case "/api/editor/backlink":
      return try await editorBacklink(payload: payload, store: store)
    case "/api/editor/table-paste":
      return try editorTablePaste(payload: payload)
    case "/api/editor/table-context":
      return try editorTableContext(payload: payload, store: store)
    case "/api/editor/table-edit":
      return try editorTableEdit(payload: payload)
    default:
      throw BrowserWorkbenchFailure(status: 404, message: "没有这项编辑器辅助操作。")
    }
  }

  private func editorCompletions(payload: [String: Any], store: WorkbenchStore) async throws
    -> [String: Any]
  {
    let trigger = (payload["trigger"] as? String) ?? "/"
    let query = (payload["query"] as? String) ?? ""
    guard query.utf8.count <= 512 else { throw Self.invalid }

    let currentDraftID = (payload["draftID"] as? String ?? payload["id"] as? String).flatMap(
      UUID.init(uuidString:))
    let current = currentDraftID.flatMap {
      accessibleDraft($0, store: store, includeLocal: allowsLocalDraft(payload))
    }

    let markdown: String
    let cursorLocation: Int
    if let bodyMarkdown = payload["bodyMarkdown"] as? String,
      let cursor = payload["cursor"] as? Int
    {
      try checkBodySize(bodyMarkdown)
      let nsLength = (bodyMarkdown as NSString).length
      guard (0...nsLength).contains(cursor) else { throw Self.invalid }
      markdown = bodyMarkdown
      cursorLocation = cursor
    } else {
      switch trigger {
      case "/":
        markdown = "/\(query)"
        cursorLocation = (markdown as NSString).length
      case "[[":
        markdown = "[[\(query)"
        cursorLocation = (markdown as NSString).length
      case "@":
        markdown = "@\(query)"
        cursorLocation = (markdown as NSString).length
      case "```":
        markdown = "```\(query)\n\n```"
        cursorLocation = 3 + (query as NSString).length
      default:
        throw Self.invalid
      }
    }

    let source = markdown as NSString
    let line = source.lineRange(for: NSRange(location: cursorLocation, length: 0))
    let prefix = source.substring(
      with: NSRange(location: line.location, length: cursorLocation - line.location))
    let articles =
      MarkdownCursorCompletionService.needsArticleCatalog(linePrefix: prefix)
      ? completionArticles(in: store, current: current) : []

    let snippets = MarkdownSnippetLibraryService.availableSnippets(
      for: store.activeProfileID,
      customSnippets: store.customMarkdownSnippets
    ).filter { $0.kind == .snippet }

    var knowledgeItems: [MarkdownCompletionKnowledgeItem] = []
    if prefix.contains("@"), enabledAreasContainsLibrary(store) {
      let docs = try await store.knowledge.activeDocumentInventory()
      try requireActiveSite(store)
      knowledgeItems = docs.filter {
        !$0.isArchived && !$0.title.trimmedForPublishing.isEmpty
      }.map { doc in
        let title = doc.title.trimmedForPublishing
        let citation = formatKnowledgeCitation(doc)
        let sourceLabel =
          doc.sourceName.nilIfEmpty
          ?? doc.summary.trimmedForPublishing.nilIfEmpty.map { String($0.prefix(40)) }
          ?? doc.kind.displayName
        return MarkdownCompletionKnowledgeItem(
          id: doc.id,
          title: title,
          subtitle: sourceLabel,
          replacement: citation,
          revisionID: doc.currentRevisionID,
          quotedExcerpt: doc.summary.trimmedForPublishing.nilIfEmpty.map { String($0.prefix(120)) }
        )
      }
    }

    let service = MarkdownCursorCompletionService()
    let context = service.completion(
      in: markdown,
      selectedRange: NSRange(location: cursorLocation, length: 0),
      articles: articles,
      codeLanguages: MarkdownCursorCompletionService.defaultCodeLanguages,
      snippets: snippets,
      knowledgeItems: knowledgeItems,
      internalLinkCandidateLimit: 20
    )

    guard let context else {
      return [
        "kind": triggerKindName(trigger),
        "query": query,
        "totalCount": 0,
        "candidates": [],
      ]
    }
    let rows: [[String: Any]] = context.candidates.map { candidate in
      var row: [String: Any] = [
        "id": candidate.id,
        "title": candidate.title,
        "detail": candidate.detail,
        "replacement": candidate.replacement,
        "expectedText": candidate.expectedText,
        "range": [
          "location": candidate.replacementRange.location,
          "length": candidate.replacementRange.length,
        ],
        "selection": [
          "location": candidate.selectedRangeAfterApplying.location,
          "length": candidate.selectedRangeAfterApplying.length,
        ],
      ]
      if let ref = candidate.knowledgeReference {
        row["documentID"] = ref.documentID.uuidString
        row["revisionID"] = ref.revisionID.uuidString
        if let excerpt = ref.quotedExcerpt { row["quotedExcerpt"] = excerpt }
      }
      return row
    }
    return [
      "kind": completionKindName(context.kind),
      "query": context.query,
      "totalCount": context.totalCandidateCount,
      "candidates": rows,
    ]
  }

  private func completionArticles(in store: WorkbenchStore, current: ArticleDraft?)
    -> [MarkdownCompletionArticle]
  {
    let profile = store.activeProfile
    return visibleWritingDrafts(store).compactMap {
      candidate -> MarkdownCompletionArticle? in
      guard candidate.id != current?.id, !candidate.isPrivate || current?.isPrivate == true else {
        return nil
      }
      let title = candidate.title.trimmedForPublishing
      let slug = candidate.slug.trimmedForPublishing
      guard !title.isEmpty || !slug.isEmpty else { return nil }
      let body = store.draftBodyEditorBuffer(for: candidate.id).bodyMarkdown
      return MarkdownCompletionArticle(
        id: candidate.id,
        title: title.nilIfEmpty ?? slug,
        slug: slug,
        destination: Self.previewRoute(candidate, profile: profile),
        sourceReference: MarkdownInternalLinkService.sourceReference(
          for: candidate, profile: profile),
        headings: MarkdownCursorCompletionService.extractHeadings(in: body)
      )
    }
  }

  private func editorBacklink(payload: [String: Any], store: WorkbenchStore) async throws
    -> [String: Any]
  {
    let allowLocal = allowsLocalDraft(payload)
    let rawDraftID = payload["draftID"] as? String ?? payload["id"] as? String
    guard let rawDraftID, let draftID = UUID(uuidString: rawDraftID) else { throw Self.invalid }
    let draft = try currentDraft(draftID, store: store, includeLocal: allowLocal)

    if let rawDocID = payload["documentID"] as? String {
      try requireEnabled("library")
      try requireWritable(store)
      guard let docID = UUID(uuidString: rawDocID) else { throw Self.invalid }
      guard let snap = try await store.knowledge.referenceDocumentSnapshot(documentID: docID),
        !snap.document.isArchived
      else {
        throw BrowserWorkbenchFailure(status: 404, message: "找不到可引用的资料文档。")
      }
      try requireActiveSite(store)
      let excerpt =
        (payload["quotedExcerpt"] as? String ?? payload["excerpt"] as? String)?
        .trimmedForPublishing.nilIfEmpty
      let recorded = await store.knowledge.recordDocumentBacklink(
        documentID: docID,
        revisionID: snap.document.currentRevisionID,
        quotedExcerpt: excerpt,
        target: .init(kind: .articleDraft, id: draft.id.uuidString, title: draft.title)
      )
      return ["recorded": recorded == .recorded, "kind": "citation"]
    }

    let summary = ArticleBacklinksGraphService().summary(
      for: draft.id,
      drafts: visibleWritingDrafts(store),
      profile: store.activeProfile,
      includePrivateArticles: false
    )
    let incoming = (summary?.incomingLinks ?? []).map { edge in
      [
        "draftID": edge.sourceDraftID.uuidString,
        "title": edge.sourceTitle,
        "anchor": edge.anchorText,
        "target": edge.target,
      ]
    }
    let outgoing = (summary?.outgoingLinks ?? []).map { edge in
      [
        "draftID": edge.targetDraftID?.uuidString ?? "",
        "title": edge.targetTitle ?? edge.target,
        "anchor": edge.anchorText,
        "target": edge.target,
      ]
    }
    return [
      "recorded": true,
      "kind": "article",
      "incomingCount": incoming.count,
      "outgoingCount": outgoing.count,
      "incoming": incoming,
      "outgoing": outgoing,
    ]
  }

  private func editorTablePaste(payload: [String: Any]) throws -> [String: Any] {
    guard
      let pastedText = (payload["text"] as? String ?? payload["pastedText"] as? String),
      !pastedText.isEmpty,
      pastedText.utf8.count <= Self.bodyLimit
    else { throw Self.invalid }

    if let bodyMarkdown = payload["markdown"] as? String ?? payload["bodyMarkdown"] as? String,
      payload["location"] != nil
    {
      try checkBodySize(bodyMarkdown)
      let selection = try tableSelectedRange(payload: payload, in: bodyMarkdown)
      guard
        let edit = MarkdownDelimitedTablePasteService().tableEdit(
          in: bodyMarkdown,
          selectedRange: selection,
          pastedText: pastedText
        )
      else {
        return ["converted": false]
      }
      return [
        "converted": true,
        "markdown": edit.replacement,
        "replacement": edit.replacement,
        "range": ["location": edit.replacedRange.location, "length": edit.replacedRange.length],
        "selection": [
          "location": edit.selectedRange.location, "length": edit.selectedRange.length,
        ],
      ]
    }

    guard let rows = MarkdownDelimitedTablePasteService.parseTabularRows(from: pastedText) else {
      return ["converted": false]
    }
    let table = MarkdownDelimitedTablePasteService.formatGFMTable(rows: rows)
    guard !table.isEmpty else { return ["converted": false] }
    return [
      "converted": true,
      "markdown": table,
      "replacement": table,
      "rowCount": rows.count,
      "columnCount": rows.map(\.count).max() ?? 0,
    ]
  }

  private func editorTableContext(payload: [String: Any], store: WorkbenchStore) throws
    -> [String: Any]
  {
    let body = try tableTargetBody(payload: payload, store: store, allowDraftFallback: true)
    let range = try tableSelectedRange(payload: payload, in: body)
    let ctx = MarkdownTableEditingService().context(in: body, selectedRange: range)
    return tableContextPayload(ctx)
  }

  private func editorTableEdit(payload: [String: Any]) throws -> [String: Any] {
    guard let rawCommand = payload["command"] as? String else { throw Self.invalid }
    let command = try tableEditingCommand(rawCommand)
    guard let body = (payload["bodyMarkdown"] ?? payload["markdown"]) as? String else {
      throw Self.invalid
    }
    try checkBodySize(body)
    let range = try tableSelectedRange(payload: payload, in: body)
    guard
      let edit = MarkdownTableEditingService().edit(
        in: body,
        selectedRange: range,
        command: command
      )
    else {
      return ["edited": false]
    }
    let nsBody = body as NSString
    guard edit.replacedRange.location >= 0,
      edit.replacedRange.length >= 0,
      edit.replacedRange.length <= nsBody.length - edit.replacedRange.location
    else { throw Self.conflict }
    let updatedBody = nsBody.replacingCharacters(in: edit.replacedRange, with: edit.replacement)
    try checkBodySize(updatedBody)
    let updatedContext = MarkdownTableEditingService().context(
      in: updatedBody,
      selectedRange: edit.selectedRange
    )
    return [
      "edited": true,
      "replacement": edit.replacement,
      "range": [
        "location": edit.replacedRange.location,
        "length": edit.replacedRange.length,
      ],
      "selection": [
        "location": edit.selectedRange.location,
        "length": edit.selectedRange.length,
      ],
      "context": tableContextPayload(updatedContext),
    ]
  }

  private func tableTargetBody(
    payload: [String: Any], store: WorkbenchStore, allowDraftFallback: Bool
  ) throws -> String {
    let rawBody = payload["bodyMarkdown"] ?? payload["markdown"]
    if let rawBody, !(rawBody is NSNull) {
      guard let body = rawBody as? String else { throw Self.invalid }
      try checkBodySize(body)
      return body
    }
    guard allowDraftFallback,
      let rawDraftID = payload["draftID"] as? String ?? payload["id"] as? String,
      let draftID = UUID(uuidString: rawDraftID)
    else { throw Self.invalid }
    let draft = try currentDraft(draftID, store: store, includeLocal: allowsLocalDraft(payload))
    let body = store.draftBodyEditorBuffer(for: draft.id).bodyMarkdown
    try checkBodySize(body)
    return body
  }

  private func tableSelectedRange(payload: [String: Any], in body: String) throws -> NSRange {
    guard let location = payload["location"] as? Int else { throw Self.invalid }
    let length: Int
    if let rawLength = payload["length"], !(rawLength is NSNull) {
      guard let value = rawLength as? Int, value >= 0 else { throw Self.invalid }
      length = value
    } else {
      length = 0
    }
    let nsLength = (body as NSString).length
    guard (0...nsLength).contains(location), length <= nsLength - location else {
      throw Self.invalid
    }
    return NSRange(location: location, length: length)
  }

  private func tableEditingCommand(_ name: String) throws -> MarkdownTableEditingCommand {
    switch name {
    case "navigateForward": return .navigateForward
    case "navigateBackward": return .navigateBackward
    case "format": return .format
    case "insertRowAbove": return .insertRowAbove
    case "insertRowBelow": return .insertRowBelow
    case "deleteRow": return .deleteRow
    case "insertColumnBefore": return .insertColumnBefore
    case "insertColumnAfter": return .insertColumnAfter
    case "deleteColumn": return .deleteColumn
    case "alignLeft": return .alignColumn(.left)
    case "alignCenter": return .alignColumn(.center)
    case "alignRight": return .alignColumn(.right)
    case "alignNone": return .alignColumn(.none)
    case "moveRowUp": return .moveRowUp
    case "moveRowDown": return .moveRowDown
    case "moveColumnLeft": return .moveColumnLeft
    case "moveColumnRight": return .moveColumnRight
    default: throw Self.invalid
    }
  }

  private func tableContextPayload(_ ctx: MarkdownTableEditingContext?) -> [String: Any] {
    guard let ctx else { return ["inTable": false] }
    return [
      "inTable": true,
      "rowIndex": ctx.rowIndex,
      "columnIndex": ctx.columnIndex,
      "isSeparatorRow": ctx.isSeparatorRow,
      "canDeleteRow": ctx.canDeleteRow,
      "canDeleteColumn": ctx.canDeleteColumn,
      "columnAlignment": ctx.columnAlignment.rawValue,
      "canMoveRowUp": ctx.canMoveRowUp,
      "canMoveRowDown": ctx.canMoveRowDown,
      "canMoveColumnLeft": ctx.canMoveColumnLeft,
      "canMoveColumnRight": ctx.canMoveColumnRight,
    ]
  }

  private func enabledAreasContainsLibrary(_ store: WorkbenchStore) -> Bool {
    enabledAreas.contains("library")
  }

  private func formatKnowledgeCitation(_ doc: KnowledgeDocument) -> String {
    let title = doc.title.trimmedForPublishing
    if let url = doc.sourceURL,
      ["http", "https"].contains(url.scheme?.lowercased()),
      url.host != nil, url.user == nil, url.password == nil
    {
      let label = title.replacingOccurrences(of: "\\", with: "\\\\")
        .replacingOccurrences(of: "[", with: "\\[")
        .replacingOccurrences(of: "]", with: "\\]")
      return "[\(label)](\(url.absoluteString))"
    }
    if let excerpt = doc.summary.trimmedForPublishing.nilIfEmpty {
      return "> \(String(excerpt.prefix(120))) —— 《\(title)》"
    }
    return "《\(title)》"
  }

  private func completionKindName(_ kind: MarkdownCompletionKind) -> String {
    switch kind {
    case .slashCommand: return "slashCommand"
    case .internalLink: return "internalLink"
    case .codeLanguage: return "codeLanguage"
    case .knowledgeReference: return "knowledgeReference"
    case .assetPath: return "assetPath"
    }
  }

  private func triggerKindName(_ trigger: String) -> String {
    switch trigger {
    case "[[": return "internalLink"
    case "@": return "knowledgeReference"
    case "```": return "codeLanguage"
    default: return "slashCommand"
    }
  }
}
