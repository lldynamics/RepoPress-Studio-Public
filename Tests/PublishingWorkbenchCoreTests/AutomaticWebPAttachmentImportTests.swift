import CoreGraphics
import Foundation
import ImageIO
import PublishingDomainContracts
import UniformTypeIdentifiers
import XCTest

@testable import PublishingWorkbenchCore

@MainActor
final class AutomaticWebPAttachmentImportTests: XCTestCase {
  func testResultRoundsAndBoundsSavedPercentage() {
    let attachment = DraftAttachment(
      originalFilename: "image.webp",
      relativePublishPath: "/images/image.webp",
      repositoryPath: "static/images/image.webp"
    )

    let result = WorkbenchStore.AutomaticWebPAttachmentImportResult(
      attachment: attachment,
      wasConvertedToWebP: true,
      originalByteSize: 1_000,
      finalByteSize: 277
    )

    XCTAssertEqual(result.savedBytes, 723)
    XCTAssertEqual(result.savedPercentage, 72)
  }

  func testAlreadyWebPImportKeepsProfileDerivedPathAndManagedCopy() async throws {
    let root = try TestWorkbenchFactory.temporaryDirectoryURL(
      prefix: "AutomaticWebPAttachmentImport"
    )
    defer { try? FileManager.default.removeItem(at: root) }
    let sourceURL = root.appendingPathComponent("ready.webp")
    try Data("existing-webp".utf8).write(to: sourceURL)
    let fileStore = ManagedAttachmentFileStore(
      rootDirectoryURL: root.appendingPathComponent("Managed", isDirectory: true)
    )
    let store = try TestWorkbenchFactory.makeStore()
    let draft = ArticleDraft(
      siteProfileID: store.activeProfileID,
      title: "WebP",
      date: fixedDate(),
      slug: "webp"
    )

    let result = try await store.makeAutomaticWebPAttachment(
      from: sourceURL,
      draft: draft,
      fileStore: fileStore
    )

    XCTAssertFalse(result.wasConvertedToWebP)
    XCTAssertEqual(result.attachment.repositoryPath, "static/images/2026/ready.webp")
    XCTAssertEqual(result.attachment.relativePublishPath, "/images/2026/ready.webp")
    XCTAssertEqual(result.originalByteSize, result.finalByteSize)
    XCTAssertTrue(
      FileManager.default.fileExists(
        atPath: try XCTUnwrap(result.attachment.sourceFilePath)
      )
    )
  }

  func testPNGImportConvertsToWebPAndRemovesManagedOriginal() async throws {
    guard SiteImageWorkbenchService.supportsWebPEncoding else {
      throw XCTSkip("Current test environment has no WebP encoder.")
    }
    let root = try TestWorkbenchFactory.temporaryDirectoryURL(
      prefix: "AutomaticWebPAttachmentConversion"
    )
    defer { try? FileManager.default.removeItem(at: root) }
    let sourceURL = root.appendingPathComponent("diagram.png")
    try writeTestImage(at: sourceURL, width: 180, height: 120, type: .png)
    let managedRoot = root.appendingPathComponent("Managed", isDirectory: true)
    let fileStore = ManagedAttachmentFileStore(rootDirectoryURL: managedRoot)
    let store = try TestWorkbenchFactory.makeStore()
    let draft = ArticleDraft(
      siteProfileID: store.activeProfileID,
      title: "Diagram",
      date: fixedDate(),
      slug: "diagram"
    )

    let result = try await store.makeAutomaticWebPAttachment(
      from: sourceURL,
      draft: draft,
      fileStore: fileStore
    )

    XCTAssertTrue(result.wasConvertedToWebP)
    XCTAssertEqual(result.attachment.originalFilename, "diagram.webp")
    XCTAssertEqual(result.attachment.repositoryPath, "static/images/2026/diagram.webp")
    XCTAssertEqual(result.attachment.relativePublishPath, "/images/2026/diagram.webp")
    let finalURL = URL(fileURLWithPath: try XCTUnwrap(result.attachment.sourceFilePath))
    XCTAssertEqual(finalURL.pathExtension, "webp")
    XCTAssertTrue(FileManager.default.fileExists(atPath: finalURL.path))
    let remainingFiles = try FileManager.default.contentsOfDirectory(
      at: finalURL.deletingLastPathComponent(),
      includingPropertiesForKeys: nil
    ).filter { !$0.lastPathComponent.hasPrefix(".") }
    XCTAssertEqual(remainingFiles.count, 1)
    XCTAssertEqual(
      remainingFiles.first?.resolvingSymlinksInPath(),
      finalURL.resolvingSymlinksInPath()
    )
  }

  func testConversionFailureCleansManagedAttachmentDirectory() async throws {
    let root = try TestWorkbenchFactory.temporaryDirectoryURL(
      prefix: "AutomaticWebPAttachmentFailure"
    )
    defer { try? FileManager.default.removeItem(at: root) }
    let sourceURL = root.appendingPathComponent("invalid.png")
    try Data("not-an-image".utf8).write(to: sourceURL)
    let managedRoot = root.appendingPathComponent("Managed", isDirectory: true)
    let fileStore = ManagedAttachmentFileStore(rootDirectoryURL: managedRoot)
    let store = try TestWorkbenchFactory.makeStore()
    let draft = ArticleDraft(
      siteProfileID: store.activeProfileID,
      title: "Invalid",
      date: fixedDate(),
      slug: "invalid"
    )

    do {
      _ = try await store.makeAutomaticWebPAttachment(
        from: sourceURL,
        draft: draft,
        fileStore: fileStore
      )
      XCTFail("Expected invalid raster conversion to fail.")
    } catch {
      let contents = try FileManager.default.contentsOfDirectory(
        at: managedRoot,
        includingPropertiesForKeys: nil
      )
      XCTAssertTrue(contents.isEmpty)
    }
  }

  func testSequentialImportsReserveEarlierResultsAndOtherDraftWebPPaths() async throws {
    guard SiteImageWorkbenchService.supportsWebPEncoding else {
      throw XCTSkip("Current test environment has no WebP encoder.")
    }
    let root = try TestWorkbenchFactory.temporaryDirectoryURL(prefix: "AutomaticWebPCollisions")
    defer { try? FileManager.default.removeItem(at: root) }
    let jpgURL = root.appendingPathComponent("cover.jpg")
    let pngURL = root.appendingPathComponent("cover.png")
    try writeTestImage(at: jpgURL, width: 32, height: 24, type: .jpeg)
    try writeTestImage(at: pngURL, width: 32, height: 24, type: .png)
    let jpgBytes = try Data(contentsOf: jpgURL)
    let pngBytes = try Data(contentsOf: pngURL)
    let fileStore = ManagedAttachmentFileStore(
      rootDirectoryURL: root.appendingPathComponent("Managed"))
    let store = try TestWorkbenchFactory.makeStore()
    let draft = ArticleDraft(
      siteProfileID: store.activeProfileID, title: "Import",
      date: fixedDate(), slug: "import")
    let existing = DraftAttachment(
      originalFilename: "cover.webp",
      relativePublishPath: "/images/2026/cover.webp",
      repositoryPath: "static/images/2026/cover.webp")
    let other = ArticleDraft(
      siteProfileID: store.activeProfileID, title: "Existing",
      date: fixedDate(), slug: "existing", attachments: [existing])
    store.setDrafts([draft, other])

    var reservationDraft = draft
    let first = try await store.makeAutomaticWebPAttachment(
      from: jpgURL,
      draft: reservationDraft, fileStore: fileStore)
    reservationDraft.attachments.append(first.attachment)
    let second = try await store.makeAutomaticWebPAttachment(
      from: pngURL,
      draft: reservationDraft, fileStore: fileStore)
    XCTAssertTrue(first.wasConvertedToWebP)
    XCTAssertTrue(second.wasConvertedToWebP)
    XCTAssertEqual(first.attachment.relativePublishPath, "/images/2026/cover-2.webp")
    XCTAssertEqual(second.attachment.relativePublishPath, "/images/2026/cover-3.webp")
    XCTAssertNoThrow(
      try store.validateImportedImageAttachments([first.attachment, second.attachment], for: draft))
    XCTAssertEqual(try Data(contentsOf: jpgURL), jpgBytes)
    XCTAssertEqual(try Data(contentsOf: pngURL), pngBytes)
    XCTAssertEqual(store.draft(for: draft.id)?.attachments.count, 0)
  }

  func testInsertionRejectsNewWorkspaceCollisionAndDuplicateImportedPaths() throws {
    let store = try TestWorkbenchFactory.makeStore()
    let draft = ArticleDraft(siteProfileID: store.activeProfileID, title: "Import", slug: "import")
    let converted = DraftAttachment(
      originalFilename: "cover.webp",
      relativePublishPath: "/images/cover.webp", repositoryPath: "static/images/cover.webp")
    store.setDrafts([draft])
    XCTAssertNoThrow(try store.validateImportedImageAttachments([converted], for: draft))
    var duplicate = converted
    duplicate.id = UUID()
    XCTAssertThrowsError(
      try store.validateImportedImageAttachments([converted, duplicate], for: draft))
    let other = ArticleDraft(
      siteProfileID: store.activeProfileID, title: "New", slug: "new",
      attachments: [duplicate])
    store.setDrafts([draft, other])
    XCTAssertThrowsError(try store.validateImportedImageAttachments([converted], for: draft))
    XCTAssertEqual(store.draft(for: draft.id)?.attachments.count, 0)
  }

  func testExistingWebPImportRejectsCollisionAndCleansOnlyItsManagedCopy() async throws {
    let root = try TestWorkbenchFactory.temporaryDirectoryURL(
      prefix: "AutomaticExistingWebPCollision")
    defer { try? FileManager.default.removeItem(at: root) }
    let sourceURL = root.appendingPathComponent("ready.webp")
    let sourceData = Data("original-webp".utf8)
    try sourceData.write(to: sourceURL)
    let managedRoot = root.appendingPathComponent("Managed")
    let fileStore = ManagedAttachmentFileStore(rootDirectoryURL: managedRoot)
    let store = try TestWorkbenchFactory.makeStore()
    let draft = ArticleDraft(
      siteProfileID: store.activeProfileID, title: "Import",
      date: fixedDate(), slug: "import")
    let existing = DraftAttachment(
      originalFilename: "ready.webp",
      relativePublishPath: "/images/2026/ready.webp",
      repositoryPath: "static/images/2026/ready.webp")
    let other = ArticleDraft(
      siteProfileID: store.activeProfileID, title: "Existing", slug: "existing",
      attachments: [existing])
    store.setDrafts([draft, other])
    do {
      _ = try await store.makeAutomaticWebPAttachment(
        from: sourceURL, draft: draft, fileStore: fileStore)
      XCTFail("Expected an existing WebP destination to reject the import")
    } catch ImageWorkbenchError.conflictingImagePath {
      // The managed copy is discarded; the user's original and existing article stay intact.
    }
    XCTAssertEqual(try Data(contentsOf: sourceURL), sourceData)
    XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: managedRoot.path).isEmpty)
    XCTAssertEqual(store.draft(for: other.id)?.attachments, [existing])
    XCTAssertEqual(store.draft(for: draft.id)?.attachments, [])
  }

  private func fixedDate() -> Date {
    var components = DateComponents()
    components.calendar = Calendar(identifier: .gregorian)
    components.timeZone = TimeZone(secondsFromGMT: 0)
    components.year = 2026
    components.month = 8
    components.day = 27
    return components.date!
  }

  private func writeTestImage(
    at url: URL,
    width: Int,
    height: Int,
    type: UTType
  ) throws {
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    for index in stride(from: 0, to: pixels.count, by: 4) {
      pixels[index] = UInt8((index / 4) % 251)
      pixels[index + 1] = UInt8((index / 7) % 239)
      pixels[index + 2] = UInt8((index / 11) % 227)
      pixels[index + 3] = 255
    }
    guard
      let context = CGContext(
        data: &pixels,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      ),
      let image = context.makeImage(),
      let destination = CGImageDestinationCreateWithURL(
        url as CFURL,
        type.identifier as CFString,
        1,
        nil
      )
    else {
      throw CocoaError(.fileWriteUnknown)
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else {
      throw CocoaError(.fileWriteUnknown)
    }
  }
}
