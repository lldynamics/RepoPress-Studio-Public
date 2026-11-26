import Combine
import Foundation
import PublishingCoreSupport
import PublishingKnowledgeCore

struct SharedLibraryFolderSnapshotEntry: Codable, Equatable, Sendable {
  let id: UUID
  let name: String
}

struct SharedInboxMetadata: Equatable, Sendable {
  var title: String?
  var tags: [String]
  var folderID: UUID?
  var folderName: String?
  var isUnfiled: Bool
  var annotation: String?

  init(
    title: String? = nil,
    tags: [String]? = nil,
    folderIDString: String? = nil,
    folderName: String? = nil,
    isUnfiled: Bool? = nil,
    annotation: String? = nil
  ) {
    if let trimmedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines),
      !trimmedTitle.isEmpty
    {
      self.title = String(trimmedTitle.prefix(200))
    } else {
      self.title = nil
    }
    self.tags = Self.normalizedTags(tags ?? [])
    self.folderID = folderIDString.flatMap(UUID.init(uuidString:))
    if let trimmedFolder = folderName?.trimmingCharacters(in: .whitespacesAndNewlines),
      !trimmedFolder.isEmpty
    {
      self.folderName = String(trimmedFolder.prefix(120))
    } else {
      self.folderName = nil
    }
    self.isUnfiled = isUnfiled == true
    if let trimmedNote = annotation?.trimmingCharacters(in: .whitespacesAndNewlines),
      !trimmedNote.isEmpty
    {
      self.annotation = String(trimmedNote.prefix(10_000))
    } else {
      self.annotation = nil
    }
  }

  static func normalizedTags(_ rawTags: [String]) -> [String] {
    var seen = Set<String>()
    var output: [String] = []
    for raw in rawTags {
      let pieces = raw.split { $0 == "," || $0 == "，" || $0 == "、" }
      for piece in pieces {
        let cleaned = String(piece.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
        guard !cleaned.isEmpty else { continue }
        if seen.insert(cleaned.lowercased()).inserted {
          output.append(cleaned)
        }
        if output.count >= 24 {
          return output
        }
      }
    }
    return output
  }

  func resolvedDestination(in folders: [KnowledgeFolder]) -> KnowledgeImportDestination {
    if isUnfiled {
      return .unfiled
    }
    if let folderID, folders.contains(where: { $0.id == folderID }) {
      return .folder(folderID)
    }
    if let folderName,
      let matched = folders.first(where: {
        $0.name.localizedCaseInsensitiveCompare(folderName) == .orderedSame
      })
    {
      return .folder(matched.id)
    }
    return .preserveExisting
  }
}

enum SharedLibraryFolderSnapshotStore {
  static let fileName = "LibraryFolders.json"
  static let maximumSnapshotBytes = 256 * 1024

  static func writeSnapshot(folders: [KnowledgeFolder], to containerURL: URL?) {
    guard let containerURL else { return }
    let entries =
      folders
      .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
      .prefix(500)
      .map { SharedLibraryFolderSnapshotEntry(id: $0.id, name: $0.name) }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    guard let data = try? encoder.encode(Array(entries)),
      data.count <= maximumSnapshotBytes
    else {
      return
    }
    let destinationURL = containerURL.appendingPathComponent(fileName, isDirectory: false)
    do {
      try FileManager.default.createDirectory(
        at: containerURL,
        withIntermediateDirectories: true
      )
      try data.write(to: destinationURL, options: .atomic)
    } catch {
      return
    }
  }

  static func readSnapshot(from containerURL: URL?) -> [SharedLibraryFolderSnapshotEntry] {
    guard let containerURL else { return [] }
    guard
      let data = try? BoundedFileReader.data(
        relativePath: fileName,
        under: containerURL,
        maximumByteCount: maximumSnapshotBytes
      ),
      let decoded = try? JSONDecoder().decode([SharedLibraryFolderSnapshotEntry].self, from: data)
    else {
      return []
    }
    return decoded
  }
}

@MainActor
enum ExternalKnowledgePostImportApplier {
  static func preparingPreview(
    _ preview: KnowledgeImportPreview,
    metadata: SharedInboxMetadata
  ) -> KnowledgeImportPreview {
    var updated = ExternalKnowledgeImportCoordinator.applyingPreferredTitle(
      metadata.title,
      to: preview
    )
    if !metadata.tags.isEmpty, !updated.candidates.isEmpty {
      var merged = updated.candidates[0].tags
      for tag in metadata.tags
      where !merged.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) {
        merged.append(tag)
      }
      updated.candidates[0].tags = merged
    }
    return updated
  }

  static func applyPostCommitMetadata(
    _ metadata: SharedInboxMetadata,
    documentIDs: [UUID],
    fallbackHighlightText: String,
    in knowledge: KnowledgeStore
  ) async throws {
    guard !documentIDs.isEmpty else { return }
    if !metadata.tags.isEmpty {
      await knowledge.addTags(metadata.tags, to: Set(documentIDs))
    }
    if let annotationText = metadata.annotation,
      let primaryID = documentIDs.first,
      let document = knowledge.documents.first(where: { $0.id == primaryID })
    {
      let excerptSource =
        metadata.title?.nilIfEmpty
        ?? document.title.nilIfEmpty
        ?? fallbackHighlightText
      let annotation = KnowledgeAnnotation(
        documentID: document.id,
        revisionID: document.currentRevisionID,
        locator: String(localized: "系统分享速存"),
        highlightedText: String(excerptSource.prefix(400)),
        note: annotationText
      )
      guard await knowledge.saveAnnotation(annotation) else {
        throw ExternalKnowledgeImportError.libraryWriteFailed(
          knowledge.lastError ?? String(localized: "批注无法保存到资料库。"))
      }
    }
  }
}
