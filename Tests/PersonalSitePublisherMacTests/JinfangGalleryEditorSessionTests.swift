import Foundation
import PublishingDomainContracts
import XCTest

@testable import PersonalSitePublisherMac

@MainActor
final class JinfangGalleryEditorSessionTests: XCTestCase {
  func testAdjacentDropBothDirectionsAndMoveToEndAreEffective() {
    let model = makeSession()
    defer { model.close() }
    let ids = model.images.map(\.id)
    model.move(ids[0], to: ids[1])
    XCTAssertEqual(model.images.map(\.id), [ids[1], ids[0], ids[2]])
    model.move(ids[0], to: ids[1])
    XCTAssertEqual(model.images.map(\.id), ids)
    model.moveToEnd(ids[0])
    XCTAssertEqual(model.images.map(\.id), [ids[1], ids[2], ids[0]])
    model.move(ids[0], by: -1)
    XCTAssertEqual(model.images.map(\.id), [ids[1], ids[0], ids[2]])
    model.move(ids[1], by: -1)
    XCTAssertEqual(model.images.map(\.id), [ids[1], ids[0], ids[2]])
  }

  func testSessionCapturesFullBodyAndRejectsStaleRevision() {
    let model = makeSession()
    defer { model.close() }
    XCTAssertEqual(
      model.snapshot.fullBodyRange,
      NSRange(location: 0, length: (model.document.source as NSString).length))
    XCTAssertTrue(
      model.snapshot.matches(
        draftID: model.snapshot.draftID, bodyMarkdown: model.document.source, bodyRevision: 7,
        editorMetadataRevision: model.snapshot.editorMetadataRevision))
    XCTAssertFalse(
      model.snapshot.matches(
        draftID: model.snapshot.draftID, bodyMarkdown: model.document.source, bodyRevision: 8,
        editorMetadataRevision: model.snapshot.editorMetadataRevision))
    XCTAssertFalse(
      model.snapshot.matches(
        draftID: model.snapshot.draftID, bodyMarkdown: model.document.source, bodyRevision: 7,
        editorMetadataRevision: model.snapshot.editorMetadataRevision + 1))
  }

  func testBulkImportStagesEachNewReferenceAndCancelDiscardsOnce() async {
    var discarded: [UUID] = []
    let model = makeSession(discard: { discarded += $0.map(\.id) })
    model.importImages([
      URL(fileURLWithPath: "/tmp/new-one.png"), URL(fileURLWithPath: "/tmp/new-two.jpg"),
    ])
    await waitForImport(model)
    XCTAssertEqual(model.attachments.count, 2)
    XCTAssertEqual(model.images.count, 5)
    XCTAssertTrue(model.hasChanges)
    XCTAssertTrue((try? model.replacementBody())?.contains("![](/gallery/new-two.jpg)") == true)
    let staged = model.attachments.map(\.id)
    model.close()
    model.close()
    XCTAssertEqual(discarded, staged)
  }

  func testDuplicatePublicPathIsRejectedAndFailedFileDiscarded() async {
    var discarded: [UUID] = []
    let model = makeSession(discard: { discarded += $0.map(\.id) })
    model.importImages([
      URL(fileURLWithPath: "/tmp/same.png"), URL(fileURLWithPath: "/var/tmp/same.png"),
    ])
    await waitForImport(model)
    XCTAssertEqual(model.attachments.count, 1)
    XCTAssertEqual(model.images.count, 4)
    XCTAssertNotNil(model.message)
    XCTAssertEqual(discarded.count, 1)
    model.markApplied()
    model.close()
    XCTAssertEqual(discarded.count, 1)
  }

  func testAppliedImportsAreRetainedOnDismissal() async {
    var discarded: [UUID] = []
    let model = makeSession(discard: { discarded += $0.map(\.id) })
    model.importImages([URL(fileURLWithPath: "/tmp/retain.png")])
    await waitForImport(model)
    model.markApplied()
    model.close()
    XCTAssertTrue(discarded.isEmpty)
  }

  func testThumbnailUsesPublishedRouteAndColocatedBundlePrecedence() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "gallery-thumbnails-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    func file(_ path: String) throws -> URL {
      let url = root.appendingPathComponent(path)
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data([0]).write(to: url)
      return url.resolvingSymlinksInPath()
    }
    let published = try file("static/gallery/demo/blue%20orange.png")
    let sourcePath = "content/gallery/demo/index.md"
    XCTAssertEqual(
      JinfangGalleryEditorSession.repositoryThumbnailURL(
        reference: "blue%2520orange.png", sourcePath: sourcePath, publicRoute: "/gallery/demo/",
        root: root), published)
    let staticImage = try file("static/gallery/demo/blue orange.png")
    XCTAssertEqual(
      JinfangGalleryEditorSession.repositoryThumbnailURL(
        reference: "blue%20orange.png", sourcePath: sourcePath, publicRoute: "/gallery/demo/",
        root: root), staticImage)
    let colocated = try file("content/gallery/demo/blue orange.png")
    XCTAssertEqual(
      JinfangGalleryEditorSession.repositoryThumbnailURL(
        reference: "blue%20orange.png", sourcePath: sourcePath, publicRoute: "/gallery/demo/",
        root: root), colocated)
    XCTAssertEqual(
      JinfangGalleryEditorSession.repositoryThumbnailURL(
        reference: "/gallery/demo/blue%20orange.png", sourcePath: sourcePath,
        publicRoute: "/gallery/demo/", root: root), colocated
    )
    let unrelated = try file("static/unrelated.png")
    XCTAssertNil(
      JinfangGalleryEditorSession.repositoryThumbnailURL(
        reference: "unrelated.png", sourcePath: sourcePath, publicRoute: "/gallery/demo/",
        root: root))
    XCTAssertEqual(
      JinfangGalleryEditorSession.repositoryThumbnailURL(
        reference: "/unrelated.png", sourcePath: sourcePath, publicRoute: "/gallery/demo/",
        root: root), unrelated)
    let sibling = try file("static/gallery/sibling.png")
    XCTAssertEqual(
      JinfangGalleryEditorSession.repositoryThumbnailURL(
        reference: "../sibling.png", sourcePath: sourcePath, publicRoute: "/gallery/demo/",
        root: root), sibling)
    XCTAssertNil(
      JinfangGalleryEditorSession.repositoryThumbnailURL(
        reference: "https://example.com/unrelated.png", sourcePath: sourcePath,
        publicRoute: "/gallery/demo/", root: root))
    XCTAssertNil(
      JinfangGalleryEditorSession.repositoryThumbnailURL(
        reference: "../../../../etc/passwd", sourcePath: sourcePath, publicRoute: "/gallery/demo/",
        root: root))
    let reservedPath = "content/gallery/demo #?%/index.md"
    let reserved = try file("static/gallery/demo #?%/photo.png")
    XCTAssertEqual(
      JinfangGalleryEditorSession.repositoryThumbnailURL(
        reference: "photo.png", sourcePath: reservedPath, publicRoute: "/gallery/demo #?%/",
        root: root), reserved)

    let outside = root.deletingLastPathComponent().appendingPathComponent(
      "outside-gallery-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: outside) }
    try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
    try Data([1]).write(to: outside.appendingPathComponent("secret.png"))
    try FileManager.default.createSymbolicLink(
      at: root.appendingPathComponent("static/escape"), withDestinationURL: outside)
    XCTAssertNil(
      JinfangGalleryEditorSession.repositoryThumbnailURL(
        reference: "/escape/secret.png", sourcePath: sourcePath, publicRoute: "/gallery/demo/",
        root: root))
    try FileManager.default.createSymbolicLink(
      at: root.appendingPathComponent("content/gallery/linked"), withDestinationURL: outside)
    XCTAssertNil(
      JinfangGalleryEditorSession.repositoryThumbnailURL(
        reference: "secret.png", sourcePath: "content/gallery/linked/index.md",
        publicRoute: "/gallery/linked/", root: root))
    try FileManager.default.removeItem(at: root.appendingPathComponent("static"))
    try FileManager.default.createSymbolicLink(
      at: root.appendingPathComponent("static"), withDestinationURL: outside)
    XCTAssertNil(
      JinfangGalleryEditorSession.repositoryThumbnailURL(
        reference: "/secret.png", sourcePath: sourcePath, publicRoute: "/gallery/demo/", root: root)
    )
  }

  private func makeSession(discard: @escaping ([DraftAttachment]) -> Void = { _ in })
    -> JinfangGalleryEditorSession
  {
    let snapshot = JinfangGalleryEditorSnapshot(
      draftID: UUID(), title: "Synthetic gallery",
      bodyMarkdown: "Intro\n![a](a.png)\nBetween\n![b](b.png)\n![c](c.png)\nTail\n",
      bodyRevision: 7, editorMetadataRevision: 0)
    return JinfangGalleryEditorSession(
      snapshot: snapshot, originalAttachments: [], repositoryRootURL: nil,
      sourcePath: "content/gallery/demo/index.md", publicRoute: "/gallery/demo/",
      importAttachment: { url, _ in
        DraftAttachment(
          originalFilename: url.lastPathComponent,
          relativePublishPath: "/gallery/" + url.lastPathComponent,
          repositoryPath: "static/gallery/" + url.lastPathComponent, sourceFilePath: url.path)
      }, validateAttachments: { _, _ in },
      pathConflictError: {
        NSError(
          domain: "SyntheticGalleryPathConflict", code: 1, userInfo: [NSLocalizedDescriptionKey: $0]
        )
      },
      discardAttachments: discard, applyChanges: { _, _, _ in true })
  }

  private func waitForImport(_ model: JinfangGalleryEditorSession) async {
    for _ in 0..<1_000 {
      if !model.isImporting { return }
      await Task.yield()
    }
    XCTFail("Synthetic attachment import did not finish")
  }
}
