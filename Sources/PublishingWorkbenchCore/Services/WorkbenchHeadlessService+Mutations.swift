import Foundation

extension WorkbenchHeadlessService {
  static let editableDraftFields: Set<String> = [
    "title", "bodyMarkdown", "summary", "slug", "tags", "categories",
    "date", "authors", "isDraft", "targetWordCount", "aliases", "coverAttachmentID",
  ]

  static let editableBatchMetadataFields: Set<String> =
    editableDraftFields.subtracting(["bodyMarkdown"])

  func requireCleanRecoveryJournal(persistence: WorkbenchPersistence) throws {
    // A surviving journal contains work that is absent from the primary store.
    // Never resolve, remove or implicitly supersede it through the headless API.
    guard try DraftRecoveryJournal(fileURL: persistence.draftRecoveryJournalURL).load().isEmpty
    else {
      throw WorkbenchHeadlessFailure(
        code: "recovery_required", message: "Recover pending editor changes in the app first.")
    }
  }

  func requireWorkspaceRevision(
    _ arguments: WorkbenchHeadlessArguments,
    expected revision: String
  ) throws {
    guard try arguments.string("expectedWorkspaceRevision", required: true) == revision else {
      throw WorkbenchHeadlessFailure(
        code: "revision_conflict", message: "Workspace changed. Query it again before writing.")
    }
  }

  func mutate(
    _ command: String, arguments: WorkbenchHeadlessArguments, snapshot: WorkbenchSnapshot,
    persistence: WorkbenchPersistence, revision: String
  ) throws -> WorkbenchHeadlessJSON {
    let fields = Self.editableDraftFields
    let control: Set<String> =
      command == "drafts.create"
      ? ["draftID", "profileID", "general", "expectedWorkspaceRevision"]
      : ["draftID", "expectedRevision", "expectedWorkspaceRevision"]
    try arguments.allowing(fields.union(control))
    try requireWorkspaceRevision(arguments, expected: revision)
    var updatedSnapshot = snapshot
    let draft: ArticleDraft
    if command == "drafts.create" {
      guard let id = try arguments.uuid("draftID", required: true),
        let profileID = try arguments.uuid("profileID", required: true),
        let profile = snapshot.profiles.first(where: { $0.id == profileID })
      else { throw WorkbenchHeadlessFailure(code: "not_found", message: "Site profile not found.") }
      guard !snapshot.drafts.contains(where: { $0.id == id }),
        !snapshot.recycledDrafts.contains(where: { $0.id == id })
      else {
        throw WorkbenchHeadlessFailure(
          code: "already_exists",
          message: "Draft ID already exists. Read it instead of retrying creation.")
      }
      let general = try arguments.bool("general")
      guard general || profile.purpose != .generalDraftBackup else {
        throw WorkbenchHeadlessFailure.invalid(
          "This profile accepts general drafts only. Set general to true.")
      }
      var created =
        general
        ? ArticleDraft.emptyGeneralDraft(editingProfile: profile)
        : ArticleDraft.empty(profile: profile)
      created.id = id
      try applyFields(arguments, to: &created, allowBody: true)
      guard !created.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        throw WorkbenchHeadlessFailure.invalid("A nonempty title is required.")
      }
      draft = created
      updatedSnapshot.drafts.insert(created, at: 0)
    } else {
      let previous = try findDraft(arguments, in: snapshot)
      guard try arguments.string("expectedRevision", required: true) == draftRevision(previous)
      else {
        throw WorkbenchHeadlessFailure(
          code: "revision_conflict", message: "Draft changed. Read it again before writing.")
      }
      guard !Set(arguments.values.keys).intersection(fields).isEmpty else {
        throw WorkbenchHeadlessFailure.invalid("No editable fields supplied.")
      }
      var replacement = previous
      try applyFields(arguments, to: &replacement, allowBody: true)
      if replacement != previous {
        recordSlugRedirectIfNeeded(from: previous, to: &replacement, in: snapshot)
        if replacement.softwareGuideID != nil { replacement.softwareGuideTemplateVersion = 0 }
        replacement.markUpdated(replacing: previous)
        updatedSnapshot.draftVersions = DraftLifecycleService().recordingVersion(
          of: previous, reason: .manual, in: snapshot.draftVersions)
        updatedSnapshot.drafts = snapshot.drafts.map { $0.id == previous.id ? replacement : $0 }
      }
      draft = replacement
    }
    let articleResult = try draftJSON(draft, includeBody: false)
    guard try JSONEncoder().encode(articleResult).count < Self.maximumResponseBytes / 2 else {
      throw WorkbenchHeadlessFailure(
        code: "response_too_large",
        message: "Draft metadata exceeds the response limit; nothing was written.")
    }
    let committed = try commitUpdatedSnapshot(updatedSnapshot, persistence: persistence)
    var result: [String: WorkbenchHeadlessJSON] = [
      "article": articleResult,
      "workspaceRevision": committed.savedRevision.map(WorkbenchHeadlessJSON.string) ?? .null,
      "savedLocally": .bool(true), "repositoryFilesWritten": .bool(false),
      "published": .bool(false),
    ]
    if let warning = committed.warning { result["warning"] = .string(warning) }
    return .object(result)
  }

  func recordSlugRedirectIfNeeded(
    from previous: ArticleDraft,
    to replacement: inout ArticleDraft,
    in snapshot: WorkbenchSnapshot
  ) {
    guard
      let profile = snapshot.profiles.first(where: { $0.id == previous.siteProfileID }),
      previous.slug != replacement.slug,
      !previous.isGeneralDraft
    else { return }
    let resolver = SiteArticleURLResolver()
    let oldRoute = resolver.relativeWebPath(
      from: profile.markdownPath(for: previous), profile: profile,
      permalink: previous.permalink)
    let newRoute = resolver.relativeWebPath(
      from: profile.markdownPath(for: replacement), profile: profile,
      permalink: replacement.permalink)
    if oldRoute != newRoute {
      replacement.recordPendingSlugRedirectPath(oldRoute)
      replacement.pendingSlugRedirectPaths.removeAll { $0 == newRoute }
    }
  }

  func commitUpdatedSnapshot(
    _ updatedSnapshot: WorkbenchSnapshot,
    persistence: WorkbenchPersistence
  ) throws -> (savedRevision: String?, warning: String?) {
    let prepared = try persistence.prepareSave(updatedSnapshot)
    var warning: String?
    var savedRevision: String?
    do {
      let saveResult = try commitOperation(persistence, prepared)
      savedRevision = persistence.baseline.version(for: persistence.fileURL.path)
      if case .savedWithoutBackup = saveResult {
        warning =
          "Saved successfully, but the recovery backup could not be refreshed. Do not repeat creation."
      }
    } catch {
      do {
        let readback = WorkbenchPersistence(fileURL: persistence.fileURL)
        let loaded = try readback.loadWithRecovery()
        let expected = try JSONDecoder.workbench.decode(
          WorkbenchSnapshot.self, from: JSONEncoder.workbench.encode(updatedSnapshot))
        guard loaded.recoveryMessage == nil, loaded.snapshot == expected else {
          throw WorkbenchHeadlessFailure(
            code: "commit_indeterminate",
            message: "Write outcome is unknown. Read the draft ID before any retry.")
        }
        savedRevision = readback.baseline.version(for: readback.fileURL.path)
        warning =
          "Saved content was verified after a storage error. Read the draft before further edits; do not repeat creation."
      } catch {
        throw WorkbenchHeadlessFailure(
          code: "commit_indeterminate",
          message: "Write outcome is unknown. Read the draft ID before any retry.")
      }
    }
    if savedRevision == nil {
      warning = "Saved successfully. Re-query the workspace for a revision before further edits."
    }
    return (savedRevision, warning)
  }

  func applyFields(
    _ arguments: WorkbenchHeadlessArguments,
    to draft: inout ArticleDraft,
    allowBody: Bool
  ) throws {
    let stringLimits: [(String, Int)] =
      allowBody
      ? [("title", 4_096), ("slug", 1_024), ("summary", 65_536), ("bodyMarkdown", 1_048_576)]
      : [("title", 4_096), ("slug", 1_024), ("summary", 65_536)]
    for (key, limit) in stringLimits {
      guard let value = try arguments.string(key) else { continue }
      guard value.utf8.count <= limit else {
        throw WorkbenchHeadlessFailure.invalid("\(key) exceeds its size limit.")
      }
      switch key {
      case "title": draft.title = value
      case "slug": draft.slug = value
      case "summary": draft.summary = value
      default: draft.bodyMarkdown = value
      }
    }
    for (key, maxItems, maxBytes) in [
      ("tags", 100, 1_024), ("categories", 100, 1_024), ("authors", 20, 256),
    ] {
      guard let value = arguments.values[key] else { continue }
      guard case .array(let items) = value, items.count <= maxItems else {
        throw WorkbenchHeadlessFailure.invalid("\(key) must contain at most \(maxItems) strings.")
      }
      let strings = try items.map { item -> String in
        guard case .string(let text) = item, text.utf8.count <= maxBytes else {
          throw WorkbenchHeadlessFailure.invalid("Invalid \(key) entry.")
        }
        return text
      }
      switch key {
      case "tags": draft.tags = strings
      case "categories": draft.categories = strings
      default: draft.authors = strings
      }
    }
    if let rawDate = try arguments.string("date") {
      guard let parsed = Self.parseISO8601Date(rawDate) else {
        throw WorkbenchHeadlessFailure.invalid("date must be a valid ISO-8601 timestamp.")
      }
      draft.date = parsed
      draft.articleDateIsTrusted = true
    }
    if arguments.values["isDraft"] != nil {
      draft.draft = try arguments.bool("isDraft")
    }
    if arguments.values["targetWordCount"] != nil {
      let count = try arguments.integer("targetWordCount", default: 0, range: 0...1_000_000)
      draft.targetWordCount = count == 0 ? nil : count
    }
    if let rawAliases = arguments.values["aliases"] {
      guard case .array(let items) = rawAliases, items.count <= 50 else {
        throw WorkbenchHeadlessFailure.invalid("aliases must contain at most 50 strings.")
      }
      draft.aliases = try items.map { item -> String in
        guard case .string(let raw) = item,
          let normalized = Self.validatedAliasPath(raw)
        else {
          throw WorkbenchHeadlessFailure.invalid("Invalid aliases entry.")
        }
        return normalized
      }
    }
    if let rawCover = try arguments.string("coverAttachmentID") {
      let trimmed = rawCover.trimmingCharacters(in: .whitespacesAndNewlines)
      if trimmed.isEmpty {
        draft.coverAttachmentID = nil
      } else {
        guard let coverID = UUID(uuidString: trimmed),
          draft.attachments.contains(where: { $0.id == coverID })
        else {
          throw WorkbenchHeadlessFailure.invalid(
            "coverAttachmentID must reference an attachment on this draft.")
        }
        draft.coverAttachmentID = coverID
      }
    }
  }

  private static func parseISO8601Date(_ raw: String) -> Date? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.utf8.count <= 64 else { return nil }
    let fractional = ISO8601DateFormatter()
    fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let parsed = fractional.date(from: trimmed) { return parsed }
    let standard = ISO8601DateFormatter()
    standard.formatOptions = [.withInternetDateTime]
    return standard.date(from: trimmed)
  }

  private static func validatedAliasPath(_ raw: String) -> String? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty,
      trimmed.utf8.count <= 512,
      !trimmed.contains("://"),
      !trimmed.hasPrefix("//"),
      !trimmed.contains("\\"),
      !trimmed.contains("?"),
      !trimmed.contains("#")
    else { return nil }
    let parts = trimmed.split(separator: "/").map(String.init)
    guard !parts.isEmpty, !parts.contains(".."), !parts.contains(".") else { return nil }
    return "/" + parts.joined(separator: "/") + "/"
  }
}
