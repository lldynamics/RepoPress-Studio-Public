import CoreGraphics
import CryptoKit
import ImageIO
import PublishingCoreSupport
import PublishingDomainContracts
import UniformTypeIdentifiers
import XCTest

@testable import PublishingWorkbenchCore

final class ImagePrivacyWorkflowTests: XCTestCase {
  func testManagedImportRemovesSensitiveMetadataByDefault() throws {
    let root = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let sourceURL = root.appendingPathComponent("phone-photo.jpg")
    try writeSensitiveJPEG(to: sourceURL)

    let sanitizer = ImagePrivacySanitizingService()
    XCTAssertTrue(try sanitizer.inspect(at: sourceURL).requiresSanitization)

    let store = ManagedAttachmentFileStore(
      rootDirectoryURL: root.appendingPathComponent("Managed", isDirectory: true)
    )
    let managedURL = try store.storeFile(at: sourceURL, attachmentID: UUID())

    XCTAssertNotEqual(managedURL.standardizedFileURL, sourceURL.standardizedFileURL)
    XCTAssertFalse(try sanitizer.inspect(at: managedURL).requiresSanitization)
  }

  func testWorkbenchReportBatchAndPreflightSharePrivacyState() throws {
    let root = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let sourceURL = root.appendingPathComponent("location.jpg")
    try writeSensitiveJPEG(to: sourceURL)

    let attachment = DraftAttachment(
      originalFilename: "location.jpg",
      relativePublishPath: "/images/location.jpg",
      repositoryPath: "static/images/location.jpg",
      altText: "Location",
      byteSize: Int64((try Data(contentsOf: sourceURL)).count),
      sourceFilePath: sourceURL.path
    )
    let profile = SiteProfile.defaultProfile
    let draft = ArticleDraft(
      siteProfileID: profile.id,
      title: "Privacy",
      slug: "privacy",
      bodyMarkdown: "![Location](/images/location.jpg)",
      attachments: [attachment]
    )
    let workbench = SiteImageWorkbenchService()

    let report = workbench.report(draft: draft, profile: profile)
    XCTAssertEqual(report.sensitiveMetadataCount, 1)
    XCTAssertEqual(report.items.first?.privacyStatus, .sensitive)
    XCTAssertTrue(report.issues.contains { $0.kind == .sensitiveMetadata })

    let preflight = PreflightCheckService().run(
      draft: draft,
      allDrafts: [draft],
      profile: profile,
      includeRepositoryReadiness: false
    )
    XCTAssertTrue(
      preflight.contains {
        $0.title == "图片包含隐私元数据"
          && $0.severity == .error
          && $0.category == .publicRisk
      })

    let result = try workbench.sanitizeImagePrivacyAttachments(
      draft: draft,
      destinationDirectory: root.appendingPathComponent("Sanitized", isDirectory: true)
    )
    XCTAssertEqual(result.optimizedCount, 1)
    let updatedAttachment = try XCTUnwrap(result.draft.attachments.first)
    let sanitizedPath = try XCTUnwrap(updatedAttachment.sourceFilePath)
    XCTAssertNotEqual(sanitizedPath, sourceURL.path)
    XCTAssertFalse(
      try ImagePrivacySanitizingService().inspect(
        at: URL(fileURLWithPath: sanitizedPath)
      ).requiresSanitization
    )

    let cleanPreflight = PreflightCheckService().run(
      draft: result.draft,
      allDrafts: [result.draft],
      profile: profile,
      includeRepositoryReadiness: false
    )
    XCTAssertFalse(cleanPreflight.contains { $0.title == "图片包含隐私元数据" })
  }

  private func writeSensitiveJPEG(to url: URL) throws {
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard
      let context = CGContext(
        data: nil,
        width: 4,
        height: 3,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      ),
      let image = context.makeImage(),
      let destination = CGImageDestinationCreateWithURL(
        url as CFURL,
        UTType.jpeg.identifier as CFString,
        1,
        nil
      )
    else {
      return XCTFail("Unable to create JPEG fixture")
    }

    let properties: [CFString: Any] = [
      kCGImagePropertyGPSDictionary: [
        kCGImagePropertyGPSLatitudeRef: "N",
        kCGImagePropertyGPSLatitude: 31.2304,
        kCGImagePropertyGPSLongitudeRef: "E",
        kCGImagePropertyGPSLongitude: 121.4737,
      ],
      kCGImagePropertyExifDictionary: [
        kCGImagePropertyExifDateTimeOriginal: "2026:08:28 12:00:00"
      ],
      kCGImagePropertyTIFFDictionary: [
        kCGImagePropertyTIFFMake: "Private Camera",
        kCGImagePropertyTIFFModel: "Serial Device",
      ],
    ]
    CGImageDestinationAddImage(destination, image, properties as CFDictionary)
    XCTAssertTrue(CGImageDestinationFinalize(destination))
  }

  private func makeTemporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(
      "ImagePrivacyWorkflowTests-\(UUID().uuidString)",
      isDirectory: true
    )
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }
}

extension ImagePrivacyWorkflowTests {
  func testRepositoryImportDefaultsToUnmodifiedBytesAndSanitizesOnlyNewCopy() throws {
    let root = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("private.jpg")
    try writeSensitiveJPEG(to: source)
    let original = try Data(contentsOf: source)
    let (profile, inventory) = try repository(at: root)
    let service = RepositoryImageInventoryService()
    let originalName = try service.importImage(
      source, folder: "static", inventory: inventory, profile: profile)
    XCTAssertEqual(originalName, "private.jpg")
    let retained = service.importImageItem(
      source, folder: "static", inventory: inventory, profile: profile, sanitizeMetadata: false)
    let cleaned = service.importImageItem(
      source, folder: "static", inventory: inventory, profile: profile, sanitizeMetadata: true)
    guard case .imported(let first) = retained.outcome,
      case .imported(let second) = cleaned.outcome
    else { return XCTFail("Expected two copies: \(retained), \(cleaned)") }
    XCTAssertEqual(first.privacy, .retained(hasGPS: true))
    XCTAssertEqual(first.name, "private-2.jpg")
    XCTAssertEqual(second.privacy, .sanitized)
    XCTAssertEqual(second.name, "private-3.jpg")
    let assets = root.appendingPathComponent("static")
    let copy = try Data(contentsOf: assets.appendingPathComponent(second.name))
    XCTAssertEqual(try Data(contentsOf: source), original)
    XCTAssertEqual(try Data(contentsOf: assets.appendingPathComponent(originalName)), original)
    XCTAssertEqual(try Data(contentsOf: assets.appendingPathComponent(first.name)), original)
    XCTAssertFalse(try ImagePrivacySanitizingService().inspect(data: copy).requiresSanitization)
    let report = RepositoryImageImportReport(items: [retained, cleaned])
    XCTAssertEqual(report.needsReview, 1)
    XCTAssertEqual(report.savedBytes, Int64(original.count - copy.count))
  }

  func testRepositoryImportReportPreservesEveryFailureAndSkipsUnsafeCleanup() throws {
    let root = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let (profile, inventory) = try repository(at: root)
    let svg = root.appendingPathComponent("diagram.svg")
    try Data(#"<svg xmlns="http://www.w3.org/2000/svg" width="2" height="2"/>"#.utf8)
      .write(to: svg)
    let plain = root.appendingPathComponent("plain.png")
    try TestWorkbenchFactory.makePNG(red: 0, green: 1, blue: 0).write(to: plain)
    try Data("not an image".utf8).write(to: root.appendingPathComponent("bad.png"))
    func item(_ path: String, repeated: Bool = false, clean: Bool = true)
      -> RepositoryImageImportReport.Item
    {
      RepositoryImageInventoryService().importImageItem(
        root.appendingPathComponent(path), folder: "static", inventory: inventory,
        profile: profile, sanitizeMetadata: clean, repeated: repeated)
    }
    let skipped = item("diagram.svg")
    XCTAssertEqual(skipped.outcome, .skipped(.cannotSanitize))
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: root.appendingPathComponent("static/diagram.svg").path)
    )
    let report = RepositoryImageImportReport(items: [
      skipped, item("plain.png"), item("bad.png"), item("missing.jpg"),
      item("plain.png", repeated: true), item("static/plain.png"), item("notes.md"),
      item("diagram.svg", clean: false),
    ])
    XCTAssertEqual(report.imported, 2)
    XCTAssertEqual(report.skipped, 4)
    XCTAssertEqual(report.failed, 2)
    XCTAssertEqual(report.needsReview, 1)
    XCTAssertEqual(report.savedBytes, 0)
    XCTAssertEqual(report.items[4].outcome, .skipped(.duplicate))
    XCTAssertEqual(report.items[5].outcome, .skipped(.alreadyInFolder))
    XCTAssertEqual(report.items[6].outcome, .skipped(.unsupported))
    guard case .failed(let invalid) = report.items[2].outcome,
      case .failed(let missing) = report.items[3].outcome,
      case .imported(let clean) = report.items[1].outcome,
      case .imported(let unchecked) = report.items[7].outcome
    else { return XCTFail("Unexpected import report: \(report)") }
    XCTAssertNotEqual(invalid, missing)
    XCTAssertEqual(clean.privacy, .noFindings)
    XCTAssertEqual(unchecked.privacy, .notFullyChecked)
    XCTAssertEqual(
      report.items.map(\.filename).prefix(4),
      ["diagram.svg", "plain.png", "bad.png", "missing.jpg"])
  }

  func testRepositoryImportWillNotFlattenAnimationOrClaimItWasCleaned() throws {
    let root = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let (profile, inventory) = try repository(at: root)
    let source = root.appendingPathComponent("frames.gif")
    let gif = try XCTUnwrap(
      CGImageDestinationCreateWithURL(source as CFURL, UTType.gif.identifier as CFString, 2, nil))
    for red: CGFloat in [0, 1] {
      let png = try TestWorkbenchFactory.makePNG(red: red, green: 0, blue: 0)
      let frame = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
      CGImageDestinationAddImageFromSource(gif, frame, 0, nil)
    }
    XCTAssertTrue(CGImageDestinationFinalize(gif))
    let service = RepositoryImageInventoryService()
    let skip = service.importImageItem(
      source, folder: "static", inventory: inventory, profile: profile, sanitizeMetadata: true)
    XCTAssertEqual(skip.outcome, .skipped(.cannotSanitize))
    let destination = root.appendingPathComponent("static/frames.gif")
    XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    let keep = service.importImageItem(
      source, folder: "static", inventory: inventory, profile: profile, sanitizeMetadata: false)
    guard case .imported(let copy) = keep.outcome else { return XCTFail("Expected a copy") }
    XCTAssertEqual(copy.privacy, .notFullyChecked)
    XCTAssertEqual(try Data(contentsOf: destination), try Data(contentsOf: source))
  }

  func testPublishReviewChecksOnlyIncludedVersionsAndWarnsOnUnverifiableHistory() throws {
    let root = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let privateURL = root.appendingPathComponent("location.jpg")
    try writeSensitiveJPEG(to: privateURL)
    let plain = root.appendingPathComponent("clean.jpg")
    try ImagePrivacySanitizingService().sanitize(at: privateURL, to: plain)
    try FileManager.default.createSymbolicLink(
      at: root.appendingPathComponent("link.jpg"), withDestinationURL: plain)
    func entry(_ path: String, version: URL, kind: RepositoryWorktreePublishEntryKind = .modified)
      throws -> RepositoryWorktreePublishEntry
    {
      let data = try Data(contentsOf: version)
      let blob = Data("blob \(data.count)\0".utf8) + data
      let oid = Insecure.SHA1.hash(data: blob).map { String(format: "%02x", $0) }.joined()
      return .init(kind: kind, status: " M", path: path, blobOID: oid)
    }
    let clean = try entry("clean.jpg", version: plain)
    let pending = try entry("location.jpg", version: privateURL, kind: .added)
    let changed = try entry("clean.jpg", version: privateURL)
    let history = RepositoryWorktreePushRetrySnapshot(
      repositoryRoot: root.path, gitCommonDirectory: "", branch: "main", originURL: "",
      remoteBranchSHA: "a", localHeadSHA: "b", localTreeSHA: "", commitCount: 1, entries: [],
      commitReviews: [
        .init(commitSHA: "b", parentSHA: "a", entries: [changed], fileReviews: [])
      ])
    let ignored: [RepositoryWorktreePublishEntry] = [
      clean, .init(kind: .deleted, status: " D", path: "old.jpg"),
      .init(kind: .added, status: "??", path: "post.md"),
    ]
    XCTAssertTrue(
      RepositoryPublishImagePrivacyReview.diagnostics(
        rootPath: root.path, entries: ignored, history: nil
      ).isEmpty)
    let snapshot = RepositoryWorktreePublishSnapshot(
      repositoryRoot: root.path, gitCommonDirectory: "", branch: "main", headSHA: "b",
      originURL: "", remoteBranchSHA: "a", statusFingerprint: "",
      entries: [clean, pending, try entry("link.jpg", version: plain)], outgoingHistory: history)
    let report = try RepositoryDraftSourceReview.validatedReport(
      snapshot: snapshot, profile: .defaultProfile, analyzer: .init())
    let warning = try XCTUnwrap(report.warnings.first { $0.code == .imagePrivacyMetadata })
    XCTAssertEqual(warning.paths, ["clean.jpg", "link.jpg", "location.jpg"])
    XCTAssertTrue(warning.message.contains("location.jpg"))
    XCTAssertFalse(warning.message.contains("Private Camera"))
    XCTAssertTrue(report.canPublish)
  }

  private func repository(at root: URL) throws -> (SiteProfile, RepositoryImageInventory) {
    var profile = SiteProfile.defaultProfile
    profile.localRepositoryRootPath = root.path
    profile.assetRoot = "static"
    try FileManager.default.createDirectory(
      at: root.appendingPathComponent("static"), withIntermediateDirectories: true)
    return (profile, try RepositoryImageInventoryService().inventory(drafts: [], profile: profile))
  }
}
