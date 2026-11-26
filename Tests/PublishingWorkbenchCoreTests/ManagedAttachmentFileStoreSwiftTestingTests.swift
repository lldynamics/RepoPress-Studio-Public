import Foundation
import Testing

@testable import PublishingWorkbenchCore

struct ManagedAttachmentFileStoreSwiftTestingTests {
  @Test
  func discardRemovesManagedFileAndEmptyAttachmentDirectory() throws {
    let temporaryRoot = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: temporaryRoot) }
    let sourceURL = temporaryRoot.appendingPathComponent("source.jpg")
    try Data("attachment".utf8).write(to: sourceURL)
    let managedRoot = temporaryRoot.appendingPathComponent("Managed", isDirectory: true)
    let store = ManagedAttachmentFileStore(rootDirectoryURL: managedRoot)
    let attachmentID = UUID()
    let storedURL = try store.storeFile(at: sourceURL, attachmentID: attachmentID)

    try store.discardStoredFile(at: storedURL)

    #expect(!FileManager.default.fileExists(atPath: storedURL.path))
    #expect(!FileManager.default.fileExists(atPath: storedURL.deletingLastPathComponent().path))
  }

  @Test
  func discardRemovesManagedFileWhenRootHasNoDirectoryHint() throws {
    let temporaryRoot = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: temporaryRoot) }
    let sourceURL = temporaryRoot.appendingPathComponent("source.jpg")
    try Data("attachment".utf8).write(to: sourceURL)
    let managedRoot = temporaryRoot.appendingPathComponent("Managed", isDirectory: false)
    let store = ManagedAttachmentFileStore(rootDirectoryURL: managedRoot)
    let storedURL = try store.storeFile(at: sourceURL, attachmentID: UUID())

    try store.discardStoredFile(at: storedURL)

    #expect(!FileManager.default.fileExists(atPath: storedURL.path))
    #expect(!FileManager.default.fileExists(atPath: storedURL.deletingLastPathComponent().path))
    #expect(FileManager.default.fileExists(atPath: sourceURL.path))
  }

  @Test
  func discardLeavesFilesOutsideExactRootUntouched() throws {
    let temporaryRoot = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: temporaryRoot) }
    let managedRoot = temporaryRoot.appendingPathComponent("Managed", isDirectory: false)
    let store = ManagedAttachmentFileStore(rootDirectoryURL: managedRoot)
    let sibling = temporaryRoot.appendingPathComponent("Managed-other", isDirectory: true)
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
      .appendingPathComponent("image.jpg", isDirectory: false)
    let nested = managedRoot.appendingPathComponent("nested", isDirectory: true)
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
      .appendingPathComponent("image.jpg", isDirectory: false)
    for url in [sibling, nested] {
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data("untouched".utf8).write(to: url)
      try store.discardStoredFile(at: url)
      #expect(try Data(contentsOf: url) == Data("untouched".utf8))
    }
  }

  @Test
  func discardRejectsNonFileURLWithMatchingPath() throws {
    let temporaryRoot = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: temporaryRoot) }
    let managedRoot = temporaryRoot.appendingPathComponent("Managed", isDirectory: true)
    let managedFile = managedRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
      .appendingPathComponent("image.jpg", isDirectory: false)
    try FileManager.default.createDirectory(
      at: managedFile.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("untouched".utf8).write(to: managedFile)
    var components = URLComponents()
    components.scheme = "https"
    components.host = "example.invalid"
    components.path = managedFile.path
    let nonFileURL = try #require(components.url)

    try ManagedAttachmentFileStore(rootDirectoryURL: managedRoot).discardStoredFile(at: nonFileURL)

    #expect(try Data(contentsOf: managedFile) == Data("untouched".utf8))
  }

  @Test
  func discardTreatsMissingManagedFileAsIdempotent() throws {
    let temporaryRoot = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: temporaryRoot) }
    let attachmentDirectory =
      temporaryRoot
      .appendingPathComponent("Managed", isDirectory: true)
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(
      at: attachmentDirectory,
      withIntermediateDirectories: true
    )
    let missingURL = attachmentDirectory.appendingPathComponent("missing.jpg")
    let store = ManagedAttachmentFileStore(
      rootDirectoryURL: temporaryRoot.appendingPathComponent("Managed", isDirectory: true)
    )

    try store.discardStoredFile(at: missingURL)

    #expect(!FileManager.default.fileExists(atPath: attachmentDirectory.path))
  }

  private func makeTemporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(
      "ManagedAttachmentFileStoreSwiftTesting-\(UUID().uuidString)",
      isDirectory: true
    )
    try FileManager.default.createDirectory(
      at: url,
      withIntermediateDirectories: true
    )
    return url
  }
}
