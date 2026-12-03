import AppKit
import PublishingTestSupport
import SwiftUI
import XCTest

@testable import PersonalSitePublisherMac

@MainActor
final class MarkdownEditorStatisticsLifecycleTests: XCTestCase {
  func testInitialScanRecoversWhenBodyContextCatchesUpToNativeText() async {
    let body = "初次打开的正文 English 123"
    let fixture = StatisticsFixture(body: body, representedBody: "")
    defer { fixture.coordinator.statisticsSession.invalidate() }
    fixture.coordinator.scheduleFullStatistics(for: "", isInitialLoad: true)
    await fixture.clock.waitForSleepCount(1)

    fixture.echo(body)

    XCTAssertGreaterThan(fixture.coordinator.statisticsFullScanCount, 1)
    guard fixture.coordinator.statisticsFullScanCount > 1 else { return }
    await fixture.finishLatestScan()
    XCTAssertEqual(fixture.delivered, [.make(for: body)])
    XCTAssertEqual(fixture.textView.string, body)
  }

  func testEditingBeforeInitialStatisticsSurvivesOldBodyEcho() async {
    await assertFullScanSurvivesBodyEcho(
      initial: "初始正文 words", insertion: " 新增内容", seedStatistics: false)
  }

  func testLargePasteFullScanSurvivesOldBodyEcho() async {
    await assertFullScanSurvivesBodyEcho(
      initial: "初始正文 words", insertion: String(repeating: "粘贴 words\n", count: 1_000),
      seedStatistics: true)
  }

  func testLongTokenFallbackSurvivesOldBodyEcho() async {
    await assertFullScanSurvivesBodyEcho(
      initial: String(repeating: "a", count: 10_000), insertion: "b", seedStatistics: true)
  }

  func testOldBodyEchoCannotPublishAfterItsFullScanDelay() async {
    let initial = "旧正文"
    let updated = "当前正文已经变化 English"
    let fixture = StatisticsFixture(body: initial)
    defer { fixture.coordinator.statisticsSession.invalidate() }
    XCTAssertTrue(fixture.coordinator.updateRepresentedText(updated))
    fixture.textView.string = updated
    fixture.echo(updated)
    fixture.coordinator.scheduleFullStatistics(for: updated)
    await fixture.clock.waitForSleepCount(1)
    let oldTask = fixture.coordinator.statisticsTask

    fixture.echo(initial)
    fixture.clock.advance(by: .seconds(3))
    await oldTask?.value
    XCTAssertTrue(fixture.delivered.isEmpty)
    XCTAssertEqual(fixture.coordinator.statisticsFullScanCount, 1)

    fixture.echo(updated)
    await fixture.finishLatestScan()
    XCTAssertEqual(fixture.delivered, [.make(for: updated)])
  }

  func testRecoveredInitialLongDocumentKeepsShortInitialDelay() async {
    let body = String(repeating: "长文章 English\n", count: 1_000)
    let fixture = StatisticsFixture(body: body, representedBody: "")
    defer { fixture.coordinator.statisticsSession.invalidate() }
    fixture.coordinator.scheduleFullStatistics(for: "", isInitialLoad: true)
    await fixture.clock.waitForSleepCount(1)
    fixture.echo(body)
    await fixture.clock.waitForSleepCount(2)
    fixture.clock.advance(by: .seconds(0.5))
    await fixture.coordinator.waitForPendingStatisticsDelivery()
    XCTAssertEqual(fixture.delivered, [.make(for: body)])
  }

  func testCompletedOrInvalidatedSessionDoesNotRestartForContextChanges() async {
    let fixture = StatisticsFixture(body: "已完成统计的正文")
    fixture.coordinator.scheduleFullStatistics(for: fixture.text)
    await fixture.finishLatestScan()
    XCTAssertNil(fixture.coordinator.statisticsSession.pendingFullScanIsInitialLoad)
    fixture.echo("旧回显")
    fixture.echo(fixture.text)
    XCTAssertEqual(fixture.coordinator.statisticsFullScanCount, 1)

    fixture.coordinator.scheduleFullStatistics(for: fixture.text)
    fixture.coordinator.statisticsSession.invalidate()
    fixture.echo("另一个回显")
    fixture.echo(fixture.text)
    XCTAssertEqual(fixture.coordinator.statisticsFullScanCount, 2)
    XCTAssertNil(fixture.coordinator.statisticsSession.pendingFullScanIsInitialLoad)
  }

  private func assertFullScanSurvivesBodyEcho(
    initial: String, insertion: String, seedStatistics: Bool,
    file: StaticString = #filePath, line: UInt = #line
  ) async {
    let fixture = StatisticsFixture(body: initial)
    defer { fixture.coordinator.statisticsSession.invalidate() }
    if seedStatistics {
      fixture.coordinator.statistics = .make(for: initial)
      fixture.coordinator.statisticsText = initial
    }
    let range = NSRange(location: (initial as NSString).length, length: 0)
    XCTAssertTrue(
      fixture.coordinator.textView(
        fixture.textView, shouldChangeTextIn: range, replacementString: insertion),
      file: file, line: line)
    fixture.textView.string = initial + insertion
    fixture.coordinator.textDidChange(
      Notification(name: NSText.didChangeNotification, object: fixture.textView))
    XCTAssertEqual(fixture.coordinator.statisticsIncrementalUpdateCount, 0, file: file, line: line)
    XCTAssertEqual(fixture.coordinator.statisticsFullScanCount, 1, file: file, line: line)
    await fixture.clock.waitForSleepCount(1)
    let pendingScan = fixture.coordinator.statisticsTask
    XCTAssertNotNil(pendingScan, file: file, line: line)

    XCTAssertFalse(fixture.coordinator.updateRepresentedText(initial), file: file, line: line)
    fixture.echo(initial)
    fixture.coordinator.flushPendingBindingWrites()
    fixture.echo(initial + insertion)

    XCTAssertEqual(fixture.coordinator.statisticsFullScanCount, 1, file: file, line: line)
    fixture.clock.advance(by: .seconds(2.5))
    await pendingScan?.value
    XCTAssertEqual(
      fixture.delivered, [.make(for: initial + insertion)], file: file, line: line)
    XCTAssertEqual(fixture.text, initial + insertion, file: file, line: line)
    XCTAssertEqual(fixture.textView.string, initial + insertion, file: file, line: line)
  }
}

@MainActor
private final class StatisticsFixture {
  let clock = ManualClock()
  let textView = NSTextView()
  var text: String
  var selection = NSRange(location: 0, length: 0)
  var isFrontMatterSelection = false
  var delivered: [MarkdownEditorStatistics] = []
  let representedBody: String

  lazy var coordinator = MacMarkdownTextView.Coordinator(
    text: Binding(
      get: { [weak self] in MainActor.assumeIsolated { self?.text ?? "" } },
      set: { [weak self] value in MainActor.assumeIsolated { self?.text = value } }),
    bodyMarkdown: representedBody, bodyUTF16Offset: 0, statisticsClock: clock,
    selectedRange: Binding(
      get: { [weak self] in
        MainActor.assumeIsolated { self?.selection ?? NSRange(location: 0, length: 0) }
      },
      set: { [weak self] value in MainActor.assumeIsolated { self?.selection = value } }),
    isFrontMatterSelection: Binding(
      get: { [weak self] in MainActor.assumeIsolated { self?.isFrontMatterSelection ?? false } },
      set: { [weak self] value in
        MainActor.assumeIsolated { self?.isFrontMatterSelection = value }
      }),
    comfortConfiguration: MarkdownEditorComfortConfiguration(), diagnostics: [],
    onStatisticsChanged: { [weak self] in self?.delivered.append($0) },
    onPasteMessage: { _ in }, onScrollPositionChanged: { _ in }, onDroppedFiles: { _ in })

  init(body: String, representedBody: String? = nil) {
    text = body
    self.representedBody = representedBody ?? body
    textView.string = body
  }

  func echo(_ body: String) {
    coordinator.updateDocumentContext(
      bodyMarkdown: body, bodyUTF16Offset: 0, allowsLiveBodyChanges: true,
      attachments: [], in: textView)
  }

  func finishLatestScan() async {
    await clock.waitForPendingSleepCount(1)
    clock.advance(by: .seconds(2.5))
    await coordinator.waitForPendingStatisticsDelivery()
  }
}
