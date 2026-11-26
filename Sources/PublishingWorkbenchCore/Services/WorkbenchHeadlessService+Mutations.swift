import Foundation

extension WorkbenchHeadlessService {
  func mutate(
    _ command: String, arguments: WorkbenchHeadlessArguments, snapshot: WorkbenchSnapshot,
    persistence: WorkbenchPersistence, revision: String
  ) throws -> WorkbenchHeadlessJSON {
    let fields: Set<String> = ["title", "bodyMarkdown", "summary", "slug", "tags", "categories"]
    let control: Set<String> =
      command == "drafts.create"
      ? ["draftID", "profileID", "general", "expectedWorkspaceRevision"]
      : ["draftID", "expectedRevision", "expectedWorkspaceRevision"]
    try arguments.allowing(fields.union(control))
    guard try arguments.string("expectedWorkspaceRevision", required: true) == revision else {
      throw WorkbenchHeadlessFailure(
        code: "revision_conflict", message: "Workspace changed. Query it again before writing.")
    }
    // A surviving journal contains work that is absent from the primary store.
    // Never resolve, remove or implicitly supersede it through the headless API.
    guard try DraftRecoveryJournal(fileURL: persistence.draftRecoveryJournalURL).load().isEmpty
    else {
      throw WorkbenchHeadlessFailure(
        code: "recovery_required", message: "Recover pending editor changes in the app first.")
    }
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
      try applyFields(arguments, to: &created)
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
      try applyFields(arguments, to: &replacement)
      if replacement != previous {
        if let profile = snapshot.profiles.first(where: { $0.id == previous.siteProfileID }),
          previous.slug != replacement.slug, !previous.isGeneralDraft
        {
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
      // A commit may throw after durable storage changed (for example while
      // reading its new revision). Verify the exact candidate before reporting
      // success; otherwise explicitly say the outcome is unknown, never retry.
      do {
        let readback = WorkbenchPersistence(fileURL: persistence.fileURL)
        let loaded = try readback.loadWithRecovery()
        // Decode with the storage codec before comparing: dates lose fractional
        // seconds, and UUID-keyed dictionary ordering is not semantically relevant.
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
    var result: [String: WorkbenchHeadlessJSON] = [
      "article": articleResult,
      "workspaceRevision": savedRevision.map(WorkbenchHeadlessJSON.string) ?? .null,
      "savedLocally": .bool(true), "repositoryFilesWritten": .bool(false),
      "published": .bool(false),
    ]
    if savedRevision == nil {
      warning = "Saved successfully. Re-query the workspace for a revision before further edits."
    }
    if let warning { result["warning"] = .string(warning) }
    return .object(result)
  }

  private func applyFields(_ arguments: WorkbenchHeadlessArguments, to draft: inout ArticleDraft)
    throws
  {
    for (key, limit) in [
      ("title", 4_096), ("slug", 1_024), ("summary", 65_536), ("bodyMarkdown", 1_048_576),
    ] {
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
    for key in ["tags", "categories"] {
      guard let value = arguments.values[key] else { continue }
      guard case .array(let items) = value, items.count <= 100 else {
        throw WorkbenchHeadlessFailure.invalid("\(key) must contain at most 100 strings.")
      }
      let strings = try items.map { item -> String in
        guard case .string(let text) = item, text.utf8.count <= 1_024 else {
          throw WorkbenchHeadlessFailure.invalid("Invalid \(key) entry.")
        }
        return text
      }
      if key == "tags" { draft.tags = strings } else { draft.categories = strings }
    }
  }
}
