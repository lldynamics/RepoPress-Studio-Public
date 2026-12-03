import Foundation

extension WorkbenchHeadlessService {
  func readTranslationStatus(
    arguments: WorkbenchHeadlessArguments,
    snapshot: WorkbenchSnapshot,
    revision: String
  ) throws -> WorkbenchHeadlessJSON {
    try arguments.allowing(["draftID", "profileID"])
    let draftID = try arguments.uuid("draftID")
    let profileID = try arguments.uuid("profileID")
    guard draftID != nil || profileID != nil else {
      throw WorkbenchHeadlessFailure.invalid("Provide draftID or profileID.")
    }

    let visible = visibleDrafts(in: snapshot)
    let visibleByID = Dictionary(uniqueKeysWithValues: visible.map { ($0.id, $0) })
    let profilesByID = Dictionary(uniqueKeysWithValues: snapshot.profiles.map { ($0.id, $0) })

    func pairJSON(for translated: ArticleDraft) throws -> WorkbenchHeadlessJSON {
      guard let link = translated.translationLink else { return .null }
      let source = visibleByID[link.sourceDraftID]
      let profile = profilesByID[translated.siteProfileID]
      let freshness = translated.translationFreshness(source: source, profile: profile)
      return .object([
        "translatedDraftID": .string(translated.id.uuidString),
        "translatedTitle": .string(translated.title),
        "targetLanguageCode": .string(link.targetLanguageCode),
        "sourceDraftID": .string(link.sourceDraftID.uuidString),
        "sourceTitle": source.map { .string($0.title) } ?? .null,
        "freshness": .string(freshness?.rawValue ?? "none"),
        "destinationMarkdownPath": profile.map { .string($0.markdownPath(for: translated)) }
          ?? .null,
        "translatedRevision": .string(try draftRevision(translated)),
      ])
    }

    if let draftID {
      guard let target = visibleByID[draftID] else {
        throw WorkbenchHeadlessFailure(code: "not_found", message: "Draft not found.")
      }
      if let profileID, target.siteProfileID != profileID {
        throw WorkbenchHeadlessFailure(
          code: "not_found", message: "Draft does not belong to the requested profile.")
      }
      let rootSourceID = target.translationLink?.sourceDraftID ?? target.id
      let rootSource = visibleByID[rootSourceID]
      let translations =
        visible
        .filter { $0.translationLink?.sourceDraftID == rootSourceID }
        .sorted { $0.id.uuidString < $1.id.uuidString }
      return .object([
        "workspaceRevision": .string(revision),
        "sourceDraftID": .string(rootSourceID.uuidString),
        "sourceAvailable": .bool(rootSource != nil),
        "sourceRevision": try rootSource.map { .string(try draftRevision($0)) } ?? .null,
        "translations": .array(try translations.map(pairJSON)),
      ])
    }

    let resolvedProfile = try findProfile(arguments, in: snapshot)
    let translations =
      visible
      .filter {
        !$0.isGeneralDraft
          && $0.siteProfileID == resolvedProfile.id
          && $0.translationLink != nil
      }
      .sorted { $0.id.uuidString < $1.id.uuidString }
    return .object([
      "workspaceRevision": .string(revision),
      "profileID": .string(resolvedProfile.id.uuidString),
      "total": .number(Double(translations.count)),
      "translations": .array(try translations.map(pairJSON)),
    ])
  }

  func mutateTranslations(
    _ command: String,
    arguments: WorkbenchHeadlessArguments,
    snapshot: WorkbenchSnapshot,
    persistence: WorkbenchPersistence,
    revision: String
  ) throws -> WorkbenchHeadlessJSON {
    if command == "translations.create" {
      return try createTranslation(
        arguments: arguments, snapshot: snapshot, persistence: persistence, revision: revision)
    }
    return try markTranslationSynced(
      arguments: arguments, snapshot: snapshot, persistence: persistence, revision: revision)
  }

  private func createTranslation(
    arguments: WorkbenchHeadlessArguments,
    snapshot: WorkbenchSnapshot,
    persistence: WorkbenchPersistence,
    revision: String
  ) throws -> WorkbenchHeadlessJSON {
    try arguments.allowing([
      "sourceDraftID", "destinationDraftID", "expectedWorkspaceRevision",
      "expectedSourceRevision", "targetLanguageCode", "translatedTitle",
      "translatedSummary", "translatedBodyMarkdown", "translatedSlug", "copiesSourceText",
    ])
    try requireWorkspaceRevision(arguments, expected: revision)
    guard let sourceID = try arguments.uuid("sourceDraftID", required: true),
      let destinationID = try arguments.uuid("destinationDraftID", required: true),
      let expectedSourceRev = try arguments.string("expectedSourceRevision", required: true),
      let language = try arguments.string("targetLanguageCode", required: true)
    else {
      throw WorkbenchHeadlessFailure.invalid("Missing required translation creation arguments.")
    }
    guard let source = visibleDrafts(in: snapshot).first(where: { $0.id == sourceID }) else {
      throw WorkbenchHeadlessFailure(code: "not_found", message: "Source draft not found.")
    }
    guard try draftRevision(source) == expectedSourceRev else {
      throw WorkbenchHeadlessFailure(
        code: "revision_conflict", message: "Source draft changed. Read it again before writing.")
    }
    guard !snapshot.drafts.contains(where: { $0.id == destinationID }),
      !snapshot.recycledDrafts.contains(where: { $0.id == destinationID })
    else {
      throw WorkbenchHeadlessFailure(
        code: "already_exists",
        message: "Destination draft ID already exists. Read it instead of retrying creation.")
    }
    guard let profile = snapshot.profiles.first(where: { $0.id == source.siteProfileID }) else {
      throw WorkbenchHeadlessFailure(code: "not_found", message: "Site profile not found.")
    }
    let copiesSourceText = try arguments.bool("copiesSourceText")
    let rawTitle = try arguments.string("translatedTitle")
    let resolvedTitle =
      rawTitle
      ?? (copiesSourceText && !source.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        ? "[\(language)] \(source.title)" : "")
    let resolvedSummary =
      try arguments.string("translatedSummary") ?? (copiesSourceText ? source.summary : "")
    let resolvedBody = try arguments.string("translatedBodyMarkdown") ?? ""
    let requestedSlug = try arguments.string("translatedSlug")
    guard resolvedTitle.utf8.count <= 4_096,
      resolvedSummary.utf8.count <= 65_536,
      resolvedBody.utf8.count <= 1_048_576,
      (requestedSlug?.utf8.count ?? 0) <= 1_024
    else {
      throw WorkbenchHeadlessFailure.invalid("Translated field exceeds its size limit.")
    }

    let creation: AITranslationDraftCreation
    let destinationPath: String
    do {
      let plan = try AITranslationDraftPlanningService.plan(
        source: source,
        profile: profile,
        targetLanguageCode: language,
        translatedTitle: resolvedTitle,
        translatedSummary: resolvedSummary,
        translatedBodyMarkdown: resolvedBody,
        translatedSlug: requestedSlug,
        destinationDraftID: destinationID,
        copiesSourceText: copiesSourceText
      )
      let existing =
        snapshot.drafts + snapshot.draftVersions.map(\.draft) + snapshot.recycledDrafts.map(\.draft)
      creation = try AITranslationDraftPlanningService.materializeCreation(
        plan, currentSource: source, profile: profile, existingDrafts: existing)
      destinationPath = profile.markdownPath(for: creation.translatedDraft)
    } catch let error as AITranslationDraftPlanningError {
      let code: String
      switch error {
      case .destinationPathExists, .targetLanguageAlreadyExists:
        code = "conflict"
      default:
        code = "invalid_request"
      }
      throw WorkbenchHeadlessFailure(code: code, message: error.localizedDescription)
    }

    var updatedSnapshot = snapshot
    var updatedSourceJSON: WorkbenchHeadlessJSON = .null
    if var updatedSource = creation.updatedSource, updatedSource != source {
      updatedSource.markUpdated(replacing: source)
      updatedSnapshot.draftVersions = DraftLifecycleService().recordingVersion(
        of: source, reason: .manual, in: updatedSnapshot.draftVersions)
      updatedSnapshot.drafts = updatedSnapshot.drafts.map {
        $0.id == source.id ? updatedSource : $0
      }
      updatedSourceJSON = try draftJSON(updatedSource, includeBody: false)
    }
    updatedSnapshot.drafts.insert(creation.translatedDraft, at: 0)

    let committed = try commitUpdatedSnapshot(updatedSnapshot, persistence: persistence)
    var result: [String: WorkbenchHeadlessJSON] = [
      "article": try draftJSON(creation.translatedDraft, includeBody: false),
      "updatedSourceArticle": updatedSourceJSON,
      "destinationMarkdownPath": .string(destinationPath),
      "workspaceRevision": committed.savedRevision.map(WorkbenchHeadlessJSON.string) ?? .null,
      "savedLocally": .bool(true),
      "repositoryFilesWritten": .bool(false),
      "published": .bool(false),
    ]
    if let warning = committed.warning { result["warning"] = .string(warning) }
    return .object(result)
  }

  private func markTranslationSynced(
    arguments: WorkbenchHeadlessArguments,
    snapshot: WorkbenchSnapshot,
    persistence: WorkbenchPersistence,
    revision: String
  ) throws -> WorkbenchHeadlessJSON {
    try arguments.allowing(["draftID", "expectedWorkspaceRevision", "expectedRevision"])
    try requireWorkspaceRevision(arguments, expected: revision)
    let previous = try findDraft(arguments, in: snapshot)
    guard try arguments.string("expectedRevision", required: true) == draftRevision(previous) else {
      throw WorkbenchHeadlessFailure(
        code: "revision_conflict", message: "Draft changed. Read it again before writing.")
    }
    guard let link = previous.translationLink else {
      throw WorkbenchHeadlessFailure.invalid("Draft is not a linked translation.")
    }
    guard let source = visibleDrafts(in: snapshot).first(where: { $0.id == link.sourceDraftID })
    else {
      throw WorkbenchHeadlessFailure(code: "not_found", message: "Source draft not found.")
    }
    let profile = snapshot.profiles.first { $0.id == previous.siteProfileID }
    var replacement = previous
    guard replacement.markTranslationReviewed(source: source, profile: profile) else {
      throw WorkbenchHeadlessFailure.invalid("Cannot synchronize translation link with source.")
    }
    var updatedSnapshot = snapshot
    let didChange = replacement != previous
    if didChange {
      replacement.markUpdated(replacing: previous)
      updatedSnapshot.draftVersions = DraftLifecycleService().recordingVersion(
        of: previous, reason: .manual, in: updatedSnapshot.draftVersions)
      updatedSnapshot.drafts = updatedSnapshot.drafts.map {
        $0.id == previous.id ? replacement : $0
      }
    }
    let committed =
      didChange
      ? try commitUpdatedSnapshot(updatedSnapshot, persistence: persistence)
      : (savedRevision: revision, warning: nil)
    var result: [String: WorkbenchHeadlessJSON] = [
      "article": try draftJSON(replacement, includeBody: false),
      "freshness": .string("current"),
      "changed": .bool(didChange),
      "workspaceRevision": committed.savedRevision.map(WorkbenchHeadlessJSON.string) ?? .null,
      "savedLocally": .bool(didChange),
      "repositoryFilesWritten": .bool(false),
      "published": .bool(false),
    ]
    if let warning = committed.warning { result["warning"] = .string(warning) }
    return .object(result)
  }
}
