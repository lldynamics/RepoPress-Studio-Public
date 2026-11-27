import Foundation
import XCTest

@testable import PublishingMarkdownCore

final class JinfangGalleryDocumentTests: XCTestCase {
  func testReorderPreservesProseMetadataSyntaxAndCRLF() throws {
    let first = "  ![original alt](</gallery/a one.jpg> \"first caption\") \t"
    let second = "{{ image(src='b.jpg', alt='fallback', meta='lens', width='80') }}"
    let prefix = "\u{FEFF}+++\r\ntitle = 'Synthetic'\r\n+++\r\nIntro\t \r\n"
    let middle = "\r\n\r\nBetween **prose** and [link](/notes/).\r\n"
    let source = prefix + first + middle + second + "\r\nTail\r\n"
    let document = JinfangGalleryDocument(source: source)
    XCTAssertEqual(document.images.count, 2)
    XCTAssertEqual(document.images[0].source, "/gallery/a one.jpg")
    XCTAssertEqual(document.images[1].caption, "fallback")
    var images = Array(document.images.reversed())
    images[0].caption = "new caption"
    let result = try document.replacing(images: images, currentSource: source)
    let editedSecond =
      "{{ image(src='b.jpg', alt='fallback', meta='lens', width='80', caption=\"new caption\") }}"
    XCTAssertEqual(
      Data(result.utf8), Data((prefix + editedSecond + middle + first + "\r\nTail\r\n").utf8))
  }

  func testMarkdownCaptionUsesTitleNotAlt() throws {
    let source = "![accessible alt](a.jpg)\n"
    let document = JinfangGalleryDocument(source: source)
    XCTAssertEqual(document.images.first?.caption, "")
    var images = document.images
    images[0].caption = "visible caption"
    XCTAssertEqual(
      try document.replacing(images: images, currentSource: source),
      "![accessible alt](a.jpg \"visible caption\")\n")
  }

  func testDuplicateReferencesHaveIndependentIdentitiesAndCaptions() throws {
    let source = "![one alt](same.jpg \"one\")\nMiddle\n![two alt](same.jpg \"two\")\n"
    let document = JinfangGalleryDocument(source: source)
    XCTAssertEqual(Set(document.images.map(\.id)).count, 2)
    var images = Array(document.images.reversed())
    images[0].caption = "changed"
    XCTAssertEqual(
      try document.replacing(images: images, currentSource: source),
      "![two alt](same.jpg \"changed\")\nMiddle\n![one alt](same.jpg \"one\")\n")
  }

  func testShortcodeCaptionEditsPreserveQuoteStyleAndAttributes() throws {
    let source =
      "{{  image( src = 'a.webp', caption = 'before', alt=\"keep\", meta='lens', width='90')  }}\n"
    let document = JinfangGalleryDocument(source: source)
    var images = document.images
    images[0].caption = "after"
    XCTAssertEqual(
      try document.replacing(images: images, currentSource: source),
      source.replacingOccurrences(of: "'before'", with: "'after'"))
  }

  func testNoOpPreservesFallbackAndUnusualCaptionsExactly() throws {
    let source =
      "![alt](a.jpg)\n{{ image(src='a.jpg', alt='fallback', caption='') }}\n{{ image(src='b.jpg', alt='has a \"quote\"') }}\n"
    let document = JinfangGalleryDocument(source: source)
    XCTAssertEqual(document.images.map(\.caption), ["", "fallback", "has a \"quote\""])
    XCTAssertEqual(
      Data(try document.replacing(images: document.images, currentSource: source).utf8),
      Data(source.utf8))
  }

  func testInlineCodeCommentsHTMLAndMathRemainUntouched() throws {
    let source =
      "Intro ![inline](x.jpg) text\n> ![quote](x.jpg)\n- ![list](x.jpg)\n```md\n![code](x.jpg)\n```\n~~~\n{{ image(src='fenced.jpg') }}\n~~~\n<!--\n![comment](x.jpg)\n-->\n<div>\n![html](x.jpg)\n</div>\n\n$$\n![math](x.jpg)\n$$\n![supported](yes.jpg)\n<img src='raw.jpg' style='width:60%'>\n"
    let document = JinfangGalleryDocument(source: source)
    XCTAssertEqual(document.images.map(\.source), ["yes.jpg"])
    XCTAssertEqual(try document.replacing(images: document.images, currentSource: source), source)
  }

  func testBulkAddRetainsProseAndLineEndings() throws {
    let source = "Intro\r\n![a](a.jpg)\r\nBetween\r\n![b](b.jpg)\r\nTail\r\n"
    let document = JinfangGalleryDocument(source: source)
    let new = try JinfangGalleryDocument.importedImage(source: "/gallery/new%20photo.jpg")
    XCTAssertEqual(
      try document.replacing(images: [new] + document.images, currentSource: source),
      "Intro\r\n![](/gallery/new%20photo.jpg)\r\nBetween\r\n![a](a.jpg)\r\n![b](b.jpg)\r\nTail\r\n")
    let empty = JinfangGalleryDocument(source: "Existing prose")
    XCTAssertEqual(
      try empty.replacing(images: [new], currentSource: "Existing prose"),
      "Existing prose\n![](/gallery/new%20photo.jpg)\n")
  }

  func testInvalidOrderCannotRemoveOrDuplicateOriginals() throws {
    let document = JinfangGalleryDocument(source: "![a](a.jpg)\n![b](b.jpg)\n")
    XCTAssertThrowsError(
      try document.replacing(images: [document.images[0]], currentSource: document.source))
    XCTAssertThrowsError(
      try document.replacing(
        images: [document.images[0], document.images[0]], currentSource: document.source))
  }

  func testUnsupportedCaptionFailsWithoutMutatingSource() throws {
    let source = "![alt](a.jpg)\n{{ image(src='b.jpg', alt='fallback') }}\n"
    let document = JinfangGalleryDocument(source: source)
    for value in ["quote \" here", "line\nbreak", "null\0byte"] {
      var images = document.images
      images[0].caption = value
      XCTAssertThrowsError(try document.replacing(images: images, currentSource: source))
    }
    for value in ["", "right ) parenthesis"] {
      var images = document.images
      images[1].caption = value
      XCTAssertThrowsError(try document.replacing(images: images, currentSource: source))
    }
  }

  func testConcurrentAndCanonicalUnicodeSourceChangesAreRejected() throws {
    let source = "Prose \u{00E9}\n![a](a.jpg)\n"
    let document = JinfangGalleryDocument(source: source)
    for other in [source + "new", source.replacingOccurrences(of: "\u{00E9}", with: "e\u{0301}")] {
      XCTAssertThrowsError(try document.replacing(images: document.images, currentSource: other)) {
        error in
        XCTAssertEqual(error as? JinfangGalleryDocument.EditError, .sourceChanged)
      }
    }
  }

  func testImportedSourceSyntaxInjectionIsRejected() {
    for source in ["a.jpg)\n![bad](bad.jpg", "a b.jpg", "<a.jpg>", ""] {
      XCTAssertThrowsError(try JinfangGalleryDocument.importedImage(source: source))
    }
  }

  func testHasMinimumImagesAndCRLFLineEndingPreservation() throws {
    XCTAssertFalse(JinfangGalleryDocument.hasMinimumImages(in: "![only-one](a.jpg)"))
    XCTAssertTrue(
      JinfangGalleryDocument.hasMinimumImages(in: "![a](a.jpg)\r\n![b](b.jpg)\r\n"))
    let source = "Intro\r\n![a](a.jpg)\r\n![b](b.jpg)\r\n"
    let document = JinfangGalleryDocument(source: source)
    XCTAssertEqual(document.images.count, 2)
    XCTAssertEqual(
      try document.replacing(images: document.images.reversed(), currentSource: source),
      "Intro\r\n![b](b.jpg)\r\n![a](a.jpg)\r\n")
  }
}
