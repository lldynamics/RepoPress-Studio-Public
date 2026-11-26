import Foundation
import XCTest

@testable import PublishingKnowledgeCore

final class KnowledgeBackupSourceTests: XCTestCase {
  func testMissingSourceParentIsNotCreatedAndExistingBackupIsPreserved() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let source = fixture.root.appendingPathComponent("missing-parent/Knowledge")
    let service = KnowledgeLibraryService(rootURL: source)

    XCTAssertThrowsError(
      try service.createBackupSynchronously(at: fixture.backup, applicationVersion: "test")
    )

    XCTAssertFalse(FileManager.default.fileExists(atPath: source.deletingLastPathComponent().path))
    try assertExistingBackupIsPreserved(fixture)
  }

  func testMissingDatabaseInExistingDirectoryIsNotCreated() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let source = fixture.root.appendingPathComponent("Knowledge")
    try FileManager.default.createDirectory(at: source, withIntermediateDirectories: false)
    let marker = source.appendingPathComponent("source-marker.txt")
    try Data("keep source directory".utf8).write(to: marker)
    let service = KnowledgeLibraryService(rootURL: source)

    XCTAssertThrowsError(
      try service.createBackupSynchronously(at: fixture.backup, applicationVersion: "test")
    )

    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: source.path), ["source-marker.txt"])
    XCTAssertEqual(try Data(contentsOf: marker), Data("keep source directory".utf8))
    try assertExistingBackupIsPreserved(fixture)
  }

  func testRemovedSourceRootIsNotRecreatedThroughCachedDatabase() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let source = fixture.root.appendingPathComponent("Knowledge")
    let service = KnowledgeLibraryService(rootURL: source)
    _ = try service.createFolder(name: "Previously committed")
    try FileManager.default.removeItem(at: source)

    XCTAssertThrowsError(
      try service.createBackupSynchronously(at: fixture.backup, applicationVersion: "test")
    )

    XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
    try assertExistingBackupIsPreserved(fixture)
  }

  func testExistingWALSourceBacksUpCommittedFoldersThroughReadOnlyConnection() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let source = fixture.root.appendingPathComponent("Knowledge")
    let writer = KnowledgeLibraryService(rootURL: source)
    let writerDatabase = try writer.database()
    try writerDatabase.execute("PRAGMA wal_autocheckpoint = 0;")
    _ = try writer.createFolder(name: "Committed first")
    _ = try writer.createFolder(name: "Committed second")
    let wal = source.appendingPathComponent("library.sqlite-wal")
    let walAttributes = try FileManager.default.attributesOfItem(atPath: wal.path)
    XCTAssertGreaterThan((walAttributes[.size] as? NSNumber)?.int64Value ?? 0, 0)
    let reader = KnowledgeLibraryService(rootURL: source)

    let preview = try reader.createBackupSynchronously(
      at: fixture.backup, applicationVersion: "test"
    )

    XCTAssertEqual(preview.folderCount, 2)
    let snapshot = try KnowledgeDatabase(
      readOnlyBackupURL: fixture.backup.appendingPathComponent("library.sqlite")
    )
    XCTAssertEqual(
      try snapshot.folders().map(\.name).sorted(),
      ["Committed first", "Committed second"]
    )
    XCTAssertEqual(try writer.folders().count, 2)
    withExtendedLifetime(writerDatabase) {}
  }

  private struct Fixture {
    let root: URL
    let backup: URL
  }

  private func makeFixture() throws -> Fixture {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "knowledge-backup-source-\(UUID().uuidString)", isDirectory: true
    )
    let backup = root.appendingPathComponent("existing.pslibrarybackup", isDirectory: true)
    try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: true)
    try Data("preserve existing backup".utf8).write(
      to: backup.appendingPathComponent("sentinel.txt")
    )
    return Fixture(root: root, backup: backup)
  }

  private func assertExistingBackupIsPreserved(
    _ fixture: Fixture, file: StaticString = #filePath, line: UInt = #line
  ) throws {
    XCTAssertEqual(
      try Data(contentsOf: fixture.backup.appendingPathComponent("sentinel.txt")),
      Data("preserve existing backup".utf8), file: file, line: line
    )
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: fixture.backup.path),
      ["sentinel.txt"], file: file, line: line
    )
    let temporaryPackages = try FileManager.default.contentsOfDirectory(atPath: fixture.root.path)
      .filter { $0.hasPrefix(".existing.pslibrarybackup.creating-") }
    XCTAssertEqual(temporaryPackages, [], file: file, line: line)
  }
}
