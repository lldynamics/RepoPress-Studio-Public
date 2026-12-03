import Foundation
import OSLog
import PublishingBrowserWorkbenchCore
import PublishingDomainContracts

extension BrowserWorkbenchSession {
  func importImage(_ payload: [String: Any], store: WorkbenchStore) async throws -> [String: Any] {
    try requireWritable(store)
    let includeLocal = allowsLocalDraft(payload)
    _ = try matchingDraft(payload, store: store, includeLocal: includeLocal)
    let originalProfile = store.activeProfile
    guard let name = payload["name"] as? String, let encoded = payload["data"] as? String else {
      throw Self.invalid
    }
    let autoRename = optionalBoolean(payload["autoRename"]) == true
    if payload["autoRename"] != nil && optionalBoolean(payload["autoRename"]) == nil {
      throw Self.invalid
    }
    if payload["cursorOffset"] != nil && !(payload["cursorOffset"] is Int) {
      throw Self.invalid
    }
    if payload["bodyMarkdown"] != nil && !(payload["bodyMarkdown"] is String) {
      throw Self.invalid
    }
    let requestedCursorOffset = payload["cursorOffset"] as? Int
    let requestedBodyMarkdown = payload["bodyMarkdown"] as? String
    if let requestedBodyMarkdown {
      try checkBodySize(requestedBodyMarkdown)
    }

    let staged = try await Task.detached(priority: .userInitiated) {
      try BrowserWorkbenchImageUpload.stage(name: name, encoded: encoded)
    }.value
    defer { BrowserWorkbenchImageUpload.removeStagingDirectory(staged.deletingLastPathComponent()) }

    try requireWritable(store)
    let checkedDraft = try matchingDraft(payload, store: store, includeLocal: includeLocal)
    guard store.activeProfile == originalProfile else { throw Self.conflict }

    let effectiveStaged =
      autoRename
      ? try resolveUniqueImageStagedURL(staged, for: checkedDraft, store: store)
      : staged

    let fileStore = store.managedAttachmentFileStore
    let attachment = try await store.makeAttachment(
      from: effectiveStaged, draft: checkedDraft, fileStore: fileStore)
    var attached = false
    defer {
      if !attached, let path = attachment.sourceFilePath {
        do { try fileStore.discardStoredFile(at: URL(fileURLWithPath: path)) } catch {
          Logger(subsystem: "com.jinfang.PersonalSitePublisherMac", category: "BrowserWorkbench")
            .error("Could not remove an unreferenced managed attachment after browser import.")
        }
      }
    }
    try requireWritable(store)
    let current = try matchingDraft(payload, store: store, includeLocal: includeLocal)
    guard store.activeProfile == originalProfile else { throw Self.conflict }
    do {
      try store.validateImportedImageAttachments([attachment], for: current)
    } catch {
      throw BrowserWorkbenchFailure(status: 409, message: "该图片路径已被使用，请更改文件名后再试。")
    }

    let link = ImageMetadataEditingService().markdownReference(
      altText: effectiveStaged.deletingPathExtension().lastPathComponent,
      imagePath: attachment.relativePublishPath)
    let oldBody = requestedBodyMarkdown ?? store.draftBodyEditorBuffer(for: current.id).bodyMarkdown
    let insertion = Self.insertImageMarkdown(
      link, into: oldBody, cursorOffset: requestedCursorOffset)
    try checkBodySize(insertion.body)
    try applyEdit(current, body: insertion.body, store: store) { $0.attachments.append(attachment) }
    attached = true  // A failed checkpoint keeps the in-memory draft and its file recoverable.

    var response = try await persist(current.id, store: store, includeLocal: includeLocal)
    response["cursorOffset"] = insertion.cursorOffset
    response["bodyMarkdown"] = response["body"] ?? insertion.body
    response["markdown"] = link
    response["path"] = attachment.relativePublishPath
    return response
  }

  private func resolveUniqueImageStagedURL(
    _ staged: URL, for draft: ArticleDraft, store: WorkbenchStore
  ) throws -> URL {
    let profile = store.profile(for: draft)
    let originalName = staged.lastPathComponent
    let nsName = originalName as NSString
    let stem = nsName.deletingPathExtension.isEmpty ? "image" : nsName.deletingPathExtension
    let ext = nsName.pathExtension
    for attempt in 1...999 {
      let candidateName =
        attempt == 1
        ? originalName
        : (ext.isEmpty ? "\(stem)-\(attempt)" : "\(stem)-\(attempt).\(ext)")
      let candidate = DraftAttachment(
        originalFilename: candidateName,
        relativePublishPath: profile.publicImagePath(filename: candidateName, draft: draft),
        repositoryPath: profile.imageRepositoryPath(filename: candidateName, draft: draft))
      do {
        try store.validateImportedImageAttachments([candidate], for: draft)
        if attempt == 1 { return staged }
        let renamed = staged.deletingLastPathComponent().appendingPathComponent(candidateName)
        try FileManager.default.moveItem(at: staged, to: renamed)
        return renamed
      } catch {
        continue
      }
    }
    throw BrowserWorkbenchFailure(status: 409, message: "该图片路径已被使用，请更改文件名后再试。")
  }

  private static func insertImageMarkdown(
    _ link: String, into body: String, cursorOffset: Int?
  ) -> (body: String, cursorOffset: Int) {
    guard let cursorOffset, (0...body.utf16.count).contains(cursorOffset) else {
      let updated = body.isEmpty ? link : body + "\n\n" + link
      return (updated, updated.utf16.count)
    }
    if body.isEmpty {
      return (link, link.utf16.count)
    }
    var utf16Offset = cursorOffset
    var insertIndex = body.endIndex
    while utf16Offset >= 0 {
      let candidate = body.utf16.index(body.utf16.startIndex, offsetBy: utf16Offset)
      if let aligned = candidate.samePosition(in: body) {
        insertIndex = aligned
        break
      }
      utf16Offset -= 1
    }
    let prefix = String(body[..<insertIndex])
    let suffix = String(body[insertIndex...])
    let leading: String
    if prefix.isEmpty || prefix.hasSuffix("\n\n") {
      leading = ""
    } else if prefix.hasSuffix("\n") {
      leading = "\n"
    } else {
      leading = "\n\n"
    }
    let trailing: String
    if suffix.isEmpty || suffix.hasPrefix("\n\n") {
      trailing = ""
    } else if suffix.hasPrefix("\n") {
      trailing = "\n"
    } else {
      trailing = "\n\n"
    }
    let updated = prefix + leading + link + trailing + suffix
    let newCursor = prefix.utf16.count + leading.utf16.count + link.utf16.count
    return (updated, newCursor)
  }
}
