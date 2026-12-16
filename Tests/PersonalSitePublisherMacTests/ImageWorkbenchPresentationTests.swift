import AppKit
import Combine
import PublishingDomainContracts
import SwiftUI
import XCTest

@testable import PersonalSitePublisherMac
@testable import PublishingWorkbenchCore

final class ImageWorkbenchPresentationTests: XCTestCase {
  @MainActor
  func testCoverSelectionChecksTheDraftAndLiveImageBeforeRefreshing() {
    let image = DraftAttachment(
      originalFilename: "lake.png", relativePublishPath: "lake.png", repositoryPath: "lake.png")
    let other = DraftAttachment(
      originalFilename: "sound.mp3", relativePublishPath: "sound.mp3", repositoryPath: "sound.mp3")
    let video = DraftAttachment(
      originalFilename: "film.mp4", relativePublishPath: "film.mp4", repositoryPath: "film.mp4")
    var article = ArticleDraft(siteProfileID: UUID(), title: "Cover")
    article.attachments = [image, other, video]
    var refreshes = 0
    let picker = ArticleCoverSelection(
      draft: Binding(get: { article }, set: { article = $0 }), onChange: { refreshes += 1 })
    let id = article.id
    picker.select(other.id, for: id)
    picker.select(video.id, for: id)
    picker.select(UUID(), for: id)
    picker.select(image.id, for: UUID())
    XCTAssertNil(article.coverAttachmentID)
    XCTAssertEqual(refreshes, 0)
    picker.select(image.id, for: id)
    picker.select(image.id, for: id)
    XCTAssertEqual(article.coverAttachmentID, image.id)
    XCTAssertEqual(refreshes, 1)
    picker.select(nil, for: id)
    XCTAssertNil(article.coverAttachmentID)
    XCTAssertEqual(refreshes, 2)
  }

  func testBatchActionsExposeSixStableUniqueIdentifiers() {
    let actions = ImageWorkbenchBatchAction.allActions

    XCTAssertEqual(
      actions.map(\.id),
      [
        "fill-metadata",
        "optimize-jpeg",
        "convert-webp",
        "optimize-svg",
        "resize-large-images",
        "remove-privacy-metadata",
      ]
    )
    XCTAssertEqual(Set(actions.map(\.id)).count, actions.count)
    XCTAssertEqual(
      actions.map(\.accessibilityIdentifier),
      [
        "image-action-fill-metadata",
        "image-action-optimize-jpeg",
        "image-action-convert-webp",
        "image-action-optimize-svg",
        "image-action-resize-large-images",
        "image-action-remove-privacy-metadata",
      ]
    )
    XCTAssertEqual(Set(actions.map(\.accessibilityIdentifier)).count, actions.count)

    let privacyAction = ImageWorkbenchBatchAction.file(.removePrivacyMetadata)
    XCTAssertEqual(privacyAction.title, "清除隐私信息")
    XCTAssertEqual(privacyAction.id, "remove-privacy-metadata")
    XCTAssertTrue(privacyAction.shortDescription.contains("脱敏副本"))
  }

  func testBatchActionTargetCountsMatchVisibleEligibleImages() {
    let metadataAndJPEG = makeItem(
      filename: "hero.jpg",
      missingAltText: true,
      missingCaption: true,
      canOptimizeJPEG: true,
      canConvertToWebP: true,
      canResizeImage: true
    )
    let metadataAndSVG = makeItem(
      filename: "diagram.svg",
      missingCaption: true,
      canOptimizeSVG: true,
      hasSensitiveMetadata: true
    )
    let sensitiveOnly = makeItem(filename: "private.jpg", hasSensitiveMetadata: true)
    let unaffected = makeItem(filename: "ready.png")
    let draftSummary = makeDraftSummary(
      issueCount: 2,
      errorCount: 0,
      warningCount: 2,
      items: [metadataAndJPEG, metadataAndSVG, sensitiveOnly, unaffected]
    )
    let summary = ImageWorkbenchSiteSummary(
      draftCount: 1,
      imageCount: 4,
      totalByteSize: 3_000,
      issueCount: 2,
      errorCount: 0,
      warningCount: 2,
      missingAltTextCount: 1,
      missingCaptionCount: 2,
      missingSourceCount: 0,
      optimizableJPEGCount: 1,
      webPConvertibleCount: 1,
      optimizableSVGCount: 1,
      resizableImageCount: 1,
      draftSummaries: [draftSummary]
    )
    let counts = Dictionary(
      uniqueKeysWithValues: ImageWorkbenchBatchAction.allActions.map {
        ($0.id, $0.targetCount(in: summary))
      }
    )

    XCTAssertEqual(counts["fill-metadata"], 2)
    XCTAssertEqual(counts["optimize-jpeg"], 1)
    XCTAssertEqual(counts["convert-webp"], 1)
    XCTAssertEqual(counts["optimize-svg"], 1)
    XCTAssertEqual(counts["resize-large-images"], 1)
    XCTAssertEqual(counts["remove-privacy-metadata"], 2)
  }

  func testPrivacyMetadataActionFiltersOnlySensitiveImages() {
    let sensitive = makeItem(filename: "with-location.jpg", hasSensitiveMetadata: true)
    let clean = makeItem(filename: "clean.jpg")

    XCTAssertTrue(ImageWorkbenchBatchAction.file(.removePrivacyMetadata).includes(sensitive))
    XCTAssertFalse(ImageWorkbenchBatchAction.file(.removePrivacyMetadata).includes(clean))
  }

  func testRepositoryImageFiltersSeparateRegisteredAndUnregisteredAssets() {
    let referenced = RepositoryImageAsset(
      repositoryPath: "static/images/used.png",
      absoluteFilePath: "/tmp/used.png",
      filename: "used.png",
      fileExtension: "png",
      byteSize: 100,
      modifiedAt: nil,
      references: [
        RepositoryImageReference(draftID: UUID(), draftTitle: "Using article", isCover: false)
      ]
    )
    let unreferenced = RepositoryImageAsset(
      repositoryPath: "static/images/free.png",
      absoluteFilePath: "/tmp/free.png",
      filename: "free.png",
      fileExtension: "png",
      byteSize: 200,
      modifiedAt: nil,
      references: []
    )

    XCTAssertTrue(RepositoryImageFilter.all.includes(referenced))
    XCTAssertTrue(RepositoryImageFilter.all.includes(unreferenced))
    XCTAssertTrue(RepositoryImageFilter.registered.includes(referenced))
    XCTAssertFalse(RepositoryImageFilter.registered.includes(unreferenced))
    XCTAssertFalse(RepositoryImageFilter.unregistered.includes(referenced))
    XCTAssertTrue(RepositoryImageFilter.unregistered.includes(unreferenced))
  }

  func testRepositoryImageProjectionFiltersQueriesAndSortsDeterministically() {
    let sharedDate = Date(timeIntervalSince1970: 100)
    let assets = [
      makeRepositoryAsset(
        path: "static/hero/apple.png",
        filename: "apple.png",
        byteSize: 100,
        modifiedAt: sharedDate,
        isRegistered: true
      ),
      makeRepositoryAsset(
        path: "static/blog/banana.png",
        filename: "banana.png",
        byteSize: 100,
        modifiedAt: sharedDate,
        isRegistered: false
      ),
      makeRepositoryAsset(
        path: "static/hero/cherry.png",
        filename: "cherry.png",
        byteSize: 300,
        modifiedAt: nil,
        isRegistered: true
      ),
      makeRepositoryAsset(
        path: "static/archive/date.png",
        filename: "date.png",
        byteSize: 50,
        modifiedAt: Date(timeIntervalSince1970: 200),
        isRegistered: false
      ),
    ]

    func projectedPaths(
      query: String = "",
      filter: RepositoryImageFilter = .all,
      sortOrder: RepositoryImageSortOrder
    ) -> [String] {
      RepositoryImageBrowserView.project(
        assets,
        query: query,
        filter: filter,
        sortOrder: sortOrder
      ).map(\.repositoryPath)
    }

    XCTAssertEqual(
      projectedPaths(query: "hero", sortOrder: .nameAsc),
      ["static/hero/apple.png", "static/hero/cherry.png"]
    )
    XCTAssertEqual(
      projectedPaths(query: "BANANA", sortOrder: .nameAsc),
      ["static/blog/banana.png"]
    )
    XCTAssertEqual(
      projectedPaths(filter: .registered, sortOrder: .nameAsc),
      ["static/hero/apple.png", "static/hero/cherry.png"]
    )
    XCTAssertEqual(
      projectedPaths(filter: .unregistered, sortOrder: .nameAsc),
      ["static/blog/banana.png", "static/archive/date.png"]
    )

    let expectedPaths: [RepositoryImageSortOrder: [String]] = [
      .nameAsc: ["apple.png", "banana.png", "cherry.png", "date.png"],
      .nameDesc: ["date.png", "cherry.png", "banana.png", "apple.png"],
      .dateNewest: ["date.png", "apple.png", "banana.png", "cherry.png"],
      .dateOldest: ["cherry.png", "apple.png", "banana.png", "date.png"],
      .sizeLargest: ["cherry.png", "apple.png", "banana.png", "date.png"],
      .sizeSmallest: ["date.png", "apple.png", "banana.png", "cherry.png"],
      .unregisteredFirst: ["banana.png", "date.png", "apple.png", "cherry.png"],
      .registeredFirst: ["apple.png", "cherry.png", "banana.png", "date.png"],
    ]
    for sortOrder in RepositoryImageSortOrder.allCases {
      XCTAssertEqual(
        RepositoryImageBrowserView.project(
          assets,
          query: "",
          filter: .all,
          sortOrder: sortOrder
        ).map(\.filename),
        expectedPaths[sortOrder],
        "Unexpected projection for \(sortOrder)"
      )
    }
  }

  func testBatchAffectedItemIdentityIncludesDraftAndAttachment() {
    let sharedAttachmentID = UUID()
    let firstDraftID = UUID()
    let secondDraftID = UUID()
    let item = ImageWorkbenchItem(
      attachmentID: sharedAttachmentID,
      originalFilename: "shared.jpg",
      relativePublishPath: "/images/shared.jpg",
      repositoryPath: "static/images/shared.jpg",
      sourceFilePath: "/tmp/shared.jpg",
      byteSize: 100,
      dimensions: nil,
      fileExists: true,
      isCover: false,
      isReferencedInMarkdown: true,
      missingAltText: true,
      missingCaption: false,
      canOptimizeJPEG: true
    )

    let first = ImageBatchAffectedItem(draftID: firstDraftID, draftTitle: "First", item: item)
    let second = ImageBatchAffectedItem(draftID: secondDraftID, draftTitle: "Second", item: item)

    XCTAssertNotEqual(first.id, second.id)
    XCTAssertEqual(Set([first.id, second.id]).count, 2)
  }

  @MainActor
  func testJPEGComparisonCanCloseWithoutConfirmingOrChangingBatchSelection() async throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString + ".jpg")
    let bitmap = try XCTUnwrap(
      NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8,
        samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0))
    var blue = [0, 0, 255]
    for y in 0..<8 {
      for x in 0..<8 { bitmap.setPixel(&blue, atX: x, y: y) }
    }
    let bytes = try XCTUnwrap(bitmap.representation(using: .jpeg, properties: [:]))
    try bytes.write(to: file)
    addTeardownBlock { try FileManager.default.removeItem(at: file) }
    var item = makeItem(filename: "compare.jpg", canOptimizeJPEG: true)
    item.sourceFilePath = file.path
    let row = ImageBatchAffectedItem(draftID: UUID(), draftTitle: "Preview", item: item)
    let preview = ImageBatchOperationPreview(action: .file(.optimizeJPEG), affectedItems: [row])
    var confirmed: [UUID: Set<UUID>]?
    let ui = EditorAccessibilityFixture(
      ImageBatchOperationPreviewView(
        preview: preview, isCurrent: { true }, cancel: { XCTFail("Unexpected cancellation") },
        confirm: { confirmed = $0 }))
    defer { ui.tearDown() }
    let button = "image-jpeg-preview-\(row.draftID)-\(item.attachmentID)"
    try await ui.wait { ui.element(identifier: button) != nil }
    try ui.press(identifier: button)
    try await ui.wait {
      ui.element(identifier: "jpeg-comparison-figures", includePopovers: true) != nil
    }
    try ui.press(identifier: "jpeg-comparison-close", includePopovers: true)
    try await ui.wait { ui.window.attachedSheet == nil }
    XCTAssertNil(confirmed)
    XCTAssertEqual(try Data(contentsOf: file), bytes)
    try ui.press(identifier: "image-batch-preview-confirm")
    XCTAssertEqual(confirmed, [row.draftID: [item.attachmentID]])
  }

  private func makeItem(
    filename: String,
    missingAltText: Bool = false,
    missingCaption: Bool = false,
    canOptimizeJPEG: Bool = false,
    canConvertToWebP: Bool = false,
    canOptimizeSVG: Bool = false,
    canResizeImage: Bool = false,
    hasSensitiveMetadata: Bool = false
  ) -> ImageWorkbenchItem {
    ImageWorkbenchItem(
      attachmentID: UUID(),
      originalFilename: filename,
      relativePublishPath: "/images/\(filename)",
      repositoryPath: "static/images/\(filename)",
      sourceFilePath: "/tmp/\(filename)",
      byteSize: 1_000,
      dimensions: ImageDimensions(width: 2_000, height: 1_200),
      fileExists: true,
      isCover: false,
      isReferencedInMarkdown: true,
      missingAltText: missingAltText,
      missingCaption: missingCaption,
      canOptimizeJPEG: canOptimizeJPEG,
      canConvertToWebP: canConvertToWebP,
      canOptimizeSVG: canOptimizeSVG,
      canResizeImage: canResizeImage,
      privacyStatus: hasSensitiveMetadata ? .sensitive : .clean
    )
  }

  private func makeRepositoryAsset(
    path: String,
    filename: String,
    byteSize: Int64,
    modifiedAt: Date?,
    isRegistered: Bool
  ) -> RepositoryImageAsset {
    RepositoryImageAsset(
      repositoryPath: path,
      absoluteFilePath: "/tmp/\(filename)",
      filename: filename,
      fileExtension: "png",
      byteSize: byteSize,
      modifiedAt: modifiedAt,
      references: isRegistered
        ? [
          RepositoryImageReference(
            draftID: UUID(),
            draftTitle: "Referenced article",
            isCover: false
          )
        ]
        : []
    )
  }

  private func makeDraftSummary(
    issueCount: Int,
    errorCount: Int,
    warningCount: Int,
    items: [ImageWorkbenchItem] = []
  ) -> ImageWorkbenchDraftSummary {
    ImageWorkbenchDraftSummary(
      draftID: UUID(),
      draftTitle: "Image article",
      imageCount: items.count,
      issueCount: issueCount,
      errorCount: errorCount,
      warningCount: warningCount,
      missingAltTextCount: items.filter(\.missingAltText).count,
      missingCaptionCount: items.filter(\.missingCaption).count,
      missingSourceCount: 0,
      optimizableJPEGCount: items.filter(\.canOptimizeJPEG).count,
      webPConvertibleCount: items.filter(\.canConvertToWebP).count,
      optimizableSVGCount: items.filter(\.canOptimizeSVG).count,
      resizableImageCount: items.filter(\.canResizeImage).count,
      items: items
    )
  }
}

final class RepositoryImageBrowserSessionTests: XCTestCase {
  func testFolderScopeIsSegmentSafeAndCanExcludeDescendants() {
    let images = [
      asset("static/images/a.png"), asset("static/images/nested/b.png"),
      asset("static/images-other/c.png"),
    ]
    let direct = RepositoryImageBrowserProjection.project(
      images, scope: .folder("static/images"), includesSubfolders: false, query: "", filter: .all,
      sortOrder: .nameAsc)
    let recursive = RepositoryImageBrowserProjection.project(
      images, scope: .folder("static/images"), includesSubfolders: true, query: "", filter: .all,
      sortOrder: .nameAsc)
    XCTAssertEqual(direct.map(\.filename), ["a.png"])
    XCTAssertEqual(recursive.map(\.filename), ["a.png", "b.png"])
  }

  func testRecentWindowAndSearchRegistrationFilterCompose() {
    let now = Date()
    let images = [
      asset("static/images/new.png", modifiedAt: now, registered: true),
      asset("static/images/old.png", modifiedAt: now.addingTimeInterval(-31 * 86400)),
      asset("static/images/unknown.png"),
    ]
    XCTAssertEqual(
      RepositoryImageBrowserProjection.project(
        images, scope: .recent, includesSubfolders: true, query: "", filter: .all,
        sortOrder: .nameAsc, now: now
      ).map(\.filename), ["new.png"])
    XCTAssertEqual(
      RepositoryImageBrowserProjection.project(
        images, scope: .all, includesSubfolders: true, query: "new", filter: .registered,
        sortOrder: .nameAsc
      ).map(\.filename), ["new.png"])
  }

  @MainActor
  func testRepeatedShiftArrowExtendsFromStableAnchor() {
    let session = RepositoryImageBrowserSession()
    session.visibleAssets = [asset("a.png"), asset("b.png"), asset("c.png")]
    session.select("a.png")
    session.moveSelection(by: 1, extending: true)
    session.moveSelection(by: 1, extending: true)
    XCTAssertEqual(session.selectedPaths, ["a.png", "b.png", "c.png"])
    session.moveSelection(by: -1, extending: true)
    XCTAssertEqual(session.selectedPaths, ["a.png", "b.png"])
  }

  @MainActor
  func testRefreshPreservesSelectionExpansionAndTargetButProfileChangeClearsThem() {
    let profile = SiteProfile.defaultProfile
    let targetDraftID = UUID()
    let session = RepositoryImageBrowserSession()
    session.prepare(for: profile, preferredDraftID: targetDraftID)
    session.selectedPaths = ["static/images/a.png", "static/images/b.png"]
    session.expandedPaths = ["static/images", "static/images/nested"]

    session.apply(inventory(profileID: profile.id, revisionID: UUID()))

    XCTAssertEqual(session.selectedPaths, ["static/images/a.png", "static/images/b.png"])
    XCTAssertTrue(session.expandedPaths.isSuperset(of: ["static/images", "static/images/nested"]))
    XCTAssertEqual(session.targetDraftID, targetDraftID)

    var changedProfile = profile
    changedProfile.id = UUID()
    session.prepare(for: changedProfile, preferredDraftID: nil)
    XCTAssertTrue(session.selectedPaths.isEmpty)
    XCTAssertTrue(session.expandedPaths.isEmpty)
    XCTAssertNil(session.targetDraftID)
  }

  private func asset(
    _ path: String,
    modifiedAt: Date? = nil,
    registered: Bool = false
  ) -> RepositoryImageAsset {
    RepositoryImageAsset(
      repositoryPath: path,
      absoluteFilePath: "/tmp/\(path)",
      filename: (path as NSString).lastPathComponent,
      fileExtension: "PNG",
      byteSize: 1,
      modifiedAt: modifiedAt,
      references: registered
        ? [RepositoryImageReference(draftID: UUID(), draftTitle: "Draft", isCover: false)] : []
    )
  }

  private func inventory(profileID: UUID, revisionID: UUID) -> RepositoryImageInventory {
    RepositoryImageInventory(
      revisionID: revisionID,
      profileID: profileID,
      repositoryRootPath: "/tmp/repository",
      assetRootPath: "static/images",
      assets: [asset("static/images/a.png"), asset("static/images/b.png")],
      directoryPaths: ["static/images", "static/images/nested"]
    )
  }
}

final class ImageBatchSelectionValidationTests: XCTestCase {
  @MainActor
  func testConfirmationFlushPreservesBufferedBodyAndRejectsChangedImageReferences() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: root.appendingPathComponent("state.json")),
      safeMode: true, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    var draft = try XCTUnwrap(store.selectedDraft)
    draft.attachments = makeDraft().attachments
    draft.bodyMarkdown = "![](/images/hero.png)"
    store.updateDraft(draft)
    let context = ImageBatchPreviewContext(store: store)
    let body = store.draftBodyEditorBuffer(for: draft.id)
    _ = store.stageDraftBody(
      body.bodyMarkdown + "\nNew paragraph", for: draft.id, baseRevision: body.revision)
    store.flushDraftBodyEditorBuffer(for: draft.id)
    XCTAssertTrue(context.matches(store))
    store.imageWorkbench.fillMissingMetadataForVisibleDrafts(includedAttachmentIDsByDraftID: [
      draft.id: [draft.attachments[0].id]
    ])
    store.flushDraftBodyEditorBuffer(for: draft.id)
    let updated = try XCTUnwrap(store.draft(for: draft.id))
    XCTAssertTrue(updated.bodyMarkdown.contains("New paragraph"))
    XCTAssertFalse(updated.bodyMarkdown.contains("![]"))

    let nextContext = ImageBatchPreviewContext(store: store)
    let next = store.draftBodyEditorBuffer(for: draft.id)
    _ = store.stageDraftBody(
      next.bodyMarkdown + "\n![](/images/new.png)", for: draft.id, baseRevision: next.revision)
    store.flushDraftBodyEditorBuffer(for: draft.id)
    XCTAssertFalse(nextContext.matches(store))
  }

  func testMatchingChildSelectionIsValid() {
    let draft = makeDraft()
    let item = makeItem(attachmentID: draft.attachments[0].id, path: "static/images/hero.png")
    let affected = [ImageBatchAffectedItem(draftID: draft.id, draftTitle: draft.title, item: item)]

    XCTAssertTrue(
      ImageBatchSelectionValidation.isValid(
        [draft.id: [draft.attachments[0].id]], affectedItems: affected, drafts: [draft]
      ))
  }

  func testUnknownAttachmentPathAndDraftAreRejected() {
    let draft = makeDraft()
    let attachmentID = draft.attachments[0].id
    let validItem = makeItem(attachmentID: attachmentID, path: "static/images/hero.png")
    let affected = [
      ImageBatchAffectedItem(draftID: draft.id, draftTitle: draft.title, item: validItem)
    ]

    XCTAssertFalse(
      ImageBatchSelectionValidation.isValid(
        [draft.id: [UUID()]], affectedItems: affected, drafts: [draft]
      ))

    let changedPath = makeItem(attachmentID: attachmentID, path: "static/images/moved.png")
    XCTAssertFalse(
      ImageBatchSelectionValidation.isValid(
        [draft.id: [attachmentID]],
        affectedItems: [
          ImageBatchAffectedItem(draftID: draft.id, draftTitle: draft.title, item: changedPath)
        ],
        drafts: [draft]
      ))

    XCTAssertFalse(
      ImageBatchSelectionValidation.isValid(
        [UUID(): [attachmentID]], affectedItems: affected, drafts: [draft]
      ))
  }

  private func makeDraft() -> ArticleDraft {
    ArticleDraft(
      siteProfileID: SiteProfile.defaultProfile.id, title: "Hero", slug: "hero",
      attachments: [
        DraftAttachment(
          originalFilename: "hero.png", relativePublishPath: "/images/hero.png",
          repositoryPath: "static/images/hero.png"
        )
      ]
    )
  }

  private func makeItem(attachmentID: UUID, path: String) -> ImageWorkbenchItem {
    ImageWorkbenchItem(
      attachmentID: attachmentID, originalFilename: "hero.png",
      relativePublishPath: "/images/hero.png", repositoryPath: path,
      sourceFilePath: nil, byteSize: 1, dimensions: nil, fileExists: true,
      isCover: false, isReferencedInMarkdown: true, missingAltText: false,
      missingCaption: false, canOptimizeJPEG: false
    )
  }
}

@MainActor
extension MarkdownInlineImageInteractionTests {
  func testImagePopoverHostsToolbarAtBoundedWidthInBothLanguages() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "InlineImageToolbar-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: root.appendingPathComponent("workbench.json")),
      safeMode: true, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    let source = "![Sunset](/images/sunset.jpg)"
    let coordinator = makeCoordinator(source: source, bodyMarkdown: source, bodyUTF16Offset: 0)
    let view = makeTextView()
    view.string = source
    coordinator.textView = view
    let draft = try XCTUnwrap(store.selectedDraft)
    let attachment = DraftAttachment(
      originalFilename: "sunset.jpg", relativePublishPath: "/images/sunset.jpg",
      repositoryPath: "static/images/sunset.jpg")
    coordinator.attachments = [attachment]
    let command = MarkdownEditorCommandTarget()
    command.bind(to: coordinator, documentID: draft.id)
    let target = try XCTUnwrap(
      coordinator.inlineImageTarget(in: NSRange(location: 0, length: source.utf16.count)))
    let window = NSWindow(
      contentRect: NSRect(x: 50, y: 50, width: 700, height: 400), styleMask: [.titled],
      backing: .buffered, defer: false)
    window.contentView = view
    window.orderFront(nil)
    defer {
      view.inlineImagePopover?.close()
      window.orderOut(nil)
      coordinator.statisticsSession.invalidate()
    }
    for language in ["zh-Hans", "en"] {
      view.inlineImageToolsProvider = { _ in
        AnyView(
          InlineImageToolsView(
            target: target, draftID: draft.id, store: store, commandTarget: command
          ).environment(\.locale, Locale(identifier: language)))
      }
      XCTAssertTrue(
        view.showInlineImageTools(
          range: target.range, rect: NSRect(x: 10, y: 10, width: 300, height: 100)))
      let popover = try XCTUnwrap(view.inlineImagePopover)
      XCTAssertTrue(popover.isShown)
      let content = try XCTUnwrap(popover.contentViewController?.view)
      content.layoutSubtreeIfNeeded()
      XCTAssertLessThanOrEqual(content.fittingSize.width, 540)
      XCTAssertGreaterThan(content.fittingSize.height, 60)
      popover.close()
    }
  }
}

@MainActor
extension MarkdownInlineImageInteractionTests {
  func testHostedImageLayoutAppliesHTMLAndRestoresMarkdownWithoutChangingAlt() async throws {
    for restoresMarkdown in [false, true] {
      let source =
        restoresMarkdown
        ? MarkdownImageSource(
          reference: "/cover.png", altText: "封面 😀", widthPercent: 50, alignment: .right
        ).rendered()
        : "![封面 😀](/cover.png)"
      let mounted = try makeHostedImageTools(source: source, registered: false)
      defer { mounted.cleanup() }
      XCTAssertFalse(
        try XCTUnwrap(mounted.ui.element(label: "设为封面")).isAccessibilityEnabled())
      XCTAssertFalse(
        try XCTUnwrap(mounted.ui.element(label: "AI 描述")).isAccessibilityEnabled())
      try mounted.ui.press(label: "对齐/宽度")
      try await mounted.ui.wait { mounted.ui.element(label: "应用布局") != nil }
      try mounted.ui.press(label: restoresMarkdown ? "恢复 Markdown 图片" : "应用布局")
      try await mounted.ui.wait { mounted.coordinator.bodyMarkdown != source }
      let result = try XCTUnwrap(
        MarkdownImageSource.occurrences(in: mounted.textView.string).first?.image)
      XCTAssertEqual(result.altText, "封面 😀")
      XCTAssertEqual(result.reference, "/cover.png")
      XCTAssertEqual(result.widthPercent, restoresMarkdown ? nil : 100)
      XCTAssertEqual(result.alignment, restoresMarkdown ? nil : .center)
      mounted.textView.undoManager?.undo()
      XCTAssertEqual(mounted.textView.string, source)
    }
  }

  func testHostedImageAltNormalizesWhitespaceAndUndoesMetadataWithText() async throws {
    let source = "![旧描述](/cover.png)"
    let mounted = try makeHostedImageTools(source: source, registered: true)
    defer { mounted.cleanup() }
    try mounted.ui.press(label: "编辑 Alt 文本")
    try await mounted.ui.wait { mounted.ui.element(label: "图片 Alt 文本") != nil }
    let field = try XCTUnwrap(
      mounted.ui.elements().first {
        $0.accessibilityLabel() == "图片 Alt 文本"
          && ($0.accessibilityRole() == .textField || $0.accessibilityRole() == .textArea)
      })
    try field.enterText("  新描述  😀\n 第二行  ")
    await MainRunLoopUpdateDeferral.waitForNextDefaultModeCycle()
    try mounted.ui.press(label: "采用描述")
    try await mounted.ui.wait { mounted.coordinator.bodyMarkdown != source }
    XCTAssertEqual(
      MarkdownImageSource.occurrences(in: mounted.textView.string).first?.image.altText,
      "新描述 😀 第二行")
    XCTAssertEqual(
      mounted.store.draft(for: mounted.draftID)?.attachments.first?.altText, "新描述 😀 第二行")
    XCTAssertTrue(mounted.textView.undoManager?.canUndo == true)
    mounted.textView.undoManager?.undo()
    XCTAssertEqual(mounted.textView.string, source)
    XCTAssertEqual(mounted.store.draft(for: mounted.draftID)?.attachments.first?.altText, "旧描述")
  }

  func testHostedImageCoverActionAndStaleToolbarPreserveOwnership() async throws {
    let current = try makeHostedImageTools(source: "![旧描述](/cover.png)", registered: true)
    defer { current.cleanup() }
    try current.ui.press(label: "设为封面")
    XCTAssertEqual(
      current.store.draft(for: current.draftID)?.coverAttachmentID,
      current.store.draft(for: current.draftID)?.attachments.first?.id)

    for action in ["设为封面", "AI 描述", "清理 EXIF"] {
      let stale = try makeHostedImageTools(source: "![旧描述](/cover.png)", registered: true)
      defer { stale.cleanup() }
      let original = try XCTUnwrap(stale.store.draft(for: stale.draftID))
      stale.textView.string += "\n另一窗口已修改"
      stale.coordinator.textDidChange(
        Notification(name: NSText.didChangeNotification, object: stale.textView))
      try stale.ui.press(label: action)
      try await stale.ui.wait {
        stale.ui.elements().contains {
          $0.accessibilityValue() as? String == "文章或图片已变化，请重新点击图片。"
            || $0.accessibilityLabel() == "文章或图片已变化，请重新点击图片。"
        }
      }
      XCTAssertEqual(stale.store.draft(for: stale.draftID)?.attachments, original.attachments)
      XCTAssertNil(stale.store.draft(for: stale.draftID)?.coverAttachmentID)
      XCTAssertTrue(stale.textView.string.hasSuffix("另一窗口已修改"))
    }
  }

  @MainActor
  private struct HostedImageTools {
    let store: WorkbenchStore
    let draftID: UUID
    let coordinator: MacMarkdownTextView.Coordinator
    let textView: DroppableMarkdownTextView
    let ui: EditorAccessibilityFixture
    let root: URL

    func cleanup() {
      ui.tearDown()
      coordinator.statisticsSession.invalidate()
      try? FileManager.default.removeItem(at: root)
    }
  }

  private func makeHostedImageTools(source: String, registered: Bool) throws -> HostedImageTools {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "HostedInlineImageTools-\(UUID().uuidString)", isDirectory: true)
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: root.appendingPathComponent("workbench.json")),
      safeMode: true, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    let attachment = DraftAttachment(
      originalFilename: "cover.png", relativePublishPath: "/cover.png",
      repositoryPath: "static/cover.png", altText: "旧描述")
    let draft = ArticleDraft(
      siteProfileID: store.activeProfileID, scope: .general, title: "图片工具隔离测试",
      bodyMarkdown: source, attachments: registered ? [attachment] : [])
    store.setDrafts([draft])
    store.setSelectedDraftID(draft.id)
    let coordinator = makeCoordinator(source: source, bodyMarkdown: source, bodyUTF16Offset: 0)
    let textView = makeTextView()
    textView.string = source
    textView.delegate = coordinator
    textView.allowsUndo = true
    coordinator.textView = textView
    coordinator.attachments = draft.attachments
    let command = MarkdownEditorCommandTarget()
    command.bind(to: coordinator, documentID: draft.id)
    let target = try XCTUnwrap(
      coordinator.inlineImageTarget(in: NSRange(location: 0, length: source.utf16.count)))
    let ui = EditorAccessibilityFixture(
      InlineImageToolsView(
        target: target, draftID: draft.id, store: store, commandTarget: command),
      width: 540, height: 500)
    // Make the editor and hosting view siblings so they share the undo manager.
    let toolbar = try XCTUnwrap(ui.window.contentView)
    let container = NSView(frame: toolbar.frame)
    ui.window.contentView = container
    container.addSubview(toolbar)
    textView.isHidden = true
    container.addSubview(textView)
    XCTAssertTrue(textView.window === ui.window)
    return HostedImageTools(
      store: store, draftID: draft.id, coordinator: coordinator, textView: textView, ui: ui,
      root: root)
  }

  @MainActor
  func testAssetResourceManagerViewScanWarningCleanupAndCompressionFlow() async throws {
    XCTAssertEqual(
      AssetResourceManagerView.operationPresentation(isPartialSuccess: false, detail: "ok"),
      .success(detail: "ok")
    )
    XCTAssertEqual(
      AssetResourceManagerView.operationPresentation(isPartialSuccess: true, detail: "part"),
      .partialSuccess(detail: "part")
    )

    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "AssetResourceManagerViewUI-\(UUID().uuidString)", isDirectory: true)
    let repoURL = root.appendingPathComponent("site", isDirectory: true)
    let assetsURL = repoURL.appendingPathComponent("static/images", isDirectory: true)
    let postsURL = repoURL.appendingPathComponent("content/posts", isDirectory: true)
    let trashURL = root.appendingPathComponent("trash", isDirectory: true)
    let unreadableMD = postsURL.appendingPathComponent("locked.md")
    try FileManager.default.createDirectory(at: assetsURL, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: postsURL, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(
      at: trashURL, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer {
      try? FileManager.default.setAttributes(
        [.posixPermissions: 0o644], ofItemAtPath: unreadableMD.path)
      try? FileManager.default.removeItem(at: root)
    }

    // Create a large unoptimized PNG (> 1600px wide) referenced by a post so it qualifies for compression.
    let referencedURL = assetsURL.appendingPathComponent("hero.png")
    let orphanURL = assetsURL.appendingPathComponent("unused.png")
    try writeSyntheticPNG(to: referencedURL, width: 1_800, height: 1_800)
    try writeSyntheticPNG(to: orphanURL, width: 32, height: 32)
    try "![hero](/images/hero.png)\n".write(
      to: postsURL.appendingPathComponent("post.md"), atomically: true, encoding: .utf8)
    try "locked".write(to: unreadableMD, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o000], ofItemAtPath: unreadableMD.path)

    var profile = SiteProfile.defaultProfile
    profile.localRepositoryRootPath = repoURL.path
    profile.assetRoot = "static/images"
    let snapshot = WorkbenchSnapshot(
      profiles: [profile], activeProfileID: profile.id, drafts: [], releaseRecords: [])
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: root.appendingPathComponent("workbench.json")),
      initialSnapshotSource: .preloaded(WorkbenchSnapshotLoadResult(snapshot: snapshot)),
      safeMode: true, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())

    let view = AssetResourceManagerView(
      store: store,
      serviceFactory: {
        AssetResourceManagerService(fileManager: IsolatedTrashFileManager(trashRoot: trashURL))
      }
    )
    let ui = EditorAccessibilityFixture(view, width: 920, height: 760)
    defer { ui.tearDown() }

    // 1. Wait for incomplete scan warning caused by unreadable markdown file.
    try await ui.wait(timeout: .seconds(5)) {
      ui.element(identifier: "asset-manager-summary") != nil
        && ui.elements().contains {
          ($0.accessibilityValue() as? String)?.contains("结果不完整") == true
            || $0.accessibilityLabel()?.contains("结果不完整") == true
        }
    }

    // 2. Restore markdown readability and refresh so cleanup & compression are both enabled.
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o644], ofItemAtPath: unreadableMD.path)
    try FileManager.default.removeItem(at: unreadableMD)
    try ui.press(identifier: "asset-manager-refresh")
    let orphanToggleID =
      "asset-manager-item-\(AssetResourceIdentifier.token(for: "static/images/unused.png"))"
    try await ui.wait(timeout: .seconds(5)) {
      ui.element(identifier: orphanToggleID) != nil
        && ui.element(identifier: "asset-manager-compress")?.isAccessibilityEnabled() == true
    }

    // 3. Select orphan and confirm cleanup sheet -> runs runCleanup with isolated trash.
    try ui.press(identifier: orphanToggleID)
    try await ui.wait(timeout: .seconds(3)) {
      ui.element(identifier: "asset-manager-cleanup")?.isAccessibilityEnabled() == true
    }
    try ui.press(identifier: "asset-manager-cleanup")
    try await ui.wait(timeout: .seconds(3)) {
      ui.element(identifier: "asset-manager-cleanup-confirm", includePopovers: true) != nil
    }
    try ui.press(identifier: "asset-manager-cleanup-confirm", includePopovers: true)
    try await ui.wait(timeout: .seconds(5)) {
      !FileManager.default.fileExists(atPath: orphanURL.path)
        && !store.imageWorkbench.hasActiveAssetResourceOperation(for: profile.id)
    }

    XCTAssertTrue(
      FileManager.default.fileExists(atPath: trashURL.appendingPathComponent("unused.png").path))

    // 4. Trigger compression on a default-initialized view (covers default serviceFactory).
    ui.tearDown()
    let compressUI = EditorAccessibilityFixture(
      AssetResourceManagerView(store: store), width: 920, height: 760)
    defer { compressUI.tearDown() }
    try await compressUI.wait(timeout: .seconds(5)) {
      compressUI.element(identifier: "asset-manager-compress")?.isAccessibilityEnabled() == true
    }
    try compressUI.press(identifier: "asset-manager-compress")
    func findCompressConfirmButton() -> NSButton? {
      if let button = compressUI.elements(includePopovers: true)
        .compactMap({ $0.object as? NSButton })
        .first(where: { $0.title == "开始瘦身" })
      {
        return button
      }
      func search(_ view: NSView) -> NSButton? {
        if let button = view as? NSButton, button.title == "开始瘦身" { return button }
        for child in view.subviews {
          if let found = search(child) { return found }
        }
        return nil
      }
      if let sheetView = compressUI.window.attachedSheet?.contentView {
        return search(sheetView)
      }
      return nil
    }
    try await ui.wait(timeout: .seconds(3)) { findCompressConfirmButton() != nil }
    try XCTUnwrap(findCompressConfirmButton()).performClick(nil)
    try await ui.wait(timeout: .seconds(10)) {
      guard !store.imageWorkbench.hasActiveAssetResourceOperation(for: profile.id),
        let presentation = store.imageWorkbench.assetResourceOperationPresentation(for: profile.id)
      else { return false }
      switch presentation {
      case .success(let detail), .partialSuccess(let detail):
        return detail.contains("瘦身") || detail.contains("优化")
      default:
        return false
      }
    }
  }

  private func writeSyntheticPNG(to url: URL, width: Int, height: Int) throws {
    guard
      let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0)
    else {
      XCTFail("Failed to allocate bitmap rep")
      return
    }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSColor.systemBlue.setFill()
    NSRect(x: 0, y: 0, width: width, height: height).fill()
    NSGraphicsContext.restoreGraphicsState()
    let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    try data.write(to: url)
  }
}

private final class IsolatedTrashFileManager: FileManager {
  let trashRoot: URL

  init(trashRoot: URL) {
    self.trashRoot = AssetResourceManagerService().canonicalFileURL(trashRoot)
    super.init()
  }

  override func url(
    for directory: SearchPathDirectory,
    in domain: SearchPathDomainMask,
    appropriateFor url: URL?,
    create shouldCreate: Bool
  ) throws -> URL {
    if directory == .trashDirectory {
      if let resolved = realpath(trashRoot.path, nil) {
        defer { free(resolved) }
        return URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
      }
      return trashRoot.standardizedFileURL
    }
    return try super.url(for: directory, in: domain, appropriateFor: url, create: shouldCreate)
  }

  override func trashItem(
    at url: URL, resultingItemURL outResultingURL: AutoreleasingUnsafeMutablePointer<NSURL?>?
  ) throws {
    let destination = trashRoot.appendingPathComponent(url.lastPathComponent)
    try moveItem(at: url, to: destination)
    outResultingURL?.pointee = destination as NSURL
  }
}

@MainActor
final class MarkdownOutlineHostedInteractionTests: XCTestCase {
  private let source =
    "## Parent\nParent body\n### Child\nChild body\n### Peer\nPeer body\n## Last\nTail"

  func testOutlineDragTokenRejectsOtherSessionDocumentRevisionAndSelfDrop() throws {
    let items = MarkdownOutlineService().outline(in: source)
    let documentID = UUID()
    let popover = makePopover(
      items: items, documentID: documentID, revision: 7, namespace: "session-one")
    let token = popover.dragToken(for: items[0])
    XCTAssertTrue(popover.canAcceptDrop(token, target: items[3]))
    XCTAssertFalse(popover.canAcceptDrop(token, target: items[0]))
    XCTAssertEqual(popover.itemForToken(token), items[0])
    XCTAssertEqual(popover.itemForToken("unknown"), items[0])
    for invalid in [
      "", "markdown-outline",
      token.replacingOccurrences(of: documentID.uuidString, with: UUID().uuidString),
      token.replacingOccurrences(of: ":7:", with: ":8:"),
      token.replacingOccurrences(of: ":\(items[0].id)", with: ":missing-item"),
      token.replacingOccurrences(of: "markdown-outline:", with: "foreign-prefix:"),
    ] {
      XCTAssertFalse(popover.canAcceptDrop(invalid, target: items[3]), invalid)
    }
    let otherSession = makePopover(items: items, documentID: documentID, revision: 7)
    XCTAssertFalse(otherSession.canAcceptDrop(token, target: items[3]))
    let stale = makePopover(items: items, documentID: documentID, revision: 7, current: false)
    XCTAssertFalse(stale.canAcceptDrop(token, target: items[3]))
    XCTAssertFalse(
      popover.onMove(items[0], items[3], .before, 7),
      "A standalone outline with no reorder owner must reject movement")
  }

  func testSiblingMovementStaysWithinItsParentAndUnknownItemsAreRejected() {
    let items = MarkdownOutlineService().outline(in: source)
    let popover = makePopover(items: items)
    XCTAssertFalse(popover.canMove(items[0], direction: .up))
    XCTAssertTrue(popover.canMove(items[0], direction: .down))
    XCTAssertFalse(popover.canMove(items[1], direction: .up))
    XCTAssertTrue(popover.canMove(items[1], direction: .down))
    XCTAssertTrue(popover.canMove(items[2], direction: .up))
    XCTAssertFalse(popover.canMove(items[2], direction: .down))
    XCTAssertTrue(popover.canMove(items[3], direction: .up))
    XCTAssertFalse(popover.canMove(items[3], direction: .down))
    XCTAssertTrue(popover.hasChildItems(items[0]))
    XCTAssertFalse(popover.hasChildItems(items[3]))
    var foreign = items[0]
    foreign.title = "No longer this heading"
    XCTAssertFalse(popover.canMove(foreign, direction: .up))
    XCTAssertFalse(popover.hasChildItems(foreign))
  }

  func testHostedOutlineActionsCallTheirOwnerAndCollapseOnlyDescendants() async throws {
    let snapshot = MarkdownEditorAnalysisService().analyze(source)
    let items = snapshot.outlineItems
    let state = OutlineInteractionProbe()
    let ui = EditorAccessibilityFixture(
      OutlineActionHarness(snapshot: snapshot, item: items[0], state: state),
      width: 400, height: 700)
    defer { ui.tearDown() }
    XCTAssertEqual(ui.element(label: "章节上移")?.isAccessibilityEnabled(), false)
    XCTAssertEqual(ui.element(label: "章节下移")?.isAccessibilityEnabled(), true)
    for title in ["章节下移", "复制章节", "复制锚点链接", "删除章节", "AI 扩写章节", "AI 压缩章节"] {
      try ui.press(label: title)
    }
    XCTAssertEqual(state.actions, ["down", "duplicate", "anchor", "delete", "expand", "condense"])
    XCTAssertEqual(state.actionItemIDs, Array(repeating: items[0].id, count: 6))
    try ui.press(label: "折叠子章节")
    try await ui.wait { state.collapsed == [items[0].id] }
    XCTAssertEqual(
      MarkdownOutlinePresentationPolicy.visibleItems(items, collapsedItemIDs: state.collapsed),
      [items[0], items[3]])
    try await ui.wait { ui.element(label: "展开子章节") != nil }
    try ui.press(label: "展开子章节")
    try await ui.wait { state.collapsed.isEmpty }
  }

  func testHostedOutlineUsesCurrentActionsAndBlocksOverflowAtBodylessH6() async throws {
    for (markdown, current, canPromote, canDemote, canFold) in [
      ("## Parent\nBody\n###### Last", true, true, false, true),
      ("## Parent\nBody\n##### Last", true, true, true, true),
      ("## Parent\n# \nBody", true, false, true, false),
      ("## Parent\nBody", false, false, false, false),
    ] {
      let snapshot = MarkdownEditorAnalysisService().analyze(markdown)
      let item = try XCTUnwrap(snapshot.outlineItems.first)
      let state = OutlineInteractionProbe()
      let ui = EditorAccessibilityFixture(
        OutlineActionHarness(snapshot: snapshot, item: item, state: state, current: current),
        width: 400, height: 700)
      defer { ui.tearDown() }
      XCTAssertEqual(ui.element(label: "提升章节及子标题层级")?.isAccessibilityEnabled(), canPromote)
      XCTAssertEqual(ui.element(label: "降低章节及子标题层级")?.isAccessibilityEnabled(), canDemote)
      XCTAssertEqual(ui.element(label: "折叠章节正文") != nil, canFold)
      if canPromote { try ui.press(label: "提升章节及子标题层级") }
      if canDemote { try ui.press(label: "降低章节及子标题层级") }
      if canFold { try ui.press(label: "折叠章节正文") }
      let expected = [
        canPromote ? "promote" : nil, canDemote ? "demote" : nil, canFold ? "fold" : nil,
      ].compactMap { $0 }
      XCTAssertEqual(state.actions, expected)
      XCTAssertEqual(state.actionItemIDs, Array(repeating: item.id, count: expected.count))
    }
  }

  func testHostedOutlineSelectPinCloseAndStaleSelectionAvailability() async throws {
    let items = MarkdownOutlineService().outline(in: source)
    for current in [true, false] {
      var selected: [String] = []
      var pinCount = 0
      var closeCount = 0
      let popover = MarkdownOutlinePopover(
        items: items, activeItemID: items[0].id, collapsedItemIDs: .constant([]),
        isPinned: current, isSnapshotCurrent: current,
        onSelect: { selected.append($0.id) }, onAction: { _, _ in },
        onTogglePinned: { pinCount += 1 }, onClose: { closeCount += 1 })
      let ui = EditorAccessibilityFixture(popover, width: 400, height: 650)
      defer { ui.tearDown() }
      let rowLabel = String(localized: "\(items[0].level) 级标题：\(items[0].title)")
      try await ui.wait { ui.element(label: rowLabel) != nil }
      XCTAssertEqual(ui.element(label: rowLabel)?.isAccessibilityEnabled(), current)
      if current {
        try ui.press(label: rowLabel)
        XCTAssertEqual(selected, [items[0].id])
      }
      try ui.press(label: current ? "取消固定大纲" : "固定大纲")
      try ui.press(label: "关闭文章大纲")
      XCTAssertEqual(pinCount, 1)
      XCTAssertEqual(closeCount, 1)
    }
  }

  func testMinimapSamplingKeepsActiveHeadingAndClampsOffsets() async throws {
    let markdown = (0..<161).map { "## Heading \($0)\nBody" }.joined(separator: "\n")
    let items = MarkdownOutlineService().outline(in: markdown, scansPublicRisk: false)
    let active = items[158]
    var selected: [String] = []
    let minimap = MarkdownOutlineMinimap(
      items: items, activeItemID: active.id, documentLength: markdown.utf16.count,
      isSnapshotCurrent: true, onSelect: { selected.append($0.id) }, onReveal: {})
    XCTAssertLessThanOrEqual(minimap.displayedItems.count, 80)
    XCTAssertTrue(minimap.displayedItems.contains(active))
    XCTAssertEqual(minimap.normalizedOffset(-1), 0)
    XCTAssertEqual(minimap.normalizedOffset(markdown.utf16.count + 99), 1)
    let ui = EditorAccessibilityFixture(minimap, width: 40, height: 700)
    defer { ui.tearDown() }
    try await ui.wait { ui.element(identifier: "markdown-outline-minimap-\(active.id)") != nil }
    try ui.press(identifier: "markdown-outline-minimap-\(active.id)")
    XCTAssertEqual(selected, [active.id])
    let empty = MarkdownOutlineMinimap(
      items: [], activeItemID: nil, documentLength: 0, isSnapshotCurrent: false,
      onSelect: { _ in XCTFail("An empty minimap must never select an item") }, onReveal: {})
    XCTAssertTrue(empty.displayedItems.isEmpty)
    XCTAssertEqual(empty.normalizedOffset(5), 0)
  }

  private func makePopover(
    items: [MarkdownOutlineItem], documentID: UUID = UUID(), revision: UInt64 = 0,
    current: Bool = true, namespace: String = UUID().uuidString
  ) -> MarkdownOutlinePopover {
    MarkdownOutlinePopover(
      items: items, activeItemID: nil, collapsedItemIDs: .constant([]), isPinned: false,
      documentID: documentID, bodyRevision: revision, isSnapshotCurrent: current,
      onSelect: { _ in }, onAction: { _, _ in }, onTogglePinned: {}, onClose: {},
      dragNamespace: namespace)
  }

  @MainActor
  private final class OutlineInteractionProbe: ObservableObject {
    @Published var collapsed: Set<String> = []
    var actions: [String] = []
    var actionItemIDs: [String] = []
  }

  private struct OutlineActionHarness: View {
    let snapshot: MarkdownEditorAnalysisSnapshot
    let item: MarkdownOutlineItem
    @ObservedObject var state: OutlineInteractionProbe
    var current = true

    var body: some View {
      let popover = MarkdownOutlinePopover(
        items: snapshot.outlineItems, activeItemID: item.id, collapsedItemIDs: $state.collapsed,
        outlineActions: snapshot.outlineActions,
        isPinned: false, isSnapshotCurrent: current, canUseAI: true,
        onSelect: { _ in },
        onAction: { action, selected in
          state.actionItemIDs.append(selected.id)
          switch action {
          case .moveUp: state.actions.append("up")
          case .moveDown: state.actions.append("down")
          case .promoteSubtree: state.actions.append("promote")
          case .demoteSubtree: state.actions.append("demote")
          case .toggleBodyFold: state.actions.append("fold")
          case .duplicate: state.actions.append("duplicate")
          case .delete: state.actions.append("delete")
          case .copyAnchorLink: state.actions.append("anchor")
          case .expandWithAI: state.actions.append("expand")
          case .condenseWithAI: state.actions.append("condense")
          }
        }, onTogglePinned: {}, onClose: {})
      VStack { popover.outlineActionContents(for: item) }
    }
  }
}
