import Foundation
import PublishingKnowledgeCore

public struct WorkbenchHeadlessStagedInboxItem: Codable, Equatable, Sendable {
  public var itemID: UUID
  public var kind: String
  public var title: String
  public var bodyMarkdown: String
  public var url: String?
  public var profileID: UUID?
  public var tags: [String]
  public var isPrivate: Bool
  public var stagedAt: Date

  public init(
    itemID: UUID,
    kind: String,
    title: String,
    bodyMarkdown: String,
    url: String?,
    profileID: UUID?,
    tags: [String],
    isPrivate: Bool,
    stagedAt: Date
  ) {
    self.itemID = itemID
    self.kind = kind
    self.title = title
    self.bodyMarkdown = bodyMarkdown
    self.url = url
    self.profileID = profileID
    self.tags = tags
    self.isPrivate = isPrivate
    self.stagedAt = stagedAt
  }
}

extension WorkbenchHeadlessService {
  static let maximumStagedInboxItems = 1_000

  func readKnowledge(
    _ command: String,
    arguments: WorkbenchHeadlessArguments,
    layout: WorkbenchDataRootLayout
  ) throws -> WorkbenchHeadlessJSON {
    let library = KnowledgeLibraryService(
      rootURL: layout.knowledgeLibraryURL,
      allowsCloudTransfers: false
    )
    func permitsDocument(_ id: UUID, isNote: Bool) throws -> Bool {
      guard isNote else { return true }
      let entry = try library.noteForExternalRead(
        documentID: id, includeText: false, excludesPrivateNotes: excludesPrivateDrafts,
        includeAttachments: false)
      return entry?.note.isArchived == false
    }
    switch command {
    case "knowledge.search":
      try arguments.allowing(["query", "limit", "onlyRemoteAIAllowed"])
      guard let query = try arguments.string("query", required: true) else {
        throw WorkbenchHeadlessFailure.invalid("Missing argument: query.")
      }
      let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmedQuery.isEmpty, trimmedQuery.utf8.count <= 1_024 else {
        throw WorkbenchHeadlessFailure.invalid("query must be 1 to 1024 UTF-8 bytes.")
      }
      let limit = try arguments.integer("limit", default: 20, range: 1...50)
      let onlyRemoteAIAllowed = try arguments.bool("onlyRemoteAIAllowed")
      let matches = try library.lexicalSearchReadOnly(
        query: trimmedQuery,
        limit: limit,
        onlyRemoteAIAllowed: excludesPrivateDrafts || onlyRemoteAIAllowed
      ).filter { try permitsDocument($0.document.id, isNote: $0.document.kind == .note) }
      return .object([
        "query": .string(trimmedQuery),
        "count": .number(Double(matches.count)),
        "results": .array(
          try matches.map { result in
            .object([
              "documentID": .string(result.document.id.uuidString),
              "chunkID": .string(result.chunk.id.uuidString),
              "kind": .string(result.document.kind.rawValue),
              "title": .string(result.document.title),
              "summary": .string(result.document.summary),
              "tags": try .encoded(result.document.tags),
              "sourceURL": safeExternalSourceURL(result.document.sourceURL),
              "allowsRemoteAIUse": .bool(result.document.allowsRemoteAIUse),
              "score": .number(result.score),
              "excerpt": .string(String(result.chunk.content.prefix(1_200))),
            ])
          }),
      ])

    case "knowledge.get":
      try arguments.allowing(["documentID"])
      guard let documentID = try arguments.uuid("documentID", required: true),
        let document = try library.document(id: documentID),
        !document.isArchived,
        !excludesPrivateDrafts || document.allowsRemoteAIUse
      else {
        throw WorkbenchHeadlessFailure(code: "not_found", message: "Knowledge document not found.")
      }
      guard try permitsDocument(documentID, isNote: document.kind == .note) else {
        throw WorkbenchHeadlessFailure(code: "not_found", message: "Knowledge document not found.")
      }
      let text = try library.normalizedText(documentID: documentID)
      return .object([
        "document": .object([
          "id": .string(document.id.uuidString),
          "kind": .string(document.kind.rawValue),
          "title": .string(document.title),
          "authors": try .encoded(document.authors),
          "summary": .string(document.summary),
          "tags": try .encoded(document.tags),
          "sourceName": .string(document.sourceName),
          "sourceURL": safeExternalSourceURL(document.sourceURL),
          "allowsRemoteAIUse": .bool(document.allowsRemoteAIUse),
          "importedAt": try .encoded(document.importedAt),
          "updatedAt": try .encoded(document.updatedAt),
        ]),
        "normalizedText": .string(text),
      ])

    case "notes.list":
      try arguments.allowing(["search", "includeArchived", "limit", "offset"])
      let search = (try arguments.string("search") ?? "").trimmingCharacters(
        in: .whitespacesAndNewlines)
      let includeArchived = try arguments.bool("includeArchived")
      let limit = try arguments.integer("limit", default: 50, range: 1...100)
      let offset = try arguments.integer("offset", default: 0, range: 0...1_000_000)
      var matches: [(id: UUID, updatedAt: Date)] = []
      for id in try library.noteDocumentIDs(includeArchived: includeArchived) {
        guard
          let entry = try library.noteForExternalRead(
            documentID: id, includeText: !search.isEmpty,
            excludesPrivateNotes: excludesPrivateDrafts,
            includeAttachments: false
          )
        else { continue }
        let note = entry.note
        if search.isEmpty || note.title.localizedCaseInsensitiveContains(search)
          || note.markdown.localizedCaseInsensitiveContains(search)
          || note.tags.contains(where: { $0.localizedCaseInsensitiveContains(search) })
        {
          matches.append((note.id, note.updatedAt))
        }
      }
      matches.sort {
        $0.updatedAt == $1.updatedAt
          ? $0.id.uuidString < $1.id.uuidString : $0.updatedAt > $1.updatedAt
      }
      return .object([
        "total": .number(Double(matches.count)),
        "notes": .array(
          try matches.dropFirst(offset).prefix(limit).compactMap { match in
            guard
              let entry = try library.noteForExternalRead(
                documentID: match.id, includeText: false,
                excludesPrivateNotes: excludesPrivateDrafts
              )
            else { return nil }
            return try noteJSON(entry.note, attachments: entry.attachments, includeBody: false)
          }),
      ])

    case "notes.get":
      try arguments.allowing(["noteID"])
      guard let noteID = try arguments.uuid("noteID", required: true),
        let entry = try library.noteForExternalRead(
          documentID: noteID, includeText: true, excludesPrivateNotes: excludesPrivateDrafts
        )
      else {
        throw WorkbenchHeadlessFailure(code: "not_found", message: "Note not found.")
      }
      return .object([
        "note": try noteJSON(entry.note, attachments: entry.attachments, includeBody: true)
      ])

    default:
      throw WorkbenchHeadlessFailure(code: "unknown_command", message: "Command is not supported.")
    }
  }

  func readExtendedWorkspace(
    _ command: String,
    arguments: WorkbenchHeadlessArguments,
    snapshot: WorkbenchSnapshot,
    revision: String
  ) throws -> WorkbenchHeadlessJSON {
    var result: [String: WorkbenchHeadlessJSON] = ["workspaceRevision": .string(revision)]
    switch command {
    case "site.health":
      try arguments.allowing(["profileID"])
      let profile = try findProfile(arguments, in: snapshot)
      let availableDrafts = visibleDrafts(in: snapshot)
      let siteDrafts = availableDrafts.filter {
        !$0.isGeneralDraft && $0.belongs(toSiteProfileID: profile.id)
      }
      let maintenance = SiteMaintenanceService().report(
        drafts: siteDrafts,
        profile: profile,
        releaseRecords: snapshot.releaseRecords
      )
      let backlinks = ArticleBacklinksGraphService().report(
        drafts: availableDrafts,
        profile: profile
      )
      let brokenCount = backlinks.summariesByDraftID.values.reduce(0) {
        $0 + $1.brokenOutgoingLinks.count
      }
      result["profileID"] = .string(profile.id.uuidString)
      result["healthSummary"] = .object([
        "level": .string(maintenance.healthSummary.level.rawValue),
        "score": .number(Double(maintenance.healthSummary.score)),
        "title": .string(maintenance.healthSummary.title),
        "message": .string(maintenance.healthSummary.message),
        "nextAction": .string(maintenance.healthSummary.nextAction),
        "drivers": .array(maintenance.healthSummary.drivers.map(WorkbenchHeadlessJSON.string)),
      ])
      let counts: [String: Int] = [
        "drafts": maintenance.draftCount,
        "publicDrafts": maintenance.publicDraftCount,
        "privateDrafts": maintenance.privateDraftCount,
        "ready": maintenance.readyCount,
        "published": maintenance.publishedCount,
        "staleArticles": maintenance.staleArticles.count,
        "orphanArticles": backlinks.orphanArticles.count,
        "brokenInternalLinks": brokenCount,
        "actionItems": maintenance.actionItems.count,
      ]
      result["counts"] = .object(counts.mapValues { .number(Double($0)) })
      result["topActionItems"] = .array(
        maintenance.actionItems.prefix(25).map { item in
          .object([
            "title": .string(item.title),
            "summary": .string(item.summary),
            "detail": .string(item.detail),
            "priority": .string(item.priority.displayName),
            "draftID": item.draftID.map { .string($0.uuidString) } ?? .null,
          ])
        })
      return .object(result)

    case "site.links":
      try arguments.allowing(["profileID", "draftID"])
      let profile = try findProfile(arguments, in: snapshot)
      let report = ArticleBacklinksGraphService().report(
        drafts: visibleDrafts(in: snapshot), profile: profile)
      result["profileID"] = .string(profile.id.uuidString)
      if let draftID = try arguments.uuid("draftID") {
        guard let summary = report.summary(for: draftID) else {
          throw WorkbenchHeadlessFailure(
            code: "not_found", message: "Draft not found in site profile.")
        }
        result["draftID"] = .string(draftID.uuidString)
        result["isOrphan"] = .bool(summary.isOrphan)
        result["isIsolated"] = .bool(summary.isIsolated)
        result["incomingLinks"] = .array(summary.incomingLinks.map(backlinkEdgeJSON))
        result["outgoingLinks"] = .array(summary.outgoingLinks.map(backlinkEdgeJSON))
        result["brokenOutgoingLinks"] = .array(summary.brokenOutgoingLinks.map(backlinkEdgeJSON))
      } else {
        let brokenLinks = report.summariesByDraftID.values
          .flatMap(\.brokenOutgoingLinks)
          .sorted { $0.id < $1.id }
        result["totalArticleCount"] = .number(Double(report.totalArticleCount))
        result["totalInternalLinkCount"] = .number(Double(report.totalInternalLinkCount))
        result["orphanArticles"] = .array(
          report.orphanArticles.map { orphan in
            .object([
              "draftID": .string(orphan.draftID.uuidString),
              "title": .string(orphan.title),
              "outgoingLinkCount": .number(Double(orphan.outgoingLinkCount)),
              "isCompletelyIsolated": .bool(orphan.isCompletelyIsolated),
              "isPrivate": .bool(orphan.isPrivate),
            ])
          })
        result["brokenLinks"] = .array(brokenLinks.map(backlinkEdgeJSON))
      }
      return .object(result)

    case "attachments.list":
      try arguments.allowing(["profileID", "draftID", "limit", "offset"])
      let profileID = try arguments.uuid("profileID")
      let draftID = try arguments.uuid("draftID")
      let limit = try arguments.integer("limit", default: 50, range: 1...100)
      let offset = try arguments.integer("offset", default: 0, range: 0...1_000_000)
      let drafts = visibleDrafts(in: snapshot).filter { draft in
        (profileID == nil || (!draft.isGeneralDraft && draft.siteProfileID == profileID))
          && (draftID == nil || draft.id == draftID)
      }.sorted { $0.id.uuidString < $1.id.uuidString }
      var entries: [WorkbenchHeadlessJSON] = []
      for draft in drafts {
        for attachment in draft.attachments {
          entries.append(
            .object([
              "id": .string(attachment.id.uuidString),
              "draftID": .string(draft.id.uuidString),
              "draftTitle": .string(draft.title),
              "profileID": .string(draft.siteProfileID.uuidString),
              "originalFilename": .string(attachment.originalFilename),
              "relativePublishPath": .string(attachment.relativePublishPath),
              "repositoryPath": .string(attachment.repositoryPath),
              "altText": .string(attachment.altText),
              "caption": .string(attachment.caption),
              "byteSize": .number(Double(attachment.byteSize)),
              "remoteURL": attachment.remoteURL.map(WorkbenchHeadlessJSON.string) ?? .null,
            ]))
        }
      }
      result["total"] = .number(Double(entries.count))
      result["attachments"] = .array(Array(entries.dropFirst(offset).prefix(limit)))
      return .object(result)

    default:
      throw WorkbenchHeadlessFailure(code: "unknown_command", message: "Command is not supported.")
    }
  }

  /// Non-blocking inbox staging for external agents: writes a bounded atomic JSON
  /// file under `<dataRoot>/HeadlessInbox/` without requiring the exclusive
  /// workspace write lock, so it succeeds even while the GUI app is open.
  func stageInboxItem(
    arguments: WorkbenchHeadlessArguments,
    layout: WorkbenchDataRootLayout
  ) throws -> WorkbenchHeadlessJSON {
    try arguments.allowing([
      "itemID", "kind", "title", "bodyMarkdown", "url", "profileID", "tags", "isPrivate",
    ])
    guard let kind = try arguments.string("kind", required: true),
      ["draft", "note", "webURL"].contains(kind)
    else {
      throw WorkbenchHeadlessFailure.invalid("kind must be one of: draft, note, webURL.")
    }
    let itemID = try arguments.uuid("itemID") ?? UUID()
    let title = (try arguments.string("title") ?? "").trimmingCharacters(
      in: .whitespacesAndNewlines)
    let bodyMarkdown = try arguments.string("bodyMarkdown") ?? ""
    let rawURL = try arguments.string("url")?.trimmingCharacters(in: .whitespacesAndNewlines)
    let profileID = try arguments.uuid("profileID")
    let isPrivate = try arguments.bool("isPrivate")
    let tags = try parseStringArray(arguments, key: "tags", maxItems: 50, maxBytes: 256)

    guard title.utf8.count <= 4_096 else {
      throw WorkbenchHeadlessFailure.invalid("title exceeds 4 KiB.")
    }
    guard bodyMarkdown.utf8.count <= 1_048_576 else {
      throw WorkbenchHeadlessFailure.invalid("bodyMarkdown exceeds 1 MiB.")
    }

    var validatedURLString: String?
    if kind == "webURL" {
      guard let rawURL,
        rawURL.utf8.count <= 16_384,
        let components = URLComponents(string: rawURL),
        let scheme = components.scheme?.lowercased(),
        scheme == "https" || scheme == "http",
        let host = components.host, !host.isEmpty,
        components.user == nil, components.password == nil,
        let normalized = components.url
      else {
        throw WorkbenchHeadlessFailure.invalid(
          "webURL requires a valid HTTP(S) url without credentials.")
      }
      validatedURLString = normalized.absoluteString
    } else {
      guard !title.isEmpty || !bodyMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      else {
        throw WorkbenchHeadlessFailure.invalid("Provide a nonempty title or bodyMarkdown.")
      }
      if let rawURL, !rawURL.isEmpty {
        guard rawURL.utf8.count <= 16_384,
          let components = URLComponents(string: rawURL),
          let scheme = components.scheme?.lowercased(),
          scheme == "https" || scheme == "http",
          let host = components.host, !host.isEmpty,
          components.user == nil, components.password == nil,
          let normalized = components.url
        else {
          throw WorkbenchHeadlessFailure.invalid(
            "url must be a valid HTTP(S) URL without credentials.")
        }
        validatedURLString = normalized.absoluteString
      }
    }

    let fileManager = FileManager.default
    let inboxDir = layout.headlessInboxURL
    try fileManager.createDirectory(at: inboxDir, withIntermediateDirectories: true)
    let existingEntries = try fileManager.contentsOfDirectory(
      at: inboxDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
    let fileURL = inboxDir.appendingPathComponent("\(itemID.uuidString).json", isDirectory: false)
    guard !fileManager.fileExists(atPath: fileURL.path) else {
      throw WorkbenchHeadlessFailure(
        code: "already_exists",
        message: "Staged inbox itemID already exists.")
    }
    guard existingEntries.count < Self.maximumStagedInboxItems else {
      throw WorkbenchHeadlessFailure(
        code: "inbox_full",
        message: "Headless inbox reached its maximum pending item limit.")
    }

    let staged = WorkbenchHeadlessStagedInboxItem(
      itemID: itemID,
      kind: kind,
      title: title,
      bodyMarkdown: bodyMarkdown,
      url: validatedURLString,
      profileID: profileID,
      tags: tags,
      isPrivate: isPrivate,
      stagedAt: Date()
    )
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    var payload = try encoder.encode(staged)
    payload.append(0x0A)
    try payload.write(to: fileURL, options: [.atomic])

    return .object([
      "staged": .bool(true),
      "itemID": .string(itemID.uuidString),
      "kind": .string(kind),
      "path": .string("HeadlessInbox/\(itemID.uuidString).json"),
      "stagedAt": try .encoded(staged.stagedAt),
      "requiresAppImport": .bool(true),
      "savedToWorkbench": .bool(false),
    ])
  }

  func findProfile(
    _ arguments: WorkbenchHeadlessArguments,
    in snapshot: WorkbenchSnapshot
  ) throws -> SiteProfile {
    guard let profileID = try arguments.uuid("profileID", required: true),
      let profile = snapshot.profiles.first(where: { $0.id == profileID })
    else {
      throw WorkbenchHeadlessFailure(code: "not_found", message: "Site profile not found.")
    }
    return profile
  }

  private func noteJSON(
    _ note: KnowledgeNote,
    attachments: [KnowledgeStoredNoteAttachment],
    includeBody: Bool
  ) throws -> WorkbenchHeadlessJSON {
    var payload: [String: WorkbenchHeadlessJSON] = [
      "id": .string(note.id.uuidString),
      "title": .string(note.title),
      "tags": try .encoded(note.tags),
      "isArchived": .bool(note.isArchived),
      "sourceURL": safeExternalSourceURL(note.sourceURL),
      "createdAt": try .encoded(note.createdAt),
      "updatedAt": try .encoded(note.updatedAt),
      "attachmentCount": .number(Double(attachments.count)),
    ]
    if includeBody {
      payload["markdown"] = .string(note.markdown)
      payload["attachments"] = .array(
        attachments.map { attachment in
          .object([
            "id": .string(attachment.id.uuidString),
            "fileName": .string(attachment.fileName),
            "mimeType": attachment.mimeType.map(WorkbenchHeadlessJSON.string) ?? .null,
            "byteCount": .number(Double(attachment.byteCount)),
          ])
        })
    }
    return .object(payload)
  }

  private func safeExternalSourceURL(_ url: URL?) -> WorkbenchHeadlessJSON {
    guard let url, !url.isFileURL else { return .null }
    return .string(url.absoluteString)
  }

  private func backlinkEdgeJSON(_ edge: ArticleBacklinkEdge) -> WorkbenchHeadlessJSON {
    .object([
      "sourceDraftID": .string(edge.sourceDraftID.uuidString),
      "sourceTitle": .string(edge.sourceTitle),
      "targetDraftID": edge.targetDraftID.map { .string($0.uuidString) } ?? .null,
      "targetTitle": edge.targetTitle.map(WorkbenchHeadlessJSON.string) ?? .null,
      "anchorText": .string(edge.anchorText),
      "target": .string(edge.target),
      "resolution": .string(edge.resolution.rawValue),
    ])
  }

  private func parseStringArray(
    _ arguments: WorkbenchHeadlessArguments,
    key: String,
    maxItems: Int,
    maxBytes: Int
  ) throws -> [String] {
    guard let value = arguments.values[key] else { return [] }
    guard case .array(let items) = value, items.count <= maxItems else {
      throw WorkbenchHeadlessFailure.invalid("\(key) must contain at most \(maxItems) strings.")
    }
    return try items.map { item in
      guard case .string(let text) = item, text.utf8.count <= maxBytes else {
        throw WorkbenchHeadlessFailure.invalid("Invalid \(key) entry.")
      }
      return text
    }
  }
}
