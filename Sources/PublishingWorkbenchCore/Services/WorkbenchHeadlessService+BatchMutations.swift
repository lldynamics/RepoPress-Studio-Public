import Foundation
import PublishingAICore

extension WorkbenchHeadlessService {
  static let maximumBatchUpdateItems = 50

  func readSiteRules(
    arguments: WorkbenchHeadlessArguments,
    snapshot: WorkbenchSnapshot,
    revision: String
  ) throws -> WorkbenchHeadlessJSON {
    try arguments.allowing(["profileID"])
    let profile = try findProfile(arguments, in: snapshot)
    let style = profile.resolvedAIWritingStyle
    return .object([
      "workspaceRevision": .string(revision),
      "profileID": .string(profile.id.uuidString),
      "name": .string(profile.name),
      "purpose": .string(profile.purpose.rawValue),
      "siteKind": .string(profile.siteKind.rawValue),
      "frontMatterStyle": .string(profile.frontMatterStyle.rawValue),
      "slugValidationRule": .string(profile.slugValidationRule.rawValue),
      "contentRoot": .string(profile.contentRoot),
      "assetRoot": .string(profile.assetRoot),
      "markdownPathPattern": .string(profile.markdownPathPattern),
      "translationMarkdownPathPattern": profile.translationMarkdownPathPattern.map(
        WorkbenchHeadlessJSON.string) ?? .null,
      "imagePathPattern": .string(profile.imagePathPattern),
      "publicImagePathPattern": .string(profile.publicImagePathPattern),
      "dateFormat": .string(profile.dateFormat),
      "defaultAuthor": .string(profile.defaultAuthor),
      "defaultTags": try .encoded(profile.defaultTags),
      "defaultCategories": try .encoded(profile.defaultCategories),
      "includeDraftFlagInFrontMatter": .bool(profile.includeDraftFlagInFrontMatter),
      "includeCoverInFrontMatter": .bool(profile.includeCoverInFrontMatter),
      "writingStyle": .object([
        "preset": .string(style.preset.rawValue),
        "tone": .string(style.tone),
        "audience": .string(style.audience),
        "summaryGuidance": .string(style.summaryGuidance),
        "tagGuidance": .string(style.tagGuidance),
        "seoGuidance": .string(style.seoGuidance),
        "preferredTerminology": try .encoded(style.preferredTerminology),
        "avoidedExpressions": try .encoded(style.avoidedExpressions),
      ]),
    ])
  }

  func batchUpdateDrafts(
    arguments: WorkbenchHeadlessArguments,
    snapshot: WorkbenchSnapshot,
    persistence: WorkbenchPersistence,
    revision: String
  ) throws -> WorkbenchHeadlessJSON {
    try arguments.allowing(["expectedWorkspaceRevision", "dryRun", "items", "taxonomyRule"])
    try requireWorkspaceRevision(arguments, expected: revision)
    let dryRun = try arguments.bool("dryRun")
    let hasItems = arguments.values["items"] != nil
    let hasTaxonomyRule = arguments.values["taxonomyRule"] != nil
    guard hasItems || hasTaxonomyRule else {
      throw WorkbenchHeadlessFailure.invalid("Provide items or taxonomyRule.")
    }

    var workingByID: [UUID: ArticleDraft] = [:]
    var baselineByID: [UUID: ArticleDraft] = [:]
    var orderedIDs: [UUID] = []

    func checkoutDraft(id: UUID, expectedRevision: String) throws -> ArticleDraft {
      if let existing = workingByID[id] { return existing }
      guard workingByID.count < Self.maximumBatchUpdateItems else {
        throw WorkbenchHeadlessFailure.invalid(
          "Batch update accepts at most \(Self.maximumBatchUpdateItems) drafts.")
      }
      guard let current = visibleDrafts(in: snapshot).first(where: { $0.id == id }) else {
        throw WorkbenchHeadlessFailure(
          code: "not_found", message: "Draft not found: \(id.uuidString).")
      }
      guard try draftRevision(current) == expectedRevision else {
        throw WorkbenchHeadlessFailure(
          code: "revision_conflict",
          message: "Draft changed (\(id.uuidString)). Read it again before writing.")
      }
      baselineByID[id] = current
      workingByID[id] = current
      orderedIDs.append(id)
      return current
    }

    if let rawItems = arguments.values["items"] {
      guard case .array(let array) = rawItems,
        !array.isEmpty, array.count <= Self.maximumBatchUpdateItems
      else {
        throw WorkbenchHeadlessFailure.invalid(
          "items must be a non-empty array of at most \(Self.maximumBatchUpdateItems) objects.")
      }
      var seenItemIDs = Set<UUID>()
      let allowedKeys = Self.editableBatchMetadataFields.union(["draftID", "expectedRevision"])
      for rawEntry in array {
        guard case .object(let dict) = rawEntry else {
          throw WorkbenchHeadlessFailure.invalid("Each item in items must be an object.")
        }
        let itemArgs = WorkbenchHeadlessArguments(values: dict)
        try itemArgs.allowing(allowedKeys)
        guard let draftID = try itemArgs.uuid("draftID", required: true),
          let expectedRev = try itemArgs.string("expectedRevision", required: true)
        else {
          throw WorkbenchHeadlessFailure.invalid("Each item requires draftID and expectedRevision.")
        }
        guard seenItemIDs.insert(draftID).inserted else {
          throw WorkbenchHeadlessFailure.invalid(
            "Duplicate draftID in items: \(draftID.uuidString).")
        }
        guard !Set(dict.keys).intersection(Self.editableBatchMetadataFields).isEmpty else {
          throw WorkbenchHeadlessFailure.invalid(
            "Each item must supply at least one metadata field.")
        }
        var candidate = try checkoutDraft(id: draftID, expectedRevision: expectedRev)
        try applyFields(itemArgs, to: &candidate, allowBody: false)
        guard !candidate.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
          throw WorkbenchHeadlessFailure.invalid("A nonempty title is required.")
        }
        workingByID[draftID] = candidate
      }
    }

    if let rawRule = arguments.values["taxonomyRule"] {
      guard case .object(let ruleDict) = rawRule else {
        throw WorkbenchHeadlessFailure.invalid("taxonomyRule must be an object.")
      }
      let ruleArgs = WorkbenchHeadlessArguments(values: ruleDict)
      try ruleArgs.allowing(["drafts", "field", "operation", "value", "destination"])
      let field = try parseTaxonomyField(ruleArgs)
      let operation = try parseTaxonomyOperation(ruleArgs)
      guard let rawTargets = ruleDict["drafts"],
        case .array(let targetArray) = rawTargets,
        !targetArray.isEmpty, targetArray.count <= Self.maximumBatchUpdateItems
      else {
        throw WorkbenchHeadlessFailure.invalid(
          "taxonomyRule.drafts must contain 1 to \(Self.maximumBatchUpdateItems) targets.")
      }
      var seenRuleIDs = Set<UUID>()
      var targetDrafts: [ArticleDraft] = []
      for rawTarget in targetArray {
        guard case .object(let targetDict) = rawTarget else {
          throw WorkbenchHeadlessFailure.invalid(
            "Each entry in taxonomyRule.drafts must be an object.")
        }
        let targetArgs = WorkbenchHeadlessArguments(values: targetDict)
        try targetArgs.allowing(["draftID", "expectedRevision"])
        guard let draftID = try targetArgs.uuid("draftID", required: true),
          let expectedRev = try targetArgs.string("expectedRevision", required: true)
        else {
          throw WorkbenchHeadlessFailure.invalid(
            "Each target in taxonomyRule.drafts requires draftID and expectedRevision.")
        }
        guard seenRuleIDs.insert(draftID).inserted else {
          throw WorkbenchHeadlessFailure.invalid(
            "Duplicate draftID in taxonomyRule.drafts: \(draftID.uuidString).")
        }
        targetDrafts.append(try checkoutDraft(id: draftID, expectedRevision: expectedRev))
      }
      let plan = MetadataBatchMaintenanceService().plan(
        drafts: targetDrafts, field: field, operation: operation)
      for preview in plan.previews where preview.hasChange {
        guard var candidate = workingByID[preview.documentID] else { continue }
        switch field {
        case .tags: candidate.tags = preview.proposedValues
        case .categories: candidate.categories = preview.proposedValues
        }
        workingByID[preview.documentID] = candidate
      }
    }

    var updatedSnapshot = snapshot
    var itemSummaries: [WorkbenchHeadlessJSON] = []
    var changedCount = 0

    for id in orderedIDs {
      guard let baseline = baselineByID[id], var candidate = workingByID[id] else { continue }
      let changed = candidate != baseline
      if changed {
        changedCount += 1
        recordSlugRedirectIfNeeded(from: baseline, to: &candidate, in: snapshot)
        if candidate.softwareGuideID != nil { candidate.softwareGuideTemplateVersion = 0 }
        candidate.markUpdated(replacing: baseline)
        updatedSnapshot.draftVersions = DraftLifecycleService().recordingVersion(
          of: baseline, reason: .manual, in: updatedSnapshot.draftVersions)
        updatedSnapshot.drafts = updatedSnapshot.drafts.map { $0.id == id ? candidate : $0 }
      }
      itemSummaries.append(
        .object([
          "draftID": .string(id.uuidString),
          "changed": .bool(changed),
          "article": try draftJSON(candidate, includeBody: false),
        ]))
    }

    if dryRun || changedCount == 0 {
      return .object([
        "dryRun": .bool(dryRun),
        "changedCount": .number(Double(changedCount)),
        "items": .array(itemSummaries),
        "workspaceRevision": .string(revision),
        "savedLocally": .bool(false),
        "repositoryFilesWritten": .bool(false),
        "published": .bool(false),
      ])
    }

    let committed = try commitUpdatedSnapshot(updatedSnapshot, persistence: persistence)
    var result: [String: WorkbenchHeadlessJSON] = [
      "dryRun": .bool(false),
      "changedCount": .number(Double(changedCount)),
      "items": .array(itemSummaries),
      "workspaceRevision": committed.savedRevision.map(WorkbenchHeadlessJSON.string) ?? .null,
      "savedLocally": .bool(true),
      "repositoryFilesWritten": .bool(false),
      "published": .bool(false),
    ]
    if let warning = committed.warning { result["warning"] = .string(warning) }
    return .object(result)
  }

  private func parseTaxonomyField(_ arguments: WorkbenchHeadlessArguments) throws
    -> MetadataBatchMaintenanceField
  {
    guard let raw = try arguments.string("field", required: true),
      let field = MetadataBatchMaintenanceField(rawValue: raw)
    else {
      throw WorkbenchHeadlessFailure.invalid("taxonomyRule.field must be tags or categories.")
    }
    return field
  }

  private func parseTaxonomyOperation(_ arguments: WorkbenchHeadlessArguments) throws
    -> MetadataBatchMaintenanceOperation
  {
    guard let op = try arguments.string("operation", required: true),
      let rawValue = try arguments.string("value", required: true)
    else {
      throw WorkbenchHeadlessFailure.invalid("taxonomyRule requires operation and value.")
    }
    let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !value.isEmpty, value.utf8.count <= 1_024 else {
      throw WorkbenchHeadlessFailure.invalid("taxonomyRule.value must be 1 to 1024 UTF-8 bytes.")
    }
    switch op {
    case "add":
      return .add(value)
    case "remove":
      return .remove(value)
    case "rename":
      guard let rawDest = try arguments.string("destination", required: true) else {
        throw WorkbenchHeadlessFailure.invalid("rename operation requires destination.")
      }
      let destination = rawDest.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !destination.isEmpty, destination.utf8.count <= 1_024 else {
        throw WorkbenchHeadlessFailure.invalid(
          "taxonomyRule.destination must be 1 to 1024 UTF-8 bytes.")
      }
      return .rename(source: value, destination: destination)
    default:
      throw WorkbenchHeadlessFailure.invalid(
        "taxonomyRule.operation must be one of: add, remove, rename.")
    }
  }
}
