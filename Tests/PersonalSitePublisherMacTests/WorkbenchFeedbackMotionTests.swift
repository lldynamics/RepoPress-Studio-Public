import AppKit
import SwiftUI
import XCTest

@testable import PersonalSitePublisherMac

@MainActor
final class WorkbenchFeedbackMotionTests: XCTestCase {
  func testRepetitionFailureAndLateReceiptExpiry() {
    var feedback = WorkbenchActionFeedback()
    XCTAssertFalse(feedback.succeeded)
    feedback.record(success: true)
    let first = feedback.revision
    feedback.record(success: true)
    let second = feedback.revision
    XCTAssertNotEqual(first, second)
    feedback.expire(first)
    XCTAssertTrue(feedback.succeeded)
    feedback.expire(second)
    XCTAssertFalse(feedback.succeeded)
    feedback.record(success: true)
    feedback.record(success: false)
    XCTAssertFalse(feedback.succeeded)
  }

  func testReducedMotionAndCachedImagesUseImmediateTransactions() {
    for reduced in [true, false] {
      let disclosure = WorkbenchMotion.disclosureTransaction(reduceMotion: reduced)
      XCTAssertEqual(disclosure.disablesAnimations, reduced)
      XCTAssertEqual(disclosure.animation == nil, reduced)
      for cached in [true, false] {
        let image = WorkbenchMotion.imageTransaction(wasCached: cached, reduceMotion: reduced)
        XCTAssertEqual(image.disablesAnimations, cached || reduced)
        XCTAssertEqual(image.animation == nil, cached || reduced)
      }
    }
  }

  func testNativeFeedbackButtonOnlyAcknowledgesSuccessfulActions() async throws {
    var calls = 0
    let view = WorkbenchFeedbackButton {
      calls += 1
      return calls < 3
    } label: { feedback in
      Text(verbatim: feedback.succeeded ? "Done" : "Copy")
    }
    .accessibilityIdentifier("test.feedback")
    let fixture = EditorAccessibilityFixture(view, width: 240, height: 90)
    defer { fixture.tearDown() }
    try await fixture.wait { fixture.element(identifier: "test.feedback") != nil }
    try fixture.press(identifier: "test.feedback")
    try await fixture.wait { fixture.element(label: "Done") != nil }
    try fixture.press(identifier: "test.feedback")
    try fixture.press(identifier: "test.feedback")
    try await fixture.wait { fixture.element(label: "Copy") != nil }
    XCTAssertEqual(calls, 3)
  }

  func testRapidDisclosureChangesAreSynchronousAndKeepTheLastSelection() async throws {
    var received: [Bool] = []
    let fixture = EditorAccessibilityFixture(
      DisclosureFixture { received.append($0) }, width: 280, height: 190)
    defer { fixture.tearDown() }
    try await fixture.wait { fixture.element(identifier: "test.disclosure") != nil }
    for _ in 0..<3 {
      try fixture.press(identifier: "test.disclosure")
    }
    XCTAssertEqual(received, [true, false, true])
    try await fixture.wait { fixture.element(identifier: "test.content") != nil }
    try fixture.press(identifier: "test.disclosure")
    XCTAssertEqual(received.last, false)
    try await fixture.wait { fixture.element(identifier: "test.content") == nil }
  }

  private struct DisclosureFixture: View {
    let changed: (Bool) -> Void
    @State private var expanded = false

    var body: some View {
      let binding = Binding(
        get: { expanded },
        set: {
          expanded = $0
          changed($0)
        })
      DisclosureGroup(isExpanded: binding) {
        Text(verbatim: "Details").accessibilityIdentifier("test.content")
      } label: {
        Text(verbatim: "Article")
      }
      .disclosureGroupStyle(WorkbenchDisclosureGroupStyle(toggleIdentifier: "test.disclosure"))
    }
  }

  func testCompletionUsesNoExtraLayoutSpace() {
    for reduced in [true, false] {
      func icon(_ revision: UInt64) -> some View {
        WorkbenchCompletionIcon(
          symbol: "checkmark.circle.fill", revision: revision, succeeded: true
        ).presentation(reduceMotion: reduced)
      }
      let host = NSHostingView(rootView: icon(0))
      let baseline = host.fittingSize
      XCTAssertGreaterThan(baseline.width, 0)
      for revision: UInt64 in 1...4 {
        host.rootView = icon(revision)
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(host.fittingSize, baseline)
      }
    }
  }

  func testCopyButtonKeepsItsSizeAndFirstBaselineWhenTheReceiptChanges() {
    func row(_ feedback: WorkbenchActionFeedback, size: CGFloat) -> some View {
      VStack(alignment: .leading, spacing: 5) {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          Label("Open Graph", systemImage: "link")
          Spacer()
          Button {
          } label: {
            WorkbenchCopyIcon(feedback: feedback)
          }
          .buttonStyle(.borderless)
        }
        Text(verbatim: "example.org/lake")
      }
      .font(.system(size: size))
      .frame(width: 280)
      .fixedSize()
    }

    for size: CGFloat in [11, 16, 22] {
      var feedback = WorkbenchActionFeedback()
      let host = NSHostingView(rootView: row(feedback, size: size))
      let baseline = host.fittingSize
      XCTAssertGreaterThan(baseline.height, 0)
      for success in [true, true, false, true] {
        feedback.record(success: success)
        host.rootView = row(feedback, size: size)
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(host.fittingSize, baseline)
      }
      feedback.expire(feedback.revision)
      host.rootView = row(feedback, size: size)
      XCTAssertEqual(host.fittingSize, baseline)
    }
  }

  func testSaveTextKeepsItsSlotButAllowsLongerErrors() {
    for (pending, saved) in [("正在保存到项目…", "已保存到项目"), ("Saving to the project…", "Saved")] {
      func label(_ text: String) -> some View {
        WorkbenchFeedbackText(text: text, widthReference: LocalizedStringKey(pending))
          .font(.system(size: 18))
      }
      let host = NSHostingView(rootView: label(pending))
      let baseline = host.fittingSize
      XCTAssertGreaterThan(baseline.width, 0)
      host.rootView = label(saved)
      XCTAssertEqual(host.fittingSize, baseline)
      host.rootView = label(String(repeating: pending, count: 3))
      XCTAssertGreaterThan(host.fittingSize.width, baseline.width)
    }
  }

  func testOnlyCurrentSaveTextIsExposedToAccessibility() async throws {
    let fixture = EditorAccessibilityFixture(
      WorkbenchFeedbackText(text: "已保存到项目", widthReference: "正在保存到项目…"),
      width: 280, height: 90)
    defer { fixture.tearDown() }
    // AppKit exposes static text as AXValue and button titles as AXLabel.
    func spokenText() -> [String] {
      fixture.elements().flatMap { element in
        [element.accessibilityLabel(), element.accessibilityValue() as? String].compactMap { $0 }
      }
    }
    try await fixture.wait { spokenText().contains("已保存到项目") }
    XCTAssertFalse(spokenText().contains { $0.contains("正在保存到项目") })
  }

  func testInlineRevealHasMonotoneOpacityAndABoundedEnd() {
    let end = WorkbenchMotion.fadeDuration
    XCTAssertGreaterThan(end, 0)
    XCTAssertLessThanOrEqual(end, 0.2)
    XCTAssertEqual(WorkbenchMotion.imageOpacity(elapsed: -1), 0)
    let samples = (0...10).map {
      WorkbenchMotion.imageOpacity(elapsed: Double($0) * end / 10)
    }
    XCTAssertEqual(samples, samples.sorted())
    XCTAssertGreaterThan(samples[5], 0)
    XCTAssertLessThan(samples[5], 1)
    XCTAssertEqual(WorkbenchMotion.imageOpacity(elapsed: end), 1)
    XCTAssertEqual(WorkbenchMotion.imageOpacity(elapsed: 30), 1)
  }

  func testFreshDecodesAndCacheHitsAreDistinctInBothImagePipelines() async throws {
    let url = try XCTUnwrap(StudioArtwork.lake.url)
    let thumbnails = WorkbenchThumbnailCache()
    let request = WorkbenchThumbnailRequest(fileURL: url, maxPixelSize: 112, displayScale: 2)
    let first = await thumbnails.image(for: request)
    let second = await thumbnails.image(for: request)
    XCTAssertEqual(first?.wasCached, false)
    XCTAssertEqual(second?.wasCached, true)
    XCTAssertTrue(first?.value === second?.value)
    let editor = MarkdownInlineAttachmentImageCache()
    let initial = await editor.image(at: url)
    let cached = await editor.image(at: url)
    XCTAssertEqual(initial?.wasCached, false)
    XCTAssertEqual(cached?.wasCached, true)
    XCTAssertTrue(initial?.image === cached?.image)
  }
}
