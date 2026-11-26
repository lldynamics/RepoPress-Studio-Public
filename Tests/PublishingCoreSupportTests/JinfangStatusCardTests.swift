import PublishingCoreSupport
import XCTest

final class JinfangStatusCardTests: XCTestCase {
  func testReadsEngineFixtureAndReturnsOriginalWhenUnchanged() throws {
    let source = """
      +++
      title = "近况 / Now"
      date = 2026-11-21
      [extra]
      status_rows = [{ label = "常驻往来", value = "杭州 ⇄ 南宁" }]
      +++

      Synthetic body with +++ and status_rows = [].
      """
    let rows = [JinfangStatusRow(label: "常驻往来", value: "杭州 ⇄ 南宁")]
    XCTAssertEqual(try JinfangStatusCard.rows(in: source), rows)
    XCTAssertEqual(try JinfangStatusCard.replacingRows(in: source, with: rows), source)
  }

  func testEditsStringsInPlacePreservingCommentsCRLFAndBody() throws {
    let source = [
      "\u{FEFF}+++", "title = \"合成\" # title", "[extra] # extra", "feed = false",
      "status_rows = [ # card", "  { value = '杭州', label = \"驻地\" }, # first",
      "  # between rows", "  { label = '计划', value = \"下一步\" },", "] # retained",
      "[other]", "status_rows = [1, 2]", "+++", "", "Body\t字\r\n\r\n",
    ].joined(separator: "\r\n")
    let updated = [
      JinfangStatusRow(label: "驻地：\"现在\"", value: "南宁\\杭州\n继续"),
      JinfangStatusRow(label: "计划", value: "下一步"),
    ]
    let result = try JinfangStatusCard.replacingRows(in: source, with: updated)
    let expected = source.replacingOccurrences(
      of: "value = '杭州'", with: "value = \"南宁\\\\杭州\\n继续\""
    )
    .replacingOccurrences(of: "label = \"驻地\"", with: "label = \"驻地：\\\"现在\\\"\"")
    XCTAssertEqual(result, expected)
    XCTAssertEqual(try JinfangStatusCard.rows(in: result), updated)
  }

  func testAddsDeletesAndReordersRowsWithoutChangingOtherSource() throws {
    let prefix = "+++\n# root\ntitle = 'Synthetic'\n[extra]\nfeed = false\nstatus_rows = "
    let suffix = " # trailing\n# extra comment\n[other]\ncount = 3\n+++\n\nRaw body\n\n"
    let source = prefix + "[{ label = '一', value = '甲' }, { label = '二', value = '乙' }]" + suffix
    let rows = [
      JinfangStatusRow(label: "二", value: "乙"), JinfangStatusRow(label: "三", value: "丙"),
      JinfangStatusRow(label: "一", value: "甲"),
    ]
    let added = try JinfangStatusCard.replacingRows(in: source, with: rows)
    XCTAssertTrue(added.hasPrefix(prefix))
    XCTAssertTrue(added.hasSuffix(suffix))
    XCTAssertEqual(try JinfangStatusCard.rows(in: added), rows)
    let reordered = try JinfangStatusCard.replacingRows(in: added, with: rows.reversed())
    XCTAssertEqual(try JinfangStatusCard.rows(in: reordered), rows.reversed())
    let deleted = try JinfangStatusCard.replacingRows(in: reordered, with: [])
    XCTAssertEqual(deleted, prefix + "[]" + suffix)
  }

  func testKeepsInternalCommentsWhenRowCountChanges() throws {
    let source =
      "+++\n[extra]\nstatus_rows = [ # array comment\n  { label = 'A', value = 'B' }, # row comment\n]\n+++\nBody"
    let result = try JinfangStatusCard.replacingRows(in: source, with: [])
    XCTAssertTrue(result.contains("# array comment\n"))
    XCTAssertTrue(result.contains("# row comment\n"))
    XCTAssertTrue(result.hasSuffix("\n+++\nBody"))
    XCTAssertEqual(try JinfangStatusCard.rows(in: result), [])
  }

  func testAddsAbsentKeyInsideExtraBeforeNestedTables() throws {
    let source =
      "+++\r\ntitle = 'Synthetic'\r\n[extra] # retained\r\nfeed = false\r\n[extra.other]\r\nvalue = 1\r\n+++\r\n\r\nBody\r\n"
    let rows = [JinfangStatusRow(label: "驻地", value: "杭州")]
    let result = try JinfangStatusCard.replacingRows(in: source, with: rows)
    XCTAssertTrue(result.contains("[extra] # retained\r\nstatus_rows = [\r\n"))
    XCTAssertTrue(
      result.hasSuffix("feed = false\r\n[extra.other]\r\nvalue = 1\r\n+++\r\n\r\nBody\r\n"))
    XCTAssertEqual(try JinfangStatusCard.rows(in: result), rows)
  }

  func testAddsAbsentTableWithoutChangingBodyOrOtherTables() throws {
    let source =
      "\u{FEFF}+++\ntitle = 'Synthetic'\n[other]\nvalue = '''\n[extra]\nstatus_rows = []\n+++\n'''\n+++\n\nBody\n"
    XCTAssertEqual(try JinfangStatusCard.rows(in: source), [])
    XCTAssertEqual(try JinfangStatusCard.replacingRows(in: source, with: []), source)
    let rows = [JinfangStatusRow(label: "A", value: "B")]
    let result = try JinfangStatusCard.replacingRows(in: source, with: rows)
    XCTAssertTrue(result.hasPrefix(String(source.dropLast("+++\n\nBody\n".count))))
    XCTAssertTrue(result.hasSuffix("]\n+++\n\nBody\n"))
    XCTAssertEqual(try JinfangStatusCard.rows(in: result), rows)
  }

  func testDecodesTOMLEscapesAndLiteralStrings() throws {
    let source =
      #"+++"# + "\n[extra]\n"
      + #"status_rows = [{ label = "\u9A7B\u5730\U0001F600", value = 'C:\folder\file' }]"#
      + "\n+++\n"
    XCTAssertEqual(
      try JinfangStatusCard.rows(in: source), [.init(label: "驻地😀", value: #"C:\folder\file"#)])
  }

  func testUnsupportedOrAmbiguousSyntaxThrowsInsteadOfLosingData() {
    let unsupported = [
      "extra = { status_rows = [] }",
      "extra.status_rows = []",
      "[extra]\nstatus_rows = [{ label = 'A', value = 'B', url = 'C' }]",
      "[extra]\nstatus_rows = [{ label = 'A', value = 4 }]",
      "[extra]\nstatus_rows = [{ label = 'A', label = 'B', value = 'C' }]",
      "[extra]\nstatus_rows = []\nstatus_rows = []",
      "[extra]\nstatus_rows = []\n[extra]\nfeed = false",
      "[[extra.status_rows]]\nlabel = 'A'\nvalue = 'B'",
      "[extra]\nstatus_rows = [{ label = '''A''', value = 'B' }]",
      "[extra]\nstatus_rows = [{ label = 'A', value = 'B' }",
    ]
    for metadata in unsupported {
      let source = "+++\n" + metadata + "\n+++\nBody"
      XCTAssertThrowsError(try JinfangStatusCard.rows(in: source), metadata)
      XCTAssertThrowsError(
        try JinfangStatusCard.replacingRows(in: source, with: [.init(label: "new", value: "row")]),
        metadata)
    }
    for source in ["Body", "---\ntitle: Synthetic\n---\nBody", "+++\n[extra]\nstatus_rows = []"] {
      XCTAssertThrowsError(try JinfangStatusCard.rows(in: source))
    }
  }
}
