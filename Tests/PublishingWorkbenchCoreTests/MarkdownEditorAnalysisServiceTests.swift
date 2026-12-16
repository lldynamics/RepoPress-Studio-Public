import PublishingMarkdownCore
import XCTest

@testable import PublishingWorkbenchCore

final class MarkdownEditorAnalysisServiceTests: XCTestCase {
  func testAppKitAndNativeDraftSourcesRequireIdenticalSpelling() {
    let prefix = String(repeating: "正文🌲\r\n", count: 1_024)
    let samples = ["", "é", "e\u{301}", "A\0B", "A\0C", "é e\u{301}", "e\u{301} é"]
    let native = samples + samples.map { prefix + $0 }
    let bridged = native.map { ("---\n" + $0 as NSString).substring(from: 4) }
    for (index, text) in bridged.enumerated() {
      XCTAssertTrue(DraftMarkdownSnapshot.sameSource(text, text))
      XCTAssertTrue(DraftMarkdownSnapshot.sameSource(text, native[index]))
      for candidate in native + bridged {
        XCTAssertEqual(
          DraftMarkdownSnapshot.sameSource(text, candidate),
          text.utf8.elementsEqual(candidate.utf8))
      }
    }
  }

  func testSharedCodeRangesKeepDiagnosticsAndOutlineInSyncAcrossCacheUpgrades() throws {
    let source = """
      # Intro 🌲
      `<bad-inline>`
      ~~~html
      ## Hidden
      <bad-block>
      ###### Hidden H6
      ~~~
      ### Visible
      1、First
      3、Next
      <bad-visible>
      ```swift
      ## Unterminated
      """
    let service = MarkdownEditorAnalysisService(cache: MarkdownEditorAnalysisCache())
    let full = service.analyze(source)
    XCTAssertEqual(full.outlineItems.map(\.title), ["Intro 🌲", "Visible"])
    XCTAssertEqual(full.outlineActions[0]?.canDemoteSubtree, true)
    XCTAssertEqual(full.diagnostics.filter { $0.id.hasPrefix("ordered-list-sequence-") }.count, 1)
    XCTAssertEqual(full.diagnostics.filter { $0.id.hasPrefix("unclosed-code-fence-") }.count, 1)
    let html = MarkdownEmbeddedHTMLService.prepare(markdown: source).issues
    XCTAssertEqual(html.count, 1)
    let issue = try XCTUnwrap(html.first)
    XCTAssertEqual(issue.range, (source as NSString).range(of: "<bad-visible>"))
    XCTAssertEqual(full.diagnostics.filter { $0.id == issue.id }.map(\.range), [issue.range])
    let upgrade = MarkdownEditorAnalysisService(cache: MarkdownEditorAnalysisCache())
    XCTAssertEqual(upgrade.analyze(source, includeOutline: false).diagnostics, full.diagnostics)
    XCTAssertEqual(upgrade.analyze(source), full)
  }

  private let markdown = """
    # 标题

    ### 跳级章节
    ![](images/cover-photo.png)

    ## 风险章节
    api_key = "abcdefghijklmnopqrstuvwxyz"

    引用[^missing]
    """

  func testBuildsDiagnosticsAndOutlineInOneSnapshot() {
    let snapshot = MarkdownEditorAnalysisService().analyze(markdown)

    XCTAssertTrue(snapshot.diagnostics.contains { $0.id.hasPrefix("heading-jump") })
    XCTAssertTrue(snapshot.diagnostics.contains { $0.id.hasPrefix("image-alt") })
    XCTAssertTrue(snapshot.diagnostics.contains { $0.id.hasPrefix("missing-footnote") })
    XCTAssertEqual(snapshot.outlineItems.map(\.title), ["标题", "跳级章节", "风险章节"])
    XCTAssertEqual(snapshot.outlineItems.last?.publicRiskSummary.errorCount, 1)
  }

  func testTypingAnalysisCanSkipOutlineWork() {
    let snapshot = MarkdownEditorAnalysisService().analyze(
      markdown,
      includeOutline: false
    )

    XCTAssertFalse(snapshot.diagnostics.isEmpty)
    XCTAssertTrue(snapshot.outlineItems.isEmpty)
    XCTAssertTrue(snapshot.outlineActions.isEmpty)
  }

  func testOutlineActionsMatchSubtreeAndFoldingServicesAtEachHeading() throws {
    let service = MarkdownEditorAnalysisService(cache: MarkdownEditorAnalysisCache(capacity: 2))
    let outline = MarkdownOutlineService()
    XCTAssertTrue(service.analyze("#### 四级标题\n正文").outlineActions.isEmpty)
    let documents = [
      "前言👩🏽‍💻\r\n# 标题\r## 同名\n### e\u{301} ###\r\n#### 四\n##### 五\r######\t六\n## 同名",
      "## 代码\n```swift\n# 注释\n###### 注释\n```\n### 示例\n~~~\n###### 注释\n~~~\n",
      "## 相邻\n## 空行\n\n## 空标题\n# \n正文\n## 深层\n###### \n## 末尾\n",
      "<h1>标题</h1>\n正文\n<h2 class=\"sub\">子标题</h2>\n<h3>末尾</h3>",
    ]

    for document in documents {
      let snapshot = service.analyze(document)
      let foldableLocations = Set(
        MarkdownBodySectionFoldingService.foldableSections(in: document).map(\.headingLocation)
      )
      XCTAssertFalse(snapshot.outlineItems.isEmpty, document)
      XCTAssertEqual(
        Set(snapshot.outlineActions.keys), Set(snapshot.outlineItems.map(\.headingLocation)),
        document
      )
      for item in snapshot.outlineItems {
        let context = "\(item.title) @ \(item.headingLocation)"
        let actions = try XCTUnwrap(snapshot.outlineActions[item.headingLocation], context)
        XCTAssertEqual(
          actions.canPromoteSubtree,
          outline.canAdjustSubtreeLevel(item, direction: .promote, in: document), context
        )
        XCTAssertEqual(
          actions.canDemoteSubtree,
          outline.canAdjustSubtreeLevel(item, direction: .demote, in: document), context
        )
        XCTAssertEqual(
          actions.canFoldBody, foldableLocations.contains(item.headingLocation), context
        )
      }
    }
  }

  @MainActor
  func testBackgroundOutlineActionsUpgradeNavigationAndTrackHiddenHeadingEdits() async throws {
    let service = MarkdownEditorAnalysisService(cache: MarkdownEditorAnalysisCache(capacity: 2))
    let original = "## 章节🚀\r\n###### 深层\r\n正文"
    let edited = "## 章节🚀\r\n#####  深层\r\n正文"
    let navigation = await service.analyzeInBackground(
      original, includeOutline: false, includeOutlineNavigation: true
    )
    let location = try XCTUnwrap(navigation.outlineItems.first?.headingLocation)
    XCTAssertTrue(navigation.outlineActions.isEmpty)

    let full = await service.analyzeInBackground(original)
    XCTAssertEqual(full.outlineActions[location]?.canDemoteSubtree, false)
    XCTAssertEqual(service.debugDiagnosticScanCount, 1)
    let projected = await service.analyzeInBackground(
      original, includeOutline: false, includeOutlineNavigation: true
    )
    XCTAssertEqual(projected.outlineItems, navigation.outlineItems)
    XCTAssertTrue(projected.outlineActions.isEmpty)
    XCTAssertTrue(service.analyze(original, includeOutline: false).outlineActions.isEmpty)

    // The visible outline and document length stay the same when H6 becomes H5.
    let updated = service.analyze(edited)
    XCTAssertEqual(updated.outlineItems, full.outlineItems)
    XCTAssertEqual(updated.outlineActions[location]?.canDemoteSubtree, true)
    let scans = service.debugOutlineScanCount
    XCTAssertEqual(service.analyze(original).outlineActions, full.outlineActions)
    XCTAssertEqual(service.debugOutlineScanCount, scans)
  }

  func testNavigationUpgradeReusesHeadingsWithoutTrustingEmptyRiskSummaries() {
    let service = MarkdownEditorAnalysisService(cache: MarkdownEditorAnalysisCache(capacity: 2))
    let source = "## A🌱\r\n```\r\n## hidden\r\n```\r\n### B\r\nlocalhost\r\n"
    let navigation = service.analyze(
      source, includeOutline: false, includeOutlineNavigation: true)
    XCTAssertEqual(navigation.outlineItems.map(\.title), ["A🌱", "B"])
    XCTAssertTrue(navigation.outlineItems.allSatisfy(\.publicRiskSummary.isClear))
    let full = service.analyze(source)
    XCTAssertEqual(full.outlineItems.map(\.publicRiskSummary.warningCount), [1, 1])
    XCTAssertEqual(service.debugSectionRiskScanCount, 2)
    XCTAssertEqual(full.outlineActions.count, 2)
    XCTAssertEqual(service.debugDiagnosticScanCount, 1)
    XCTAssertEqual(service.debugOutlineScanCount, 1)
    let projected = service.analyze(
      source, includeOutline: false, includeOutlineNavigation: true)
    XCTAssertEqual(projected, navigation)
  }

  func testEditedHeadingAndShiftedSectionsMatchFreshAnalysis() {
    let measure = ProcessInfo.processInfo.environment["REPOPRESS_MEASURE_OUTLINE_REVISION"] == "1"
    let paragraph = String(repeating: "一段正文，带有 Markdown 和 emoji 🌲。\n", count: measure ? 50 : 2)
    let source = (0..<(measure ? 160 : 8)).map { "## Chapter \($0)\n\(paragraph)" }
      .joined(separator: "\n")
    let service = MarkdownEditorAnalysisService(cache: MarkdownEditorAnalysisCache(capacity: 2))
    let baseline = service.analyze(source)
    let edited = source.replacingOccurrences(of: "## Chapter 0\n", with: "## Chapter 0🌳\n")
    let started = ContinuousClock.now
    let updated = service.analyze(edited)
    let elapsed = started.duration(to: .now)
    if measure {
      print("Outline revision utf16=\(source.utf16.count) elapsed=\(elapsed)")
    }
    XCTAssertEqual(updated.outlineItems.count, baseline.outlineItems.count)
    XCTAssertEqual(updated.outlineItems.first?.title, "Chapter 0🌳")
    XCTAssertEqual(service.debugSectionRiskScanCount, baseline.outlineItems.count + 1)
    XCTAssertEqual(
      updated, MarkdownEditorAnalysisService(cache: MarkdownEditorAnalysisCache()).analyze(edited))
  }

  func testSameLengthEditsRescanAffectedAncestorsAndPreviouslyFlaggedSections() {
    let service = MarkdownEditorAnalysisService(cache: MarkdownEditorAnalysisCache(capacity: 2))
    let source = "# Parent\r\n## Same\r\nlocaltest\r\n## Same\r\nSafe\r\n# End\r\nLast\r\n"
    let original = service.analyze(source)
    XCTAssertEqual(original.outlineItems.map(\.publicRiskSummary.warningCount), [0, 0, 0, 0])
    XCTAssertEqual(service.debugSectionRiskScanCount, 4)
    let changed = source.replacingOccurrences(of: "localtest", with: "localhost")
    let updated = service.analyze(changed)
    XCTAssertEqual(
      updated.outlineItems.map(\.sectionRange), original.outlineItems.map(\.sectionRange))
    XCTAssertEqual(updated.outlineItems.map(\.publicRiskSummary.warningCount), [1, 1, 0, 0])
    XCTAssertEqual(service.debugSectionRiskScanCount, 6)
    let shifted = service.analyze("🌲\n" + changed)
    XCTAssertEqual(shifted.outlineItems.map(\.publicRiskSummary.warningCount), [1, 1, 0, 0])
    XCTAssertEqual(service.debugSectionRiskScanCount, 8)
    let cleared = service.analyze("🌲\n" + source)
    XCTAssertTrue(cleared.outlineItems.allSatisfy(\.publicRiskSummary.isClear))
    XCTAssertEqual(service.debugSectionRiskScanCount, 10)
  }

  func testRiskReuseRejectsCanonicalEquivalentsAndDifferentContexts() {
    let service = MarkdownEditorAnalysisService(cache: MarkdownEditorAnalysisCache(capacity: 2))
    let source = "## A\ne\u{301}é\n## Next\nStable\n"
    let changed = "## A\née\u{301}\n## Next\nStable\n"
    XCTAssertEqual(source, changed)
    _ = service.analyze(source)
    _ = service.analyze(changed)
    XCTAssertEqual(service.debugSectionRiskScanCount, 3)
    _ = service.analyze(
      changed, diagnosticContext: MarkdownInlineDiagnosticContext(knownArticleTitles: ["Other"]))
    XCTAssertEqual(service.debugSectionRiskScanCount, 5)
  }

  func testSectionRiskScanStopsBeforeTheNextSectionWhenCancelled() {
    let service = MarkdownOutlineService()
    let source = "## A\nlocalhost\n## B\nlocalhost\n## C\nlocalhost\n"
    var items = service.outline(in: source, scansPublicRisk: false)
    var checks = 0
    let scans = service.scanSectionRisks(in: source, items: &items) {
      checks += 1
      return checks > 1
    }
    XCTAssertEqual(scans, 1)
    XCTAssertEqual(items.map(\.publicRiskSummary.warningCount), [1, 0, 0])
  }

  func testSharedAnalysisSurvivesOneWindowClosing() async throws {
    let cache = MarkdownEditorAnalysisCache(capacity: 2)
    let service = MarkdownEditorAnalysisService(cache: cache)
    let source = "## Shared🌲\nBody"
    let input = MarkdownAnalysisRequests.Input(
      markdown: source, context: .empty, outline: true, navigation: false)
    let started = AsyncStream.makeStream(of: Void.self)
    let release = AsyncStream.makeStream(of: Void.self)
    defer { release.continuation.finish() }
    let first = Task {
      await cache.requests.snapshot(for: input) {
        started.continuation.yield(())
        for await _ in release.stream {}
        return service.analyze(source)
      }
    }
    var iterator = started.stream.makeAsyncIterator()
    _ = await iterator.next()
    let second = Task { await service.analyzeInBackground(source) }
    let deadline = ContinuousClock.now.advanced(by: .seconds(3))
    while await cache.requests.observerCount != 2, ContinuousClock.now < deadline {
      await Task.yield()
    }
    let waiting = await cache.requests.observerCount
    XCTAssertEqual(waiting, 2)
    first.cancel()
    let cancelled = await first.value
    XCTAssertEqual(cancelled, .empty)
    let remaining = await cache.requests.observerCount
    XCTAssertEqual(remaining, 1)
    release.continuation.finish()
    let actual = await second.value
    XCTAssertEqual(actual.outlineItems.map(\.title), ["Shared🌲"])
    XCTAssertEqual(service.debugDiagnosticScanCount, 1)
    XCTAssertEqual(service.debugOutlineScanCount, 1)
    let finished = await cache.requests.observerCount
    XCTAssertEqual(finished, 0)
  }

  func testAnalysisRequestIdentityIncludesSpellingContextAndScope() {
    let full = MarkdownAnalysisRequests.Input(
      markdown: "# é", context: .empty, outline: true, navigation: false)
    XCTAssertNotEqual(
      full, .init(markdown: "# e\u{301}", context: .empty, outline: true, navigation: false))
    XCTAssertNotEqual(
      full, .init(markdown: "# é", context: .empty, outline: false, navigation: true))
    XCTAssertNotEqual(
      full,
      .init(
        markdown: "# é", context: .init(knownArticleTitles: ["A"]), outline: true,
        navigation: false))
  }

  func testLastClosedWindowCancelsWorkerAndAllowsImmediateRetry() async {
    let cache = MarkdownEditorAnalysisCache(capacity: 2)
    let input = MarkdownAnalysisRequests.Input(
      markdown: "# Retry", context: .empty, outline: true, navigation: false)
    let events = AsyncStream.makeStream(of: String.self)
    let wait = AsyncStream.makeStream(of: Void.self)
    let first = Task {
      await cache.requests.snapshot(for: input) {
        events.continuation.yield("started")
        for await _ in wait.stream {}
        events.continuation.yield(Task.isCancelled ? "cancelled" : "completed")
        return .empty
      }
    }
    var iterator = events.stream.makeAsyncIterator()
    let start = await iterator.next()
    XCTAssertEqual(start, "started")
    first.cancel()
    let result = await first.value
    XCTAssertEqual(result, .empty)
    let service = MarkdownEditorAnalysisService(cache: cache)
    let retry = await service.analyzeInBackground(input.markdown)
    wait.continuation.finish()
    let end = await iterator.next()
    XCTAssertEqual(end, "cancelled")
    XCTAssertEqual(retry.outlineItems.map(\.title), ["Retry"])
  }

  func testBackgroundAnalysisMatchesSynchronousSnapshot() async {
    let service = MarkdownEditorAnalysisService()
    let expected = service.analyze(markdown)
    let background = await service.analyzeInBackground(markdown)

    XCTAssertEqual(background.diagnostics, expected.diagnostics)
    XCTAssertEqual(background.outlineActions, expected.outlineActions)
    XCTAssertEqual(background.outlineItems.map(\.level), expected.outlineItems.map(\.level))
    XCTAssertEqual(background.outlineItems.map(\.title), expected.outlineItems.map(\.title))
    XCTAssertEqual(
      background.outlineItems.map(\.sectionRange),
      expected.outlineItems.map(\.sectionRange)
    )
    XCTAssertEqual(
      background.outlineItems.map(\.publicRiskSummary.errorCount),
      expected.outlineItems.map(\.publicRiskSummary.errorCount)
    )
  }

  @MainActor
  func testAlreadyCancelledBackgroundAnalysisDoesNotScanOrPopulateCache() async {
    let service = MarkdownEditorAnalysisService(cache: MarkdownEditorAnalysisCache(capacity: 2))
    let task = Task { @MainActor in
      await service.analyzeInBackground("# Synthetic\n\nBody")
    }
    task.cancel()
    let snapshot = await task.value
    XCTAssertEqual(snapshot, .empty)
    XCTAssertEqual(service.debugDiagnosticScanCount, 0)
    XCTAssertEqual(service.debugOutlineScanCount, 0)
  }

  func testBoundedCacheReusesDiagnosticsOnOutlineUpgradeAndEvictsOldestEntry() {
    let cache = MarkdownEditorAnalysisCache(capacity: 2)
    let service = MarkdownEditorAnalysisService(cache: cache)

    // 1. Typing pass skips outline work -> 1 diagnostic scan, 0 outline scans.
    let typingSnapshot = service.analyze(markdown, includeOutline: false)
    XCTAssertFalse(typingSnapshot.diagnostics.isEmpty)
    XCTAssertTrue(typingSnapshot.outlineItems.isEmpty)
    XCTAssertEqual(service.debugDiagnosticScanCount, 1)
    XCTAssertEqual(service.debugOutlineScanCount, 0)

    // 2. Opening the outline panel upgrades the cached entry without rescanning diagnostics!
    let fullSnapshot = service.analyze(markdown, includeOutline: true)
    XCTAssertEqual(fullSnapshot.diagnostics, typingSnapshot.diagnostics)
    XCTAssertEqual(fullSnapshot.outlineItems.count, 3)
    XCTAssertEqual(fullSnapshot.outlineActions.count, 3)
    XCTAssertEqual(service.debugDiagnosticScanCount, 1)
    XCTAssertEqual(service.debugOutlineScanCount, 1)

    // 3. Dual-editor / tab switch hit reuses both diagnostics and outline!
    let repeatSnapshot = service.analyze(markdown, includeOutline: true)
    XCTAssertEqual(repeatSnapshot, fullSnapshot)
    XCTAssertEqual(service.debugDiagnosticScanCount, 1)
    XCTAssertEqual(service.debugOutlineScanCount, 1)

    // 4. Navigation-only request projects clean risk summaries without rescanning!
    let navOnly = service.analyze(markdown, includeOutline: false, includeOutlineNavigation: true)
    XCTAssertTrue(navOnly.outlineItems.allSatisfy(\.publicRiskSummary.isClear))
    XCTAssertTrue(navOnly.outlineActions.isEmpty)
    XCTAssertEqual(service.debugDiagnosticScanCount, 1)
    XCTAssertEqual(service.debugOutlineScanCount, 1)

    // 5. Bounded LRU capacity (2) evicts oldest document cleanly.
    _ = service.analyze("# Doc B\nBody B", includeOutline: false)
    _ = service.analyze("# Doc C\nBody C", includeOutline: false)
    XCTAssertEqual(service.debugDiagnosticScanCount, 3)
    _ = service.analyze(markdown, includeOutline: false)
    XCTAssertEqual(service.debugDiagnosticScanCount, 4)
  }
}
