import PublishingDomainContracts
import XCTest

@testable import PublishingWorkbenchCore

final class RepositoryImageInventoryServiceTests: XCTestCase {
  func testImportKeepsExistingImageAndRejectsInvalidLocationsAndFormats() throws {
    let root = try temporaryDirectory()
    let outside = try temporaryDirectory()
    var profile = SiteProfile.defaultProfile
    profile.localRepositoryRootPath = root.path
    profile.assetRoot = "static"
    let assets = root.appendingPathComponent("static")
    try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
    let service = RepositoryImageInventoryService()
    let inventory = try service.inventory(drafts: [], profile: profile)
    let image = outside.appendingPathComponent("photo.png")
    let png = try TestWorkbenchFactory.makePNG(red: 1, green: 0, blue: 0)
    try png.write(to: image)
    func save(_ url: URL, _ folder: String) throws -> String {
      try service.importImage(url, folder: folder, inventory: inventory, profile: profile)
    }
    XCTAssertEqual(try save(image, "static"), "photo.png")
    XCTAssertEqual(try save(image, "static"), "photo-2.png")
    XCTAssertEqual(try Data(contentsOf: assets.appendingPathComponent("photo.png")), png)
    XCTAssertThrowsError(try save(image, "static/../other"))
    let link = assets.appendingPathComponent("shortcut")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
    XCTAssertThrowsError(try save(image, "static/shortcut"))
    let alias = outside.appendingPathComponent("other.png")
    try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: image)
    XCTAssertThrowsError(try save(alias, "static"))
    try Data("plain".utf8).write(to: image)
    XCTAssertThrowsError(try save(image, "static"))
  }

  func testInventoryScansOnlySupportedRegularImagesAndBuildsArticleReferences() throws {
    let rootURL = try temporaryDirectory()
    let imageDirectory = rootURL.appendingPathComponent("static/images/2026", isDirectory: true)
    try FileManager.default.createDirectory(at: imageDirectory, withIntermediateDirectories: true)
    try Data([1, 2, 3]).write(to: imageDirectory.appendingPathComponent("used.jpg"))
    try Data([4, 5]).write(to: imageDirectory.appendingPathComponent("diagram.SVG"))
    try Data([6]).write(to: imageDirectory.appendingPathComponent("notes.txt"))
    try Data([7]).write(to: imageDirectory.appendingPathComponent(".hidden.png"))
    try Data([8]).write(to: rootURL.appendingPathComponent("outside.png"))

    let escapedTarget = rootURL.deletingLastPathComponent().appendingPathComponent(
      "escaped-\(UUID().uuidString).png")
    try Data([9]).write(to: escapedTarget)
    defer { try? FileManager.default.removeItem(at: escapedTarget) }
    try FileManager.default.createSymbolicLink(
      at: imageDirectory.appendingPathComponent("escaped.png"),
      withDestinationURL: escapedTarget
    )

    let firstAttachment = DraftAttachment(
      originalFilename: "used.jpg",
      relativePublishPath: "/images/2026/used.jpg",
      repositoryPath: "static/images/2026/used.jpg"
    )
    let firstDraft = ArticleDraft(
      siteProfileID: SiteProfile.defaultProfile.id,
      title: "First Article",
      slug: "first",
      coverAttachmentID: firstAttachment.id,
      attachments: [
        firstAttachment,
        DraftAttachment(
          originalFilename: "used-again.jpg",
          relativePublishPath: "/images/2026/used.jpg",
          repositoryPath: "static/images/2026/used.jpg"
        ),
      ]
    )
    let secondAttachment = DraftAttachment(
      originalFilename: "used.jpg",
      relativePublishPath: "/images/2026/used.jpg",
      repositoryPath: "static/images/2026/used.jpg"
    )
    let secondDraft = ArticleDraft(
      siteProfileID: SiteProfile.defaultProfile.id,
      title: "Second Article",
      slug: "second",
      attachments: [secondAttachment]
    )
    var profile = SiteProfile.defaultProfile
    profile.localRepositoryRootPath = rootURL.path
    profile.assetRoot = "static"

    let inventory = try RepositoryImageInventoryService().inventory(
      drafts: [secondDraft, firstDraft],
      profile: profile
    )

    XCTAssertEqual(
      inventory.assets.map(\.repositoryPath),
      ["static/images/2026/diagram.SVG", "static/images/2026/used.jpg"]
    )
    XCTAssertEqual(inventory.totalByteSize, 5)
    XCTAssertEqual(inventory.registeredCount, 1)
    XCTAssertEqual(inventory.unregisteredCount, 1)
    XCTAssertFalse(inventory.wasTruncated)

    let used = try XCTUnwrap(inventory.assets.last)
    XCTAssertEqual(used.references.map(\.draftTitle), ["First Article", "Second Article"])
    XCTAssertEqual(used.references.map(\.isCover), [true, false])
  }

  func testValidatedAssetLocationRejectsUnsafeOrUnavailablePaths() throws {
    let rootURL = try temporaryDirectory()
    let imageDirectory = rootURL.appendingPathComponent("static/images", isDirectory: true)
    try FileManager.default.createDirectory(at: imageDirectory, withIntermediateDirectories: true)
    let validURL = imageDirectory.appendingPathComponent("valid.png")
    try Data([1, 2, 3, 4]).write(to: validURL)
    try Data([5]).write(to: rootURL.appendingPathComponent("outside.png"))
    try Data([6]).write(to: imageDirectory.appendingPathComponent("invalid.txt"))

    let externalURL = rootURL.deletingLastPathComponent().appendingPathComponent(
      "external-\(UUID().uuidString).jpg")
    try Data([7]).write(to: externalURL)
    defer { try? FileManager.default.removeItem(at: externalURL) }
    try FileManager.default.createSymbolicLink(
      at: imageDirectory.appendingPathComponent("external.jpg"),
      withDestinationURL: externalURL
    )

    var profile = SiteProfile.defaultProfile
    profile.localRepositoryRootPath = rootURL.path
    profile.assetRoot = "static"
    let service = RepositoryImageInventoryService()

    let valid = try service.validatedAssetLocation(
      profile: profile,
      repositoryPath: "static/images/valid.png"
    )
    XCTAssertEqual(valid.repositoryPath, "static/images/valid.png")
    XCTAssertEqual(valid.byteSize, 4)

    assertInventoryError(.invalidRepositoryPath) {
      try service.validatedAssetLocation(profile: profile, repositoryPath: "../outside.png")
    }
    assertInventoryError(.invalidRepositoryPath) {
      try service.validatedAssetLocation(profile: profile, repositoryPath: validURL.path)
    }
    assertInventoryError(.pathOutsideAssetRoot) {
      try service.validatedAssetLocation(profile: profile, repositoryPath: "outside.png")
    }
    assertInventoryError(.unsupportedImageFormat) {
      try service.validatedAssetLocation(
        profile: profile, repositoryPath: "static/images/invalid.txt")
    }
    assertInventoryError(.imageFileUnavailable("static/images/missing.png")) {
      try service.validatedAssetLocation(
        profile: profile, repositoryPath: "static/images/missing.png")
    }
    assertInventoryError(.pathOutsideAssetRoot) {
      try service.validatedAssetLocation(
        profile: profile, repositoryPath: "static/images/external.jpg")
    }
  }

  func testInventoryReportsMissingRepositoryAndAssetDirectory() throws {
    var profile = SiteProfile.defaultProfile
    profile.localRepositoryRootPath = ""
    let service = RepositoryImageInventoryService()

    assertInventoryError(.repositoryUnavailable) {
      try service.inventory(drafts: [], profile: profile)
    }

    let rootURL = try temporaryDirectory()
    profile.localRepositoryRootPath = rootURL.path
    assertInventoryError(.assetDirectoryUnavailable("static")) {
      try service.inventory(drafts: [], profile: profile)
    }

    let actualAssetDirectory = rootURL.appendingPathComponent("actual-static", isDirectory: true)
    try FileManager.default.createDirectory(
      at: actualAssetDirectory, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
      at: rootURL.appendingPathComponent("linked-static"),
      withDestinationURL: actualAssetDirectory
    )
    profile.assetRoot = "linked-static"
    assertInventoryError(.unsafeAssetRoot) {
      try service.inventory(drafts: [], profile: profile)
    }
  }

  func testInventoryRetainsEmptyDirectoriesAndSkipsEscapingSymlinkDirectories() throws {
    let rootURL = try temporaryDirectory()
    let assetDirectory = rootURL.appendingPathComponent("static/images", isDirectory: true)
    let emptyDirectory = assetDirectory.appendingPathComponent("empty", isDirectory: true)
    try FileManager.default.createDirectory(at: emptyDirectory, withIntermediateDirectories: true)

    let outsideDirectory = rootURL.deletingLastPathComponent()
      .appendingPathComponent("image-inventory-outside-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: outsideDirectory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: outsideDirectory) }
    try Data([1]).write(to: outsideDirectory.appendingPathComponent("escaped.png"))
    try FileManager.default.createSymbolicLink(
      at: assetDirectory.appendingPathComponent("linked", isDirectory: true),
      withDestinationURL: outsideDirectory
    )

    var profile = SiteProfile.defaultProfile
    profile.localRepositoryRootPath = rootURL.path
    profile.assetRoot = "static"
    let result = try RepositoryImageInventoryService().inventory(drafts: [], profile: profile)

    XCTAssertTrue(result.assets.isEmpty)
    XCTAssertTrue(result.directoryPaths.contains("static/images/empty"))
    XCTAssertFalse(result.directoryPaths.contains("static/images/linked"))
  }

  func testInventoryAsyncHonorsCancellationBeforeReturningAResult() async throws {
    let rootURL = try temporaryDirectory()
    try FileManager.default.createDirectory(
      at: rootURL.appendingPathComponent("static", isDirectory: true),
      withIntermediateDirectories: true
    )
    var profile = SiteProfile.defaultProfile
    profile.localRepositoryRootPath = rootURL.path
    profile.assetRoot = "static"

    let task = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return try await RepositoryImageInventoryService().inventoryAsync(
        drafts: [],
        profile: profile
      )
    }

    do {
      _ = try await task.value
      XCTFail("Expected cancellation")
    } catch is CancellationError {
      // Expected.
    }
  }

  private func assertInventoryError<T>(
    _ expected: RepositoryImageInventoryError,
    operation: () throws -> T,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    XCTAssertThrowsError(try operation(), file: file, line: line) { error in
      XCTAssertEqual(error as? RepositoryImageInventoryError, expected, file: file, line: line)
    }
  }

  private func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "RepositoryImageInventoryServiceTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: url) }
    return url
  }
}

extension RepositoryImageInventoryServiceTests {
  private func imageFixture(_ files: [String: Data]) throws -> (URL, SiteProfile) {
    let root = try temporaryDirectory()
    let folder = root.appendingPathComponent("static", isDirectory: true)
    for (path, contents) in files {
      let file = folder.appendingPathComponent(path)
      try FileManager.default.createDirectory(
        at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try contents.write(to: file)
    }
    var profile = SiteProfile.defaultProfile
    profile.localRepositoryRootPath = root.path
    profile.assetRoot = "static"
    return (folder, profile)
  }

  @MainActor
  func testDuplicateImagesUseFullContentsOfVisibleFilesAndKeepOnePerGroup() async throws {
    let bytes = Data(repeating: 42, count: 65_536)
    let original = bytes + Data([1])
    let small = Data([1, 2, 3])
    let (folder, profile) = try imageFixture([
      "a.png": original, "nested/b.jpg": original, "nested/c.png": original,
      "same-size.png": bytes + Data([2]), "d.png": small, "e.png": small, "unique.png": Data([1]),
    ])
    let service = RepositoryImageInventoryService()
    let inventory = try service.inventory(drafts: [], profile: profile)
    let paths = Set(inventory.assets.map(\.repositoryPath))
    let report = try await service.duplicateReportAsync(
      inventory: inventory, visiblePaths: paths, profile: profile)
    XCTAssertFalse(report.isIncomplete)
    XCTAssertEqual(
      report.groups.map { $0.files.map(\.repositoryPath) },
      [
        ["static/a.png", "static/nested/b.jpg", "static/nested/c.png"],
        ["static/d.png", "static/e.png"],
      ])
    XCTAssertEqual(report.groups.map(\.extraBytes), [131_074, 3])
    XCTAssertEqual(report.extraBytes, 131_077)
    let filtered = try service.duplicateReport(
      inventory: inventory, visiblePaths: ["static/a.png", "static/same-size.png"],
      profile: profile)
    XCTAssertTrue(filtered.groups.isEmpty)
    XCTAssertFalse(filtered.isIncomplete)
    XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("nested/b.jpg")), original)
  }

  func testDuplicateImagesSkipChangedUnreadableAndLinkedFilesAndFlagPartialScan() throws {
    let image = Data([1, 2, 3])
    let (folder, profile) = try imageFixture([
      "a.png": image, "b.png": image, "gone.png": image, "changed.png": image, "linked.png": image,
      "subdir/c.png": image, "empty.png": Data(),
    ])
    let service = RepositoryImageInventoryService()
    let inventory = try service.inventory(drafts: [], profile: profile)
    let partial = RepositoryImageInventory(
      profileID: inventory.profileID, repositoryRootPath: inventory.repositoryRootPath,
      assetRootPath: inventory.assetRootPath, assets: inventory.assets, wasTruncated: true)
    try FileManager.default.removeItem(at: folder.appendingPathComponent("gone.png"))
    try Data([4]).write(to: folder.appendingPathComponent("changed.png"))
    try FileManager.default.linkItem(
      at: folder.appendingPathComponent("linked.png"), to: folder.appendingPathComponent("link.png")
    )
    let subdir = folder.appendingPathComponent("subdir")
    let replacement = folder.deletingLastPathComponent().appendingPathComponent("elsewhere")
    try FileManager.default.moveItem(at: subdir, to: replacement)
    try FileManager.default.createSymbolicLink(at: subdir, withDestinationURL: replacement)
    let report = try service.duplicateReport(
      inventory: partial, visiblePaths: Set(inventory.assets.map(\.repositoryPath)),
      profile: profile)
    XCTAssertTrue(report.isIncomplete)
    XCTAssertTrue(report.wasTruncated)
    XCTAssertEqual(report.skippedCount, 5)
    XCTAssertEqual(
      report.groups.map { $0.files.map(\.repositoryPath) }, [["static/a.png", "static/b.png"]])
  }

  func testDuplicateImagesRequireCurrentProfileAndAssetDirectoryAndHonorCancellation() throws {
    let bytes = Data(repeating: 23, count: 200_000)
    let (_, profile) = try imageFixture(["first.png": bytes, "second.png": bytes])
    let service = RepositoryImageInventoryService()
    let inventory = try service.inventory(drafts: [], profile: profile)
    let paths = Set(inventory.assets.map(\.repositoryPath))
    var other = SiteProfile(name: "Other")
    other.localRepositoryRootPath = profile.localRepositoryRootPath
    other.assetRoot = profile.assetRoot
    var changed = profile
    changed.assetRoot = "elsewhere"
    var moved = profile
    moved.localRepositoryRootPath = try temporaryDirectory().path
    for mismatched in [other, changed, moved] {
      assertInventoryError(.pathOutsideAssetRoot) {
        try service.duplicateReport(inventory: inventory, visiblePaths: paths, profile: mismatched)
      }
    }
    var checks = 0
    XCTAssertThrowsError(
      try service.duplicateReport(inventory: inventory, visiblePaths: paths, profile: profile) {
        checks += 1
        // Initial check, two paths, first candidate, then two chunks of the same file.
        if checks == 6 { throw CancellationError() }
      }
    ) { XCTAssertTrue($0 is CancellationError) }
    XCTAssertEqual(checks, 6)
  }
}

extension RepositoryImageInventoryServiceTests {
  @MainActor
  func testBrowserMediaListsPublicFilesAndImportsWithoutOverwritingOrFollowingLinks() async throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let repository = root.appendingPathComponent("site", isDirectory: true)
    let folder = repository.appendingPathComponent("static/photos", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let png =
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP4x8j0HwAFAwIBZoWSIgAAAABJRU5ErkJggg=="
    let data = try XCTUnwrap(Data(base64Encoded: png))
    let hidden = folder.appendingPathComponent("hidden.png")
    try data.write(to: hidden)
    var profile = SiteProfile(name: "图片")
    profile.localRepositoryRootPath = repository.path
    profile.assetRoot = "static"
    let privateDraft = ArticleDraft(
      siteProfileID: profile.id, title: "Private", visibility: .private,
      bodyMarkdown: "![私密图片](/photos/hidden.png)")
    var otherSite = SiteProfile(name: "另一个站点")
    otherSite.localRepositoryRootPath = repository.path
    let snapshot = WorkbenchSnapshot(
      profiles: [profile, otherSite], activeProfileID: profile.id, drafts: [privateDraft],
      softwareGuideSeedVersion: ArticleDraft.currentSoftwareGuideSeedVersion, releaseRecords: [])
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: root.appendingPathComponent("workspace.json")),
      initialSnapshotSource: .preloaded(.init(snapshot: snapshot)),
      knowledgeStartsAutomaticServices: false,
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment())
    let session = store.makeBrowserWorkbenchSession()
    let list = try await session.handle(path: "/api/media/list", payload: [:])
    XCTAssertEqual((list["images"] as? [[String: Any]])?.count, 0)
    XCTAssertTrue((list["directories"] as? [String])?.contains("static/photos") == true)
    let scope = try XCTUnwrap(list["scope"] as? String)
    let payload: [String: Any] = [
      "scope": scope, "directory": "static/photos", "name": "new.png", "data": png,
    ]
    let imported = try await session.handle(path: "/api/media/import", payload: payload)
    let uploaded = folder.appendingPathComponent("new.png")
    XCTAssertEqual(imported["path"] as? String, "static/photos/new.png")
    XCTAssertEqual(try Data(contentsOf: uploaded), data)
    do {
      _ = try await session.handle(path: "/api/media/import", payload: payload)
      XCTFail("A repeated import must not overwrite a gallery file")
    } catch let failure as BrowserWorkbenchFailure { XCTAssertEqual(failure.status, 409) }

    let refreshed = try await session.handle(path: "/api/media/list", payload: [:])
    let images = try XCTUnwrap(refreshed["images"] as? [[String: Any]])
    XCTAssertEqual(images.compactMap { $0["path"] as? String }, ["static/photos/new.png"])
    let preview = try await session.handle(
      path: "/api/media/preview",
      payload: ["scope": scope, "path": "static/photos/new.png", "thumbnail": true])
    let encoded = try XCTUnwrap(preview["image"] as? String)
    XCTAssertEqual(try XCTUnwrap(Data(base64Encoded: encoded)).prefix(2), Data([0xFF, 0xD8]))

    // The visible inventory is still cached, but a private editor can change before a thumbnail request.
    let aSecond = folder.appendingPathComponent("second.png")
    try data.write(to: aSecond)
    _ = try await session.handle(path: "/api/media/list", payload: [:])
    for _ in 0..<3 {
      let read = try await session.handle(
        path: "/api/media/preview",
        payload: ["scope": scope, "path": "static/photos/second.png", "thumbnail": true])
      XCTAssertNotNil(read["image"] as? String)
    }
    let pending = store.stageDraftBody(
      privateDraft.bodyMarkdown + "\n![敏感](/photos/second.png)", for: privateDraft.id,
      baseRevision: store.draftBodyEditorBuffer(for: privateDraft.id).revision)
    XCTAssertEqual(pending?.wasAccepted, true)
    do {
      _ = try await session.handle(
        path: "/api/media/preview", payload: ["scope": scope, "path": "static/photos/second.png"])
      XCTFail("A cached gallery row must respect new private image references")
    } catch let failure as BrowserWorkbenchFailure { XCTAssertEqual(failure.status, 404) }

    let undone = store.stageDraftBody(
      privateDraft.bodyMarkdown, for: privateDraft.id,
      baseRevision: store.draftBodyEditorBuffer(for: privateDraft.id).revision)
    XCTAssertEqual(undone?.wasAccepted, true)
    let availableAfterUndo = try await session.handle(
      path: "/api/media/preview", payload: ["scope": scope, "path": "static/photos/second.png"])
    XCTAssertNotNil(availableAfterUndo["image"] as? String)
    _ = store.createManualVersion(for: privateDraft.id)
    let privateVersion = try XCTUnwrap(store.versions(for: privateDraft.id).first)
    var publicNow = privateDraft
    publicNow.visibility = .public
    store.updateDraft(publicNow)
    _ = try await session.handle(path: "/api/media/list", payload: [:])
    do {
      _ = try await session.handle(
        path: "/api/media/preview", payload: ["scope": scope, "path": "static/photos/hidden.png"])
      XCTFail("Private draft history must protect its image after the draft becomes public")
    } catch let failure as BrowserWorkbenchFailure { XCTAssertEqual(failure.status, 404) }

    XCTAssertTrue(store.restoreDraftVersion(privateVersion.id))
    var changed = try XCTUnwrap(store.draft(for: privateDraft.id))
    changed.bodyMarkdown = "![新引用](/photos/second.png)"
    store.updateDraft(changed)
    do {
      _ = try await session.handle(
        path: "/api/media/preview", payload: ["scope": scope, "path": "static/photos/second.png"])
      XCTFail("A restored and edited private draft must invalidate a previously allowed photo")
    } catch let failure as BrowserWorkbenchFailure { XCTAssertEqual(failure.status, 404) }

    let moved = repository.appendingPathComponent("moved")
    try FileManager.default.moveItem(at: folder, to: moved)
    try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: moved)
    do {
      _ = try await session.handle(
        path: "/api/media/preview", payload: ["scope": scope, "path": "static/photos/new.png"])
      XCTFail("A symlink swapped into a listed path must not be read")
    } catch let failure as BrowserWorkbenchFailure { XCTAssertEqual(failure.status, 404) }
    var rejected = payload
    rejected["name"] = "outside.png"
    do {
      _ = try await session.handle(path: "/api/media/import", payload: rejected)
      XCTFail("A symlink swapped into a listed directory must not be written")
    } catch let failure as BrowserWorkbenchFailure { XCTAssertEqual(failure.status, 409) }
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: moved.appendingPathComponent("outside.png").path))
    let originalSite = root.appendingPathComponent("original-site")
    try FileManager.default.moveItem(at: repository, to: originalSite)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let replacement = folder.appendingPathComponent("replacement.png")
    try data.write(to: replacement)
    let otherClientList = try await session.handle(path: "/api/media/list", payload: [:])
    XCTAssertNotEqual(otherClientList["scope"] as? String, scope)
    do {
      _ = try await session.handle(
        path: "/api/media/preview",
        payload: [
          "scope": scope, "path": "static/photos/replacement.png",
        ])
      XCTFail("The old gallery must not open a photo in the replacement project")
    } catch let failure as BrowserWorkbenchFailure { XCTAssertEqual(failure.status, 409) }
    do {
      _ = try await session.handle(path: "/api/media/import", payload: payload)
      XCTFail(
        "A second client refreshing the replacement checkout must not rebind the old client's upload"
      )
    } catch let failure as BrowserWorkbenchFailure { XCTAssertEqual(failure.status, 409) }
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: folder.appendingPathComponent("new.png").path))
    // A new repository may declare its asset root before its first image is imported.
    try FileManager.default.moveItem(
      at: repository.appendingPathComponent("static"),
      to: repository.appendingPathComponent("saved"))
    let emptyList = try await session.handle(path: "/api/media/list", payload: [:])
    var first = payload
    first["scope"] = try XCTUnwrap(emptyList["scope"] as? String)
    first["directory"] = "static"
    let firstImage = try await session.handle(path: "/api/media/import", payload: first)
    XCTAssertEqual(firstImage["path"] as? String, "static/new.png")
    XCTAssertEqual(try Data(contentsOf: repository.appendingPathComponent("static/new.png")), data)
    store.selectProfile(otherSite.id)
    do {
      _ = try await session.handle(path: "/api/media/list", payload: [:])
      XCTFail("A session must not access another profile even when both point to the same checkout")
    } catch let failure as BrowserWorkbenchFailure { XCTAssertEqual(failure.status, 401) }
  }
}

@MainActor
extension RepositoryImageInventoryServiceTests {
  private func consolidationFixture() async throws -> (
    WorkbenchStore, RepositoryImageConsolidation, ArticleDraft, URL
  ) {
    let data = Data(repeating: 11, count: 70_000)
    let (folder, profile) = try imageFixture(["copy.png": data, "keep.png": data])
    let service = RepositoryImageInventoryService()
    let location = try service.validatedAssetLocation(
      profile: profile, repositoryPath: "static/copy.png")
    var draft = ArticleDraft(
      siteProfileID: profile.id, title: "Article",
      bodyMarkdown:
        "📝\r\n![Alt](/copy.png \"Title\")\r\n\r\n![B](/copy.png)\r\n\r\n`![example](/copy.png)`")
    var attachment = RepositoryImageInventoryService.repositoryAttachment(
      location: location, profile: profile, draft: draft)
    attachment.caption = "Caption"
    draft.attachments = [attachment]
    draft.coverAttachmentID = attachment.id
    var other = draft
    other.id = UUID()
    other.title = "Other"
    var ambiguous = draft
    ambiguous.id = UUID()
    ambiguous.bodyMarkdown = "Prefix ![ambiguous](/copy.png)"
    var remote = draft
    remote.id = UUID()
    remote.attachments[0].remoteObjectKey = "remote"
    var hidden = draft
    hidden.id = UUID()
    hidden.visibility = .private
    let drafts = [draft, other, ambiguous, remote, hidden]
    let inventory = try service.inventory(drafts: drafts, profile: profile)
    let report = try service.duplicateReport(
      inventory: inventory, visiblePaths: Set(inventory.assets.map(\.repositoryPath)),
      profile: profile)
    let group = try XCTUnwrap(report.groups.first)
    let snapshot = WorkbenchSnapshot(
      profiles: [profile], activeProfileID: profile.id, drafts: drafts, releaseRecords: [])
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(
        fileURL: folder.deletingLastPathComponent().appendingPathComponent("workspace.json")),
      initialSnapshotSource: .preloaded(.init(snapshot: snapshot)), safeMode: true,
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment())
    let plan = try await store.previewRepositoryImageConsolidation(
      group: group, keeping: "static/keep.png", inventory: inventory)
    XCTAssertEqual(plan.skipped, 3)
    XCTAssertEqual(plan.edits.map(\.id), [draft.id, other.id])
    return (store, plan, draft, folder)
  }

  func testConsolidationPreservesImageBytesMetadataCodeAndRecovery() async throws {
    let (store, plan, original, folder) = try await consolidationFixture()
    XCTAssertEqual(plan.edits.first?.imageCount, 2)
    XCTAssertEqual(store.draft(for: original.id), original)
    XCTAssertTrue(store.draftVersions.isEmpty)
    var checkpointSequence: UInt64?
    let saved = try await store.applyRepositoryImageConsolidation(
      plan, selected: [original.id],
      isCurrent: {
        if !store.versions(for: original.id).isEmpty {
          checkpointSequence = store.persistenceStore.successfulSaveSequence
        }
        return true
      })
    XCTAssertTrue(saved)
    let checkpoint = try XCTUnwrap(checkpointSequence)
    XCTAssertGreaterThan(checkpoint, 0)
    XCTAssertEqual(
      store.persistenceStore.successfulSaveSequence, checkpoint + 1,
      "Only the edited documents need a save after their recovery versions are confirmed.")
    let changed = try XCTUnwrap(store.draft(for: original.id))
    XCTAssertEqual(changed.coverAttachmentID, original.coverAttachmentID)
    XCTAssertEqual(changed.attachments.first?.id, original.attachments.first?.id)
    XCTAssertEqual(changed.attachments.first?.caption, "Caption")
    XCTAssertEqual(changed.attachments.first?.altText, original.attachments.first?.altText)
    XCTAssertEqual(changed.attachments.first?.repositoryPath, "static/keep.png")
    XCTAssertEqual(
      changed.bodyMarkdown,
      "📝\r\n![Alt](/keep.png \"Title\")\r\n\r\n![B](/keep.png)\r\n\r\n`![example](/copy.png)`")
    XCTAssertEqual(store.versions(for: original.id).first?.draft, original)
    XCTAssertEqual(store.drafts[1].bodyMarkdown, original.bodyMarkdown)
    for name in ["keep.png", "copy.png"] {
      XCTAssertEqual(
        try Data(contentsOf: folder.appendingPathComponent(name)),
        Data(repeating: 11, count: 70_000))
    }
  }

  func testConsolidationRevalidatesSelectionAfterSavingRecovery() async throws {
    let (store, plan, original, _) = try await consolidationFixture()
    do {
      _ = try await store.applyRepositoryImageConsolidation(
        plan, selected: [original.id],
        isCurrent: { store.versions(for: original.id).isEmpty })
      XCTFail("A changed selection was applied after the checkpoint")
    } catch AssetReferenceRepairError.stalePreview {}
    XCTAssertEqual(store.versions(for: original.id).first?.draft, original)
    XCTAssertEqual(store.draft(for: original.id), original)
  }

  func testConsolidationRejectsChangedImagesAndPendingInputBeforeMutation() async throws {
    for change in ["bytes", "buffer", "selection"] {
      let (store, plan, original, folder) = try await consolidationFixture()
      if change == "bytes" {
        try Data(repeating: 22, count: 70_000).write(to: folder.appendingPathComponent("keep.png"))
      } else if change == "buffer" {
        let revision = store.draftBodyEditorBuffer(for: original.id).revision
        _ = store.stageDraftBody("typing", for: original.id, baseRevision: revision)
      }
      do {
        _ = try await store.applyRepositoryImageConsolidation(
          plan, selected: [original.id], isCurrent: { change != "selection" })
        XCTFail("Stale consolidation succeeded: \(change)")
      } catch AssetReferenceRepairError.stalePreview {}
      XCTAssertTrue(store.draftVersions.isEmpty)
      XCTAssertEqual(store.draft(for: original.id), original)
    }
  }
}
