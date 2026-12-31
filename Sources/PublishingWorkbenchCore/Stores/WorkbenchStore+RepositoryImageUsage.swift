import Foundation
import PublishingDomainContracts
import PublishingMarkdownCore

public enum RepositoryImageUsageEdit: Sendable {
  case altText(String)
  case caption(String)
  case cover(Bool)
  case fillMissing
}

extension WorkbenchStore {
  /// Applies one field to the current attachment, without changing window selection.
  /// The expected path prevents a stale inspector from editing a replaced attachment.
  @discardableResult
  public func editRepositoryImageUsage(
    draftID: UUID, attachmentID: UUID, expectedRepositoryPath: String,
    profileID: UUID, edit: RepositoryImageUsageEdit
  ) -> Bool {
    guard activeProfile.id == profileID,
      let original = draft(for: draftID), original.belongs(toSiteProfileID: profileID),
      let attachment = original.attachments.first(where: { $0.id == attachmentID }),
      attachment.mediaKind == .image,
      attachment.repositoryPath == expectedRepositoryPath
    else { return false }

    flushDraftBodyEditorBuffer(for: draftID)
    guard let current = draft(for: draftID),
      let index = current.attachments.firstIndex(where: { $0.id == attachmentID })
    else { return false }
    let buffer = draftBodyEditorBuffer(for: draftID)
    var updated = current
    switch edit {
    case .altText(let value):
      guard
        let result = ImageMetadataEditingService().updating(
          draft: current, attachmentID: attachmentID, altText: value,
          caption: current.attachments[index].caption,
          isCover: current.coverAttachmentID == attachmentID
        )
      else { return false }
      updated = result.draft
      // Preserve in-progress whitespace in the input; Markdown uses normalized, escaped text.
      updated.attachments[index].altText = value
    case .caption(let value):
      updated.attachments[index].caption = value
    case .cover(let value):
      if value {
        updated.coverAttachmentID = attachmentID
      } else if updated.coverAttachmentID == attachmentID {
        updated.coverAttachmentID = nil
      }
    case .fillMissing:
      updated =
        SiteImageWorkbenchService().fillMissingMetadata(
          draft: current, includedAttachmentIDs: [attachmentID]
        ).draft
    }
    if updated.bodyMarkdown != buffer.bodyMarkdown {
      guard
        stageDraftBody(
          updated.bodyMarkdown, for: draftID, baseRevision: buffer.revision,
          replacingBaseBody: buffer.bodyMarkdown
        )?.wasAccepted == true
      else { return false }
    }
    return updateDraftFromEditor(updated)
  }
}

/// A preview owns the immutable source and edits. The UI can only select
/// existing rows, never supply replacement paths or body ranges.
package struct RepositoryImageConsolidation: Sendable {
  package struct Edit: Identifiable, Sendable {
    package var id: UUID { baseline.draft.id }
    package var title: String { baseline.draft.title }
    package let oldPath: String
    package let isCover: Bool
    package let imageCount: Int
    fileprivate let baseline: DraftOperationBaseline
    fileprivate let updated: ArticleDraft
  }

  package let edits: [Edit]
  package let skipped: Int
  fileprivate let profile: SiteProfile
  fileprivate let inventory: RepositoryImageInventory
  fileprivate let group: RepositoryImageDuplicateReport.Group

  fileprivate func verifyFiles() async throws {
    let report = try await RepositoryImageInventoryService().duplicateReportAsync(
      inventory: inventory, visiblePaths: Set(group.files.map(\.repositoryPath)),
      profile: profile, verifyBytes: true)
    guard report.skippedCount == 0, report.groups.count == 1,
      let match = report.groups.first, match.files == group.files,
      match.fingerprint == group.fingerprint
    else { throw AssetReferenceRepairError.stalePreview }
  }

  fileprivate static func edit(
    _ baseline: DraftOperationBaseline, source: RepositoryImageAsset,
    target: RepositoryImageAsset, profile: SiteProfile
  ) -> Edit? {
    let draft = baseline.draft
    let indices = draft.attachments.indices.filter {
      draft.attachments[$0].repositoryPath == source.repositoryPath
    }
    guard indices.count == 1, let index = indices.first,
      // Identical SVG bytes can resolve linked resources relative to different directories.
      source.fileExtension.lowercased() != "svg",
      source.fileExtension.lowercased() == target.fileExtension.lowercased()
    else { return nil }
    let old = draft.attachments[index]
    let replacement = RepositoryImageInventoryService.repositoryAttachment(
      location: .init(
        repositoryPath: target.repositoryPath, absoluteFilePath: target.absoluteFilePath,
        byteSize: target.byteSize), profile: profile, draft: draft)
    let path = replacement.relativePublishPath
    let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "/._-"))
    guard old.mediaKind == .image, old.remoteObjectKey == nil, old.remoteURL == nil,
      old.remoteETag == nil, old.repositorySHA == nil,
      let file = old.sourceFilePath,
      URL(fileURLWithPath: file).standardizedFileURL == source.fileURL.standardizedFileURL,
      old.relativePublishPath == "/"
        + source.repositoryPath.dropFirst(profile.assetRoot.normalizedRelativePath().count + 1),
      path.unicodeScalars.allSatisfy(safe.contains),
      !draft.attachments.indices.contains(where: { other in
        guard other != index else { return false }
        let item = draft.attachments[other]
        return item.id == old.id || item.repositoryPath == target.repositoryPath
          || item.relativePublishPath == path || item.relativePublishPath == old.relativePublishPath
      }),
      let body = replacingImages(in: draft.bodyMarkdown, from: old.relativePublishPath, to: path)
    else { return nil }

    // Preserve the attachment ID, cover, alt text and caption.
    var updated = draft
    updated.attachments[index].sourceFilePath = replacement.sourceFilePath
    updated.attachments[index].originalFilename = replacement.originalFilename
    updated.attachments[index].byteSize = replacement.byteSize
    updated.attachments[index].repositoryPath = replacement.repositoryPath
    updated.attachments[index].relativePublishPath = path
    updated.bodyMarkdown = body.text
    return Edit(
      oldPath: source.repositoryPath, isCover: draft.coverAttachmentID == old.id,
      imageCount: body.count, baseline: baseline, updated: updated)
  }

  /// Limit writes to recognized standalone image tokens. Leave code examples
  /// alone and reject the draft if any other use of the path is ambiguous.
  private static func replacingImages(in body: String, from old: String, to new: String)
    -> (text: String, count: Int)?
  {
    guard body.contains(old) else { return (body, 0) }
    guard !body.contains("<!--") else { return nil }
    let source = body as NSString
    var replacements = Set<NSRange>()
    for match in MarkdownImageSource.occurrences(in: body) where match.image.reference == old {
      let line = source.lineRange(for: match.range)
      let prefix = source.substring(
        with: NSRange(location: line.location, length: match.range.location - line.location))
      guard !prefix.contains("\t"), prefix.count < 4 else { return nil }
      let token = source.range(of: old, options: .literal, range: match.range)
      guard token.location != NSNotFound else { return nil }
      replacements.insert(token)
    }
    let code = MarkdownCodeRangeScanner.scan(body).allRanges
    var offset = 0
    var codeIndex = 0
    while offset < source.length {
      let hit = source.range(
        of: old, options: .literal, range: NSRange(location: offset, length: source.length - offset)
      )
      guard hit.location != NSNotFound else { break }
      offset = NSMaxRange(hit)
      while codeIndex < code.count && NSMaxRange(code[codeIndex]) <= hit.location { codeIndex += 1 }
      if codeIndex < code.count && NSIntersectionRange(code[codeIndex], hit) == hit { continue }
      guard replacements.contains(hit) else { return nil }
    }
    guard !replacements.isEmpty else { return nil }
    let output = NSMutableString(string: body)
    for token in replacements.sorted(by: { $0.location > $1.location }) {
      output.replaceCharacters(in: token, with: new)
    }
    return (output as String, replacements.count)
  }
}

extension WorkbenchStore {
  package func previewRepositoryImageConsolidation(
    group: RepositoryImageDuplicateReport.Group, keeping path: String,
    inventory: RepositoryImageInventory
  ) async throws -> RepositoryImageConsolidation {
    let profile = activeProfile
    guard profile.id == inventory.profileID,
      let target = group.files.first(where: { $0.repositoryPath == path })
    else { throw AssetReferenceRepairError.stalePreview }
    var sources: [UUID: [RepositoryImageAsset]] = [:]
    for file in group.files where file.repositoryPath != path {
      for reference in file.references { sources[reference.draftID, default: []].append(file) }
    }
    let inputs = sources.compactMap {
      id, files -> (DraftOperationBaseline, RepositoryImageAsset)? in
      guard files.count == 1, let file = files.first,
        let baseline = draftOperationBaseline(for: id), canConsolidate(baseline)
      else { return nil }
      return (baseline, file)
    }
    let worker = Task.detached(priority: .userInitiated) {
      try inputs.compactMap { baseline, file in
        try Task.checkCancellation()
        return RepositoryImageConsolidation.edit(
          baseline, source: file, target: target, profile: profile)
      }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }
    let edits = try await withTaskCancellationHandler {
      try await worker.value
    } onCancel: {
      worker.cancel()
    }
    let plan = RepositoryImageConsolidation(
      edits: edits, skipped: sources.count - edits.count, profile: profile, inventory: inventory,
      group: group)
    try await plan.verifyFiles()
    guard profile == activeProfile, edits.allSatisfy({ canConsolidate($0.baseline) }) else {
      throw AssetReferenceRepairError.stalePreview
    }
    return plan
  }

  private func canConsolidate(_ baseline: DraftOperationBaseline) -> Bool {
    let original = baseline.draft
    guard acceptsDraftEditorWrites, !imageWorkbench.isProcessingBatch,
      original.belongs(toSiteProfileID: activeProfileID), original.visibility != .private,
      !privateContentDisplay(for: original).isMasked, draftStillMatchesOperationBaseline(baseline),
      let current = draft(for: original.id)
    else { return false }
    return current.bodyMarkdown.utf8.elementsEqual(original.bodyMarkdown.utf8)
      && draftBodyEditorBuffer(for: original.id).bodyMarkdown.utf8.elementsEqual(
        original.bodyMarkdown.utf8)
  }

  package func applyRepositoryImageConsolidation(
    _ plan: RepositoryImageConsolidation, selected: Set<UUID>,
    isCurrent: @MainActor () -> Bool
  ) async throws -> Bool {
    let edits = plan.edits.filter { selected.contains($0.id) }
    func valid() -> Bool {
      isCurrent() && activeProfile == plan.profile && !Task.isCancelled
        && edits.allSatisfy { canConsolidate($0.baseline) }
    }
    guard !edits.isEmpty, edits.count == selected.count, valid() else {
      throw AssetReferenceRepairError.stalePreview
    }
    try await plan.verifyFiles()
    guard valid() else { throw AssetReferenceRepairError.stalePreview }
    guard flushPendingChanges() else { throw AssetReferenceRepairError.recoveryUnavailable }
    let updates = Dictionary(uniqueKeysWithValues: edits.map { ($0.id, $0.updated) })
    let applied = try applyReviewedDraftBatch(updates) {
      guard valid() else { throw AssetReferenceRepairError.stalePreview }
    }
    guard applied else { throw AssetReferenceRepairError.recoveryUnavailable }
    return flushPendingChanges()
  }
}
