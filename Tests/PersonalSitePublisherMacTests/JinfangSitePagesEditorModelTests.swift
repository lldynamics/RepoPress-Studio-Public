import Combine
import Foundation
import XCTest

@testable import PersonalSitePublisherMac

@MainActor
final class JinfangSitePagesEditorModelTests: XCTestCase {
  func testCreateSelectsDraftAndKeepsExistingDirtyBuffersForPreview() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let model = JinfangSitePagesEditorModel(repositoryRoot: fixture.root)
    model.refresh()
    let home = try XCTUnwrap(model.pages.first(where: { $0.kind == .home }))
    model.open(home)
    model.updateSource(fixture.home + "\nUnsaved home edit")
    XCTAssertTrue(model.createPage(title: "Synthetic new page", filename: "关于..新版.md"))
    let created = try XCTUnwrap(model.selectedDocument)
    XCTAssertEqual(created.page.relativePath, "content/关于..新版.md")
    XCTAssertEqual(model.newPageRoute(filename: "关于..新版.md"), created.page.route)
    XCTAssertTrue(created.page.isDraft)
    XCTAssertFalse(created.isDirty)
    XCTAssertEqual(model.documents[home.id]?.source, fixture.home + "\nUnsaved home edit")
    XCTAssertEqual(model.dirtyCount, 1)
    model.updateSource(created.source + "Synthetic preview body\n")
    let previewPage = try XCTUnwrap(model.saveForPreview())
    XCTAssertEqual(previewPage.id, created.page.id)
    XCTAssertTrue(previewPage.isDraft)
    XCTAssertTrue(
      try String(contentsOf: fixture.file(previewPage.relativePath), encoding: .utf8).contains(
        "Synthetic preview body"))
    XCTAssertEqual(
      try String(contentsOf: fixture.file(home.relativePath), encoding: .utf8), fixture.home)
  }

  func testCreateCollisionRetainsSelectionAndSource() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let model = JinfangSitePagesEditorModel(repositoryRoot: fixture.root)
    model.refresh()
    let selection = model.selection
    let source = model.selectedDocument?.source
    XCTAssertFalse(model.createPage(title: "Replacement", filename: "now.md"))
    XCTAssertNotNil(model.errorMessage)
    XCTAssertEqual(model.selection, selection)
    XCTAssertEqual(model.selectedDocument?.source, source)
    XCTAssertEqual(
      try String(contentsOf: fixture.file("content/now.md"), encoding: .utf8), fixture.now)
  }

  func testNavigationAndRefreshRetainEveryDirtyPage() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let model = JinfangSitePagesEditorModel(repositoryRoot: fixture.root)
    model.refresh()
    let home = try XCTUnwrap(model.pages.first(where: { $0.kind == .home }))
    let now = try XCTUnwrap(model.pages.first(where: { $0.route == "/now/" }))
    model.open(home)
    model.updateSource(fixture.home + "\nHome edit")
    model.open(now)
    model.updateSource(fixture.now + "\nNow edit")
    try fixture.write("content/about.md", "+++\ntitle = 'External addition'\n+++\nBody")
    model.refresh()
    XCTAssertEqual(model.selectedDocument?.source, fixture.now + "\nNow edit")
    XCTAssertTrue(model.pages.contains(where: { $0.route == "/about/" }))
    model.open(home)
    XCTAssertEqual(model.selectedDocument?.source, fixture.home + "\nHome edit")
    XCTAssertEqual(model.dirtyCount, 2)
    XCTAssertEqual(
      try String(contentsOf: fixture.file("content/_index.md"), encoding: .utf8), fixture.home)
  }

  func testSaveConflictPreventsPreviewAndPreservesBothVersions() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let model = JinfangSitePagesEditorModel(repositoryRoot: fixture.root)
    model.refresh()
    model.open(try XCTUnwrap(model.pages.first(where: { $0.route == "/now/" })))
    let edited = fixture.now + "\nUnsaved edit"
    let external = fixture.now + "\nExternal edit"
    model.updateSource(edited)
    try fixture.write("content/now.md", external)
    model.refresh()
    XCTAssertTrue(try XCTUnwrap(model.selectedDocument).externalChange)
    XCTAssertNil(model.saveForPreview())
    XCTAssertNotNil(model.errorMessage)
    XCTAssertEqual(model.selectedDocument?.source, edited)
    XCTAssertEqual(
      try String(contentsOf: fixture.file("content/now.md"), encoding: .utf8), external)
    model.reloadSelected()
    XCTAssertEqual(model.selectedDocument?.source, external)
    XCTAssertFalse(model.hasUnsavedChanges)
  }

  func testPreviewReturnsFreshSavedTitleAndDraftMetadata() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let model = JinfangSitePagesEditorModel(repositoryRoot: fixture.root)
    model.refresh()
    model.open(try XCTUnwrap(model.pages.first(where: { $0.route == "/now/" })))
    let edited = "+++\ntitle = 'Saved new title'\ndraft = true\n+++\n\nPreview body\n"
    model.updateSource(edited)
    let page = try XCTUnwrap(model.saveForPreview())
    XCTAssertEqual(page.title, "Saved new title")
    XCTAssertTrue(page.isDraft)
    XCTAssertEqual(model.selectedDocument?.page.title, "Saved new title")
    XCTAssertEqual(try Data(contentsOf: fixture.file("content/now.md")), Data(edited.utf8))
    XCTAssertFalse(model.hasUnsavedChanges)
  }

  func testCleanRefreshFollowsExternalEditAndSaveWritesExactBytes() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let model = JinfangSitePagesEditorModel(repositoryRoot: fixture.root)
    model.refresh()
    model.open(try XCTUnwrap(model.pages.first(where: { $0.route == "/now/" })))
    let external = "\u{FEFF}+++\r\ntitle = 'Now'\r\n+++\r\n\r\nBody\t \r\n"
    try fixture.write("content/now.md", external)
    model.refresh()
    XCTAssertEqual(Data(try XCTUnwrap(model.selectedDocument?.source).utf8), Data(external.utf8))
    let edited = external + "\r\nNew text \t\r\n"
    model.updateSource(edited)
    XCTAssertTrue(model.saveSelected())
    XCTAssertFalse(model.hasUnsavedChanges)
    XCTAssertEqual(try Data(contentsOf: fixture.file("content/now.md")), Data(edited.utf8))
  }

  func testCanonicalUnicodeDifferencesStayDirtyAndTriggerExternalConflict() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let composed = fixture.now + "\n\u{00E9}"
    let decomposed = fixture.now + "\ne\u{0301}"
    try fixture.write("content/now.md", composed)
    let model = JinfangSitePagesEditorModel(repositoryRoot: fixture.root)
    model.refresh()
    model.open(try XCTUnwrap(model.pages.first(where: { $0.route == "/now/" })))
    model.updateSource(decomposed)
    XCTAssertTrue(model.hasUnsavedChanges)
    model.updateSource(composed + "\nLocal edit")
    try fixture.write("content/now.md", decomposed)
    model.refresh()
    XCTAssertTrue(try XCTUnwrap(model.selectedDocument).externalChange)
    XCTAssertNil(model.saveForPreview())
  }

  func testDeletedDirtyPageStaysSelectableWhileCleanPageIsRemoved() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let model = JinfangSitePagesEditorModel(repositoryRoot: fixture.root)
    model.refresh()
    let now = try XCTUnwrap(model.pages.first(where: { $0.route == "/now/" }))
    model.open(now)
    model.updateSource(fixture.now + "\nKeep me")
    try FileManager.default.removeItem(at: fixture.file("content/now.md"))
    model.refresh()
    XCTAssertTrue(model.pages.contains(where: { $0.id == now.id }))
    XCTAssertEqual(model.selectedDocument?.source, fixture.now + "\nKeep me")
    XCTAssertFalse(model.saveAll())
    XCTAssertTrue(model.hasUnsavedChanges)
    try fixture.write("content/now.md", fixture.now)
    model.reloadSelected()
    try FileManager.default.removeItem(at: fixture.file("content/now.md"))
    model.refresh()
    XCTAssertFalse(model.pages.contains(where: { $0.id == now.id }))
    XCTAssertNil(model.documents[now.id])
  }

  func testStatusRowEditingChangesBufferUntilExplicitSave() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let model = JinfangSitePagesEditorModel(repositoryRoot: fixture.root)
    model.refresh()
    model.open(try XCTUnwrap(model.pages.first(where: { $0.route == "/now/" })))
    model.addStatusRow()
    model.setStatusLabel("Location", at: 0)
    model.setStatusValue("Synthetic place", at: 0)
    model.addStatusRow()
    model.removeStatusRow(at: 1)
    let source = try XCTUnwrap(model.selectedDocument?.source)
    XCTAssertEqual(model.statusRows?.count, 1)
    XCTAssertEqual(model.statusLabel(at: 0), "Location")
    XCTAssertEqual(model.statusValue(at: 0), "Synthetic place")
    let expected = fixture.now.replacingOccurrences(
      of: "status_rows = []",
      with: "status_rows = [\n  { label = \"Location\", value = \"Synthetic place\" },\n]")
    XCTAssertEqual(source, expected)
    XCTAssertTrue(model.hasUnsavedChanges)
    XCTAssertEqual(
      try String(contentsOf: fixture.file("content/now.md"), encoding: .utf8), fixture.now)
    XCTAssertTrue(model.saveSelected())
    let saved = try String(contentsOf: fixture.file("content/now.md"), encoding: .utf8)
    XCTAssertEqual(saved, expected)
  }

  func testWatcherReconcilesChangesDuringStartupWithoutDiscardingUnsavedText() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let model = JinfangSitePagesEditorModel(repositoryRoot: fixture.root)
    model.start()
    defer { model.stop() }
    model.open(try XCTUnwrap(model.pages.first(where: { $0.route == "/now/" })))
    model.updateSource(fixture.now + "\nIn progress")
    // The main actor has not yielded to the registration callback yet.
    let reconciled = expectation(description: "First scan after watcher registration")
    let observation = model.$pages.dropFirst().first().sink { pages in
      XCTAssertTrue(pages.contains { $0.route == "/opening/" })
      reconciled.fulfill()
    }
    defer { observation.cancel() }
    try fixture.write("content/opening.md", "+++\ntitle = 'During startup'\n+++\nBody")
    await fulfillment(of: [reconciled], timeout: 10)
    XCTAssertEqual(model.selectedDocument?.source, fixture.now + "\nIn progress")
    XCTAssertTrue(model.hasUnsavedChanges)
  }

  func testWatcherDiscoversExternalAdditionWithoutDiscardingUnsavedText() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let model = JinfangSitePagesEditorModel(repositoryRoot: fixture.root)
    model.start()
    defer { model.stop() }
    model.open(try XCTUnwrap(model.pages.first(where: { $0.route == "/now/" })))
    model.updateSource(fixture.now + "\nStill editing")
    let ready = expectation(description: "Watcher completed its initial reconciliation")
    let observation = model.$pages.dropFirst().first().sink { _ in ready.fulfill() }
    defer { observation.cancel() }
    await fulfillment(of: [ready], timeout: 10)
    try fixture.write("content/added.md", "+++\ntitle = 'Added externally'\n+++\nBody")
    for _ in 0..<60 {
      if model.pages.contains(where: { $0.route == "/added/" }) { break }
      try await Task.sleep(for: .milliseconds(50))
    }
    XCTAssertTrue(model.pages.contains(where: { $0.route == "/added/" }))
    XCTAssertEqual(model.selectedDocument?.source, fixture.now + "\nStill editing")
  }

  func testRepositoryReplacementCannotRebindDirtyDocumentOrOverwriteNewFile() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let model = JinfangSitePagesEditorModel(repositoryRoot: fixture.root)
    model.refresh()
    model.open(try XCTUnwrap(model.pages.first(where: { $0.route == "/now/" })))
    model.updateSource(fixture.now + "\nOld repository edit")
    let moved = fixture.root.appendingPathExtension("original")
    try FileManager.default.moveItem(at: fixture.root, to: moved)
    defer { try? FileManager.default.removeItem(at: moved) }
    try FileManager.default.createDirectory(
      at: fixture.file("content"), withIntermediateDirectories: true)
    let replacement = "+++\ntitle = 'Replacement'\n+++\nNew repository body"
    try fixture.write("content/now.md", replacement)
    model.refresh()
    XCTAssertEqual(model.selectedDocument?.source, fixture.now + "\nOld repository edit")
    XCTAssertNil(model.saveForPreview())
    XCTAssertEqual(try Data(contentsOf: fixture.file("content/now.md")), Data(replacement.utf8))
  }

  func testRepositoryReplacementEvictsCleanCachedSource() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let model = JinfangSitePagesEditorModel(repositoryRoot: fixture.root)
    model.refresh()
    model.open(try XCTUnwrap(model.pages.first(where: { $0.route == "/now/" })))
    let moved = fixture.root.appendingPathExtension("original")
    try FileManager.default.moveItem(at: fixture.root, to: moved)
    defer { try? FileManager.default.removeItem(at: moved) }
    try FileManager.default.createDirectory(
      at: fixture.file("content"), withIntermediateDirectories: true)
    let replacement = "+++\ntitle = 'Replacement'\n+++\nNew repository body"
    try fixture.write("content/now.md", replacement)
    model.refresh()
    XCTAssertEqual(model.selectedDocument?.source, replacement)
    XCTAssertEqual(model.selectedDocument?.page.title, "Replacement")
    XCTAssertFalse(model.hasUnsavedChanges)
  }

  private struct Fixture {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString, isDirectory: true)
    let home = "+++\ntitle = 'Synthetic home'\n+++\n\nHome body\n"
    let now = "+++\ntitle = 'Synthetic now'\n[extra]\nstatus_rows = []\n+++\n\nNow body\n"

    init() throws {
      try FileManager.default.createDirectory(
        at: root.appendingPathComponent("content"), withIntermediateDirectories: true)
      try write("content/_index.md", home)
      try write("content/now.md", now)
    }

    func file(_ path: String) -> URL { root.appendingPathComponent(path) }
    func write(_ path: String, _ source: String) throws {
      try Data(source.utf8).write(to: file(path), options: .atomic)
    }
    func remove() { try? FileManager.default.removeItem(at: root) }
  }
}
