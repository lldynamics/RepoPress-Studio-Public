import Foundation
import PublishingDomainContracts
import XCTest

@testable import PublishingWorkbenchCore

final class ImageWorkbenchBackgroundRefreshTests: XCTestCase {
  func testAsyncReportAndSiteSummaryMatchSynchronousResults() async throws {
    let profile = SiteProfile.defaultProfile
    let draft = ArticleDraft(
      siteProfileID: profile.id,
      title: "Async image report",
      slug: "async-image-report",
      bodyMarkdown: "No image attachments"
    )
    let service = SiteImageWorkbenchService()

    let synchronousReport = service.report(draft: draft, profile: profile)
    let asynchronousReport = try await service.reportAsync(draft: draft, profile: profile)
    XCTAssertEqual(asynchronousReport.draftID, synchronousReport.draftID)
    XCTAssertEqual(asynchronousReport.items, synchronousReport.items)
    XCTAssertEqual(asynchronousReport.coverStatus, synchronousReport.coverStatus)
    XCTAssertEqual(
      asynchronousReport.issues.map(semanticIssueIdentity),
      synchronousReport.issues.map(semanticIssueIdentity)
    )

    let synchronousSummary = service.siteSummary(drafts: [draft], profile: profile)
    let asynchronousSummary = try await service.siteSummaryAsync(drafts: [draft], profile: profile)
    XCTAssertEqual(asynchronousSummary, synchronousSummary)
  }

  @MainActor
  func testOlderBackgroundReportCannotOverwriteChangedDraftResult() async throws {
    let tracker = AsyncReportInvocationTracker()
    let baseService = SiteImageWorkbenchService()
    let service = SiteImageWorkbenchService(
      asyncReportOperation: { draft, profile in
        await tracker.recordStart(title: draft.title)
        if draft.title == "Original" || draft.title == "Profile Baseline" {
          try await Task.sleep(for: .milliseconds(200))
        } else {
          try await Task.sleep(for: .milliseconds(10))
        }
        var report = baseService.report(draft: draft, profile: profile)
        report.issues = [
          ImageWorkbenchIssue(
            severity: .warning,
            title: draft.title,
            message: "Result for \(draft.title)"
          )
        ]
        return report
      }
    )
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: temporaryPersistenceURL()),
      imageWorkbenchService: service, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment()
    )
    let draftID = try XCTUnwrap(store.drafts.first?.id)
    store.selectDraft(draftID)

    var original = try XCTUnwrap(store.selectedDraft)
    original.title = "Original"
    store.updateDraft(original)
    original = try XCTUnwrap(store.selectedDraft)

    let olderRefresh = Task { @MainActor in
      await store.refreshImageWorkbenchReportInBackground(for: original, force: true)
    }
    let didStartOriginal = await tracker.waitUntilStarted(title: "Original")
    XCTAssertTrue(didStartOriginal)

    var changed = try XCTUnwrap(store.selectedDraft)
    changed.title = "Changed"
    store.updateDraft(changed)
    changed = try XCTUnwrap(store.selectedDraft)

    let currentRefresh = Task { @MainActor in
      await store.refreshImageWorkbenchReportInBackground(for: changed, force: true)
    }
    await currentRefresh.value
    await olderRefresh.value

    let cached = try XCTUnwrap(store.cachedImageWorkbenchReport(for: changed))
    XCTAssertEqual(cached.issues.first?.title, "Changed")
    // Title-only edits do not change the semantic inputs of a per-draft image
    // report, so the current report remains reusable for that value as well.
    XCTAssertNotNil(store.cachedImageWorkbenchReport(for: original))
    XCTAssertFalse(store.isImageWorkbenchReportLoading(for: changed))

    var profileBaselineDraft = changed
    profileBaselineDraft.title = "Profile Baseline"
    store.updateDraft(profileBaselineDraft)
    profileBaselineDraft = try XCTUnwrap(store.selectedDraft)
    let profileRefresh = Task { @MainActor in
      await store.refreshImageWorkbenchReportInBackground(for: profileBaselineDraft, force: true)
    }
    let didStartBaseline = await tracker.waitUntilStarted(title: "Profile Baseline")
    XCTAssertTrue(didStartBaseline)

    var changedProfile = store.activeProfile
    changedProfile.includeCoverInFrontMatter.toggle()
    store.updateActiveProfile(changedProfile)
    await profileRefresh.value

    XCTAssertNil(store.cachedImageWorkbenchReport(for: profileBaselineDraft))
    XCTAssertFalse(store.isImageWorkbenchReportLoading(for: profileBaselineDraft))
  }

  @MainActor
  func testBackgroundReportsAreIsolatedPerDraftAndProjectOnlySelectedDraft() async throws {
    let baseService = SiteImageWorkbenchService()
    let tracker = AsyncReportInvocationTracker()
    let service = SiteImageWorkbenchService(
      asyncReportOperation: { draft, profile in
        await tracker.recordStart(title: draft.title)
        if draft.title == "A" {
          try await Task.sleep(for: .milliseconds(200))
        } else {
          try await Task.sleep(for: .milliseconds(10))
        }
        var report = baseService.report(draft: draft, profile: profile)
        report.issues = [
          ImageWorkbenchIssue(
            severity: .warning,
            title: draft.title,
            message: "Result for \(draft.title)"
          )
        ]
        return report
      }
    )
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: temporaryPersistenceURL()),
      imageWorkbenchService: service, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment()
    )
    let profile = store.activeProfile
    var draftA = try XCTUnwrap(store.drafts.first)
    draftA.title = "A"
    let draftB = ArticleDraft(
      siteProfileID: profile.id,
      title: "B",
      slug: "b",
      bodyMarkdown: "No image attachments"
    )
    store.setDrafts([draftA, draftB])
    store.setSelectedDraftID(draftA.id)
    draftA = try XCTUnwrap(store.drafts.first(where: { $0.id == draftA.id }))

    let refreshA = Task { @MainActor in
      await store.refreshImageWorkbenchReportInBackground(for: draftA, force: true)
    }
    let didStartA = await tracker.waitUntilStarted(title: "A")
    XCTAssertTrue(didStartA)

    let refreshB = Task { @MainActor in
      await store.refreshImageWorkbenchReportInBackground(for: draftB, force: true)
    }
    let didStartB = await tracker.waitUntilStarted(title: "B")
    XCTAssertTrue(didStartB)

    await refreshB.value
    XCTAssertNotNil(store.cachedImageWorkbenchReport(for: draftB))
    XCTAssertNil(
      store.imageWorkbenchReport,
      "A non-selected report must not replace the selected A projection while A is still loading."
    )
    XCTAssertTrue(store.isImageWorkbenchReportLoading(for: draftA))
    XCTAssertFalse(store.isImageWorkbenchReportLoading(for: draftB))

    await refreshA.value
    XCTAssertNotNil(store.cachedImageWorkbenchReport(for: draftA))
    XCTAssertNotNil(store.cachedImageWorkbenchReport(for: draftB))
    XCTAssertEqual(store.imageWorkbenchReport?.draftID, draftA.id)
    XCTAssertEqual(store.imageWorkbenchReport?.issues.first?.title, "A")
    XCTAssertFalse(store.isImageWorkbenchReportLoading(for: draftA))
    XCTAssertFalse(store.isImageWorkbenchReportLoading(for: draftB))
  }

  @MainActor
  func testSelectingDraftImmediatelyRestoresItsCachedReportProjection() throws {
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: temporaryPersistenceURL()),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    let profile = store.activeProfile
    var draftA = try XCTUnwrap(store.drafts.first)
    draftA.title = "A"
    let draftB = ArticleDraft(
      siteProfileID: profile.id,
      title: "B",
      slug: "b",
      bodyMarkdown: "No image attachments"
    )
    store.setDrafts([draftA, draftB])

    store.selectDraft(draftA.id)
    store.refreshImageWorkbenchReport()
    XCTAssertEqual(store.imageWorkbenchReport?.draftID, draftA.id)

    store.selectDraft(draftB.id)
    store.refreshImageWorkbenchReport()
    XCTAssertEqual(store.imageWorkbenchReport?.draftID, draftB.id)

    store.selectDraft(draftA.id)
    XCTAssertEqual(store.imageWorkbenchReport?.draftID, draftA.id)
  }

  @MainActor
  func testScheduledCacheRefreshKeepsRootStoreAliveUntilAsyncChildrenFinish() async throws {
    let gate = ImageRefreshLifetimeGate(expectedStarts: 2)
    let baseService = SiteImageWorkbenchService()
    let service = SiteImageWorkbenchService(
      asyncReportOperation: { draft, profile in
        await gate.suspendUntilReleased()
        return baseService.report(draft: draft, profile: profile)
      },
      asyncSiteSummaryOperation: { drafts, profile in
        await gate.suspendUntilReleased()
        return baseService.siteSummary(drafts: drafts, profile: profile)
      }
    )

    var store: WorkbenchStore? = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: temporaryPersistenceURL()),
      imageWorkbenchService: service, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment()
    )
    let weakStore = WeakReference(store)
    let draft = try XCTUnwrap(store?.selectedDraft)

    store?.scheduleImageWorkbenchCachesRefresh(for: draft, force: true)
    let didStartAll = await gate.waitUntilAllStarted()
    XCTAssertTrue(didStartAll)
    store = nil

    XCTAssertNotNil(
      weakStore.value,
      "The in-flight image refresh must retain its root owner across suspension."
    )

    await gate.releaseAll()
    for _ in 0..<100 where weakStore.value != nil {
      await Task.yield()
    }
    XCTAssertNil(weakStore.value)
  }

  func testImageInputSignaturesIgnoreOrdinaryProseAndTrackImageChanges() {
    let profile = SiteProfile.defaultProfile
    let attachment = DraftAttachment(
      originalFilename: "hero.jpg",
      relativePublishPath: "/images/hero.jpg",
      repositoryPath: "static/images/hero.jpg",
      altText: "Hero",
      caption: "Caption",
      byteSize: 128,
      sourceFilePath: "/tmp/hero.jpg"
    )
    let original = ArticleDraft(
      siteProfileID: profile.id,
      title: "Image signature",
      coverAttachmentID: attachment.id,
      bodyMarkdown: "Intro\n\n![Hero](/images/hero.jpg)\n",
      attachments: [attachment]
    )

    var proseEdit = original
    proseEdit.bodyMarkdown += "\nAn ordinary paragraph with no image."
    XCTAssertEqual(
      ImageWorkbenchReportInputSignature(draft: original, profile: profile),
      ImageWorkbenchReportInputSignature(draft: proseEdit, profile: profile)
    )
    XCTAssertEqual(
      ImageWorkbenchSiteSummaryInputSignature(drafts: [original], profile: profile),
      ImageWorkbenchSiteSummaryInputSignature(drafts: [proseEdit], profile: profile)
    )

    var imageReferenceEdit = proseEdit
    imageReferenceEdit.bodyMarkdown += "\n![Detail](/images/detail.png)"
    XCTAssertNotEqual(
      ImageWorkbenchReportInputSignature(draft: original, profile: profile),
      ImageWorkbenchReportInputSignature(draft: imageReferenceEdit, profile: profile)
    )

    var attachmentEdit = proseEdit
    attachmentEdit.attachments[0].caption = "Updated caption"
    XCTAssertNotEqual(
      ImageWorkbenchReportInputSignature(draft: original, profile: profile),
      ImageWorkbenchReportInputSignature(draft: attachmentEdit, profile: profile)
    )
  }

  func testImageInputSignatureTracksSourceFileChanges() throws {
    let profile = SiteProfile.defaultProfile
    let sourceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("ImageWorkbenchSignature-\(UUID().uuidString).jpg")
    defer { try? FileManager.default.removeItem(at: sourceURL) }
    try Data([0x01]).write(to: sourceURL)

    let attachment = DraftAttachment(
      originalFilename: sourceURL.lastPathComponent,
      relativePublishPath: "/images/source.jpg",
      repositoryPath: "static/images/source.jpg",
      sourceFilePath: sourceURL.path
    )
    let draft = ArticleDraft(
      siteProfileID: profile.id,
      title: "File signature",
      bodyMarkdown: "![Source](/images/source.jpg)",
      attachments: [attachment]
    )
    let original = ImageWorkbenchReportInputSignature(draft: draft, profile: profile)

    try Data([0x01, 0x02, 0x03]).write(to: sourceURL)
    let changed = ImageWorkbenchReportInputSignature(draft: draft, profile: profile)
    XCTAssertNotEqual(original, changed)

    try FileManager.default.removeItem(at: sourceURL)
    let missing = ImageWorkbenchReportInputSignature(draft: draft, profile: profile)
    XCTAssertNotEqual(changed, missing)
  }

  @MainActor
  func testOrdinaryProseKeepsCachedReportWhileImageInputsInvalidateIt() async throws {
    let tracker = AsyncReportInvocationTracker()
    let baseService = SiteImageWorkbenchService()
    let service = SiteImageWorkbenchService(
      asyncReportOperation: { draft, profile in
        await tracker.recordStart(title: draft.title)
        return baseService.report(draft: draft, profile: profile)
      }
    )
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: temporaryPersistenceURL()),
      imageWorkbenchService: service, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment()
    )
    let draftID = try XCTUnwrap(store.drafts.first?.id)
    store.setSelectedDraftID(draftID)
    var draft = try XCTUnwrap(store.selectedDraft)

    await store.refreshImageWorkbenchReportInBackground(for: draft, force: true)
    var startCount = await tracker.startCount
    XCTAssertEqual(startCount, 1)

    draft.bodyMarkdown += "\nThis is ordinary prose."
    store.updateDraft(draft)
    draft = try XCTUnwrap(store.selectedDraft)
    XCTAssertNotNil(store.cachedImageWorkbenchReport(for: draft))
    await store.refreshImageWorkbenchReportInBackground(for: draft)
    startCount = await tracker.startCount
    XCTAssertEqual(startCount, 1)

    draft.bodyMarkdown += "\n![New image](/images/new.png)"
    store.updateDraft(draft)
    draft = try XCTUnwrap(store.selectedDraft)
    XCTAssertNil(store.cachedImageWorkbenchReport(for: draft))
    await store.refreshImageWorkbenchReportInBackground(for: draft)
    startCount = await tracker.startCount
    XCTAssertEqual(startCount, 2)

    draft.attachments.append(
      DraftAttachment(
        originalFilename: "new.png",
        relativePublishPath: "/images/new.png",
        repositoryPath: "static/images/new.png"
      )
    )
    store.updateDraft(draft)
    draft = try XCTUnwrap(store.selectedDraft)
    XCTAssertNil(store.cachedImageWorkbenchReport(for: draft))
    await store.refreshImageWorkbenchReportInBackground(for: draft)
    startCount = await tracker.startCount
    XCTAssertEqual(startCount, 3)
  }

  @MainActor
  func testSupersededScansAreCancelledWithoutAccumulating() async throws {
    let tracker = CancellableReportInvocationTracker()
    let baseService = SiteImageWorkbenchService()
    let service = SiteImageWorkbenchService(
      asyncReportOperation: { draft, profile in
        try await tracker.perform(title: draft.title)
        return baseService.report(draft: draft, profile: profile)
      }
    )
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: temporaryPersistenceURL()),
      imageWorkbenchService: service, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment()
    )
    let draftID = try XCTUnwrap(store.drafts.first?.id)
    store.setSelectedDraftID(draftID)

    var first = try XCTUnwrap(store.selectedDraft)
    first.title = "First"
    store.updateDraft(first)
    first = try XCTUnwrap(store.selectedDraft)
    let firstRefresh = Task { @MainActor in
      await store.refreshImageWorkbenchReportInBackground(for: first, force: true)
    }
    let didStartFirst = await tracker.waitUntilStarted(title: "First")
    XCTAssertTrue(didStartFirst)

    var second = first
    second.title = "Second"
    store.updateDraft(second)
    second = try XCTUnwrap(store.selectedDraft)
    let secondRefresh = Task { @MainActor in
      await store.refreshImageWorkbenchReportInBackground(for: second, force: true)
    }
    let didStartSecond = await tracker.waitUntilStarted(title: "Second")
    let didCancelFirst = await tracker.waitForCancellationCount(1)
    XCTAssertTrue(didStartSecond)
    XCTAssertTrue(didCancelFirst)

    var final = second
    final.title = "Final"
    store.updateDraft(final)
    final = try XCTUnwrap(store.selectedDraft)
    let finalRefresh = Task { @MainActor in
      await store.refreshImageWorkbenchReportInBackground(for: final, force: true)
    }
    let didStartFinal = await tracker.waitUntilStarted(title: "Final")
    let didCancelSecond = await tracker.waitForCancellationCount(2)
    XCTAssertTrue(didStartFinal)
    XCTAssertTrue(didCancelSecond)

    await finalRefresh.value
    await secondRefresh.value
    await firstRefresh.value

    let snapshot = await tracker.snapshot
    XCTAssertEqual(snapshot.started, 3)
    XCTAssertEqual(snapshot.cancelled, 2)
    XCTAssertEqual(snapshot.completed, 1)
    XCTAssertEqual(snapshot.active, 0)
    XCTAssertLessThanOrEqual(snapshot.maximumActive, 2)
    XCTAssertNotNil(store.cachedImageWorkbenchReport(for: final))
  }

  @MainActor
  func testReconcileRemovesDeletedDraftReportStateAndKeepsSelectedProjection() async throws {
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: temporaryPersistenceURL()),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    let profile = store.activeProfile
    var draftA = try XCTUnwrap(store.drafts.first)
    draftA.title = "A"
    let draftB = ArticleDraft(
      siteProfileID: profile.id,
      title: "B",
      slug: "b",
      bodyMarkdown: "No image attachments"
    )
    store.setDrafts([draftA, draftB])

    store.selectDraft(draftA.id)
    store.refreshImageWorkbenchReport()
    store.selectDraft(draftB.id)
    store.refreshImageWorkbenchReport()
    store.selectDraft(draftA.id)

    XCTAssertNotNil(store.cachedImageWorkbenchReport(for: draftA))
    XCTAssertNotNil(store.cachedImageWorkbenchReport(for: draftB))
    XCTAssertEqual(store.imageWorkbenchReport?.draftID, draftA.id)

    store.setDrafts([draftA])
    // Draft reconciliation is delivered on the next main run-loop turn.
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: .seconds(2))
    while store.isImageWorkbenchReportLoading(for: draftB) && clock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }

    XCTAssertNotNil(store.cachedImageWorkbenchReport(for: draftA))
    XCTAssertNil(store.cachedImageWorkbenchReport(for: draftB))
    XCTAssertEqual(
      store.imageWorkbenchReport?.draftID,
      draftA.id,
      "Removing a non-selected draft must not replace the selected report projection."
    )
    XCTAssertFalse(store.isImageWorkbenchReportLoading(for: draftB))
  }

  @MainActor
  func testReconcileCancelsDeletedDraftRefreshAndRejectsLateResult() async throws {
    let tracker = CancellableReportInvocationTracker()
    let baseService = SiteImageWorkbenchService()
    let service = SiteImageWorkbenchService(
      asyncReportOperation: { draft, profile in
        try await tracker.perform(title: draft.title)
        return baseService.report(draft: draft, profile: profile)
      }
    )
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: temporaryPersistenceURL()),
      imageWorkbenchService: service, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment()
    )
    let profile = store.activeProfile
    let draftA = try XCTUnwrap(store.drafts.first)
    let draftB = ArticleDraft(
      siteProfileID: profile.id,
      title: "B",
      slug: "b",
      bodyMarkdown: "No image attachments"
    )
    store.setDrafts([draftA, draftB])
    store.selectDraft(draftA.id)

    let refreshB = Task { @MainActor in
      await store.refreshImageWorkbenchReportInBackground(for: draftB, force: true)
    }
    let didStartB = await tracker.waitUntilStarted(title: "B")
    XCTAssertTrue(didStartB)
    XCTAssertTrue(store.isImageWorkbenchReportLoading(for: draftB))

    store.imageStore.reconcileDraftReportState(validDraftIDs: [draftA.id])
    XCTAssertFalse(store.isImageWorkbenchReportLoading(for: draftB))
    XCTAssertNil(store.cachedImageWorkbenchReport(for: draftB))

    await refreshB.value
    let snapshot = await tracker.snapshot
    XCTAssertEqual(snapshot.cancelled, 1)
    XCTAssertNil(store.cachedImageWorkbenchReport(for: draftB))
    XCTAssertFalse(store.isImageWorkbenchReportLoading(for: draftB))
  }

  private func temporaryPersistenceURL() -> URL {
    FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "image-workbench-background-tests-\(UUID().uuidString)", isDirectory: true
      )
      .appendingPathComponent("workbench.json")
  }

  private func semanticIssueIdentity(_ issue: ImageWorkbenchIssue) -> String {
    [
      issue.severity.rawValue,
      issue.title,
      issue.message,
      issue.attachmentID?.uuidString ?? "",
    ].joined(separator: "|")
  }
}

private actor AsyncReportInvocationTracker {
  private var startedTitles = Set<String>()
  private var totalStartCount = 0

  var startCount: Int { totalStartCount }

  func recordStart(title: String) {
    startedTitles.insert(title)
    totalStartCount += 1
  }

  func waitUntilStarted(title: String) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: .seconds(2))
    while !startedTitles.contains(title) {
      guard clock.now < deadline else { return false }
      try? await clock.sleep(for: .milliseconds(1))
    }
    return true
  }
}

private actor CancellableReportInvocationTracker {
  struct Snapshot: Sendable {
    let started: Int
    let cancelled: Int
    let completed: Int
    let active: Int
    let maximumActive: Int
  }

  private var startedTitles = Set<String>()
  private var cancellationCount = 0
  private var completedCount = 0
  private var activeCount = 0
  private var maximumActiveCount = 0

  var snapshot: Snapshot {
    Snapshot(
      started: startedTitles.count,
      cancelled: cancellationCount,
      completed: completedCount,
      active: activeCount,
      maximumActive: maximumActiveCount
    )
  }

  func perform(title: String) async throws {
    startedTitles.insert(title)
    activeCount += 1
    maximumActiveCount = max(maximumActiveCount, activeCount)
    do {
      if title == "Final" {
        try await Task.sleep(for: .milliseconds(10))
      } else {
        try await Task.sleep(for: .seconds(10))
      }
      activeCount -= 1
      completedCount += 1
    } catch {
      activeCount -= 1
      if error is CancellationError {
        cancellationCount += 1
      }
      throw error
    }
  }

  func waitUntilStarted(title: String) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: .seconds(2))
    while !startedTitles.contains(title) {
      guard clock.now < deadline else { return false }
      try? await clock.sleep(for: .milliseconds(1))
    }
    return true
  }

  func waitForCancellationCount(_ expectedCount: Int) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: .seconds(2))
    while cancellationCount < expectedCount {
      guard clock.now < deadline else { return false }
      try? await clock.sleep(for: .milliseconds(1))
    }
    return true
  }
}

@MainActor
private final class WeakReference<Value: AnyObject> {
  weak var value: Value?

  init(_ value: Value?) {
    self.value = value
  }
}

private actor ImageRefreshLifetimeGate {
  private let expectedStarts: Int
  private var startCount = 0
  private var continuations: [CheckedContinuation<Void, Never>] = []

  init(expectedStarts: Int) {
    self.expectedStarts = expectedStarts
  }

  func suspendUntilReleased() async {
    startCount += 1
    await withCheckedContinuation { continuation in
      continuations.append(continuation)
    }
  }

  func waitUntilAllStarted() async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: .seconds(2))
    while startCount < expectedStarts {
      guard clock.now < deadline else { return false }
      try? await clock.sleep(for: .milliseconds(1))
    }
    return true
  }

  func releaseAll() {
    let pending = continuations
    continuations.removeAll()
    for continuation in pending { continuation.resume() }
  }
}

@MainActor
final class ImageWorkbenchCacheReadTests: XCTestCase {
  func testRepeatedReadsReuseProjectionAndValidationAcrossTheWholeSite() async throws {
    let root = temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = makeStore(root: root)
    let drafts = (0..<12).map { index in
      ArticleDraft(
        siteProfileID: store.activeProfileID, title: "Article \(index)",
        bodyMarkdown: String(repeating: "Ordinary prose.\n", count: 1_000)
      )
    }
    store.setDrafts(drafts)
    store.setSelectedDraftID(drafts[0].id)
    await store.refreshImageWorkbenchCachesInBackground(for: drafts[0])
    XCTAssertNotNil(store.cachedImageWorkbenchReport(for: drafts[0]))
    XCTAssertNotNil(store.cachedImageWorkbenchSiteSummary)
    let cache = store.imageStore.memoryInputCache
    let builds = cache.projectionBuildCount
    let scans = cache.markdownScanCount
    let validations = cache.validationCount

    for _ in 0..<100 {
      XCTAssertNotNil(store.cachedImageWorkbenchReport(for: drafts[0]))
      XCTAssertNotNil(store.cachedImageWorkbenchSiteSummary)
    }
    XCTAssertEqual(cache.projectionBuildCount, builds)
    XCTAssertEqual(cache.markdownScanCount, scans)
    XCTAssertEqual(cache.validationCount, validations)

    var renamed = drafts[0]
    renamed.title = "Renamed"
    store.updateDraft(renamed)
    XCTAssertNotNil(store.cachedImageWorkbenchReport(for: renamed))
    XCTAssertNil(store.cachedImageWorkbenchSiteSummary)
    XCTAssertEqual(cache.markdownScanCount, scans, "Metadata edits reuse body reference scans")
    await store.refreshImageWorkbenchSiteSummaryInBackground()
    XCTAssertNotNil(store.cachedImageWorkbenchSiteSummary)

    var proseEdit = try XCTUnwrap(store.selectedDraft)
    proseEdit.bodyMarkdown += "More prose."
    store.updateDraft(proseEdit)
    XCTAssertNotNil(store.cachedImageWorkbenchReport(for: proseEdit))
    XCTAssertNotNil(store.cachedImageWorkbenchSiteSummary)
    XCTAssertEqual(
      cache.markdownScanCount, scans, "Prose-only updates keep the image revision warm")
    proseEdit.bodyMarkdown += "\n![New image](/images/new.png)"
    store.updateDraft(proseEdit)
    XCTAssertNil(store.cachedImageWorkbenchReport(for: proseEdit))
    XCTAssertNil(store.cachedImageWorkbenchSiteSummary)
    XCTAssertEqual(
      cache.markdownScanCount, scans + 1, "Only the changed image-bearing body is rescanned")
    await store.waitForPendingSave()
  }

  func testBackgroundRefreshDetectsExternalFileChangesWithoutFilesystemReadsInGetter() async throws
  {
    let root = temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let (store, draft, source) = try makeFileFixture(root: root)
    await store.refreshImageWorkbenchCachesInBackground(for: draft)
    XCTAssertEqual(store.cachedImageWorkbenchReport(for: draft)?.totalByteSize, 1)
    XCTAssertEqual(store.cachedImageWorkbenchSiteSummary?.totalByteSize, 1)

    try Data([1, 2, 3]).write(to: source)
    // Getters return the last validated snapshot. File freshness is checked
    // by refresh, including its cache-hit path, rather than during UI reads.
    XCTAssertEqual(store.cachedImageWorkbenchReport(for: draft)?.totalByteSize, 1)
    await store.refreshImageWorkbenchCachesInBackground(for: draft)
    XCTAssertEqual(store.cachedImageWorkbenchReport(for: draft)?.totalByteSize, 3)
    XCTAssertEqual(store.cachedImageWorkbenchSiteSummary?.totalByteSize, 3)

    try FileManager.default.removeItem(at: source)
    await store.refreshImageWorkbenchCachesInBackground(for: draft)
    XCTAssertEqual(store.cachedImageWorkbenchReport(for: draft)?.missingSourceCount, 1)
    XCTAssertNotNil(store.cachedImageWorkbenchSiteSummary)
    await store.waitForPendingSave()
  }

  func testFileChangeDuringRefreshRejectsResultAndEvictsPreviouslyCachedReport() async throws {
    let root = temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let gate = ImageCacheRefreshGate()
    let base = SiteImageWorkbenchService()
    let service = SiteImageWorkbenchService(asyncReportOperation: { draft, profile in
      let report = base.report(draft: draft, profile: profile)
      await gate.pauseIfArmed()
      return report
    })
    let (store, draft, source) = try makeFileFixture(root: root, service: service)
    await store.refreshImageWorkbenchReportInBackground(for: draft)
    XCTAssertNotNil(store.cachedImageWorkbenchReport(for: draft))
    await gate.arm()
    let refresh = Task {
      await store.refreshImageWorkbenchReportInBackground(for: draft, force: true)
    }
    await gate.waitUntilPaused()
    try Data([1, 2, 3]).write(to: source)
    await gate.release()
    await refresh.value

    XCTAssertNil(store.cachedImageWorkbenchReport(for: draft))
    XCTAssertNil(store.imageWorkbenchReport)
    XCTAssertFalse(store.isImageWorkbenchReportLoading(for: draft))
    await store.refreshImageWorkbenchReportInBackground(for: draft)
    XCTAssertEqual(store.cachedImageWorkbenchReport(for: draft)?.totalByteSize, 3)
    await store.waitForPendingSave()
  }

  func testFileChangeDuringSiteRefreshEvictsPreviousSummary() async throws {
    let root = temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let gate = ImageCacheRefreshGate()
    let base = SiteImageWorkbenchService()
    let service = SiteImageWorkbenchService(asyncSiteSummaryOperation: { drafts, profile in
      let summary = base.siteSummary(drafts: drafts, profile: profile)
      await gate.pauseIfArmed()
      return summary
    })
    let (store, _, source) = try makeFileFixture(root: root, service: service)
    await store.refreshImageWorkbenchSiteSummaryInBackground()
    XCTAssertNotNil(store.cachedImageWorkbenchSiteSummary)
    await gate.arm()
    let refresh = Task { await store.refreshImageWorkbenchSiteSummaryInBackground(force: true) }
    await gate.waitUntilPaused()
    try Data([1, 2, 3]).write(to: source)
    await gate.release()
    await refresh.value

    XCTAssertNil(store.cachedImageWorkbenchSiteSummary)
    XCTAssertNil(store.imageStore.backgroundSiteSummary)
    XCTAssertFalse(store.imageStore.isSiteSummaryLoading)
    await store.waitForPendingSave()
  }

  func testCancellationKeepsPreviouslyValidatedReport() async throws {
    let root = temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let gate = ImageCacheRefreshGate()
    let base = SiteImageWorkbenchService()
    let service = SiteImageWorkbenchService(asyncReportOperation: { draft, profile in
      let report = base.report(draft: draft, profile: profile)
      await gate.pauseIfArmed()
      return report
    })
    let (store, draft, _) = try makeFileFixture(root: root, service: service)
    await store.refreshImageWorkbenchReportInBackground(for: draft)
    let cached = try XCTUnwrap(store.cachedImageWorkbenchReport(for: draft))
    await gate.arm()
    let refresh = Task {
      await store.refreshImageWorkbenchReportInBackground(for: draft, force: true)
    }
    await gate.waitUntilPaused()
    refresh.cancel()
    await gate.release()
    await refresh.value

    XCTAssertEqual(store.cachedImageWorkbenchReport(for: draft), cached)
    XCTAssertFalse(store.isImageWorkbenchReportLoading(for: draft))
    await store.waitForPendingSave()
  }

  private func temporaryRoot() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent(
      "image-cache-read-\(UUID().uuidString)")
  }

  private func makeStore(
    root: URL, service: SiteImageWorkbenchService = SiteImageWorkbenchService()
  ) -> WorkbenchStore {
    WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: root.appendingPathComponent("workbench.json")),
      imageWorkbenchService: service, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment()
    )
  }

  private func makeFileFixture(
    root: URL, service: SiteImageWorkbenchService = SiteImageWorkbenchService()
  ) throws -> (WorkbenchStore, ArticleDraft, URL) {
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let source = root.appendingPathComponent("source.jpg")
    try Data([1]).write(to: source)
    let store = makeStore(root: root, service: service)
    let draft = ArticleDraft(
      siteProfileID: store.activeProfileID, title: "Image cache",
      bodyMarkdown: "![Source](/images/source.jpg)",
      attachments: [
        DraftAttachment(
          originalFilename: "source.jpg", relativePublishPath: "/images/source.jpg",
          repositoryPath: "static/images/source.jpg", sourceFilePath: source.path
        )
      ]
    )
    store.setDrafts([draft])
    store.setSelectedDraftID(draft.id)
    return (store, draft, source)
  }
}

private actor ImageCacheRefreshGate {
  private var armed = false
  private var paused: CheckedContinuation<Void, Never>?
  private var observer: CheckedContinuation<Void, Never>?

  func arm() { armed = true }

  func pauseIfArmed() async {
    guard armed else { return }
    armed = false
    await withCheckedContinuation { continuation in
      paused = continuation
      observer?.resume()
      observer = nil
    }
  }

  func waitUntilPaused() async {
    guard paused == nil else { return }
    await withCheckedContinuation { observer = $0 }
  }

  func release() {
    paused?.resume()
    paused = nil
  }
}
