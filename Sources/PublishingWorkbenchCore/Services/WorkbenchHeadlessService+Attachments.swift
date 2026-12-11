import Foundation
import ImageIO
import PublishingBrowserWorkbenchCore
import PublishingCoreSupport
import PublishingDomainContracts
import UniformTypeIdentifiers

extension WorkbenchHeadlessService {
  private static let supportedRasterExtensions: Set<String> = [
    "png", "jpg", "jpeg", "webp", "gif", "heic", "heif",
  ]
  private static let maximumImportedMediaBytes: Int64 = 64 * 1_024 * 1_024
  private static let maximumStaticSVGBytes = 6 * 1_024 * 1_024

  func mutateAttachments(
    _ command: String,
    arguments: WorkbenchHeadlessArguments,
    snapshot: WorkbenchSnapshot,
    persistence: WorkbenchPersistence,
    layout: WorkbenchDataRootLayout,
    revision: String
  ) throws -> WorkbenchHeadlessJSON {
    switch command {
    case "attachments.import":
      return try importAttachment(
        arguments: arguments, snapshot: snapshot, persistence: persistence,
        layout: layout, revision: revision)
    case "attachments.update":
      return try updateAttachment(
        arguments: arguments, snapshot: snapshot, persistence: persistence, revision: revision)
    default:
      return try removeAttachment(
        arguments: arguments, snapshot: snapshot, persistence: persistence,
        layout: layout, revision: revision)
    }
  }

  private func importAttachment(
    arguments: WorkbenchHeadlessArguments,
    snapshot: WorkbenchSnapshot,
    persistence: WorkbenchPersistence,
    layout: WorkbenchDataRootLayout,
    revision: String
  ) throws -> WorkbenchHeadlessJSON {
    try arguments.allowing([
      "draftID", "expectedWorkspaceRevision", "expectedRevision",
      "sourcePath", "attachmentID", "altText", "caption", "setAsCover",
    ])
    try requireWorkspaceRevision(arguments, expected: revision)
    let previous = try findDraft(arguments, in: snapshot)
    guard try arguments.string("expectedRevision", required: true) == draftRevision(previous) else {
      throw WorkbenchHeadlessFailure(
        code: "revision_conflict", message: "Draft changed. Read it again before writing.")
    }
    guard let profile = snapshot.profiles.first(where: { $0.id == previous.siteProfileID }) else {
      throw WorkbenchHeadlessFailure(code: "not_found", message: "Site profile not found.")
    }
    guard let rawSourcePath = try arguments.string("sourcePath", required: true),
      rawSourcePath.hasPrefix("/"), rawSourcePath.utf8.count <= 4_096
    else {
      throw WorkbenchHeadlessFailure.invalid("sourcePath must be an absolute file path.")
    }
    let altText = try arguments.string("altText") ?? ""
    let caption = try arguments.string("caption") ?? ""
    let setAsCover = try arguments.bool("setAsCover")
    guard altText.utf8.count <= 4_096, caption.utf8.count <= 8_192 else {
      throw WorkbenchHeadlessFailure.invalid("altText or caption exceeds its size limit.")
    }

    let attachmentID = try arguments.uuid("attachmentID") ?? UUID()
    guard
      !snapshot.drafts.contains(where: { draft in
        draft.attachments.contains(where: { $0.id == attachmentID })
      })
    else {
      throw WorkbenchHeadlessFailure(
        code: "already_exists",
        message: "Attachment ID is unavailable.")
    }

    let sourceURL = URL(fileURLWithPath: rawSourcePath, isDirectory: false).standardizedFileURL
    let stagingDirectory = FileManager.default.temporaryDirectory
      .appendingPathComponent("RepoPress-media-\(UUID().uuidString)", isDirectory: true)
    let stagedSource = stagingDirectory.appendingPathComponent(sourceURL.lastPathComponent)
    try FileManager.default.createDirectory(
      at: stagingDirectory, withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700]
    )
    defer { try? FileManager.default.removeItem(at: stagingDirectory) }
    do {
      let data = try BoundedFileReader.data(
        at: sourceURL, maximumByteCount: Int(Self.maximumImportedMediaBytes))
      try data.write(to: stagedSource, options: .withoutOverwriting)
    } catch {
      throw WorkbenchHeadlessFailure(
        code: "invalid_source", message: "Cannot safely read media source file.")
    }
    let verifiedByteSize = try Self.validateSafeMediaSource(at: stagedSource)

    let fileStore = ManagedAttachmentFileStore(rootDirectoryURL: layout.managedAttachmentsURL)
    let storedURL: URL
    do {
      storedURL = try fileStore.storeFile(
        at: stagedSource, attachmentID: attachmentID, allowsExistingFile: false)
    } catch {
      throw WorkbenchHeadlessFailure(
        code: "invalid_source", message: "Cannot read or sanitize media source file.")
    }

    var committedSuccessfully = false
    defer {
      if !committedSuccessfully {
        do {
          try fileStore.discardStoredFile(at: storedURL)
        } catch {
          // Best-effort rollback of unreferenced staging file.
        }
      }
    }

    let storedSize: Int64
    do {
      storedSize =
        try storedURL.resourceValues(forKeys: [.fileSizeKey]).fileSize.map(Int64.init)
        ?? verifiedByteSize
    } catch {
      storedSize = verifiedByteSize
    }
    let requestedName = sourceURL.lastPathComponent
    // Restricted sessions use fresh names so the result cannot reveal
    // whether a caller-chosen filename collided with a hidden draft.
    let preferredName =
      excludesPrivateDrafts
      ? UUID().uuidString.lowercased() + "." + sourceURL.pathExtension.lowercased()
      : requestedName
    let resolvedFilename = try resolveUniqueAttachmentFilename(
      preferredName: preferredName,
      draft: previous,
      profile: profile,
      allDrafts: snapshot.drafts
    )
    let relativePublishPath = profile.publicImagePath(filename: resolvedFilename, draft: previous)
    let repositoryPath = profile.imageRepositoryPath(filename: resolvedFilename, draft: previous)
    let defaultAlt =
      altText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      ? (requestedName as NSString).deletingPathExtension : altText

    let attachment = DraftAttachment(
      id: attachmentID,
      originalFilename: resolvedFilename,
      relativePublishPath: relativePublishPath,
      repositoryPath: repositoryPath,
      altText: altText,
      caption: caption,
      byteSize: storedSize,
      sourceFilePath: storedURL.path
    )

    var replacement = previous
    replacement.attachments.append(attachment)
    if setAsCover {
      replacement.coverAttachmentID = attachment.id
    }
    replacement.markUpdated(replacing: previous)

    var updatedSnapshot = snapshot
    updatedSnapshot.draftVersions = DraftLifecycleService().recordingVersion(
      of: previous, reason: .manual, in: snapshot.draftVersions)
    updatedSnapshot.drafts = snapshot.drafts.map { $0.id == previous.id ? replacement : $0 }

    let committed = try commitUpdatedSnapshot(updatedSnapshot, persistence: persistence)
    committedSuccessfully = true

    let markdownReference = ImageMetadataEditingService().markdownReference(
      altText: defaultAlt,
      imagePath: attachment.relativePublishPath
    )
    var result: [String: WorkbenchHeadlessJSON] = [
      "attachment": attachmentJSON(attachment, draft: replacement),
      "markdownReference": .string(markdownReference),
      "article": try draftJSON(replacement, includeBody: false),
      "workspaceRevision": committed.savedRevision.map(WorkbenchHeadlessJSON.string) ?? .null,
      "savedLocally": .bool(true),
      "repositoryFilesWritten": .bool(false),
      "published": .bool(false),
    ]
    if let warning = committed.warning { result["warning"] = .string(warning) }
    return .object(result)
  }

  private func updateAttachment(
    arguments: WorkbenchHeadlessArguments,
    snapshot: WorkbenchSnapshot,
    persistence: WorkbenchPersistence,
    revision: String
  ) throws -> WorkbenchHeadlessJSON {
    try arguments.allowing([
      "draftID", "attachmentID", "expectedWorkspaceRevision", "expectedRevision",
      "altText", "caption", "setAsCover",
    ])
    try requireWorkspaceRevision(arguments, expected: revision)
    let previous = try findDraft(arguments, in: snapshot)
    guard try arguments.string("expectedRevision", required: true) == draftRevision(previous) else {
      throw WorkbenchHeadlessFailure(
        code: "revision_conflict", message: "Draft changed. Read it again before writing.")
    }
    guard let attachmentID = try arguments.uuid("attachmentID", required: true),
      let index = previous.attachments.firstIndex(where: { $0.id == attachmentID })
    else {
      throw WorkbenchHeadlessFailure(code: "not_found", message: "Attachment not found on draft.")
    }
    let hasAlt = arguments.values["altText"] != nil
    let hasCaption = arguments.values["caption"] != nil
    let hasCover = arguments.values["setAsCover"] != nil
    guard hasAlt || hasCaption || hasCover else {
      throw WorkbenchHeadlessFailure.invalid("Provide altText, caption, or setAsCover.")
    }

    var replacement = previous
    if let altText = try arguments.string("altText") {
      guard altText.utf8.count <= 4_096 else {
        throw WorkbenchHeadlessFailure.invalid("altText exceeds 4 KiB.")
      }
      replacement.attachments[index].altText = altText
    }
    if let caption = try arguments.string("caption") {
      guard caption.utf8.count <= 8_192 else {
        throw WorkbenchHeadlessFailure.invalid("caption exceeds 8 KiB.")
      }
      replacement.attachments[index].caption = caption
    }
    if hasCover {
      if try arguments.bool("setAsCover") {
        replacement.coverAttachmentID = attachmentID
      } else if replacement.coverAttachmentID == attachmentID {
        replacement.coverAttachmentID = nil
      }
    }

    let didChange = replacement != previous
    var updatedSnapshot = snapshot
    if didChange {
      replacement.markUpdated(replacing: previous)
      updatedSnapshot.draftVersions = DraftLifecycleService().recordingVersion(
        of: previous, reason: .manual, in: snapshot.draftVersions)
      updatedSnapshot.drafts = snapshot.drafts.map { $0.id == previous.id ? replacement : $0 }
    }
    let committed =
      didChange
      ? try commitUpdatedSnapshot(updatedSnapshot, persistence: persistence)
      : (savedRevision: revision, warning: nil)
    var result: [String: WorkbenchHeadlessJSON] = [
      "attachment": attachmentJSON(replacement.attachments[index], draft: replacement),
      "article": try draftJSON(replacement, includeBody: false),
      "workspaceRevision": committed.savedRevision.map(WorkbenchHeadlessJSON.string) ?? .null,
      "savedLocally": .bool(didChange),
      "repositoryFilesWritten": .bool(false),
      "published": .bool(false),
    ]
    if let warning = committed.warning { result["warning"] = .string(warning) }
    return .object(result)
  }

  private func removeAttachment(
    arguments: WorkbenchHeadlessArguments,
    snapshot: WorkbenchSnapshot,
    persistence: WorkbenchPersistence,
    layout: WorkbenchDataRootLayout,
    revision: String
  ) throws -> WorkbenchHeadlessJSON {
    try arguments.allowing([
      "draftID", "attachmentID", "expectedWorkspaceRevision", "expectedRevision",
    ])
    try requireWorkspaceRevision(arguments, expected: revision)
    let previous = try findDraft(arguments, in: snapshot)
    guard try arguments.string("expectedRevision", required: true) == draftRevision(previous) else {
      throw WorkbenchHeadlessFailure(
        code: "revision_conflict", message: "Draft changed. Read it again before writing.")
    }
    guard let attachmentID = try arguments.uuid("attachmentID", required: true),
      let removed = previous.attachments.first(where: { $0.id == attachmentID })
    else {
      throw WorkbenchHeadlessFailure(code: "not_found", message: "Attachment not found on draft.")
    }

    var replacement = previous
    replacement.attachments.removeAll { $0.id == attachmentID }
    if replacement.coverAttachmentID == attachmentID {
      replacement.coverAttachmentID = nil
    }
    replacement.markUpdated(replacing: previous)

    var updatedSnapshot = snapshot
    updatedSnapshot.draftVersions = DraftLifecycleService().recordingVersion(
      of: previous, reason: .manual, in: snapshot.draftVersions)
    updatedSnapshot.drafts = snapshot.drafts.map { $0.id == previous.id ? replacement : $0 }

    let committed = try commitUpdatedSnapshot(updatedSnapshot, persistence: persistence)
    if let sourcePath = removed.sourceFilePath {
      let stillReferenced =
        (updatedSnapshot.drafts + updatedSnapshot.draftVersions.map(\.draft)
        + updatedSnapshot.recycledDrafts.map(\.draft))
        .flatMap(\.attachments)
        .contains { $0.sourceFilePath == sourcePath }
      if !stillReferenced {
        let fileStore = ManagedAttachmentFileStore(rootDirectoryURL: layout.managedAttachmentsURL)
        do {
          try fileStore.discardStoredFile(at: URL(fileURLWithPath: sourcePath))
        } catch {
          // Best-effort cleanup after snapshot commit succeeded.
        }
      }
    }

    var result: [String: WorkbenchHeadlessJSON] = [
      "removedAttachmentID": .string(attachmentID.uuidString),
      "article": try draftJSON(replacement, includeBody: false),
      "workspaceRevision": committed.savedRevision.map(WorkbenchHeadlessJSON.string) ?? .null,
      "savedLocally": .bool(true),
      "repositoryFilesWritten": .bool(false),
      "published": .bool(false),
    ]
    if let warning = committed.warning { result["warning"] = .string(warning) }
    return .object(result)
  }

  private func attachmentJSON(_ attachment: DraftAttachment, draft: ArticleDraft)
    -> WorkbenchHeadlessJSON
  {
    .object([
      "id": .string(attachment.id.uuidString),
      "draftID": .string(draft.id.uuidString),
      "originalFilename": .string(attachment.originalFilename),
      "relativePublishPath": .string(attachment.relativePublishPath),
      "repositoryPath": .string(attachment.repositoryPath),
      "altText": .string(attachment.altText),
      "caption": .string(attachment.caption),
      "byteSize": .number(Double(attachment.byteSize)),
      "isCover": .bool(draft.coverAttachmentID == attachment.id),
    ])
  }

  private func resolveUniqueAttachmentFilename(
    preferredName: String,
    draft: ArticleDraft,
    profile: SiteProfile,
    allDrafts: [ArticleDraft]
  ) throws -> String {
    let usedPaths = Set(
      allDrafts
        .filter { $0.siteProfileID == profile.id }
        .flatMap(\.attachments)
        .map { $0.repositoryPath.normalizedRelativePath() }
    )
    let rawStem = (preferredName as NSString).deletingPathExtension
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let stem = rawStem.isEmpty ? "image" : rawStem
    let ext = (preferredName as NSString).pathExtension.lowercased()
    for attempt in 1...999 {
      let candidate =
        attempt == 1
        ? (ext.isEmpty ? stem : "\(stem).\(ext)")
        : (ext.isEmpty ? "\(stem)-\(attempt)" : "\(stem)-\(attempt).\(ext)")
      let repoPath = profile.imageRepositoryPath(filename: candidate, draft: draft)
        .normalizedRelativePath()
      if !usedPaths.contains(repoPath) {
        return candidate
      }
    }
    throw WorkbenchHeadlessFailure(
      code: "conflict", message: "Attachment destination path is already occupied.")
  }

  static func validateSafeMediaSource(at sourceURL: URL) throws -> Int64 {
    let fileManager = FileManager.default
    let attrs: [FileAttributeKey: Any]
    do {
      attrs = try fileManager.attributesOfItem(atPath: sourceURL.path)
    } catch {
      throw WorkbenchHeadlessFailure(
        code: "invalid_source",
        message:
          "Source file must be an existing readable regular file (not a symlink or directory)."
      )
    }
    guard let fileType = attrs[.type] as? FileAttributeType,
      fileType == .typeRegular,
      fileManager.isReadableFile(atPath: sourceURL.path),
      let rawSize = attrs[.size] as? NSNumber
    else {
      throw WorkbenchHeadlessFailure(
        code: "invalid_source",
        message:
          "Source file must be an existing readable regular file (not a symlink or directory)."
      )
    }
    let byteSize = rawSize.int64Value
    guard byteSize > 0, byteSize <= maximumImportedMediaBytes else {
      throw WorkbenchHeadlessFailure(
        code: "invalid_source", message: "Media file must be between 1 byte and 64 MiB.")
    }
    let ext = sourceURL.pathExtension.lowercased()
    if ext == "svg" {
      guard byteSize <= Int64(maximumStaticSVGBytes) else {
        throw WorkbenchHeadlessFailure(
          code: "unsupported_media", message: "Static SVG attachments must not exceed 6 MiB.")
      }
      do {
        let data = try Data(contentsOf: sourceURL, options: [.mappedIfSafe])
        _ = try BrowserWorkbenchSVGValidator.validateStaticSVG(data)
      } catch {
        throw WorkbenchHeadlessFailure(
          code: "unsupported_media",
          message: "SVG failed static safety validation.")
      }
      return byteSize
    }
    guard supportedRasterExtensions.contains(ext),
      let imageSource = CGImageSourceCreateWithURL(
        sourceURL as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
      let rawUTType = CGImageSourceGetType(imageSource),
      let utType = UTType(rawUTType as String),
      utType.conforms(to: .image),
      CGImageSourceGetCount(imageSource) > 0,
      let dimensions = SiteImageWorkbenchService().imageDimensions(from: imageSource),
      dimensions.width > 0,
      dimensions.width <= SiteImageWorkbenchService.maximumSafeInputPixelDimension,
      dimensions.height > 0,
      dimensions.height <= SiteImageWorkbenchService.maximumSafeInputPixelDimension,
      dimensions.width * dimensions.height <= SiteImageWorkbenchService.maximumSafeInputPixelCount
    else {
      throw WorkbenchHeadlessFailure(
        code: "unsupported_media",
        message:
          "Only verified raster images (PNG, JPEG, WebP, GIF, HEIC) and safe static SVGs are allowed."
      )
    }
    return byteSize
  }
}
