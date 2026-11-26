import AppKit
import PublishingMarkdownCore
import XCTest

@testable import PersonalSitePublisherMac

@MainActor
final class MarkdownLiveBlockRendererTests: XCTestCase {
  func testRendersTableWithUnicodeWithoutNetworkResources() async throws {
    let source = "| 项目 | 数量 |\n| --- | ---: |\n| 苹果 🍎 | 3 |\n"
    let image = await MarkdownLiveBlockRenderer().render(
      block(.table, source), width: 480, fontSize: 16, dark: false)
    try assertRendered(image)
  }

  func testBundledMermaidRendersRealDiagram() async throws {
    let image = await MarkdownLiveBlockRenderer().render(
      block(.mermaid, "graph LR\n A[开始] --> B[完成]"), width: 480, fontSize: 16, dark: false)
    try assertRendered(image)
  }

  func testBundledKaTeXRendersComplexDisplayMath() async throws {
    let image = await MarkdownLiveBlockRenderer().render(
      block(.math, #"\int_0^\infty e^{-x^2}\,dx = \frac{\sqrt{\pi}}{2}"#),
      width: 480, fontSize: 18, dark: true)
    try assertRendered(image)
  }

  func testInvalidMathKeepsSourceInsteadOfProducingCard() async {
    let image = await MarkdownLiveBlockRenderer().render(
      block(.math, #"\frac{"#), width: 480, fontSize: 16, dark: false)
    XCTAssertNil(image)
  }

  func testShortcodeProducesExplicitLocalSummary() async throws {
    let image = await MarkdownLiveBlockRenderer().render(
      block(.shortcode, #"{{< youtube id="private-video" >}}"#),
      width: 480, fontSize: 16, dark: false)
    try assertRendered(image)
  }

  func testOversizedBlockRejectedBeforeCreatingWebContent() async {
    let image = await MarkdownLiveBlockRenderer().render(
      block(.mermaid, String(repeating: "a", count: 16_001)),
      width: 480, fontSize: 16, dark: false)
    XCTAssertNil(image)
  }

  func testWideMathRetainsSourceInsteadOfCropping() async {
    let formula =
      #"\begin{matrix}"# + Array(repeating: "123456789", count: 12).joined(separator: " & ")
      + #"\end{matrix}"#
    let image = await MarkdownLiveBlockRenderer().render(
      block(.math, formula), width: 200, fontSize: 18, dark: false)
    XCTAssertNil(image)
  }

  func testSequentialMixedPreviewsReuseOneWebViewAndLoadedLibraries() async throws {
    let renderer = MarkdownLiveBlockRenderer()
    defer { renderer.reset() }
    let fixtures: [(MarkdownLiveBlock.Kind, String)] = [
      (.table, "| A | B |\n| --- | --- |\n| 😀 | 1 |"),
      (.mermaid, "graph LR\n A[Start] --> B[Finish]"),
      (.math, #"\int_0^\infty e^{-x^2}\,dx = \frac{\sqrt{\pi}}{2}"#),
      (.shortcode, #"{{< youtube id="literal-data" >}}"#),
    ]
    for (kind, source) in fixtures {
      try assertRendered(
        await renderer.render(
          block(kind, source), width: 480, fontSize: 16, dark: false),
        captureName: "mixed-\(kind.rawValue)-light")
    }
    XCTAssertEqual(renderer.webViewCreationCount, 1)
    XCTAssertEqual(renderer.libraryInstallationCount, 2)
    let reads = await MarkdownLiveBlockResources.shared.readCount
    for (kind, source) in fixtures.reversed() {
      try assertRendered(
        await renderer.render(
          block(kind, source), width: 380, fontSize: 18, dark: true),
        captureName: "mixed-\(kind.rawValue)-dark")
    }
    let repeatedReads = await MarkdownLiveBlockResources.shared.readCount
    XCTAssertEqual(reads, repeatedReads)
    XCTAssertEqual(renderer.webViewCreationCount, 1)
    XCTAssertEqual(renderer.libraryInstallationCount, 2)
    renderer.reset()
    XCTAssertFalse(renderer.hasWebView)
  }

  func testLateCancellationCannotCancelReplacementJobAndFailureRecovers() async throws {
    let renderer = MarkdownLiveBlockRenderer()
    defer { renderer.reset() }
    let old = Task { @MainActor in
      await renderer.render(
        block(.mermaid, "graph LR\n A --> B"), width: 480, fontSize: 16, dark: false)
    }
    await Task.yield()
    renderer.cancel()
    old.cancel()
    // The old task's cancellation handler is queued on MainActor and may run
    // after this replacement job has started. It must match its own token.
    let image = await renderer.render(
      block(.table, "| New | Table |\n| --- | --- |\n| x | y |"),
      width: 480, fontSize: 16, dark: false)
    try assertRendered(image)
    let oldImage = await old.value
    XCTAssertNil(oldImage)
    let invalid = await renderer.render(
      block(.math, #"\frac{"#), width: 480, fontSize: 16, dark: false)
    XCTAssertNil(invalid)
    XCTAssertFalse(renderer.hasWebView)
    try assertRendered(
      await renderer.render(
        block(.math, #"\int_0^\infty e^{-x^2}\,dx = \frac{\sqrt{\pi}}{2}"#), width: 480,
        fontSize: 16, dark: false))
    XCTAssertTrue(renderer.hasWebView)
  }

  func testTerminatedIdleWebContentIsRecreatedForNextJob() async throws {
    let renderer = MarkdownLiveBlockRenderer()
    defer { renderer.reset() }
    try assertRendered(
      await renderer.render(
        block(.math, #"\int_0^\infty e^{-x^2}\,dx = \frac{\sqrt{\pi}}{2}"#), width: 480,
        fontSize: 16, dark: false))
    let terminated = try XCTUnwrap(renderer.webView)
    renderer.webViewWebContentProcessDidTerminate(terminated)
    XCTAssertFalse(renderer.hasWebView)
    try assertRendered(
      await renderer.render(
        block(.shortcode, "{{< figure src=cover.png >}}"), width: 380, fontSize: 18, dark: true))
    XCTAssertEqual(renderer.webViewCreationCount, 2)
  }

  func testUserSourceRemainsLiteralAcrossReusedJobs() async throws {
    let renderer = MarkdownLiveBlockRenderer()
    defer { renderer.reset() }
    let source = #"</pre><script>document.body.remove()</script>${throw new Error('user code')}"#
    try assertRendered(
      await renderer.render(
        block(.shortcode, source), width: 480, fontSize: 16, dark: false))
    try assertRendered(
      await renderer.render(
        block(.table, "| Safe | Still |\n| --- | --- |\n| yes | yes |"),
        width: 480, fontSize: 16, dark: false))
    XCTAssertEqual(renderer.webViewCreationCount, 1)
  }

  private func block(_ kind: MarkdownLiveBlock.Kind, _ source: String) -> MarkdownLiveBlock {
    MarkdownLiveBlock(
      range: NSRange(location: 0, length: source.utf16.count), kind: kind, source: source)
  }

  private func assertRendered(
    _ result: NSImage?, captureName: String? = nil,
    file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let image = try XCTUnwrap(result, file: file, line: line)
    XCTAssertGreaterThan(image.size.width, 100, file: file, line: line)
    XCTAssertGreaterThan(image.size.height, 24, file: file, line: line)
    XCTAssertLessThanOrEqual(image.size.height, 900, file: file, line: line)
    let data = try XCTUnwrap(image.tiffRepresentation, file: file, line: line)
    let bitmap = try XCTUnwrap(NSBitmapImageRep(data: data), file: file, line: line)
    if let directory = ProcessInfo.processInfo.environment["REPOPRESS_BLOCK_PREVIEW_CAPTURE_DIR"],
      let png = bitmap.representation(using: .png, properties: [:])
    {
      let root = URL(fileURLWithPath: directory, isDirectory: true)
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      try png.write(to: root.appendingPathComponent("preview-\(captureName ?? String(line)).png"))
    }
    var coloredPixels = 0
    for y in stride(from: 0, to: bitmap.pixelsHigh, by: 4) {
      for x in stride(from: 0, to: bitmap.pixelsWide, by: 4) {
        if let color = bitmap.colorAt(x: x, y: y), color.alphaComponent > 0.1 { coloredPixels += 1 }
      }
    }
    XCTAssertGreaterThan(
      coloredPixels, 10, "Rendered snapshot must contain visible content", file: file, line: line)
  }
}
