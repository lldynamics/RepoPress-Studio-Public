import Foundation
import XCTest

@testable import PublishingKnowledgeCore

final class KnowledgeExtendedDocumentExtractionTests: XCTestCase {
  private let extractionService = KnowledgeContentExtractionService(
    htmlExtractor: { data, sourceName in
      try KnowledgeContentExtractionHTMLAdapter.extract(data: data, sourceName: sourceName)
    }
  )

  func testExtractRTFSkipsControlDestinationsAndDecodesUnicode() throws {
    let rtf =
      #"{\rtf1\ansi{\fonttbl\f0 Helvetica;}{\info{\author Ignored}}Hello \u20013? World!\par Second paragraph.}"#
    let result = try extractionService.extract(
      data: Data(rtf.utf8),
      sourceName: "sample-note.rtf",
      fileExtension: "rtf",
      preferredKind: nil,
      options: KnowledgeImportOptions()
    )
    XCTAssertEqual(result.kind, .text)
    XCTAssertEqual(result.title, "sample note")
    XCTAssertEqual(result.sections.count, 2)
    XCTAssertTrue(result.sections[0].text.contains("Hello 中 World!"))
    XCTAssertEqual(result.sections[1].text, "Second paragraph.")
  }

  func testExtractBibTeXAndRISProduceStructuredCitations() throws {
    let bib = """
      @article{knuth1984,
        title = {Literate Programming},
        author = {Donald E. Knuth and Jane Doe},
        year = {1984},
        journal = {The Computer Journal},
        doi = {10.1093/comjnl/27.2.97},
        keywords = {programming, documentation},
        abstract = {Programs should be written for humans to read.}
      }
      """
    let bibResult = try extractionService.extract(
      data: Data(bib.utf8),
      sourceName: "references.bib",
      fileExtension: "bib",
      preferredKind: nil,
      options: KnowledgeImportOptions()
    )
    XCTAssertEqual(bibResult.title, "Literate Programming")
    XCTAssertEqual(bibResult.authors, ["Donald E. Knuth", "Jane Doe"])
    XCTAssertTrue(bibResult.tags.contains("bibtex"))
    XCTAssertTrue(bibResult.tags.contains("1984"))
    XCTAssertTrue(bibResult.sections[0].text.contains("https://doi.org/10.1093/comjnl/27.2.97"))

    let ris = """
      TY  - JOUR
      TI  - Local-First Software
      AU  - Kleppmann, Martin
      PY  - 2019
      JO  - Onward!
      DO  - 10.1145/3359591.3359737
      AB  - You own your data, in spite of the cloud.
      KW  - local-first
      ER  -
      """
    let risResult = try extractionService.extract(
      data: Data(ris.utf8),
      sourceName: "local-first.ris",
      fileExtension: "ris",
      preferredKind: nil,
      options: KnowledgeImportOptions()
    )
    XCTAssertEqual(risResult.title, "Local-First Software")
    XCTAssertEqual(risResult.authors, ["Kleppmann, Martin"])
    XCTAssertTrue(risResult.tags.contains("ris"))
    XCTAssertTrue(risResult.sections[0].text.contains("You own your data"))
  }

  func testExtractDOCXAndEPUBFromStoredZIPArchives() throws {
    let docxData = makeStoredZIP([
      (
        "docProps/core.xml",
        Data(
          #"<?xml version="1.0"?><cp:coreProperties><dc:title>Design Doc</dc:title><dc:creator>Ada</dc:creator></cp:coreProperties>"#
            .utf8)
      ),
      (
        "word/document.xml",
        Data(
          #"<?xml version="1.0"?><w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body><w:p><w:pPr><w:pStyle w:val="Heading1"/></w:pPr><w:r><w:t>Architecture</w:t></w:r></w:p><w:p><w:r><w:t>Offline first &amp; reliable.</w:t></w:r></w:p></w:body></w:document>"#
            .utf8)
      ),
    ])
    let docxResult = try extractionService.extract(
      data: docxData,
      sourceName: "design.docx",
      fileExtension: "docx",
      preferredKind: nil,
      options: KnowledgeImportOptions()
    )
    XCTAssertEqual(docxResult.title, "Design Doc")
    XCTAssertEqual(docxResult.authors, ["Ada"])
    XCTAssertEqual(docxResult.sections.first?.headingPath, "Architecture")
    XCTAssertEqual(docxResult.sections.first?.text, "Offline first & reliable.")

    let epubData = makeStoredZIP([
      (
        "META-INF/container.xml",
        Data(
          #"<?xml version="1.0"?><container><rootfiles><rootfile full-path="OEBPS/content.opf"/></rootfiles></container>"#
            .utf8)
      ),
      (
        "OEBPS/content.opf",
        Data(
          #"<?xml version="1.0"?><package><metadata><dc:title>Static Publishing</dc:title><dc:creator>Author One</dc:creator><dc:language>zh-Hans</dc:language></metadata><manifest><item id="c1" href="ch1.xhtml" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="c1"/></spine></package>"#
            .utf8)
      ),
      (
        "OEBPS/ch1.xhtml",
        Data(
          #"<html><head><title>Chapter 1</title></head><body><h1>Intro</h1><p>Welcome to RepoPress EPUB import.</p></body></html>"#
            .utf8)
      ),
    ])
    let epubResult = try extractionService.extract(
      data: epubData,
      sourceName: "book.epub",
      fileExtension: "epub",
      preferredKind: nil,
      options: KnowledgeImportOptions()
    )
    XCTAssertEqual(epubResult.kind, .book)
    XCTAssertEqual(epubResult.title, "Static Publishing")
    XCTAssertEqual(epubResult.authors, ["Author One"])
    XCTAssertEqual(epubResult.language, "zh-Hans")
    XCTAssertTrue(
      epubResult.sections.contains(where: { $0.text.contains("RepoPress EPUB import") }))
  }

  func testExtractRTFDecodesGBKCodepageAndUC2SkipCounts() throws {
    let gbkRTF =
      #"{\rtf1\ansi\ansicpg936 {\fonttbl\f0 SimSun;}\'d6\'d0\'ce\'c4测试\par \uc2\u20013\'d6\'d0\u25991\'ce\'c4结束}"#
    let result = try extractionService.extract(
      data: Data(gbkRTF.utf8),
      sourceName: "chinese-gbk.rtf",
      fileExtension: "rtf",
      preferredKind: nil,
      options: KnowledgeImportOptions()
    )
    XCTAssertEqual(result.sections.count, 2)
    XCTAssertEqual(result.sections[0].text, "中文测试")
    XCTAssertEqual(result.sections[1].text, "中文结束")
  }

  func testExtractDOCXSupportsBreaksTabsOutlineLvlAndEPUBPreservesBookAsideAndMHTML() throws {
    let docxData = makeStoredZIP([
      (
        "word/document.xml",
        Data(
          #"<?xml version="1.0"?><w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body><w:p><w:pPr><w:outlineLvl w:val="0"/></w:pPr><w:r><w:t>第一章 总览</w:t></w:r></w:p><w:p><w:r><w:t>第一行</w:t><w:br/><w:t>第二行</w:t><w:tab/><w:t>制表列</w:t></w:r></w:p></w:body></w:document>"#
            .utf8)
      )
    ])
    let docxResult = try extractionService.extract(
      data: docxData,
      sourceName: "outline.docx",
      fileExtension: "docx",
      preferredKind: nil,
      options: KnowledgeImportOptions()
    )
    XCTAssertEqual(docxResult.sections.first?.headingPath, "第一章 总览")
    XCTAssertEqual(docxResult.sections.first?.text, "第一行\n第二行\t制表列")

    var epubEntries: [(String, Data)] = [
      (
        "META-INF/container.xml",
        Data(
          #"<?xml version="1.0"?><container><rootfiles><rootfile full-path="OEBPS/content.opf"/></rootfiles></container>"#
            .utf8)
      ),
      (
        "OEBPS/content.opf",
        Data(
          #"<?xml version="1.0"?><package><metadata><dc:title>Book With Aside</dc:title></metadata><manifest><item id="c1" href="ch1.xhtml" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="c1"/></spine></package>"#
            .utf8)
      ),
      (
        "OEBPS/ch1.xhtml",
        Data(
          #"<html><body><h1>Chapter</h1><p>Main body paragraph.</p><aside class="sidebar"><p>Important book callout preserved.</p></aside></body></html>"#
            .utf8)
      ),
    ]
    for idx in 0..<280 {
      epubEntries.append(("OEBPS/assets/dummy-\(idx).txt", Data("x".utf8)))
    }
    let epubResult = try extractionService.extract(
      data: makeStoredZIP(epubEntries),
      sourceName: "large-book.epub",
      fileExtension: "epub",
      preferredKind: nil,
      options: KnowledgeImportOptions()
    )
    let epubCombined = epubResult.sections.map(\.text).joined(separator: "\n")
    XCTAssertTrue(epubCombined.contains("Important book callout preserved."))

    let mhtml = """
      MIME-Version: 1.0
      Content-Type: multipart/related; boundary="BOUNDARY"

      --BOUNDARY
      Content-Type: text/html; charset="utf-8"
      Content-Transfer-Encoding: quoted-printable

      <html><body><article><h1>MHTML =E6=AD=A3=E6=96=87</h1><p>Local archive import works.</p></article></body></html>
      --BOUNDARY--
      """
    let mhtmlResult = try extractionService.extract(
      data: Data(mhtml.utf8),
      sourceName: "saved.mhtml",
      fileExtension: "mhtml",
      preferredKind: nil,
      options: KnowledgeImportOptions()
    )
    XCTAssertEqual(mhtmlResult.kind, .webpage)
    XCTAssertTrue(mhtmlResult.sections.contains { $0.text.contains("Local archive import works.") })
  }

  /// Minimal valid uncompressed (method 0) ZIP builder for deterministic offline tests.
  private func makeStoredZIP(_ entries: [(String, Data)]) -> Data {
    var body = Data()
    var centralDir = Data()

    func appendUInt16(_ value: UInt16, to data: inout Data) {
      var le = value.littleEndian
      withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }
    func appendUInt32(_ value: UInt32, to data: inout Data) {
      var le = value.littleEndian
      withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    for (name, payload) in entries {
      let nameData = Data(name.utf8)
      let localOffset = UInt32(body.count)

      appendUInt32(0x0403_4b50, to: &body)
      appendUInt16(20, to: &body)
      appendUInt16(0, to: &body)
      appendUInt16(0, to: &body)
      appendUInt16(0, to: &body)
      appendUInt16(0, to: &body)
      appendUInt32(0, to: &body)
      appendUInt32(UInt32(payload.count), to: &body)
      appendUInt32(UInt32(payload.count), to: &body)
      appendUInt16(UInt16(nameData.count), to: &body)
      appendUInt16(0, to: &body)
      body.append(nameData)
      body.append(payload)

      appendUInt32(0x0201_4b50, to: &centralDir)
      appendUInt16(20, to: &centralDir)
      appendUInt16(20, to: &centralDir)
      appendUInt16(0, to: &centralDir)
      appendUInt16(0, to: &centralDir)
      appendUInt16(0, to: &centralDir)
      appendUInt16(0, to: &centralDir)
      appendUInt32(0, to: &centralDir)
      appendUInt32(UInt32(payload.count), to: &centralDir)
      appendUInt32(UInt32(payload.count), to: &centralDir)
      appendUInt16(UInt16(nameData.count), to: &centralDir)
      appendUInt16(0, to: &centralDir)
      appendUInt16(0, to: &centralDir)
      appendUInt16(0, to: &centralDir)
      appendUInt16(0, to: &centralDir)
      appendUInt32(0, to: &centralDir)
      appendUInt32(localOffset, to: &centralDir)
      centralDir.append(nameData)
    }

    let centralOffset = UInt32(body.count)
    body.append(centralDir)

    appendUInt32(0x0605_4b50, to: &body)
    appendUInt16(0, to: &body)
    appendUInt16(0, to: &body)
    appendUInt16(UInt16(entries.count), to: &body)
    appendUInt16(UInt16(entries.count), to: &body)
    appendUInt32(UInt32(centralDir.count), to: &body)
    appendUInt32(centralOffset, to: &body)
    appendUInt16(0, to: &body)
    return body
  }
}
