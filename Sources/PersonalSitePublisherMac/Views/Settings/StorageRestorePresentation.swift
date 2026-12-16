import AppKit
import Foundation
import OSLog
import PublishingBackupCore
import PublishingKnowledgeCore
import PublishingWorkbenchCore
import SwiftUI

/// Each count uses the same population as the corresponding backup count,
/// including recycled library items and archived RSS articles.
struct RestoreContentCounts: Sendable {
  var drafts: Int
  var documents: Int
  var feeds: Int
  var articles: Int
  var records: Int
  var unreadable: Set<WorkspaceBackupCategory> = []

  @MainActor static func read(
    for content: StorageRestorePreview.Content, from data: WorkbenchDataManagementFeatureFacade
  ) async -> Self {
    let root = data.knowledge.rootURL
    let rssURL = data.rssDatabaseURL
    let categories: Set<WorkspaceBackupCategory>
    switch content {
    case .library: categories = [.knowledgeLibrary]
    case .workspace(let preview): categories = Set(preview.availableCategories)
    }
    let (documents, rss, unreadable) = await Task.detached(priority: .utility) {
      var unreadable: Set<WorkspaceBackupCategory> = []
      var documents = 0
      if categories.contains(.knowledgeLibrary) {
        do {
          documents = try KnowledgeLibraryService.restoreComparisonDocumentCount(rootURL: root)
        } catch {
          unreadable.insert(.knowledgeLibrary)
        }
      }
      var rss = (feeds: 0, articles: 0)
      if categories.contains(.rssReader) {
        do {
          guard let rssURL else { throw CocoaError(.fileReadNoSuchFile) }
          rss = try RSSReaderBackupService.liveCounts(at: rssURL)
        } catch {
          unreadable.insert(.rssReader)
        }
      }
      return (documents, rss, unreadable)
    }.value
    return Self(
      drafts: data.draftCount, documents: documents, feeds: rss.feeds,
      articles: rss.articles, records: data.operationRecordCount, unreadable: unreadable)
  }

  func risksClearing(_ category: WorkspaceBackupCategory, with backup: WorkspaceBackupPreview)
    -> Bool
  {
    switch category {
    case .workbench: drafts > 0 && backup.draftCount == 0
    case .knowledgeLibrary: documents > 0 && backup.knowledgeDocumentCount == 0
    case .rssReader:
      (feeds > 0 && backup.rssFeedCount == 0) || (articles > 0 && backup.rssArticleCount == 0)
    case .operationHistory: records > 0 && backup.operationRecordCount == 0
    }
  }

  func matches(_ other: Self, categories: Set<WorkspaceBackupCategory>) -> Bool {
    categories.allSatisfy { category in
      if unreadable.contains(category) || other.unreadable.contains(category) {
        return unreadable.contains(category) == other.unreadable.contains(category)
      }
      return switch category {
      case .workbench: drafts == other.drafts
      case .knowledgeLibrary: documents == other.documents
      case .rssReader: feeds == other.feeds && articles == other.articles
      case .operationHistory: records == other.records
      }
    }
  }

  static func initialSelection(_ preview: WorkspaceBackupSelectiveRestorePreview, current: Self?)
    -> Set<WorkspaceBackupCategory>
  {
    Set(
      preview.availableCategories.filter { category in
        current?.unreadable.contains(category) != true
          && current?.risksClearing(category, with: preview.backupPreview) != true
      })
  }

  static func comparison(current: Int, restored: Int) -> String {
    String(format: String(localized: "当前 %@ → 恢复后 %@"), current.formatted(), restored.formatted())
  }
}

final class StorageRestorePreview: Identifiable, Sendable {
  enum Content: Sendable {
    case library(KnowledgeLibraryBackupPreview)
    case workspace(WorkspaceBackupSelectiveRestorePreview)
  }

  let id = UUID()
  let content: Content
  let target: URL
  let current: RestoreContentCounts?
  private let downloadDirectory: URL?

  private init(
    content: Content, target: URL, current: RestoreContentCounts?, downloadDirectory: URL?
  ) {
    self.content = content
    self.target = target
    self.current = current
    self.downloadDirectory = downloadDirectory
  }

  deinit {
    if let downloadDirectory { try? FileManager.default.removeItem(at: downloadDirectory) }
  }

  @MainActor func prepare(
    in data: WorkbenchDataManagementFeatureFacade, categories: Set<WorkspaceBackupCategory>
  ) async throws -> StorageRestoreCommit {
    guard target == data.workspaceRestoreDirectory, let current,
      await current.matches(
        RestoreContentCounts.read(for: content, from: data), categories: categories)
    else {
      throw WorkspaceBackupError.stagingFailed(String(localized: "当前工作区的数量已变化，请关闭并重新预览。"))
    }
    let knowledgePendingURL = KnowledgeLibraryService.pendingRestoreURL(for: data.knowledge.rootURL)
    let workspacePendingURL = data.workspacePendingRestoreURL
    guard
      ![knowledgePendingURL, workspacePendingURL].contains(where: {
        FileManager.default.fileExists(atPath: $0.path)
      })
    else {
      throw WorkspaceBackupError.stagingFailed(String(localized: "已有待处理恢复包，请先完成或取消它"))
    }
    switch content {
    case .workspace(let workspace):
      let commit = StorageRestoreCommit(pendingURL: workspacePendingURL, workspaceDirectory: target)
      _ = try await data.stageSelectiveWorkspaceBackupRestore(
        preview: workspace, categories: categories, to: commit.stagingURL)
      return commit
    case .library(let library):
      let commit = StorageRestoreCommit(pendingURL: knowledgePendingURL, workspaceDirectory: target)
      guard
        await data.knowledge.stageRestore(
          from: library.backupURL, expectedPreview: library, to: commit.stagingURL)
      else {
        throw WorkspaceBackupError.stagingFailed(
          data.knowledge.lastError ?? String(localized: "恢复准备失败"))
      }
      return commit
    }
  }

  @MainActor static func inspect(
    _ url: URL, target: URL, data: WorkbenchDataManagementFeatureFacade? = nil,
    history: (scheduler: WorkspaceBackupScheduler, snapshot: WorkspaceBackupPreview)? = nil
  ) async throws -> StorageRestorePreview {
    let changed = WorkspaceBackupError.stagingFailed(
      String(localized: "自动快照已变化，请刷新列表后重新选择。"))
    if let history {
      guard history.snapshot.backupURL == url, history.scheduler.isCurrentSnapshot(history.snapshot)
      else { throw changed }
    }
    var downloadDirectory: URL?
    do {
      var local = url
      if try url.resourceValues(forKeys: [.isUbiquitousItemKey]).isUbiquitousItem == true {
        local = try await iCloudWorkspaceBackupStore().downloadToLocalStaging(url)
        downloadDirectory = local.deletingLastPathComponent()
      }
      let content: Content
      if local.pathExtension.lowercased() == "pslibrarybackup" {
        content = .library(
          try await KnowledgeLibraryService(rootURL: local).inspectBackup(at: local))
      } else {
        let version = WorkbenchLaunchCoordinator.currentApplicationVersion
        let package = local
        content = .workspace(
          try await Task.detached(priority: .utility) {
            try WorkspaceBackupService().inspectSelectiveRestore(
              at: package, currentApplicationVersion: version)
          }.value)
      }
      let current: RestoreContentCounts?
      if let data {
        current = await RestoreContentCounts.read(for: content, from: data)
      } else {
        current = nil
      }
      try Task.checkCancellation()
      if let history {
        // iCloud downloads use a different local URL. Compare the verified
        // manifest bytes, including all file digests, against the selected row.
        guard case .workspace(let reviewed) = content,
          history.scheduler.isCurrentSnapshot(history.snapshot),
          reviewed.backupPreview.manifestDigest == history.snapshot.manifestDigest
        else { throw changed }
      }
      return StorageRestorePreview(
        content: content, target: target, current: current, downloadDirectory: downloadDirectory)
    } catch {
      if let downloadDirectory { try? FileManager.default.removeItem(at: downloadDirectory) }
      throw error
    }
  }
}

struct StorageRestorePresentation: View {
  let preview: StorageRestorePreview
  var dataManagement: WorkbenchDataManagementFeatureFacade?
  let prepare: @MainActor (Set<WorkspaceBackupCategory>) async throws -> Void
  let onRestorePrepared: @MainActor () -> Void

  var body: some View {
    switch preview.content {
    case .library(let library):
      KnowledgeLibraryRestorePreviewView(
        preview: library, target: preview.target, currentCount: preview.current?.documents,
        currentCountUnreadable: preview.current?.unreadable.contains(.knowledgeLibrary) == true,
        prepare: { try await prepare([.knowledgeLibrary]) }, onRestorePrepared: onRestorePrepared)
    case .workspace(let contents):
      SelectiveWorkspaceBackupPreviewSheet(
        preview: contents, target: preview.target, current: preview.current,
        dataManagement: dataManagement, prepareRestore: prepare,
        onRestorePrepared: onRestorePrepared)
    }
  }
}

/// The startup path recognizes only the well-known pending package name.
/// A reviewed candidate is promoted there after safe termination succeeds.
struct StorageRestoreCommit: Sendable {
  let pendingURL: URL
  let stagingURL: URL
  let workspaceDirectory: URL

  init(pendingURL: URL, workspaceDirectory: URL) {
    self.pendingURL = pendingURL
    self.workspaceDirectory = workspaceDirectory
    stagingURL = pendingURL.deletingLastPathComponent()
      .appendingPathComponent(".RepoPress-ConfirmedRestore-\(UUID().uuidString)", isDirectory: true)
      .appendingPathExtension(pendingURL.pathExtension)
  }

  func promote() throws {
    try FileManager.default.moveItem(at: stagingURL, to: pendingURL)
  }

  static func discardStagedPackage(at url: URL) {
    do {
      try FileManager.default.removeItem(at: url)
    } catch let error as CocoaError
      where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile
    {
      return
    } catch {
      Logger(subsystem: "com.jinfang.PersonalSitePublisherMac", category: "WorkspaceRestore")
        .error("Restore staging cleanup failed: \(error.localizedDescription, privacy: .private)")
    }
  }
}

@MainActor
final class StorageRestoreExitRequest: ObservableObject {
  @Published private(set) var isPending = false
  private var isPreparing = false
  private var commit: StorageRestoreCommit?

  func prepare(_ operation: () async throws -> StorageRestoreCommit) async throws {
    guard !isPreparing, commit == nil else {
      throw WorkspaceBackupError.stagingFailed(String(localized: "已有待处理恢复包，请先完成或取消它"))
    }
    isPreparing = true
    defer { isPreparing = false }
    commit = try await operation()
    isPending = true
  }

  func finish(mayExit: Bool, currentTarget: URL?) throws {
    guard let commit else { return }
    self.commit = nil
    isPending = false
    if mayExit {
      do {
        guard currentTarget == commit.workspaceDirectory else {
          throw WorkspaceBackupError.stagingFailed(
            String(localized: "当前工作区的数量已变化，请关闭并重新预览。"))
        }
        try commit.promote()
        return
      } catch {
        discard(commit)
        throw error
      }
    }
    discard(commit)
  }

  func cancel() {
    guard let commit else { return }
    self.commit = nil
    isPending = false
    discard(commit)
  }

  private func discard(_ commit: StorageRestoreCommit) {
    Task.detached(priority: .utility) {
      StorageRestoreCommit.discardStagedPackage(at: commit.stagingURL)
    }
  }
}

/// An exit request belongs to a particular sheet and is consumed only after it dismisses.
struct RestoreExitAfterSheetDismissal {
  enum Sheet: Equatable {
    case restorePreview
    case dataTask
  }

  private var pendingSheet: Sheet?

  var isPending: Bool { pendingSheet != nil }

  mutating func request(after sheet: Sheet) {
    guard pendingSheet == nil else { return }
    pendingSheet = sheet
  }

  mutating func consumeDismissal(of sheet: Sheet) -> Bool {
    guard pendingSheet == sheet else { return false }
    pendingSheet = nil
    return true
  }

  @MainActor static func terminateApplication() {
    NSApp.terminate(nil)
  }
}
