import XCTest

@testable import PublishingWorkbenchCore

final class SiteProfileRepositoryPathTests: XCTestCase {
  func testResolvesLocalRepositoryRootFromStoredPath() throws {
    let rootURL = try makeTemporaryDirectory()
    defer {
      try? FileManager.default.removeItem(at: rootURL)
    }

    var profile = SiteProfile.defaultProfile
    profile.localRepositoryRootPath =
      rootURL
      .appendingPathComponent("nested/../", isDirectory: true)
      .path

    XCTAssertEqual(
      profile.resolvedLocalRepositoryRootURL?.standardizedFileURL.path,
      rootURL.standardizedFileURL.path)

    let resolvedPath = try XCTUnwrap(
      profile.withLocalRepositoryRootAccess { url in
        url.standardizedFileURL.path
      }
    )
    XCTAssertEqual(resolvedPath, rootURL.standardizedFileURL.path)
  }

  func testRememberLocalRepositoryRootAlwaysStoresReadablePath() throws {
    let rootURL = try makeTemporaryDirectory()
    defer {
      try? FileManager.default.removeItem(at: rootURL)
    }

    var profile = SiteProfile.defaultProfile
    XCTAssertTrue(profile.rememberLocalRepositoryRoot(rootURL))

    XCTAssertEqual(profile.localRepositoryRootPath, rootURL.standardizedFileURL.path)
    XCTAssertEqual(
      profile.resolvedLocalRepositoryRootURL?.standardizedFileURL.path,
      rootURL.standardizedFileURL.path)
  }

  private func makeTemporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "PersonalSitePublisherMacPathTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }
}

final class JinfangSitePageServiceTests: XCTestCase {
  private let service = JinfangSitePageService()

  func testDiscoversOnlySitePagesAndKeepsSourceIdentitySeparateFromRoute() throws {
    let root = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let documents = [
      "_index.md": "title = 'Home'",
      "about.md": "title = 'About'\nslug = 'ignored'\npath = 'also-ignored'",
      "index.md": "title = 'Root index'",
      "关于 我%?#/index.md": "title = 'Leaf'",
      "posts/_index.md": "title = 'Articles'",
      "posts/2026/_index.md": "title = 'Year'",
      "notes/_index.md": "title = 'Notes'",
      "projects/_index.md": "title = 'Projects'",
      "gallery/_index.md": "title = 'Gallery'",
      "unknown/_index.md": "title = 'Not a supported section'",
      "private/secret.md": "title = 'Private'",
      ".hidden.md": "title = 'Hidden'",
      "._junk.md": "title = 'Junk'",
      "nested/about/index.md": "title = 'Too deep'",
    ]
    for (path, metadata) in documents { try write(document(metadata), path: path, root: root) }
    // Invalid UTF-8 formal articles prove discovery does not import article bodies.
    try write(Data([0xFF]), path: "posts/2026/article.md", root: root)
    try write(Data([0xFF]), path: "posts/2026/bundle/index.md", root: root)
    try write(Data([0xFF]), path: "notes/2026-01-01/index.md", root: root)
    try FileManager.default.createSymbolicLink(
      at: root.appendingPathComponent("content/linked.md"),
      withDestinationURL: root.appendingPathComponent("content/about.md"))

    let pages = try service.discover(in: root)
    XCTAssertEqual(pages.count, 9)
    XCTAssertEqual(pages.first?.kind, .home)
    XCTAssertEqual(pages.first?.route, "/")
    let about = try XCTUnwrap(pages.first { $0.relativePath == "content/about.md" })
    XCTAssertEqual(about.id, "content/about.md")
    XCTAssertEqual(about.route, "/about/")
    XCTAssertEqual(about.title, "About")
    XCTAssertEqual(pages.first { $0.relativePath == "content/index.md" }?.route, "/index/")
    XCTAssertEqual(
      pages.first { $0.title == "Leaf" }?.route, "/%E5%85%B3%E4%BA%8E%20%E6%88%91%25%3F%23/")
    XCTAssertEqual(pages.first { $0.title == "Year" }?.kind, .year)
  }

  func testDraftPagesRemainEditableAndInheritedSectionDraftsEnablePreview() throws {
    let root = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    try write(document("title = 'New page'\ndraft = true"), path: "new.md", root: root)
    try write(document("draft = true"), path: "posts/_index.md", root: root)
    try write(document("title = 'Year'"), path: "posts/2026/_index.md", root: root)
    let pages = try service.discover(in: root)
    XCTAssertEqual(pages.count, 3)
    XCTAssertTrue(pages.allSatisfy(\.isDraft))
    let page = try XCTUnwrap(pages.first { $0.title == "New page" })
    XCTAssertTrue(try service.read(page, in: root).contains("draft = true"))
  }

  func testPrivateAndUnlistedMetadataAndPrivateSectionDescendantsAreExcluded() throws {
    let root = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    for (name, metadata) in [
      "private": "private = true",
      "private-string": "private = ' PRIVATE '",
      "visibility": "visibility = 'private'",
      "unlisted": "visibility = 'unlisted'",
      "extra": "[extra]\nprivate = true",
      "dotted": "extra.visibility = 'private'",
      "inline": "extra = { visibility = 'private' }",
      "inline-escaped": #"extra = { visibility = "\u0070rivate" }"#,
      "quoted": "'extra'.'visibility' = 'private'",
      "multiline": "visibility = \"\"\"\nprivate\"\"\"",
      "multiline-literal": "visibility = '''\nprivate'''",
    ] { try write(document(metadata), path: name + ".md", root: root) }
    try write(
      document("title = 'Visible'\nprivate = false\n# visibility = 'private'"), path: "visible.md",
      root: root)
    try write(document("visibility = 'private'"), path: "posts/_index.md", root: root)
    try write(document("title = 'Hidden year'"), path: "posts/2026/_index.md", root: root)
    let pages = try service.discover(in: root)
    XCTAssertEqual(pages.map(\.title), ["Visible"])
  }

  func testExistingSelectionCannotReadANewlyPrivateAncestor() throws {
    let root = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let original = document("title = 'Year'")
    try write(original, path: "posts/2026/_index.md", root: root)
    let page = try XCTUnwrap(service.discover(in: root).first)
    try write(document("[extra]\nvisibility = 'private'"), path: "posts/_index.md", root: root)
    XCTAssertThrowsError(try service.read(page, in: root))
    XCTAssertThrowsError(
      try service.save(original + "new", for: page, in: root, original: original))
    XCTAssertEqual(
      try Data(contentsOf: root.appendingPathComponent(page.relativePath)), Data(original.utf8))
  }

  func testRoutesNormalizeUnicodeWithoutChangingSourceFilename() throws {
    let root = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    try write(document("title = 'Unicode'"), path: "cafe\u{0301}.md", root: root)
    let page = try XCTUnwrap(service.discover(in: root).first)
    XCTAssertEqual(page.route, "/caf%C3%A9/")
    XCTAssertEqual(Array(page.relativePath.utf8), Array("content/cafe\u{0301}.md".utf8))
    XCTAssertEqual(try service.read(page, in: root), document("title = 'Unicode'"))
  }

  func testDoubleDotsInPageAndBundleNamesRoundTripToTheirOriginalFiles() throws {
    let root = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let original = document("title = 'Original'")
    let changed = document("title = 'Updated'", body: "Edited in place")
    let cases = [
      ("关于..新版.md", "/%E5%85%B3%E4%BA%8E..%E6%96%B0%E7%89%88/"),
      ("release..notes/index.md", "/release..notes/"),
    ]
    for (path, _) in cases { try write(original, path: path, root: root) }
    let pages = try service.discover(in: root)
    XCTAssertEqual(pages.count, cases.count)
    for (path, route) in cases {
      let page = try XCTUnwrap(pages.first { $0.relativePath == "content/" + path })
      XCTAssertEqual(page.route, route)
      let source = try service.read(page, in: root)
      XCTAssertEqual(source, original)
      try service.save(changed, for: page, in: root, original: source)
      XCTAssertEqual(
        try Data(contentsOf: root.appendingPathComponent("content/" + path)), Data(changed.utf8))
    }
    XCTAssertEqual(try service.discover(in: root).map(\.title), ["Updated", "Updated"])
  }

  func testDoubleDotComponentAndAbsolutePathsRemainInvalid() throws {
    let root = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let writer = LocalPublishPreviewService()
    for path in ["..", "../page.md", "content/../page.md", "content/..", "/content/page.md"] {
      XCTAssertNil(writer.destinationURL(rootURL: root, repositoryPath: path), path)
    }
  }

  func testUntouchedRawTextPreservesBOMCRLFUnknownMetadataAndFileIdentity() throws {
    let root = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let original =
      "\u{FEFF}+++\r\ntitle = 'Original'\r\ncustom = { keep = true }\r\n+++\r\n\r\n# Body  \r\n"
    try write(original, path: "about.md", root: root)
    let page = try XCTUnwrap(service.discover(in: root).first)
    let url = root.appendingPathComponent(page.relativePath)
    let before =
      try FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? NSNumber
    let read = try service.read(page, in: root)
    XCTAssertEqual(Data(read.utf8), Data(original.utf8))
    try service.save(read, for: page, in: root, original: read)
    XCTAssertEqual(try Data(contentsOf: url), Data(original.utf8))
    XCTAssertEqual(
      try FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? NSNumber,
      before)
  }

  func testSaveUpdatesOnlyOriginalPathAndRetainsRawFormatting() throws {
    let root = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let original =
      "\u{FEFF}+++\r\ntitle = 'Original'\r\ncustom = { keep = true }\r\n+++\r\n\r\nBody\r\n"
    try write(original, path: "about.md", root: root)
    try write(document("title = 'Other'"), path: "other.md", root: root)
    let page = try XCTUnwrap(
      service.discover(in: root).first { $0.relativePath == "content/about.md" })
    let changed = original.replacingOccurrences(of: "Original", with: "Changed") + "More\r\n"
    try service.save(changed, for: page, in: root, original: original)
    XCTAssertEqual(
      try Data(contentsOf: root.appendingPathComponent(page.relativePath)), Data(changed.utf8))
    XCTAssertEqual(try service.discover(in: root).first { $0.id == page.id }?.title, "Changed")
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: root.appendingPathComponent("content/Changed.md").path)
    )
    XCTAssertEqual(
      try Data(contentsOf: root.appendingPathComponent("content/other.md")),
      Data(document("title = 'Other'").utf8))
    XCTAssertFalse(
      try FileManager.default.contentsOfDirectory(atPath: root.path).contains {
        $0.hasPrefix(".repopress-local-publish")
      })
  }

  func testExternalChangesIncludingCanonicallyEquivalentUnicodeBlockSave() throws {
    let root = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let original = document("title = 'About'", body: "café")
    try write(original, path: "about.md", root: root)
    let page = try XCTUnwrap(service.discover(in: root).first)
    let external = document("title = 'About'", body: "cafe\u{0301}")
    XCTAssertEqual(original, external)  // Swift String equality folds canonical equivalents.
    try write(external, path: "about.md", root: root)
    XCTAssertThrowsError(
      try service.save(original + "new", for: page, in: root, original: original))
    XCTAssertEqual(
      try Data(contentsOf: root.appendingPathComponent(page.relativePath)), Data(external.utf8))
  }

  func testDeletedFileCannotBeRecreatedEvenForAnUnchangedSave() throws {
    let root = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let original = document("title = 'About'")
    try write(original, path: "about.md", root: root)
    let page = try XCTUnwrap(service.discover(in: root).first)
    let url = root.appendingPathComponent(page.relativePath)
    try FileManager.default.removeItem(at: url)
    XCTAssertThrowsError(try service.save(original, for: page, in: root, original: original))
    XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
  }

  func testReplacedRootAndSymlinkedSourceAreRejected() throws {
    let root = try fixture()
    let displaced = root.appendingPathExtension("original")
    defer {
      try? FileManager.default.removeItem(at: root)
      try? FileManager.default.removeItem(at: displaced)
    }
    let original = document("title = 'About'")
    try write(original, path: "about.md", root: root)
    let page = try XCTUnwrap(service.discover(in: root).first)
    try FileManager.default.moveItem(at: root, to: displaced)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try write(original, path: "about.md", root: root)
    XCTAssertThrowsError(try service.read(page, in: root))
    XCTAssertThrowsError(
      try service.save(original + "new", for: page, in: root, original: original))
    let replacementPage = try XCTUnwrap(service.discover(in: root).first)
    let url = root.appendingPathComponent(replacementPage.relativePath)
    try FileManager.default.removeItem(at: url)
    try FileManager.default.createSymbolicLink(
      at: url, withDestinationURL: displaced.appendingPathComponent(page.relativePath))
    XCTAssertThrowsError(try service.read(replacementPage, in: root))
    XCTAssertThrowsError(
      try service.save(original + "new", for: replacementPage, in: root, original: original))
    XCTAssertEqual(
      try Data(contentsOf: displaced.appendingPathComponent(page.relativePath)), Data(original.utf8)
    )
  }

  func testCreatesDraftWithEscapedTitleAndEncodedRouteWithoutTouchingExistingFiles() throws {
    let root = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let existing = Data(document("title = 'Unchanged'").utf8)
    let existingURL = root.appendingPathComponent("content/existing.md")
    try write(existing, path: "existing.md", root: root)
    let title = "  Synthetic \"title\" \\ path\nSecond line  "
    let page = try service.create(title: title, filename: "关于..新版.md", in: root)
    XCTAssertEqual(page.relativePath, "content/关于..新版.md")
    XCTAssertEqual(page.route, "/%E5%85%B3%E4%BA%8E..%E6%96%B0%E7%89%88/")
    XCTAssertEqual(page.title, title.trimmingCharacters(in: .whitespacesAndNewlines))
    XCTAssertTrue(page.isDraft)
    let source = try service.read(page, in: root)
    XCTAssertTrue(source.contains("draft = true\n"))
    XCTAssertTrue(source.contains(#"title = "Synthetic \"title\" \\ path\u000ASecond line""#))
    let discovered = try XCTUnwrap(service.discover(in: root).first { $0.id == page.id })
    XCTAssertEqual(discovered.title, page.title)
    XCTAssertTrue(discovered.isDraft)
    XCTAssertEqual(try Data(contentsOf: existingURL), existing)
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["content"])
  }

  func testRejectsInvalidFilenameAndEmptyTitleWithoutWriting() throws {
    let root = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    for filename in [
      "", ".md", "../escape.md", "nested/page.md", "nested\\page.md", "/page.md",
      ".hidden.md", "_index.md", "_INDEX.md", "page.txt", " page.md", "page.md ", "a\n.md",
      "a:b.md",
    ] {
      XCTAssertThrowsError(
        try service.create(title: "Synthetic", filename: filename, in: root), filename)
    }
    XCTAssertThrowsError(try service.create(title: " \n ", filename: "valid.md", in: root))
    XCTAssertTrue(
      try FileManager.default.contentsOfDirectory(
        atPath: root.appendingPathComponent("content").path
      ).isEmpty)
  }

  func testRejectsExistingFileBundleAndDanglingSymlinkWithoutReplacingAnything() throws {
    let root = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let existing = root.appendingPathComponent("content/existing.md")
    try write("Existing bytes", path: "existing.md", root: root)
    try FileManager.default.createDirectory(
      at: root.appendingPathComponent("content/bundle"), withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
      atPath: root.appendingPathComponent("content/linked.md").path,
      withDestinationPath: "missing.md")
    try FileManager.default.createSymbolicLink(
      atPath: root.appendingPathComponent("content/linked-route").path,
      withDestinationPath: "missing")
    for filename in ["existing.md", "EXISTING.md", "bundle.md", "linked.md", "linked-route.md"] {
      XCTAssertThrowsError(
        try service.create(title: "Replacement", filename: filename, in: root), filename)
    }
    XCTAssertEqual(try Data(contentsOf: existing), Data("Existing bytes".utf8))
    XCTAssertEqual(
      try FileManager.default.destinationOfSymbolicLink(
        atPath: root.appendingPathComponent("content/linked.md").path), "missing.md")
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(
        atPath: root.appendingPathComponent("content").path
      ).count, 4)
  }

  func testRejectsGeneratedRoutesAndStaticAndFunctionOwners() throws {
    let root = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    for directory in ["static", "functions"] {
      try FileManager.default.createDirectory(
        at: root.appendingPathComponent(directory), withIntermediateDirectories: true)
    }
    try Data("Static bytes".utf8).write(to: root.appendingPathComponent("static/static-file"))
    try FileManager.default.createSymbolicLink(
      atPath: root.appendingPathComponent("static/static-link").path, withDestinationPath: "missing"
    )
    try FileManager.default.createDirectory(
      at: root.appendingPathComponent("functions/function-route"), withIntermediateDirectories: true
    )
    try Data("export function onRequest() {}".utf8).write(
      to: root.appendingPathComponent("functions/script-handler.js"))
    try Data("export function onRequest() {}".utf8).write(
      to: root.appendingPathComponent("functions/typed-handler.ts"))
    for name in [
      "posts", "notes", "projects", "gallery", "private", "all", "search", "tags", "prefs",
      "random", "on-this-day", "graph", "pgp", "colophon", "og", "topics", "categories",
      "subscribe",
      "updates", "404.html", "rss.xml", "index.html", "style.0123abcd.css",
      "style.search.0123abcd.css",
      "static-file", "static-link", "function-route", "script-handler", "typed-handler",
    ] {
      XCTAssertThrowsError(
        try service.create(title: "Synthetic", filename: name + ".md", in: root), name)
    }
    XCTAssertTrue(
      try FileManager.default.contentsOfDirectory(
        atPath: root.appendingPathComponent("content").path
      ).isEmpty)
  }

  func testUnrelatedFunctionDirectoryFileDoesNotReserveAnExtensionlessRoute() throws {
    let root = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(
      at: root.appendingPathComponent("functions"), withIntermediateDirectories: true)
    try Data("Synthetic reference".utf8).write(
      to: root.appendingPathComponent("functions/reference.txt"))
    let page = try service.create(title: "Synthetic", filename: "reference.md", in: root)
    XCTAssertEqual(page.route, "/reference/")
  }

  func testRejectsSymlinkedContentDirectoryAndPrivateHome() throws {
    let root = try fixture()
    let outside = try fixture()
    defer {
      try? FileManager.default.removeItem(at: root)
      try? FileManager.default.removeItem(at: outside)
    }
    let content = root.appendingPathComponent("content")
    try FileManager.default.removeItem(at: content)
    try FileManager.default.createSymbolicLink(
      at: content, withDestinationURL: outside.appendingPathComponent("content"))
    XCTAssertThrowsError(try service.create(title: "Synthetic", filename: "new.md", in: root))
    XCTAssertTrue(
      try FileManager.default.contentsOfDirectory(
        atPath: outside.appendingPathComponent("content").path
      ).isEmpty)
    try FileManager.default.removeItem(at: content)
    try FileManager.default.createDirectory(at: content, withIntermediateDirectories: true)
    try write(document("private = true"), path: "_index.md", root: root)
    XCTAssertThrowsError(try service.create(title: "Synthetic", filename: "new.md", in: root))
  }

  func testRepeatedCreatePreservesFirstDraft() throws {
    let root = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let page = try service.create(title: "First draft", filename: "new.md", in: root)
    let original = try service.read(page, in: root)
    XCTAssertThrowsError(try service.create(title: "Second draft", filename: "new.md", in: root))
    XCTAssertEqual(try service.read(page, in: root), original)
  }

  private func fixture() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(
      "JinfangSitePages-" + UUID().uuidString)
    try FileManager.default.createDirectory(
      at: url.appendingPathComponent("content"), withIntermediateDirectories: true)
    return url
  }

  private func document(_ metadata: String, body: String = "Synthetic body") -> String {
    "+++\n" + metadata + "\n+++\n\n" + body + "\n"
  }

  private func write(_ text: String, path: String, root: URL) throws {
    try write(Data(text.utf8), path: path, root: root)
  }

  private func write(_ data: Data, path: String, root: URL) throws {
    let url = root.appendingPathComponent("content/" + path)
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url)
  }
}
