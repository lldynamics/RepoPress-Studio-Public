import Foundation
import PublishingBackupCore
import PublishingCoreSupport
import PublishingDomainContracts
import PublishingKnowledgeCore

public struct WorkbenchHeadlessInboxEntry: Identifiable, Equatable, Sendable {
  public var id: UUID { item.itemID }
  public var fileURL: URL
  public var item: WorkbenchHeadlessStagedInboxItem

  public init(fileURL: URL, item: WorkbenchHeadlessStagedInboxItem) {
    self.fileURL = fileURL
    self.item = item
  }
}

public enum WorkbenchHeadlessInboxImportOutcome: Equatable, Sendable {
  case draft(UUID)
  case note(UUID)
  case webURL(URL)
}

public struct WorkbenchHeadlessInboxImportSummary: Equatable, Sendable {
  public var importedDraftIDs: [UUID]
  public var importedNoteIDs: [UUID]
  public var importedWebURLs: [URL]
  public var failedCount: Int

  public var totalImported: Int {
    importedDraftIDs.count + importedNoteIDs.count + importedWebURLs.count
  }

  public init(
    importedDraftIDs: [UUID] = [],
    importedNoteIDs: [UUID] = [],
    importedWebURLs: [URL] = [],
    failedCount: Int = 0
  ) {
    self.importedDraftIDs = importedDraftIDs
    self.importedNoteIDs = importedNoteIDs
    self.importedWebURLs = importedWebURLs
    self.failedCount = failedCount
  }
}

public enum WorkbenchHeadlessInboxImportError: Error, LocalizedError, Equatable, Sendable {
  case unsupportedKind(String)
  case invalidWebURL
  case noteCreationFailed

  public var errorDescription: String? {
    switch self {
    case .unsupportedKind(let kind):
      return CoreL10n.format("暂存项类型不受支持：%@", kind)
    case .invalidWebURL:
      return CoreL10n.text("暂存的网页链接无效，无法导入。")
    case .noteCreationFailed:
      return CoreL10n.text("无法将暂存笔记写入本地资料库。")
    }
  }
}

/// Discovers and consumes items staged by external MCP / `--headless` clients
/// via `inbox.stage` under `<dataRoot>/HeadlessInbox/`.
public struct WorkbenchHeadlessInboxService: Sendable {
  public static let maximumEntryBytes = 2 * 1_024 * 1_024

  public init() {}

  public func pendingEntries(in inboxDirectoryURL: URL) -> [WorkbenchHeadlessInboxEntry] {
    let fileManager = FileManager.default
    var isDirectory: ObjCBool = false
    guard fileManager.fileExists(atPath: inboxDirectoryURL.path, isDirectory: &isDirectory),
      isDirectory.boolValue
    else { return [] }

    let candidates: [URL]
    do {
      candidates = try fileManager.contentsOfDirectory(
        at: inboxDirectoryURL,
        includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
        options: [.skipsHiddenFiles]
      )
    } catch {
      return []
    }

    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    var entries: [WorkbenchHeadlessInboxEntry] = []

    for url in candidates where url.pathExtension.lowercased() == "json" {
      do {
        let values = try url.resourceValues(
          forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
          (values.fileSize ?? 0) <= Self.maximumEntryBytes
        else { continue }
        let data = try BoundedFileReader.data(at: url, maximumByteCount: Self.maximumEntryBytes)
        let item = try decoder.decode(WorkbenchHeadlessStagedInboxItem.self, from: data)
        entries.append(WorkbenchHeadlessInboxEntry(fileURL: url, item: item))
      } catch {
        continue
      }
    }

    return entries.sorted {
      if $0.item.stagedAt != $1.item.stagedAt { return $0.item.stagedAt < $1.item.stagedAt }
      return $0.item.itemID.uuidString < $1.item.itemID.uuidString
    }
  }

  public func removeEntry(at fileURL: URL) throws {
    let fileManager = FileManager.default
    guard fileManager.fileExists(atPath: fileURL.path) else { return }
    try fileManager.removeItem(at: fileURL)
  }
}

extension WorkbenchStore {
  public var headlessInboxDirectoryURL: URL {
    WorkbenchDataRootLayout(
      rootURL: persistenceStore.persistence.fileURL.deletingLastPathComponent()
    ).headlessInboxURL
  }

  public func pendingHeadlessInboxEntries() -> [WorkbenchHeadlessInboxEntry] {
    WorkbenchHeadlessInboxService().pendingEntries(in: headlessInboxDirectoryURL)
  }

  @discardableResult
  public func importHeadlessInboxEntry(
    _ entry: WorkbenchHeadlessInboxEntry,
    webURLImporter: (@MainActor (URL, String?, [String]) async throws -> Void)? = nil
  ) async throws -> WorkbenchHeadlessInboxImportOutcome {
    let item = entry.item
    let service = WorkbenchHeadlessInboxService()

    switch item.kind {
    case "draft":
      guard !isPersistenceRecoveryWriteProtected else {
        throw WorkspaceExchangeError.unavailable
      }
      let targetProfile =
        item.profileID.flatMap { id in profiles.first(where: { $0.id == id }) }
        ?? activeProfile
      let isGeneral = targetProfile.purpose == .generalDraftBackup
      let resolvedTitle =
        item.title.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        ?? CoreL10n.text("未命名草稿")
      var created = createDraftWithContent(
        title: resolvedTitle,
        summary: "",
        bodyMarkdown: item.bodyMarkdown,
        tags: item.tags,
        categories: [],
        asGeneralDraft: isGeneral,
        targetProfile: targetProfile,
        selectCreatedDraft: true
      )
      if item.isPrivate && !created.isGeneralDraft {
        created.visibility = .private
        updateDraft(created)
      }
      guard flushPendingChanges() else {
        throw WorkspaceExchangeError.unavailable
      }
      try service.removeEntry(at: entry.fileURL)
      return .draft(created.id)

    case "note":
      let resolvedTitle =
        item.title.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        ?? item.bodyMarkdown.components(separatedBy: .newlines)
        .first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        .map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(48)) }
        ?? CoreL10n.text("外部暂存笔记")
      var tags = item.tags
      if item.isPrivate && !tags.contains("private") {
        tags.append("private")
      }
      let sourceURL = item.url.flatMap(URL.init(string:))
      let note = KnowledgeNote(
        id: item.itemID,
        title: resolvedTitle,
        tags: tags,
        sourceURL: sourceURL,
        markdown: item.bodyMarkdown
      )
      guard let saved = await knowledge.createNote(note) else {
        throw WorkbenchHeadlessInboxImportError.noteCreationFailed
      }
      try service.removeEntry(at: entry.fileURL)
      return .note(saved.id)

    case "webURL":
      guard let rawURL = item.url, let parsedURL = URL(string: rawURL),
        let scheme = parsedURL.scheme?.lowercased(), scheme == "https" || scheme == "http",
        parsedURL.host?.isEmpty == false
      else {
        throw WorkbenchHeadlessInboxImportError.invalidWebURL
      }
      if let webURLImporter {
        try await webURLImporter(parsedURL, item.title.nilIfEmpty, item.tags)
      } else {
        let fallbackTitle =
          item.title.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
          ?? parsedURL.host
          ?? parsedURL.absoluteString
        let bookmarkNote = KnowledgeNote(
          id: item.itemID,
          title: fallbackTitle,
          tags: item.tags,
          sourceURL: parsedURL,
          markdown: item.bodyMarkdown.trimmedForPublishing.nilIfEmpty ?? parsedURL.absoluteString
        )
        guard await knowledge.createNote(bookmarkNote) != nil else {
          throw WorkbenchHeadlessInboxImportError.noteCreationFailed
        }
      }
      try service.removeEntry(at: entry.fileURL)
      return .webURL(parsedURL)

    default:
      throw WorkbenchHeadlessInboxImportError.unsupportedKind(item.kind)
    }
  }

  public func importAllPendingHeadlessInboxEntries(
    webURLImporter: (@MainActor (URL, String?, [String]) async throws -> Void)? = nil
  ) async -> WorkbenchHeadlessInboxImportSummary {
    let entries = pendingHeadlessInboxEntries()
    var summary = WorkbenchHeadlessInboxImportSummary()
    for entry in entries {
      do {
        switch try await importHeadlessInboxEntry(entry, webURLImporter: webURLImporter) {
        case .draft(let id):
          summary.importedDraftIDs.append(id)
        case .note(let id):
          summary.importedNoteIDs.append(id)
        case .webURL(let url):
          summary.importedWebURLs.append(url)
        }
      } catch {
        summary.failedCount += 1
      }
    }
    return summary
  }
}
