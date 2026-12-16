import XCTest

@testable import PublishingWorkbenchCore

final class AssetResourceManagerServiceTests: XCTestCase {
  func testOriginalBytesIncludeOnlySuccessfullyOptimizedRepositoryPaths() {
    func item(_ path: String, _ size: Int64) -> AssetResourceItem {
      AssetResourceItem(
        repositoryPath: path, absoluteFilePath: "/" + path, filename: "cover.png",
        fileExtension: "png", kind: .image, byteSize: size, modifiedAt: nil,
        dimensions: nil, references: [], canCompress: true)
    }
    let items = [
      item("a/cover.png", 100), item("b/cover.png", 200),
      item("c/cover.png", 300), item("d/cover.png", 400),
    ]
    let result = AssetResourceOptimizationResult(
      optimizedPaths: ["d/cover.png", "a/cover.png"], savedBytes: 50,
      skippedPaths: ["b/cover.png"], failedPaths: ["c/cover.png"])
    XCTAssertEqual(result.originalOptimizedBytes(in: items), 500)
  }

  func testLiteralReferencesInStylesTemplatesScriptsAndConfigurationProtectAssets() throws {
    let root = try temporaryDirectory()
    _ = try makeAssetRepository(at: root)
    let assets = [
      "css.png", "relative.png", "html.png", "script.png", "config.png", "template.png",
      "astro.png",
    ]
    for name in assets + ["unknown.png"] {
      try Data([1]).write(to: root.appendingPathComponent("static/images/" + name))
    }
    let css = root.appendingPathComponent("static/css", isDirectory: true)
    let templates = root.appendingPathComponent("templates", isDirectory: true)
    try FileManager.default.createDirectory(at: css, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: templates, withIntermediateDirectories: true)
    try """
    .hero { background: url(/images/css.png); }
    .other { background: url('../images/relative.png'); }
    .dynamic { background: url('/images/' + name); }
    """.write(to: css.appendingPathComponent("theme.css"), atomically: true, encoding: .utf8)
    try "<img src=\"/images/html.png\">".write(
      to: templates.appendingPathComponent("page.html"), atomically: true, encoding: .utf8)
    try "const hero = 'images/script.png';".write(
      to: root.appendingPathComponent("site.js"), atomically: true, encoding: .utf8)
    try "image: /images/config.png\n".write(
      to: root.appendingPathComponent("site.yml"), atomically: true, encoding: .utf8)
    try "{{ \"/images/template.png\" | relURL }}".write(
      to: templates.appendingPathComponent("hero.tmpl"), atomically: true, encoding: .utf8)
    try "---\nconst hero = '/images/astro.png';\n---\n".write(
      to: templates.appendingPathComponent("hero.astro"), atomically: true, encoding: .utf8)

    let report = try AssetResourceManagerService().scan(profile: profile(rootURL: root))
    XCTAssertTrue(report.isComplete)
    XCTAssertEqual(report.scannedSupplementalFileCount, 6)
    XCTAssertEqual(report.referencedAssetCount, assets.count)
    XCTAssertEqual(report.orphanedAssets.map(\.filename), ["unknown.png"])
    let cssAsset = try XCTUnwrap(report.assets.first { $0.filename == "css.png" })
    XCTAssertTrue(cssAsset.references.contains { $0.sourceMarkdownPath == "static/css/theme.css" })
    let relative = try XCTUnwrap(report.assets.first { $0.filename == "relative.png" })
    XCTAssertTrue(relative.references.contains { $0.lineNumber == 2 })
  }

  func testPublicAssetRootDoesNotHideStylesheetReferences() throws {
    let root = try temporaryDirectory()
    let images = root.appendingPathComponent("public/images", isDirectory: true)
    let styles = root.appendingPathComponent("public/css", isDirectory: true)
    try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: styles, withIntermediateDirectories: true)
    try Data([1]).write(to: images.appendingPathComponent("logo.png"))
    try ".logo { background: url('../images/logo.png'); }".write(
      to: styles.appendingPathComponent("site.css"), atomically: true, encoding: .utf8)
    let report = try AssetResourceManagerService().scan(
      repositoryRootURL: root, assetRoot: "public")
    XCTAssertTrue(report.isComplete)
    XCTAssertEqual(report.referencedAssetCount, 1)
    XCTAssertTrue(report.orphanedAssets.isEmpty)
  }

  func testStyleReferenceAddedAfterReviewRejectsTheEntireCleanup() throws {
    let root = try temporaryDirectory()
    _ = try makeAssetRepository(at: root)
    let first = root.appendingPathComponent("static/images/first.png")
    let second = root.appendingPathComponent("static/images/second.png")
    try Data([1]).write(to: first)
    try Data([2]).write(to: second)
    let profile = profile(rootURL: root)
    let service = AssetResourceManagerService()
    let reviewed = try service.scan(profile: profile)
    try ".logo { background: url(/images/first.png); }".write(
      to: root.appendingPathComponent("theme.css"), atomically: true, encoding: .utf8)
    assertCleanupReviewChanged {
      try service.validateOrphanedAssetsForCleanup(
        repositoryRootURL: root, assetRoot: "static", profileID: profile.id,
        items: reviewed.orphanedAssets, reviewedReport: reviewed)
    }
    XCTAssertTrue(FileManager.default.fileExists(atPath: first.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: second.path))
  }

  func testUnreadableSiteSourcePreventsCleanup() throws {
    let root = try temporaryDirectory()
    _ = try makeAssetRepository(at: root)
    try Data([1]).write(to: root.appendingPathComponent("static/images/example.png"))
    let profile = profile(rootURL: root)
    let service = AssetResourceManagerService()
    let reviewed = try service.scan(profile: profile)
    try Data([0xff, 0xfe, 0xff]).write(to: root.appendingPathComponent("site.css"))
    let current = try service.scan(profile: profile)
    XCTAssertFalse(current.isComplete)
    XCTAssertEqual(current.skippedSupplementalFileCount, 1)
    assertCleanupReviewChanged {
      try service.validateOrphanedAssetsForCleanup(
        repositoryRootURL: root, assetRoot: "static", profileID: profile.id,
        items: reviewed.orphanedAssets, reviewedReport: reviewed)
    }
  }

  func testSupplementalReadBudgetStopsCleanupBeforeAnyFileIsMoved() throws {
    let root = try temporaryDirectory()
    _ = try makeAssetRepository(at: root)
    let asset = root.appendingPathComponent("static/images/example.png")
    try Data([1]).write(to: asset)
    let profile = profile(rootURL: root)
    let service = AssetResourceManagerService(maximumTotalSupplementalByteCount: 4)
    let reviewed = try service.scan(profile: profile)
    try ".banner { background: url(/images/example.png); }".write(
      to: root.appendingPathComponent("site.css"), atomically: true, encoding: .utf8)
    let current = try service.scan(profile: profile)
    XCTAssertTrue(current.wasTruncated)
    XCTAssertFalse(current.isComplete)
    assertCleanupReviewChanged {
      try service.validateOrphanedAssetsForCleanup(
        repositoryRootURL: root, assetRoot: "static", profileID: profile.id,
        items: reviewed.orphanedAssets, reviewedReport: reviewed)
    }
    XCTAssertTrue(FileManager.default.fileExists(atPath: asset.path))
  }

  func testLegacyReportWithoutSupplementalScanCannotAuthorizeCleanup() throws {
    let root = try temporaryDirectory()
    _ = try makeAssetRepository(at: root)
    try Data([1]).write(to: root.appendingPathComponent("static/images/example.png"))
    let profile = profile(rootURL: root)
    let service = AssetResourceManagerService()
    let report = try service.scan(profile: profile)
    var legacyJSON = try XCTUnwrap(
      JSONSerialization.jsonObject(with: JSONEncoder().encode(report)) as? [String: Any])
    legacyJSON.removeValue(forKey: "scannedSupplementalFileCount")
    legacyJSON.removeValue(forKey: "skippedSupplementalFileCount")
    let legacy = try JSONDecoder().decode(
      AssetResourceScanReport.self, from: JSONSerialization.data(withJSONObject: legacyJSON))
    XCTAssertFalse(legacy.isComplete)
    assertCleanupReviewChanged {
      try service.validateOrphanedAssetsForCleanup(
        repositoryRootURL: root, assetRoot: "static", profileID: profile.id,
        items: legacy.orphanedAssets, reviewedReport: legacy)
    }
  }

  func testFrontMatterCoversProtectAssetsAcrossFormatsAndFields() throws {
    let root = try temporaryDirectory()
    let posts = try makeAssetRepository(at: root)
    let service = AssetResourceManagerService()
    let documents = [
      "---\ncover: \"/images/yaml.png\"\n---\nBody",
      "---\r\nextra:\r\n  og_preview_img: '/images/zola.png'\r\n---\r\nBody",
      "+++\n[extra]\nimage = \"/images/toml.png\"\n+++\nBody",
      "---\nsocialImage: /images/quartz.png # cover\n---\nBody",
      "---\ncover: [\"/images/first.png\", '/images/second.png']\n---\nBody",
      "---\nimage: \"/images/space file.png\"\n---\nBody",
      "---\n\"cover\": \"/images/quoted.png\"\n---\nBody",
      "+++\n'cover' = '/images/quoted-toml.png'\n+++\nBody",
      "---\n\"co\\u0076er\": \"/images/escaped-key.png\"\n---\nBody",
      "+++\n\"extra\" . 'image' = '/images/dotted-key.png'\n+++\nBody",
    ]
    let names = [
      "yaml.png", "zola.png", "toml.png", "quartz.png", "first.png", "second.png", "space file.png",
      "quoted.png", "quoted-toml.png", "escaped-key.png",
      "dotted-key.png",
    ]
    for name in names {
      try Data([1]).write(to: root.appendingPathComponent("static/images/" + name))
    }
    for (index, document) in documents.enumerated() {
      try document.write(
        to: posts.appendingPathComponent("post-\(index).md"), atomically: true, encoding: .utf8)
    }
    let report = try service.scan(profile: profile(rootURL: root))
    XCTAssertTrue(report.isComplete)
    XCTAssertEqual(report.referencedAssetCount, names.count)
    XCTAssertTrue(report.orphanedAssets.isEmpty)
    XCTAssertTrue(report.brokenReferences.isEmpty)
    let nested = try XCTUnwrap(report.assets.first { $0.repositoryPath.hasSuffix("zola.png") })
    XCTAssertEqual(nested.references.first?.lineNumber, 3)
  }

  func testCoverAddedAfterReviewPreventsCleanup() throws {
    let root = try temporaryDirectory()
    let posts = try makeAssetRepository(at: root)
    let asset = root.appendingPathComponent("static/images/cover.png")
    try Data([1]).write(to: asset)
    let profile = profile(rootURL: root)
    let service = AssetResourceManagerService()
    let reviewed = try service.scan(profile: profile)
    let candidate = try XCTUnwrap(reviewed.orphanedAssets.first)
    try "---\ncover: \"/images/cover.png\"\n---\n".write(
      to: posts.appendingPathComponent("cover.md"), atomically: true, encoding: .utf8)
    assertCleanupReviewChanged {
      try service.validateOrphanedAssetsForCleanup(
        repositoryRootURL: root, assetRoot: "static", profileID: profile.id,
        items: [candidate], reviewedReport: reviewed)
    }
    XCTAssertTrue(FileManager.default.fileExists(atPath: asset.path))
  }

  func testUnsupportedCoverExpressionsCannotAuthorizeCleanup() throws {
    let root = try temporaryDirectory()
    let posts = try makeAssetRepository(at: root)
    try Data([1]).write(to: root.appendingPathComponent("static/images/cover.png"))
    let profile = profile(rootURL: root)
    let service = AssetResourceManagerService()
    let reviewed = try service.scan(profile: profile)
    for expression in [
      "*coverAlias", ">", "[images/cover.png]", "[\"/images/cover.png\", *alias]",
      "\n  - /images/cover.png", "\n- /images/cover.png", "\n  - \"/images/cover.png\"",
      "[\n  \"/images/cover.png\"\n]",
      "\n  \"/images/cover.png\"", "\n  /images/cover.png", "# comment\n  /images/cover.png",
    ] {
      try "---\ncover: \(expression)\n---\n".write(
        to: posts.appendingPathComponent("cover.md"), atomically: true, encoding: .utf8)
      XCTAssertFalse(try service.scan(profile: profile).isComplete)
      assertCleanupReviewChanged {
        try service.validateOrphanedAssetsForCleanup(
          repositoryRootURL: root, assetRoot: "static", profileID: profile.id,
          items: reviewed.orphanedAssets, reviewedReport: reviewed)
      }
    }
    for expression in ["\"\"\"\n/images/cover.png\n\"\"\"", "'''\n/images/cover.png\n'''"] {
      try "+++\ncover = \(expression)\n+++\n".write(
        to: posts.appendingPathComponent("cover.md"), atomically: true, encoding: .utf8)
      XCTAssertFalse(try service.scan(profile: profile).isComplete)
      assertCleanupReviewChanged {
        try service.validateOrphanedAssetsForCleanup(
          repositoryRootURL: root, assetRoot: "static", profileID: profile.id,
          items: reviewed.orphanedAssets, reviewedReport: reviewed)
      }
    }
  }

  func testEncodedFilenameDelimitersRemainReferencedAndBlockStaleCleanup() throws {
    let root = try temporaryDirectory()
    let images = root.appendingPathComponent("static/images", isDirectory: true)
    try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
    let filenames = ["photo#1.png", "photo?1.png", "photo%231.png", "normal.png"]
    for filename in filenames {
      try Data([1, 2]).write(to: images.appendingPathComponent(filename))
    }
    let service = AssetResourceManagerService()
    let profileID = UUID()
    let before = try service.scan(
      repositoryRootURL: root, assetRoot: "static", profileID: profileID)
    XCTAssertEqual(before.orphanedAssets.count, filenames.count)
    try """
    ![hash](/images/photo%231.png?width=200#preview)
    ![question](/images/photo%3F1.png#preview)
    ![percent](/images/photo%25231.png)
    ![normal](/images/normal.png?width=200#preview)
    """.write(to: root.appendingPathComponent("post.md"), atomically: true, encoding: .utf8)

    let after = try service.scan(repositoryRootURL: root, assetRoot: "static", profileID: profileID)
    XCTAssertEqual(after.referencedAssetCount, filenames.count)
    XCTAssertTrue(after.brokenReferences.isEmpty)
    XCTAssertTrue(after.orphanedAssets.isEmpty)
    assertCleanupReviewChanged {
      try service.validateOrphanedAssetsForCleanup(
        repositoryRootURL: root, assetRoot: "static", profileID: profileID,
        items: before.orphanedAssets, reviewedReport: before)
    }
    for filename in filenames {
      XCTAssertTrue(
        FileManager.default.fileExists(atPath: images.appendingPathComponent(filename).path))
    }
  }

  func testScanFindsOrphanedImagesAttachmentsAndBrokenLocalReferences() throws {
    let rootURL = try temporaryDirectory()
    let postsURL = rootURL.appendingPathComponent("content/posts", isDirectory: true)
    let imagesURL = rootURL.appendingPathComponent("static/images", isDirectory: true)
    let filesURL = rootURL.appendingPathComponent("static/files", isDirectory: true)
    try FileManager.default.createDirectory(at: postsURL, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: imagesURL, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: filesURL, withIntermediateDirectories: true)

    try Data(repeating: 1, count: 300_000).write(to: imagesURL.appendingPathComponent("used.jpg"))
    try Data([2, 3]).write(to: imagesURL.appendingPathComponent("orphan.png"))
    try Data([4, 5]).write(to: filesURL.appendingPathComponent("report.pdf"))
    try Data([6, 7]).write(to: rootURL.appendingPathComponent("outside.png"))
    try """
    # Article

    ![used](/images/used.jpg)

    <img src="/images/used.jpg">

    [report](../../static/files/report.pdf)

    ![missing](/images/missing.png)

    [outside](../../outside.png)

    ```markdown
    ![fake](/images/fake.png)
    ```

    `![inline](/images/inline.png)`

    ![external](https://example.com/image.png)
    """.write(
      to: postsURL.appendingPathComponent("article.md"),
      atomically: true,
      encoding: .utf8
    )
    let report = try AssetResourceManagerService().scan(
      repositoryRootURL: rootURL,
      assetRoot: "static",
      profileID: UUID()
    )

    XCTAssertEqual(
      report.assets.map(\.repositoryPath),
      ["static/files/report.pdf", "static/images/orphan.png", "static/images/used.jpg"]
    )
    XCTAssertEqual(report.referencedAssetCount, 2)
    XCTAssertEqual(report.orphanedAssets.map(\.repositoryPath), ["static/images/orphan.png"])
    XCTAssertEqual(report.orphanedByteSize, 2)
    XCTAssertEqual(report.compressionCandidates.map(\.repositoryPath), ["static/images/used.jpg"])

    let used = try XCTUnwrap(
      report.assets.first(where: { $0.repositoryPath == "static/images/used.jpg" }))
    XCTAssertEqual(used.references.count, 2)
    XCTAssertTrue(
      used.references.allSatisfy { $0.sourceMarkdownPath == "content/posts/article.md" })

    XCTAssertEqual(report.brokenReferences.count, 2)
    XCTAssertTrue(
      report.brokenReferences.contains { reference in
        reference.rawPath == "/images/missing.png" && reference.kind == .missing
      })
    XCTAssertTrue(
      report.brokenReferences.contains { reference in
        reference.rawPath == "../../outside.png" && reference.kind == .outsideAssetRoot
      })
    XCTAssertFalse(report.brokenReferences.contains { $0.rawPath.contains("fake.png") })
    XCTAssertFalse(report.brokenReferences.contains { $0.rawPath.contains("inline.png") })
    XCTAssertEqual(report.scannedMarkdownFileCount, 1)
  }

  func testScanRejectsAssetRootSymlink() throws {
    let rootURL = try temporaryDirectory()
    let actualURL = rootURL.appendingPathComponent("actual", isDirectory: true)
    try FileManager.default.createDirectory(at: actualURL, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
      at: rootURL.appendingPathComponent("static"),
      withDestinationURL: actualURL
    )

    XCTAssertThrowsError(
      try AssetResourceManagerService().scan(
        repositoryRootURL: rootURL,
        assetRoot: "static"
      )
    ) { error in
      XCTAssertEqual(error as? AssetResourceManagerError, .invalidAssetRoot)
    }
  }

  func testScanAsyncHonorsCancellation() async throws {
    let rootURL = try temporaryDirectory()
    try FileManager.default.createDirectory(
      at: rootURL.appendingPathComponent("static", isDirectory: true),
      withIntermediateDirectories: true
    )
    let scanProfile = profile(rootURL: rootURL)

    let task = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return try await AssetResourceManagerService().scanAsync(
        profile: scanProfile
      )
    }

    do {
      _ = try await task.value
      XCTFail("Expected cancellation")
    } catch is CancellationError {
      // Expected.
    }
  }

  func testCumulativeMarkdownBudgetMarksScanIncompleteAndPreventsSafeOrphanCleanup() throws {
    let rootURL = try temporaryDirectory()
    let postsURL = rootURL.appendingPathComponent("content/posts", isDirectory: true)
    let imagesURL = rootURL.appendingPathComponent("static/images", isDirectory: true)
    try FileManager.default.createDirectory(at: postsURL, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: imagesURL, withIntermediateDirectories: true)
    try Data([1]).write(to: imagesURL.appendingPathComponent("one.png"))
    try Data([2]).write(to: imagesURL.appendingPathComponent("two.png"))

    let firstDocument = "![one](/images/one.png)\n"
    let secondDocument = "![two](/images/two.png)\n"
    try firstDocument.write(
      to: postsURL.appendingPathComponent("01-first.md"), atomically: true, encoding: .utf8)
    try secondDocument.write(
      to: postsURL.appendingPathComponent("02-second.md"), atomically: true, encoding: .utf8)

    // Enumeration order is unspecified; either equally sized document fits.
    XCTAssertEqual(firstDocument.utf8.count, secondDocument.utf8.count)
    let cleanupProfile = profile(rootURL: rootURL)
    let constrainedService = AssetResourceManagerService(
      maximumTotalMarkdownByteCount: Int64(firstDocument.lengthOfBytes(using: .utf8))
    )
    let report = try constrainedService.scan(
      repositoryRootURL: rootURL, assetRoot: "static", profileID: cleanupProfile.id
    )

    XCTAssertEqual(report.scannedMarkdownFileCount, 1)
    XCTAssertTrue(report.wasTruncated)
    XCTAssertFalse(report.isComplete)
    XCTAssertEqual(report.referencedAssetCount, 1)
    XCTAssertEqual(report.orphanedAssets.count, 1)

    assertCleanupReviewChanged {
      _ = try constrainedService.moveOrphanedAssetsToTrash(
        profile: cleanupProfile,
        items: report.orphanedAssets,
        reviewedReport: report
      )
    }
    XCTAssertTrue(
      report.orphanedAssets.allSatisfy {
        FileManager.default.fileExists(atPath: $0.absoluteFilePath)
      })
  }

  func testCleanupRejectsReferenceAddedAfterReviewWithoutChangingAssetMetadata() throws {
    let rootURL = try temporaryDirectory()
    let postsURL = try makeAssetRepository(at: rootURL)
    let assetURL = rootURL.appendingPathComponent("static/images/stale.png")
    try Data([1, 2, 3]).write(to: assetURL)
    let cleanupProfile = profile(rootURL: rootURL)
    let service = AssetResourceManagerService()
    let report = try service.scan(profile: cleanupProfile)
    let item = try XCTUnwrap(report.orphanedAssets.first)
    let originalAttributes = try FileManager.default.attributesOfItem(atPath: assetURL.path)

    try "![now referenced](/images/stale.png)\n".write(
      to: postsURL.appendingPathComponent("new-reference.md"), atomically: true, encoding: .utf8
    )

    assertCleanupReviewChanged {
      _ = try service.moveOrphanedAssetsToTrash(
        profile: cleanupProfile, items: [item], reviewedReport: report
      )
    }
    XCTAssertTrue(FileManager.default.fileExists(atPath: assetURL.path))
    let currentAttributes = try FileManager.default.attributesOfItem(atPath: assetURL.path)
    XCTAssertEqual(currentAttributes[.size] as? NSNumber, originalAttributes[.size] as? NSNumber)
    XCTAssertEqual(
      currentAttributes[.modificationDate] as? Date,
      originalAttributes[.modificationDate] as? Date
    )
  }

  func testCleanupRejectsEntireBatchWhenOneReviewedOrphanBecomesReferenced() throws {
    let rootURL = try temporaryDirectory()
    let postsURL = try makeAssetRepository(at: rootURL)
    let firstURL = rootURL.appendingPathComponent("static/images/first.png")
    let secondURL = rootURL.appendingPathComponent("static/images/second.png")
    try Data([1]).write(to: firstURL)
    try Data([2]).write(to: secondURL)
    let cleanupProfile = profile(rootURL: rootURL)
    let service = AssetResourceManagerService()
    let report = try service.scan(profile: cleanupProfile)
    XCTAssertEqual(report.orphanedAssets.count, 2)

    try "![first](/images/first.png)\n".write(
      to: postsURL.appendingPathComponent("first-is-now-used.md"), atomically: true, encoding: .utf8
    )
    let freshReport = try service.scan(profile: cleanupProfile)
    XCTAssertFalse(
      try XCTUnwrap(
        freshReport.assets.first(where: { $0.repositoryPath == "static/images/first.png" })
      )
      .isOrphaned
    )
    XCTAssertTrue(
      try XCTUnwrap(
        freshReport.assets.first(where: { $0.repositoryPath == "static/images/second.png" })
      )
      .isOrphaned
    )

    assertCleanupReviewChanged {
      _ = try service.moveOrphanedAssetsToTrash(
        profile: cleanupProfile, items: report.orphanedAssets, reviewedReport: report
      )
    }
    XCTAssertTrue(FileManager.default.fileExists(atPath: firstURL.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: secondURL.path))
  }

  func testCleanupRejectsReviewFromAnotherRepositoryAndProfile() throws {
    let firstRootURL = try temporaryDirectory()
    _ = try makeAssetRepository(at: firstRootURL)
    let firstAssetURL = firstRootURL.appendingPathComponent("static/images/shared.png")
    try Data([1]).write(to: firstAssetURL)
    let firstProfile = profile(rootURL: firstRootURL)
    let service = AssetResourceManagerService()
    let firstReport = try service.scan(profile: firstProfile)
    let reviewedItem = try XCTUnwrap(firstReport.orphanedAssets.first)

    let secondRootURL = try temporaryDirectory()
    _ = try makeAssetRepository(at: secondRootURL)
    let secondAssetURL = secondRootURL.appendingPathComponent("static/images/shared.png")
    try Data([2]).write(to: secondAssetURL)
    var secondProfile = profile(rootURL: secondRootURL)
    secondProfile.id = UUID()

    assertCleanupReviewChanged {
      _ = try service.moveOrphanedAssetsToTrash(
        profile: secondProfile, items: [reviewedItem], reviewedReport: firstReport
      )
    }
    XCTAssertTrue(FileManager.default.fileExists(atPath: firstAssetURL.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: secondAssetURL.path))
  }

  func testUnchangedReviewPassesInternalValidationWithoutMovingAsset() throws {
    let rootURL = try temporaryDirectory()
    _ = try makeAssetRepository(at: rootURL)
    let assetURL = rootURL.appendingPathComponent("static/images/unchanged.png")
    try Data([1, 2]).write(to: assetURL)
    let cleanupProfile = profile(rootURL: rootURL)
    let service = AssetResourceManagerService()
    let report = try service.scan(profile: cleanupProfile)
    let item = try XCTUnwrap(report.orphanedAssets.first)

    XCTAssertNoThrow(
      try service.validateOrphanedAssetsForCleanup(
        repositoryRootURL: rootURL,
        assetRoot: cleanupProfile.assetRoot,
        profileID: cleanupProfile.id,
        items: [item],
        reviewedReport: report
      )
    )
    XCTAssertTrue(FileManager.default.fileExists(atPath: assetURL.path))
  }

  func testReviewedAssetMovesToSameVolumeTrashWithoutOverwritingNames() throws {
    let root = try temporaryDirectory()
    let trash = try temporaryDirectory()
    _ = try makeAssetRepository(at: root)
    let asset = root.appendingPathComponent("static/images/orphan.png")
    let contents = Data([1, 2])
    let existing = Data([3, 4])
    try contents.write(to: asset)
    try existing.write(to: trash.appendingPathComponent(asset.lastPathComponent))
    let service = AssetResourceManagerService()
    let profile = profile(rootURL: root)
    let report = try service.scan(profile: profile)
    let item = try XCTUnwrap(report.orphanedAssets.first)

    let result = try service.moveOrphanedAssetsToTrash(
      repositoryRootURL: root, assetRoot: profile.assetRoot, profileID: profile.id,
      items: [item], reviewedReport: report, trashDirectory: service.canonicalFileURL(trash)
    )

    XCTAssertTrue(result.needsReviewPaths.isEmpty)
    XCTAssertTrue(result.failedPaths.isEmpty)
    XCTAssertEqual(result.movedToTrashPaths, [item.repositoryPath])
    XCTAssertFalse(FileManager.default.fileExists(atPath: asset.path))
    XCTAssertEqual(
      try Data(contentsOf: trash.appendingPathComponent(asset.lastPathComponent)), existing)
    let relocated = try FileManager.default.contentsOfDirectory(
      at: trash, includingPropertiesForKeys: nil
    )
    .first { $0.lastPathComponent != asset.lastPathComponent }
    XCTAssertEqual(try Data(contentsOf: XCTUnwrap(relocated)), contents)
  }

  func testMoveOrphanedAssetsHandlesTrashDirectoryLookupError() throws {
    final class FailingTrashURLFileManager: FileManager {
      override func url(
        for directory: SearchPathDirectory,
        in domain: SearchPathDomainMask,
        appropriateFor url: URL?,
        create shouldCreate: Bool
      ) throws -> URL {
        if directory == .trashDirectory {
          throw NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError)
        }
        return try super.url(
          for: directory, in: domain, appropriateFor: url, create: shouldCreate)
      }
    }

    let root = try temporaryDirectory()
    _ = try makeAssetRepository(at: root)
    let asset = root.appendingPathComponent("static/images/orphan-fallback.png")
    try Data([9, 8]).write(to: asset)
    let service = AssetResourceManagerService(fileManager: FailingTrashURLFileManager())
    let cleanupProfile = profile(rootURL: root)
    let report = try service.scan(profile: cleanupProfile)
    let item = try XCTUnwrap(report.orphanedAssets.first)

    let result = try service.moveOrphanedAssetsToTrash(
      repositoryRootURL: root, assetRoot: cleanupProfile.assetRoot, profileID: cleanupProfile.id,
      items: [item], reviewedReport: report
    )
    XCTAssertEqual(result.movedToTrashPaths, [])
    XCTAssertEqual(result.needsReviewPaths, [item.repositoryPath])
    XCTAssertTrue(FileManager.default.fileExists(atPath: asset.path))
  }

  func testExtractReferencesPreservesLineNumbersAndExcludesCodeAcrossCRLFAndEmoji() throws {
    let service = AssetResourceManagerService()
    let yamlMarkdown = [
      "---",
      "cover: /images/yaml-cover.png",
      "---",
      "Hello 😀 ![inline](/images/inline.png)",
      "```markdown",
      "![ignored](/images/in-fence.png)",
      "```",
      "<img src=\"/images/html-attr.png\">",
      "Inline code `![ignored](/images/in-code.png)` and [refdef]",
      "[refdef]: /images/def.png",
    ].joined(separator: "\r\n")

    let yamlRefs = try service.extractReferences(
      text: yamlMarkdown, documentPath: "content/posts/test.md")
    let yamlByPath = Dictionary(uniqueKeysWithValues: yamlRefs.map { ($0.rawPath, $0) })

    XCTAssertNil(yamlByPath["/images/in-fence.png"])
    XCTAssertNil(yamlByPath["/images/in-code.png"])
    XCTAssertEqual(yamlByPath["/images/yaml-cover.png"]?.lineNumber, 2)
    XCTAssertEqual(yamlByPath["/images/inline.png"]?.lineNumber, 4)
    XCTAssertEqual(yamlByPath["/images/inline.png"]?.isImageSyntax, true)
    XCTAssertEqual(yamlByPath["/images/html-attr.png"]?.lineNumber, 8)
    XCTAssertEqual(yamlByPath["/images/def.png"]?.lineNumber, 10)

    let inlineRef = try XCTUnwrap(yamlByPath["/images/inline.png"])
    let nsSource = yamlMarkdown as NSString
    XCTAssertEqual(
      nsSource.substring(
        with: NSRange(location: inlineRef.tokenUTF16Location, length: inlineRef.tokenUTF16Length)
      ),
      "/images/inline.png"
    )

    let tomlMarkdown = [
      "+++",
      "image = \"/images/toml-cover.png\"",
      "+++",
      "Body <a href=\"/images/doc.pdf\">pdf</a>",
    ].joined(separator: "\n")
    let tomlRefs = try service.extractReferences(
      text: tomlMarkdown, documentPath: "content/posts/toml.md")
    let tomlByPath = Dictionary(uniqueKeysWithValues: tomlRefs.map { ($0.rawPath, $0) })
    XCTAssertEqual(tomlByPath["/images/toml-cover.png"]?.lineNumber, 2)
    XCTAssertEqual(tomlByPath["/images/toml-cover.png"]?.isImageSyntax, true)
    XCTAssertEqual(tomlByPath["/images/doc.pdf"]?.lineNumber, 4)
    XCTAssertEqual(tomlByPath["/images/doc.pdf"]?.isImageSyntax, false)
  }

  private func profile(rootURL: URL) -> SiteProfile {
    var profile = SiteProfile.defaultProfile
    profile.localRepositoryRootPath = rootURL.path
    profile.assetRoot = "static"
    return profile
  }

  private func makeAssetRepository(at rootURL: URL) throws -> URL {
    let postsURL = rootURL.appendingPathComponent("content/posts", isDirectory: true)
    let imagesURL = rootURL.appendingPathComponent("static/images", isDirectory: true)
    try FileManager.default.createDirectory(at: postsURL, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: imagesURL, withIntermediateDirectories: true)
    return postsURL
  }

  private func assertCleanupReviewChanged(
    _ expression: () throws -> Void,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    XCTAssertThrowsError(try expression(), file: file, line: line) { error in
      XCTAssertEqual(
        error as? AssetResourceManagerError, .cleanupReviewChanged, file: file, line: line)
    }
  }

  private func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "AssetResourceManagerServiceTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: url) }
    return url
  }
}
