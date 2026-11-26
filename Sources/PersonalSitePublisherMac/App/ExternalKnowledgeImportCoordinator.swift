import AppKit
import Combine
import Foundation
import PublishingCoreSupport
import PublishingKnowledgeCore
import PublishingWorkbenchCore

/// Receives user-initiated content from Shortcuts and the macOS Share extension.
/// The extension only stages bytes; the configured workbench owns every library write.
@MainActor
final class ExternalKnowledgeImportCoordinator: NSObject, ObservableObject {
  static let shared = ExternalKnowledgeImportCoordinator(
    isSharedInboxEnabled: SharedInboxAccessPolicy.isEnabled,
    inboxContainerURL: {
      FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier)
    }
  )

  static let appGroupIdentifier = "3H8UVVUCP3.com.jinfang.repopress.intake"
  static let notificationName = Notification.Name("com.jinfang.repopress.intake.ready")
  static let maximumFileByteCount = 50 * 1_024 * 1_024
  static let maximumTextByteCount = 1 * 1_024 * 1_024
  static let maximumURLByteCount = 16_384
  static let maximumManifestByteCount = maximumTextByteCount * 6 + 16_384

  typealias WebImportPreviewLoader =
    @MainActor (WorkbenchStore, URL) async throws -> KnowledgeImportPreview

  @Published private(set) var inboxError: String?
  @Published private(set) var failedInboxEntryNames: Set<String> = []
  let isSharedInboxEnabled: Bool
  private let inboxContainerURL: @MainActor () -> URL?
  private let rssVisibilityDefaults: UserDefaults
  private let webImportPreviewLoader: WebImportPreviewLoader
  private weak var workbenchStore: WorkbenchStore?
  private weak var rssReaderStore: RSSReaderStore?
  private(set) var drainTask: Task<Void, Never>?
  private var needsAnotherDrain = false
  private var folderSnapshotSubscription: AnyCancellable?

  init(
    isSharedInboxEnabled: Bool,
    inboxContainerURL: @escaping @MainActor () -> URL?,
    rssVisibilityDefaults: UserDefaults = .standard,
    webImportPreviewLoader: @escaping WebImportPreviewLoader = { store, url in
      try await store.knowledge.makeWebImportPreview(url: url)
    }
  ) {
    self.isSharedInboxEnabled = isSharedInboxEnabled
    self.inboxContainerURL = inboxContainerURL
    self.rssVisibilityDefaults = rssVisibilityDefaults
    self.webImportPreviewLoader = webImportPreviewLoader
    super.init()
    guard isSharedInboxEnabled else { return }
    DistributedNotificationCenter.default().addObserver(
      self,
      selector: #selector(inboxDidChange(_:)),
      name: Self.notificationName,
      object: nil
    )
  }

  deinit {
    DistributedNotificationCenter.default().removeObserver(self)
  }

  func install(store: WorkbenchStore, rssStore: RSSReaderStore? = nil) {
    guard isSharedInboxEnabled else { return }
    workbenchStore = store
    if let rssStore {
      rssReaderStore = rssStore
    }
    let containerLookup = inboxContainerURL
    SharedLibraryFolderSnapshotStore.writeSnapshot(
      folders: store.knowledge.folders,
      to: containerLookup()
    )
    folderSnapshotSubscription = store.knowledge.$folders
      .receive(on: RunLoop.main)
      .sink { folders in
        SharedLibraryFolderSnapshotStore.writeSnapshot(
          folders: folders,
          to: containerLookup()
        )
      }
    scheduleInboxDrain()
  }

  func setRSSReaderStore(_ rssStore: RSSReaderStore?) {
    self.rssReaderStore = rssStore
  }

  func scheduleInboxDrain() {
    guard isSharedInboxEnabled, workbenchStore != nil else { return }
    guard drainTask == nil else {
      needsAnotherDrain = true
      return
    }
    drainTask = Task { @MainActor in
      await drainInbox()
      drainTask = nil
      if needsAnotherDrain {
        needsAnotherDrain = false
        scheduleInboxDrain()
      }
    }
  }

  @objc private func inboxDidChange(_ notification: Notification) {
    scheduleInboxDrain()
  }

  @discardableResult
  func importWebURL(
    _ url: URL,
    preferredTitle: String? = nil,
    metadata: SharedInboxMetadata? = nil,
    sharedIdentity: KnowledgeSharedImportIdentity? = nil
  ) async throws -> String {
    guard url.scheme?.lowercased() == "https",
      url.host != nil,
      url.user == nil,
      url.password == nil,
      url.absoluteString.lengthOfBytes(using: .utf8) <= Self.maximumURLByteCount
    else {
      throw ExternalKnowledgeImportError.invalidWebURL
    }
    let store = try readyStore()
    let effectiveMeta = metadata ?? SharedInboxMetadata(title: preferredTitle)
    if let sharedIdentity,
      let receipt = try await store.knowledge.sharedImportReceipt(sharedIdentity)
    {
      return try await finishSharedImport(
        receipt, metadata: effectiveMeta, fallback: url.absoluteString, store: store)
    }
    let rawPreview = try await webImportPreviewLoader(store, url)
    let preview = ExternalKnowledgePostImportApplier.preparingPreview(
      rawPreview,
      metadata: effectiveMeta
    )
    let destination = effectiveMeta.resolvedDestination(in: store.knowledge.folders)
    if let sharedIdentity {
      let receipt = try await store.knowledge.commitSharedImport(
        preview, destination: destination, identity: sharedIdentity)
      return try await finishSharedImport(
        receipt, metadata: effectiveMeta, fallback: url.absoluteString, store: store)
    }
    let result = try await store.knowledge.commit(preview, destination: destination)
    try await ExternalKnowledgePostImportApplier.applyPostCommitMetadata(
      effectiveMeta,
      documentIDs: result.documentIDs,
      fallbackHighlightText: url.absoluteString,
      in: store.knowledge
    )
    store.selectSection(.library)
    return resultSummary(result)
  }

  func importFile(
    at fileURL: URL,
    displayName: String? = nil,
    metadata: SharedInboxMetadata? = nil,
    sharedIdentity: KnowledgeSharedImportIdentity? = nil,
    stagedData: Data? = nil
  ) async throws -> String {
    let safeName = try validatedFileName(displayName ?? fileURL.lastPathComponent)
    if let displayName {
      guard safeName == displayName,
        (safeName as NSString).pathExtension.lowercased()
          == (fileURL.lastPathComponent as NSString).pathExtension.lowercased()
      else { throw ExternalKnowledgeImportError.invalidInboxItem }
    }
    let store = try readyStore()
    let effectiveMeta = metadata ?? SharedInboxMetadata()
    if let sharedIdentity,
      let receipt = try await store.knowledge.sharedImportReceipt(sharedIdentity)
    {
      return try await finishSharedImport(
        receipt, metadata: effectiveMeta, fallback: safeName, store: store)
    }
    if stagedData != nil || safeName != fileURL.lastPathComponent {
      let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("RepoPressIntake-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: directory) }
      let namedURL = directory.appendingPathComponent(safeName, isDirectory: false)
      try await Task.detached(priority: .userInitiated) {
        if let stagedData {
          // This is the exact bounded snapshot whose bytes the receipt hashes.
          try stagedData.write(to: namedURL, options: .atomic)
        } else {
          try FileManager.default.copyItem(at: fileURL, to: namedURL)
        }
      }.value
      return try await importFile(
        at: namedURL, metadata: metadata, sharedIdentity: sharedIdentity)
    }
    let rawPreview = try await store.knowledge.makeImportPreview(sourceURL: fileURL)
    let preview = ExternalKnowledgePostImportApplier.preparingPreview(
      rawPreview,
      metadata: effectiveMeta
    )
    let destination = effectiveMeta.resolvedDestination(in: store.knowledge.folders)
    if let sharedIdentity {
      let receipt = try await store.knowledge.commitSharedImport(
        preview, destination: destination, identity: sharedIdentity)
      return try await finishSharedImport(
        receipt, metadata: effectiveMeta, fallback: fileURL.lastPathComponent, store: store)
    }
    let result = try await store.knowledge.commit(preview, destination: destination)
    try await ExternalKnowledgePostImportApplier.applyPostCommitMetadata(
      effectiveMeta,
      documentIDs: result.documentIDs,
      fallbackHighlightText: fileURL.lastPathComponent,
      in: store.knowledge
    )
    store.selectSection(.library)
    return resultSummary(result)
  }

  private func finishSharedImport(
    _ receipt: KnowledgeSharedImportReceipt,
    metadata: SharedInboxMetadata,
    fallback: String,
    store: WorkbenchStore
  ) async throws -> String {
    guard let target = receipt.targets.first else {
      throw ExternalKnowledgeImportError.invalidInboxItem
    }
    let annotation = metadata.annotation.map {
      KnowledgeAnnotation(
        id: receipt.identity.inboxID,
        documentID: target.documentID,
        revisionID: target.revisionID,
        locator: String(localized: "系统分享速存"),
        highlightedText: String((metadata.title ?? fallback).prefix(400)),
        note: $0)
    }
    try await store.knowledge.finishSharedImport(
      receipt.identity, tags: metadata.tags, annotation: annotation,
      useDocumentTitle: metadata.title == nil)
    store.selectSection(.library)
    return resultSummary(receipt.result)
  }

  @discardableResult
  func importRSSSubscriptionURL(
    _ url: URL,
    preferredTitle: String? = nil,
    folderName: String? = nil
  ) async throws -> String {
    guard let validatedURL = WorkbenchShortcutRequest.validatedFeedSubscriptionURL(url) else {
      throw ExternalKnowledgeImportError.invalidWebURL
    }
    guard let rssStore = rssReaderStore else {
      throw ExternalKnowledgeImportError.dataRootUnavailable
    }
    let feedID = try rssStore.addFeed(
      url: validatedURL,
      title: preferredTitle,
      folder: folderName
    )
    if let workbenchStore,
      WorkspaceModuleVisibility.load(defaults: rssVisibilityDefaults).rssEnabled
    {
      workbenchStore.selectSection(.rss)
    }
    WorkbenchShortcutCoordinator.shared.enqueue(
      .openRSSArticle(articleID: nil, feedID: feedID)
    )
    await rssStore.refresh(feedID: feedID)
    return String(localized: "已添加 RSS 订阅。")
  }

  @discardableResult
  func importFile(data: Data, fileName: String) async throws -> String {
    guard !data.isEmpty, data.count <= Self.maximumFileByteCount else {
      throw ExternalKnowledgeImportError.fileLimitExceeded
    }
    let safeName = try validatedFileName(fileName)
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("RepoPressIntake-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let fileURL = directory.appendingPathComponent(safeName, isDirectory: false)
    try data.write(to: fileURL, options: .atomic)
    return try await importFile(at: fileURL)
  }

  @discardableResult
  func importNote(title: String, text: String) async throws -> String {
    try await importNote(title: title, text: text, id: UUID())
  }

  private func importNote(
    title: String,
    text: String,
    id: UUID,
    metadata: SharedInboxMetadata? = nil
  ) async throws -> String {
    let normalizedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !normalizedText.isEmpty,
      normalizedText.lengthOfBytes(using: .utf8) <= Self.maximumTextByteCount
    else {
      throw ExternalKnowledgeImportError.invalidNote
    }
    let store = try readyStore()
    let effectiveMeta = metadata ?? SharedInboxMetadata(title: title)
    let normalizedTitle = (effectiveMeta.title ?? title).trimmingCharacters(
      in: .whitespacesAndNewlines
    )
    let displayTitle =
      normalizedTitle.isEmpty
      ? (normalizedText.components(separatedBy: .newlines).first ?? String(localized: "灵感备忘"))
      : normalizedTitle
    let note = KnowledgeNote(
      id: id,
      title: String(displayTitle.prefix(200)),
      tags: effectiveMeta.tags,
      markdown: normalizedText
    )
    let successMessage = String(localized: "已保存到 RepoPress 资料库。")
    if let metadata {
      let annotation = metadata.annotation.map {
        KnowledgeAnnotation(
          id: id,
          documentID: id,
          locator: String(localized: "系统分享速存"),
          highlightedText: String(normalizedText.prefix(400)).trimmingCharacters(
            in: .whitespacesAndNewlines),
          note: $0)
      }
      let inserted = try await store.knowledge.acceptSharedNote(
        note,
        folderID: metadata.isUnfiled ? nil : metadata.folderID,
        folderName: metadata.isUnfiled ? nil : metadata.folderName,
        annotation: annotation)
      if inserted { store.selectSection(.library) }
      return successMessage
    }
    guard await store.knowledge.createNote(note) != nil else {
      throw ExternalKnowledgeImportError.libraryWriteFailed(
        store.knowledge.lastError ?? String(localized: "笔记无法保存到资料库。")
      )
    }
    store.selectSection(.library)
    return successMessage
  }

  private func readyStore() throws -> WorkbenchStore {
    guard let workbenchStore else {
      throw ExternalKnowledgeImportError.dataRootUnavailable
    }
    return workbenchStore
  }

  func discardFailedInboxEntries() {
    guard isSharedInboxEnabled else { return }
    let targetNames = failedInboxEntryNames
    guard !targetNames.isEmpty else {
      inboxError = nil
      return
    }
    guard let container = inboxContainerURL() else {
      inboxError = String(localized: "系统共享暂存区不可用。请检查 RepoPress 的 App Group 签名。")
      return
    }
    let fileManager = FileManager.default
    let inboxURL = container.appendingPathComponent("Inbox", isDirectory: true).standardizedFileURL
    var remainingFailures: Set<String> = []
    var deletionFailure: String?

    for name in targetNames.sorted() {
      guard !name.isEmpty, name != ".", name != "..", !name.contains("/") else { continue }
      let entryURL = inboxURL.appendingPathComponent(name, isDirectory: true).standardizedFileURL
      guard entryURL.deletingLastPathComponent().path == inboxURL.path else { continue }
      guard fileManager.fileExists(atPath: entryURL.path) else { continue }
      do {
        try fileManager.removeItem(at: entryURL)
      } catch {
        remainingFailures.insert(name)
        if deletionFailure == nil {
          deletionFailure = String(
            format: String(localized: "无法移除异常共享暂存项：%@"),
            error.localizedDescription
          )
        }
      }
    }

    failedInboxEntryNames = remainingFailures
    inboxError = deletionFailure
    if deletionFailure == nil {
      scheduleInboxDrain()
    }
  }

  private func drainInbox() async {
    guard isSharedInboxEnabled else { return }
    let fileManager = FileManager.default
    guard let container = inboxContainerURL() else {
      failedInboxEntryNames = []
      inboxError = String(localized: "系统共享暂存区不可用。请检查 RepoPress 的 App Group 签名。")
      return
    }
    let inboxURL = container.appendingPathComponent("Inbox", isDirectory: true)
    let entryURLs: [URL]
    do {
      entryURLs = try fileManager.contentsOfDirectory(
        at: inboxURL,
        includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
        options: [.skipsHiddenFiles]
      ).sorted { $0.lastPathComponent < $1.lastPathComponent }
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
      failedInboxEntryNames = []
      inboxError = nil
      return
    } catch {
      failedInboxEntryNames = []
      inboxError = String(
        format: String(localized: "无法读取系统共享暂存区：%@"),
        error.localizedDescription
      )
      return
    }
    guard !entryURLs.isEmpty else {
      failedInboxEntryNames = []
      inboxError = nil
      return
    }
    var firstFailure: String?
    var failedNames: Set<String> = []
    for entryURL in entryURLs {
      do {
        try await importInboxEntry(at: entryURL, under: container)
        try fileManager.removeItem(at: entryURL)
      } catch ExternalKnowledgeImportError.dataRootUnavailable {
        if firstFailure == nil {
          firstFailure = String(
            format: String(localized: "系统共享资料待导入：%@"),
            ExternalKnowledgeImportError.dataRootUnavailable.localizedDescription
          )
        }
      } catch {
        // Keep the staged bytes for a later retry; never acknowledge a failed
        // library write by silently deleting the only copy.
        failedNames.insert(entryURL.lastPathComponent)
        if firstFailure == nil {
          firstFailure = String(
            format: String(localized: "系统共享资料待导入：%@"),
            error.localizedDescription
          )
        }
      }
    }
    failedInboxEntryNames = failedNames
    inboxError = firstFailure
  }

  static func readInboxManifestData(at entryURL: URL, under containerURL: URL) throws -> Data {
    try BoundedFileReader.data(
      relativePath: "Inbox/\(entryURL.lastPathComponent)/manifest.json",
      under: containerURL,
      maximumByteCount: maximumManifestByteCount
    )
  }

  private func importInboxEntry(at entryURL: URL, under containerURL: URL) async throws {
    let values = try entryURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
    guard values.isDirectory == true, values.isSymbolicLink != true,
      let noteID = UUID(uuidString: entryURL.lastPathComponent)
    else {
      throw ExternalKnowledgeImportError.invalidInboxItem
    }
    let manifestURL = entryURL.appendingPathComponent("manifest.json", isDirectory: false)
    let manifestValues = try manifestURL.resourceValues(forKeys: [
      .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
    ])
    guard manifestValues.isRegularFile == true, manifestValues.isSymbolicLink != true,
      (manifestValues.fileSize ?? 0) <= Self.maximumManifestByteCount
    else {
      throw ExternalKnowledgeImportError.invalidInboxItem
    }
    let manifestData = try Self.readInboxManifestData(at: entryURL, under: containerURL)
    let manifest = try JSONDecoder().decode(InboxManifest.self, from: manifestData)
    guard manifest.version == 1 else {
      throw ExternalKnowledgeImportError.invalidInboxItem
    }
    let metadata = SharedInboxMetadata(
      title: manifest.title,
      tags: manifest.tags,
      folderIDString: manifest.folderID,
      folderName: manifest.folderName,
      isUnfiled: manifest.unfiled,
      annotation: manifest.annotation
    )
    switch manifest.kind {
    case .webURL:
      guard let rawURL = manifest.url,
        let url = URL(string: rawURL)
      else { throw ExternalKnowledgeImportError.invalidWebURL }
      let identity: KnowledgeSharedImportIdentity?
      if metadata.annotation != nil {
        identity = try await Self.sharedImportIdentity(inboxID: noteID, manifest: manifestData)
      } else {
        identity = nil
      }
      try await importWebURL(
        url, preferredTitle: manifest.title, metadata: metadata, sharedIdentity: identity)
    case .rssSubscription:
      guard let rawURL = manifest.url,
        let url = URL(string: rawURL)
      else { throw ExternalKnowledgeImportError.invalidWebURL }
      _ = try await importRSSSubscriptionURL(
        url,
        preferredTitle: manifest.title,
        folderName: manifest.folderName
      )
    case .note:
      guard let text = manifest.text else {
        throw ExternalKnowledgeImportError.invalidNote
      }
      _ = try await importNote(
        title: manifest.title ?? "",
        text: text,
        id: noteID,
        metadata: metadata
      )
    case .file:
      guard let storedFileName = manifest.storedFileName ?? manifest.fileName else {
        throw ExternalKnowledgeImportError.invalidInboxItem
      }
      let safeName = try validatedFileName(storedFileName)
      guard safeName == storedFileName else {
        throw ExternalKnowledgeImportError.invalidInboxItem
      }
      let fileURL = entryURL.appendingPathComponent(safeName, isDirectory: false)
      let fileValues = try fileURL.resourceValues(
        forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
      )
      guard fileValues.isRegularFile == true, fileValues.isSymbolicLink != true,
        let byteCount = fileValues.fileSize,
        byteCount > 0,
        byteCount <= Self.maximumFileByteCount
      else { throw ExternalKnowledgeImportError.fileLimitExceeded }
      let identity: KnowledgeSharedImportIdentity?
      let stagedData: Data?
      if metadata.annotation != nil {
        let relativePath = "Inbox/\(entryURL.lastPathComponent)/\(safeName)"
        let maximumByteCount = Self.maximumFileByteCount
        let payload = try await Task.detached(priority: .userInitiated) {
          try BoundedFileReader.data(
            relativePath: relativePath, under: containerURL, maximumByteCount: maximumByteCount)
        }.value
        guard !payload.isEmpty else { throw ExternalKnowledgeImportError.fileLimitExceeded }
        stagedData = payload
        identity = try await Self.sharedImportIdentity(
          inboxID: noteID, manifest: manifestData, fileData: payload)
      } else {
        identity = nil
        stagedData = nil
      }
      _ = try await importFile(
        at: fileURL, displayName: manifest.fileName, metadata: metadata,
        sharedIdentity: identity, stagedData: stagedData)
    }
  }
}
