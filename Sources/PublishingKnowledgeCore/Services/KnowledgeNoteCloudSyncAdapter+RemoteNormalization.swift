import Foundation

extension KnowledgeNoteCloudSyncAdapter {
  func prepareRemoteNote(_ raw: RPNote, sha256: String) async throws -> RPNote {
    guard !sha256.isEmpty else {
      throw KnowledgeLibraryError.databaseIntegrity("iCloud 笔记内容摘要不匹配。")
    }
    let note = normalizedRemoteNote(raw)
    try await service.validateNotesForImportAsync([Self.knowledgeNote(note)])
    return note
  }

  func normalizedRemoteNote(_ raw: RPNote) -> RPNote {
    let createdAt =
      raw.createdAt.timeIntervalSinceReferenceDate.isFinite ? raw.createdAt : Date()
    let rawUpdatedAt =
      raw.updatedAt.timeIntervalSinceReferenceDate.isFinite ? raw.updatedAt : createdAt
    let updatedAt = max(rawUpdatedAt, createdAt)

    let sanitizedTags = raw.tags.map { $0.replacingOccurrences(of: "\0", with: "") }
    let tags = service.normalizedMetadataValues(
      sanitizedTags,
      maximumCount: 50,
      maximumLength: 80
    )

    var seenAttachmentIDs = Set<UUID>()
    var attachments: [RPNoteAttachment] = []
    for attachment in raw.attachments {
      guard seenAttachmentIDs.insert(attachment.id).inserted else { continue }
      let fileName = Self.sanitizedRemoteAttachmentFileName(
        attachment.fileName,
        id: attachment.id
      )
      let mimeType =
        attachment.mimeType
        .replacingOccurrences(of: "\0", with: "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .nilIfEmpty ?? "application/octet-stream"
      attachments.append(
        RPNoteAttachment(
          id: attachment.id,
          fileName: fileName,
          mimeType: mimeType,
          data: attachment.data
        )
      )
      if attachments.count == 100 { break }
    }

    return RPNote(
      id: raw.id,
      title: Self.normalizedRemoteTitle(raw.title),
      tags: tags,
      createdAt: createdAt,
      updatedAt: updatedAt,
      isArchived: raw.isArchived,
      sourceURL: Self.normalizedRemoteSourceURL(raw.sourceURL),
      markdown: raw.markdown,
      attachments: attachments
    )
  }

  private static func normalizedRemoteTitle(_ raw: String) -> String {
    let cleaned =
      raw
      .replacingOccurrences(of: "\0", with: "")
      .replacingOccurrences(of: "[\\r\\n\\t]+", with: " ", options: .regularExpression)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard cleaned.count > 300 else { return cleaned }
    return String(cleaned.prefix(300)).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private static func normalizedRemoteSourceURL(_ url: URL?) -> URL? {
    guard let url,
      let scheme = url.scheme?.lowercased(),
      ["http", "https"].contains(scheme),
      url.host?.isEmpty == false,
      url.user == nil,
      url.password == nil
    else { return nil }
    return url
  }

  private static func sanitizedRemoteAttachmentFileName(_ raw: String, id: UUID) -> String {
    var cleaned =
      raw
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "\\", with: "_")
      .replacingOccurrences(of: "\0", with: "")
      .replacingOccurrences(of: "[\\r\\n\\t]+", with: " ", options: .regularExpression)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    if cleaned.isEmpty || cleaned == "." || cleaned == ".." {
      return "attachment-\(id.uuidString.lowercased().prefix(8))"
    }
    if cleaned.count > 255 {
      cleaned = String(cleaned.prefix(255)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    if cleaned.isEmpty || cleaned == "." || cleaned == ".." {
      return "attachment-\(id.uuidString.lowercased().prefix(8))"
    }
    return cleaned
  }
}
