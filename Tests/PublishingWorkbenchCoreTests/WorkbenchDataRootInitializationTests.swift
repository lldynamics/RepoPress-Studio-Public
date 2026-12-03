import Foundation
import Testing

@testable import PublishingKnowledgeCore
@testable import PublishingWorkbenchCore

struct WorkbenchDataRootInitializationTests {
  @Test
  func initializesCompleteValidatedRootInsideSelectedEmptyFolder() throws {
    let parentURL = try makeTemporaryDirectory(prefix: "data-root-initialization")
    defer { try? FileManager.default.removeItem(at: parentURL) }
    let rootURL = parentURL.appendingPathComponent("selected-empty-folder", isDirectory: true)
    try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: false)
    let dataID = UUID()
    let createdAt = Date(timeIntervalSince1970: 1_700_000_000)

    let manifest = try WorkbenchDataRootManifestStore().initializeNewRoot(
      at: rootURL,
      appVersion: "0.31.0",
      dataID: dataID,
      createdAt: createdAt
    )
    let layout = WorkbenchDataRootLayout(rootURL: rootURL)

    #expect(manifest.dataID == dataID)
    #expect(manifest.createdAt == createdAt)
    #expect(
      manifest.components
        == WorkbenchDataRootComponent.allCases.sorted { $0.rawValue < $1.rawValue })
    #expect(WorkbenchDataRootInspector().probe(at: rootURL) == .existing(manifest))
    let snapshot = try #require(try WorkbenchPersistence(fileURL: layout.workbenchFileURL).load())
    #expect(snapshot.profiles.count == 1)
    #expect(snapshot.drafts.count == 1)

    let knowledgeInspection = try {
      let database = try KnowledgeDatabase(fileURL: layout.knowledgeDatabaseURL)
      return try database.inspectOpenDatabase()
    }()
    #expect(knowledgeInspection.documentCount == 0)
    #expect(knowledgeInspection.revisionCount == 0)
    let rssStatistics = try RSSReaderDatabase(fileURL: layout.rssReaderDatabaseURL).statistics()
    #expect(rssStatistics.feedCount == 0)
    #expect(rssStatistics.articleCount == 0)
    #expect(
      try layout.managedAttachmentsURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory
        == true)
    let stagingNames = try FileManager.default.contentsOfDirectory(atPath: rootURL.path)
      .filter { $0.contains("repopress-initialization") }
    #expect(stagingNames.isEmpty)
    let siblingStagingNames = try FileManager.default.contentsOfDirectory(atPath: parentURL.path)
      .filter { $0.contains(".initialization-") }
    #expect(siblingStagingNames.isEmpty)

    #expect(
      throws: WorkbenchDataRootInitializationError.rootIsNotNew(.existing(manifest))
    ) {
      try WorkbenchDataRootManifestStore().initializeNewRoot(
        at: rootURL,
        appVersion: "0.31.0"
      )
    }
  }

  @Test
  func initializesMissingRootAndRejectsNonEmptyUnownedFolder() throws {
    let parentURL = try makeTemporaryDirectory(prefix: "data-root-initialization-boundary")
    defer { try? FileManager.default.removeItem(at: parentURL) }
    let missingRootURL = parentURL.appendingPathComponent("missing", isDirectory: true)

    let manifest = try WorkbenchDataRootInitializer().initializeNewRoot(
      at: missingRootURL,
      appVersion: "test"
    )
    #expect(FileManager.default.fileExists(atPath: missingRootURL.path))
    #expect(WorkbenchDataRootInspector().probe(at: missingRootURL) == .existing(manifest))

    let unownedRootURL = parentURL.appendingPathComponent("unowned", isDirectory: true)
    try FileManager.default.createDirectory(at: unownedRootURL, withIntermediateDirectories: false)
    let keepURL = unownedRootURL.appendingPathComponent("keep.txt")
    try Data("keep".utf8).write(to: keepURL)
    #expect(
      throws: WorkbenchDataRootInitializationError.rootIsNotNew(
        .incompatible(.missingManifestForNonEmptyRoot)
      )
    ) {
      try WorkbenchDataRootInitializer().initializeNewRoot(
        at: unownedRootURL,
        appVersion: "test"
      )
    }
    #expect(try Data(contentsOf: keepURL) == Data("keep".utf8))
  }

  @Test
  func initializesExternalVolumeFolderContainingOnlyFileSystemMetadata() throws {
    let parentURL = try makeTemporaryDirectory(prefix: "data-root-external-metadata")
    defer { try? FileManager.default.removeItem(at: parentURL) }
    let rootURL = parentURL.appendingPathComponent("RepoPress Data", isDirectory: true)
    try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: false)
    let appleDoubleURL = rootURL.appendingPathComponent("._previous-stage")
    let finderMetadataURL = rootURL.appendingPathComponent(".DS_Store")
    try Data("apple-double".utf8).write(to: appleDoubleURL)
    try Data("finder".utf8).write(to: finderMetadataURL)

    let manifest = try WorkbenchDataRootInitializer().initializeNewRoot(
      at: rootURL,
      appVersion: "test"
    )

    #expect(WorkbenchDataRootInspector().probe(at: rootURL) == .existing(manifest))
    #expect(try Data(contentsOf: appleDoubleURL) == Data("apple-double".utf8))
    #expect(try Data(contentsOf: finderMetadataURL) == Data("finder".utf8))
  }

  @Test
  func bootstrapAndMigrationDoNotOverwriteBackupOrRecordStoreWithBlankWorkbenchJSON() throws {
    let parentURL = try makeTemporaryDirectory(prefix: "data-root-preserve-workbench-state")
    defer {
      do {
        try FileManager.default.removeItem(at: parentURL)
      } catch {}
    }

    let backupSourceURL = parentURL.appendingPathComponent("backup-source", isDirectory: true)
    let backupDestURL = parentURL.appendingPathComponent("backup-dest", isDirectory: true)
    try FileManager.default.createDirectory(at: backupSourceURL, withIntermediateDirectories: false)
    let backupSourceLayout = WorkbenchDataRootLayout(rootURL: backupSourceURL)
    let profile = SiteProfile.defaultProfile
    var preservedDraft = ArticleDraft.empty(profile: profile)
    preservedDraft.title = "Preserved Backup Draft"
    let snapshot = WorkbenchSnapshot(
      profiles: [profile],
      activeProfileID: profile.id,
      drafts: [preservedDraft],
      releaseRecords: []
    )
    let persistence = WorkbenchPersistence(fileURL: backupSourceLayout.workbenchFileURL)
    _ = try persistence.save(snapshot)
    #expect(
      FileManager.default.fileExists(atPath: backupSourceLayout.workbenchLastKnownGoodURL.path)
    )
    try FileManager.default.removeItem(at: persistence.fileURL)

    let backupResult = try WorkbenchDataRootMigrator().copyLegacyRoot(
      from: backupSourceURL,
      to: backupDestURL,
      appVersion: "test"
    )
    let backupDestLayout = WorkbenchDataRootLayout(rootURL: backupDestURL)
    #expect(!FileManager.default.fileExists(atPath: backupDestLayout.workbenchFileURL.path))
    #expect(
      FileManager.default.fileExists(atPath: backupDestLayout.workbenchLastKnownGoodURL.path)
    )
    let loadedBackup = try #require(
      try WorkbenchPersistence(fileURL: backupDestLayout.workbenchFileURL).load()
    )
    #expect(loadedBackup.drafts.first?.title == "Preserved Backup Draft")
    #expect(
      WorkbenchDataRootInspector().probe(at: backupDestURL) == .existing(backupResult.manifest)
    )

    let storeSourceURL = parentURL.appendingPathComponent("store-source", isDirectory: true)
    let storeDestURL = parentURL.appendingPathComponent("store-dest", isDirectory: true)
    try FileManager.default.createDirectory(at: storeSourceURL, withIntermediateDirectories: false)
    let storeSourceLayout = WorkbenchDataRootLayout(rootURL: storeSourceURL)
    try FileManager.default.createDirectory(
      at: storeSourceLayout.workbenchRecordStoreURL,
      withIntermediateDirectories: true
    )
    let sqliteData = Data("sqlite-record-store".utf8)
    try sqliteData.write(
      to: storeSourceLayout.workbenchRecordStoreURL.appendingPathComponent("records.sqlite")
    )

    let storeResult = try WorkbenchDataRootMigrator().copyLegacyRoot(
      from: storeSourceURL,
      to: storeDestURL,
      appVersion: "test"
    )
    let storeDestLayout = WorkbenchDataRootLayout(rootURL: storeDestURL)
    #expect(!FileManager.default.fileExists(atPath: storeDestLayout.workbenchFileURL.path))
    #expect(
      try Data(
        contentsOf: storeDestLayout.workbenchRecordStoreURL.appendingPathComponent("records.sqlite")
      ) == sqliteData
    )
    #expect(WorkbenchDataRootInspector().probe(at: storeDestURL) == .existing(storeResult.manifest))

    let stagedOnlyLayout = WorkbenchDataRootLayout(
      rootURL: parentURL.appendingPathComponent("staged-only", isDirectory: true)
    )
    try FileManager.default.createDirectory(
      at: stagedOnlyLayout.workbenchRecordStoreURL,
      withIntermediateDirectories: true
    )
    try sqliteData.write(
      to: stagedOnlyLayout.workbenchRecordStoreURL.appendingPathComponent("records.sqlite")
    )
    let initializer = WorkbenchDataRootInitializer()
    try initializer.bootstrapMissingComponents(in: stagedOnlyLayout, fileManager: .default)
    try initializer.validateCompleteRoot(stagedOnlyLayout)
    #expect(!FileManager.default.fileExists(atPath: stagedOnlyLayout.workbenchFileURL.path))
  }

  private func makeTemporaryDirectory(prefix: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    return url
  }
}
