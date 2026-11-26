import Foundation
import XCTest

@testable import PublishingMarkdownCore

final class MarkdownImageSourceTests: XCTestCase {
  func testParsesAndRendersMarkdownWithAnglePathAndTitle() {
    let image = MarkdownImageSource.parse("![封面 🙂](<assets/cover image.png> \"说明\")")
    XCTAssertEqual(image?.reference, "assets/cover image.png")
    XCTAssertEqual(image?.altText, "封面 🙂")
    XCTAssertEqual(image?.title, "说明")
    XCTAssertEqual(image?.rendered(), "![封面 🙂](<assets/cover image.png> \"说明\")")
  }

  func testHTMLLayoutEscapesAndRoundTripsEntities() {
    let image = MarkdownImageSource(
      reference: "a&b.png", altText: "<封面> \"x\"", title: "t & u", widthPercent: 75,
      alignment: .center)
    let rendered = image.rendered()
    XCTAssertEqual(
      rendered,
      "<p align=\"center\"><img src=\"a&amp;b.png\" alt=\"&lt;封面&gt; &quot;x&quot;\" title=\"t &amp; u\" width=\"75%\"></p>"
    )
    XCTAssertEqual(MarkdownImageSource.parse(rendered), image)
  }

  func testOccurrencesIgnoreCodeAndFindDuplicatesWithUTF16Ranges() {
    let source = "![一](one.png)\n`![inline](no.png)`\n```\n![fenced](no.png)\n```\n![二](two.png)"
    let occurrences = MarkdownImageSource.occurrences(in: source)
    XCTAssertEqual(occurrences.count, 2)
    XCTAssertEqual((source as NSString).substring(with: occurrences[0].range), "![一](one.png)")
    XCTAssertEqual((source as NSString).substring(with: occurrences[1].range), "![二](two.png)")
    XCTAssertEqual(occurrences.map(\.image.reference), ["one.png", "two.png"])
  }

  func testUnsupportedHTMLAttributesAndWidthsAreRejected() {
    XCTAssertNil(
      MarkdownImageSource.parse(
        "<p align=\"center\"><img src=\"x\" alt=\"y\" class=\"bad\" width=\"50%\"></p>"))
    XCTAssertNil(
      MarkdownImageSource.parse("<p align=\"center\"><img src=\"x\" alt=\"y\" width=\"10%\"></p>"))
    XCTAssertNil(
      MarkdownImageSource.parse(
        "<p align=\"center\"><img src=\"javascript:alert(1)\" alt=\"y\" width=\"50%\"></p>"))
  }

  func testResettingWidthFallsBackToMarkdownAndPreservesFields() {
    let image = MarkdownImageSource(
      reference: "x.png", altText: "alt", title: "title", widthPercent: 50, alignment: .right)
    let reset = MarkdownImageSource(
      reference: image.reference, altText: image.altText, title: image.title, widthPercent: nil,
      alignment: image.alignment)
    XCTAssertEqual(
      reset.rendered(),
      "<p align=\"right\"><img src=\"x.png\" alt=\"alt\" title=\"title\" width=\"100%\"></p>")
    let cleared = MarkdownImageSource(
      reference: image.reference, altText: image.altText, title: image.title)
    XCTAssertEqual(cleared.rendered(), "![alt](x.png \"title\")")
  }

  func testRejectsPartialEditorHTML() {
    XCTAssertNil(
      MarkdownImageSource.parse(
        "<p align=\"center\"><img src=\"x.png\" alt=\"x\" width=\"50%\"</p>"))
    XCTAssertNil(MarkdownImageSource.parse("<p align=\"center\"><img src=\"x.png\" alt=\"x\"></p>"))
  }
}
