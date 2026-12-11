import XCTest

@testable import PublishingMarkdownCore

final class MarkdownThreeWayMergeServiceTests: XCTestCase {
  private let service = MarkdownThreeWayMergeService()

  func testAutomaticallyMergesDifferentYAMLFieldsWithoutRewritingTheBody() throws {
    let base = "---\ntitle: Base\ndescription: Old\n---\n\nBody\n"
    let local = "---\ntitle: Local\ndescription: Old\n---\n\nBody\n"
    let remote = "---\ntitle: Base\ndescription: Remote\n---\n\nBody\n"
    let plan = try ready(base: base, local: local, remote: remote)

    XCTAssertTrue(plan.frontMatterConflicts.isEmpty)
    XCTAssertEqual(
      plan.resolvedDocument(frontMatterChoices: [:], bodyChoices: [:]),
      "---\ntitle: Local\ndescription: Remote\n---\n\nBody\n"
    )
  }

  func testMakesSameFieldConflictExplicitAndSupportsAddDelete() throws {
    let base = "---\ntitle: Base\ndescription: Delete me\n---\nBody"
    let local = "---\ntitle: Local\n---\nBody"
    let remote = "---\ntitle: Remote\ndescription: Delete me\n---\nBody"
    let plan = try ready(base: base, local: local, remote: remote)

    XCTAssertEqual(plan.frontMatterConflicts.map(\.key), ["title"])
    XCTAssertNil(plan.resolvedDocument(frontMatterChoices: [:], bodyChoices: [:]))
    XCTAssertEqual(
      plan.resolvedDocument(frontMatterChoices: ["title": .remote], bodyChoices: [:]),
      "---\ntitle: Remote\n---\nBody"
    )
  }

  func testMakesDeleteVersusModifyFieldConflictExplicit() throws {
    let base = "---\ntitle: Base\ndescription: Old\n---\nBody"
    let local = "---\ntitle: Base\n---\nBody"
    let remote = "---\ntitle: Base\ndescription: Remote\n---\nBody"
    let plan = try ready(base: base, local: local, remote: remote)
    let conflict = try XCTUnwrap(plan.frontMatterConflicts.first)

    XCTAssertEqual(conflict.key, "description")
    XCTAssertNil(conflict.local)
    XCTAssertEqual(
      plan.resolvedDocument(
        frontMatterChoices: [conflict.id: .local],
        bodyChoices: [:]
      ),
      "---\ntitle: Base\n---\nBody"
    )
    XCTAssertEqual(
      plan.resolvedDocument(
        frontMatterChoices: [conflict.id: .remote],
        bodyChoices: [:]
      ),
      remote
    )
  }

  func testAutomaticallyMergesIndependentFieldAdditionsAndTOML() throws {
    let base = "+++\ntitle = \"Base\"\n+++\nText"
    let local = "+++\ntitle = \"Base\"\ndescription = \"Local\"\n+++\nText"
    let remote = "+++\ntitle = \"Base\"\ntags = [\"swift\", \"macos\"]\n+++\nText"
    let plan = try ready(base: base, local: local, remote: remote)

    XCTAssertEqual(
      plan.resolvedDocument(frontMatterChoices: [:], bodyChoices: [:]),
      "+++\ntitle = \"Base\"\ndescription = \"Local\"\ntags = [\"swift\", \"macos\"]\n+++\nText"
    )
  }

  func testRejectsUnsafeOrAmbiguousFrontMatter() {
    assertUnsupported(
      "---\ntitle: Base # comment\n---\nBody", reason: .unsupportedFrontMatterSyntax)
    assertUnsupported(
      "---\nunknown: value\n---\nBody", reason: .unsupportedFrontMatterKey("unknown"))
    assertUnsupported(
      "---\ntitle: One\ntitle: Two\n---\nBody", reason: .duplicateFrontMatterKey("title"))
    assertUnsupported(
      "---\ntitle: Base\n---\nBody", local: "+++\ntitle = \"Base\"\n+++\nBody",
      reason: .frontMatterPresenceOrDelimiterDiffers)
  }

  func testAutomaticallyMergesNonOverlappingBodyEdits() throws {
    let plan = try ready(
      base: "one\ntwo\nthree\n",
      local: "local one\ntwo\nthree\n",
      remote: "one\ntwo\nremote three\n"
    )

    XCTAssertTrue(plan.bodyConflicts.isEmpty)
    XCTAssertEqual(
      plan.resolvedDocument(frontMatterChoices: [:], bodyChoices: [:]),
      "local one\ntwo\nremote three\n")
  }

  func testAutomaticallyMergesIdenticalOverlappingBodyEdit() throws {
    let plan = try ready(base: "one\ntwo\n", local: "one\nshared\n", remote: "one\nshared\n")

    XCTAssertTrue(plan.bodyConflicts.isEmpty)
    XCTAssertEqual(
      plan.resolvedDocument(frontMatterChoices: [:], bodyChoices: [:]), "one\nshared\n")
  }

  func testBodyConflictRequiresChoiceAndCanKeepBothInAnExplicitOrder() throws {
    let plan = try ready(base: "one\ntwo\n", local: "one\nlocal\n", remote: "one\nremote\n")
    let conflict = try XCTUnwrap(plan.bodyConflicts.first)

    XCTAssertNil(plan.resolvedDocument(frontMatterChoices: [:], bodyChoices: [:]))
    XCTAssertEqual(
      plan.resolvedDocument(frontMatterChoices: [:], bodyChoices: [conflict.id: .local]),
      "one\nlocal\n")
    XCTAssertEqual(
      plan.resolvedDocument(frontMatterChoices: [:], bodyChoices: [conflict.id: .remote]),
      "one\nremote\n")
    XCTAssertEqual(
      plan.resolvedDocument(frontMatterChoices: [:], bodyChoices: [conflict.id: .both]),
      "one\nlocal\nremote\n")
  }

  func testPreservesSetextUnicodeAndTrailingNewline() throws {
    let source = "标题\n=====\n\n你好，世界\n"
    let plan = try ready(base: source, local: source, remote: source)

    XCTAssertEqual(plan.autoMergedFrontMatterFieldCount, 0)
    XCTAssertEqual(plan.resolvedDocument(frontMatterChoices: [:], bodyChoices: [:]), source)
  }

  func testPreservesAnUnchangedFrontMatterDocumentByteForByte() throws {
    let source = "---\ntitle: Base\ntags: [swift, macos]\n---\n\nBody\n"
    let plan = try ready(base: source, local: source, remote: source)

    XCTAssertEqual(plan.resolvedDocument(frontMatterChoices: [:], bodyChoices: [:]), source)
  }

  func testMakesSameAnchorAndEOFInsertionsExplicit() throws {
    let insertion = try ready(base: "base\n", local: "local\nbase\n", remote: "remote\nbase\n")
    let insertionConflict = try XCTUnwrap(insertion.bodyConflicts.first)
    XCTAssertEqual(
      insertion.resolvedDocument(
        frontMatterChoices: [:], bodyChoices: [insertionConflict.id: .both]),
      "local\nremote\nbase\n"
    )

    let eof = try ready(base: "base\n", local: "base\nlocal\n", remote: "base\nremote\n")
    let eofConflict = try XCTUnwrap(eof.bodyConflicts.first)
    XCTAssertEqual(
      eof.resolvedDocument(frontMatterChoices: [:], bodyChoices: [eofConflict.id: .both]),
      "base\nlocal\nremote\n"
    )
  }

  func testBothPreservesExistingHunkBoundariesWithoutInventingNewlines() throws {
    let leadingRemoteNewline = try ready(base: "", local: "local", remote: "\nremote")
    let leadingConflict = try XCTUnwrap(leadingRemoteNewline.bodyConflicts.first)
    XCTAssertEqual(
      leadingRemoteNewline.resolvedDocument(
        frontMatterChoices: [:],
        bodyChoices: [leadingConflict.id: .both]
      ),
      "local\nremote"
    )

    let localTrailingNewline = try ready(base: "", local: "local\n", remote: "remote")
    let trailingConflict = try XCTUnwrap(localTrailingNewline.bodyConflicts.first)
    XCTAssertEqual(
      localTrailingNewline.resolvedDocument(
        frontMatterChoices: [:],
        bodyChoices: [trailingConflict.id: .both]
      ),
      "local\nremote"
    )

    let crlf = try ready(base: "", local: "local\r\n", remote: "remote")
    let crlfConflict = try XCTUnwrap(crlf.bodyConflicts.first)
    XCTAssertEqual(
      crlf.resolvedDocument(
        frontMatterChoices: [:],
        bodyChoices: [crlfConflict.id: .both]
      ),
      "local\r\nremote"
    )
  }

  func testPreservesConsistentCRLFAndRejectsInconsistentLineEndings() throws {
    let source = "one\r\ntwo\r\n"
    let plan = try ready(base: source, local: source, remote: source)
    XCTAssertEqual(plan.resolvedDocument(frontMatterChoices: [:], bodyChoices: [:]), source)

    assertUnsupported("one\ntwo\n", local: "one\r\ntwo\r\n", reason: .inconsistentLineEndings)
  }

  func testRejectsSizeAndLineComplexityBoundaries() {
    assertUnsupported(
      String(repeating: "a", count: MarkdownThreeWayMergeService.maximumTextByteCount + 1),
      reason: .documentTooLarge
    )
    let tooManyLines = Array(
      repeating: "x", count: MarkdownThreeWayMergeService.maximumLineCount + 1
    ).joined(separator: "\n")
    assertUnsupported(tooManyLines, reason: .tooManyLines)
  }

  func testCombineMergeLinesConcatenatesHunksWithoutSpuriousBlankLines() throws {
    let midDoc = try ready(
      base: "head\nbase1\nbase2\ntail\n",
      local: "head\nlocal1\nlocal2\ntail\n",
      remote: "head\nremote1\nremote2\ntail\n"
    )
    let midConflict = try XCTUnwrap(midDoc.bodyConflicts.first)
    XCTAssertEqual(
      midDoc.resolvedDocument(frontMatterChoices: [:], bodyChoices: [midConflict.id: .both]),
      "head\nlocal1\nlocal2\nremote1\nremote2\ntail\n"
    )

    let mixedEOF = try ready(
      base: "head\nold",
      local: "head\nlocal",
      remote: "head\nremote\n"
    )
    let eofConflict = try XCTUnwrap(mixedEOF.bodyConflicts.first)
    XCTAssertEqual(
      mixedEOF.resolvedDocument(frontMatterChoices: [:], bodyChoices: [eofConflict.id: .both]),
      "head\nlocal\nremote\n"
    )

    let deleteVersusEdit = try ready(
      base: "head\nold\ntail\n",
      local: "head\ntail\n",
      remote: "head\nremote\ntail\n"
    )
    let deleteConflict = try XCTUnwrap(deleteVersusEdit.bodyConflicts.first)
    XCTAssertEqual(
      deleteVersusEdit.resolvedDocument(
        frontMatterChoices: [:],
        bodyChoices: [deleteConflict.id: .both]
      ),
      "head\nremote\ntail\n"
    )

    let explicitBlank = try ready(
      base: "head\nold\ntail\n",
      local: "head\nlocal\n\ntail\n",
      remote: "head\nremote\ntail\n"
    )
    let blankConflict = try XCTUnwrap(explicitBlank.bodyConflicts.first)
    XCTAssertEqual(
      explicitBlank.resolvedDocument(
        frontMatterChoices: [:],
        bodyChoices: [blankConflict.id: .both]
      ),
      "head\nlocal\n\nremote\ntail\n"
    )
  }

  func testMergesLargeDocumentWithLocalizedTwoLineEdits() throws {
    let baseLines = (0..<798).map { "line-\($0)" }
    var localLines = baseLines
    localLines[120] = "local-edit-120"
    var remoteLines = baseLines
    remoteLines[640] = "remote-edit-640"

    let plan = try ready(
      base: baseLines.joined(separator: "\n") + "\n",
      local: localLines.joined(separator: "\n") + "\n",
      remote: remoteLines.joined(separator: "\n") + "\n"
    )

    XCTAssertTrue(plan.bodyConflicts.isEmpty)
    XCTAssertEqual(plan.autoMergedBodyHunkCount, 2)
    var expectedLines = baseLines
    expectedLines[120] = "local-edit-120"
    expectedLines[640] = "remote-edit-640"
    XCTAssertEqual(
      plan.resolvedDocument(frontMatterChoices: [:], bodyChoices: [:]),
      expectedLines.joined(separator: "\n") + "\n"
    )
  }

  func testPureInsertDeleteDuplicateLinesAndOverlappingMultiHunkConflicts() throws {
    let insertPlan = try ready(
      base: "dup\ndup\nend\n",
      local: "dup\ninserted\ndup\nend\n",
      remote: "dup\ndup\nend\n"
    )
    XCTAssertEqual(
      insertPlan.resolvedDocument(frontMatterChoices: [:], bodyChoices: [:]),
      "dup\ninserted\ndup\nend\n"
    )

    let deletePlan = try ready(
      base: "alpha\nbeta\ngamma\n",
      local: "alpha\ngamma\n",
      remote: "alpha\nbeta\ngamma\n"
    )
    XCTAssertEqual(
      deletePlan.resolvedDocument(frontMatterChoices: [:], bodyChoices: [:]),
      "alpha\ngamma\n"
    )

    let overlapPlan = try ready(
      base: "a\nb\nc\nd\ne\nf\n",
      local: "a\nb-local\nc\nd\ne-local\nf\n",
      remote: "a\nb-remote\nc\nd\ne-remote\nf\n"
    )
    XCTAssertEqual(overlapPlan.bodyConflicts.count, 2)
    XCTAssertEqual(
      overlapPlan.resolvedDocument(
        frontMatterChoices: [:],
        bodyChoices: [
          overlapPlan.bodyConflicts[0].id: .local,
          overlapPlan.bodyConflicts[1].id: .remote,
        ]
      ),
      "a\nb-local\nc\nd\ne-remote\nf\n"
    )
  }

  private func ready(base: String, local: String, remote: String) throws
    -> MarkdownThreeWayMergePlan
  {
    switch service.analyze(base: base, local: local, remote: remote) {
    case .ready(let plan): return plan
    case .unsupported(let reason): throw TestFailure.unexpectedUnsupported(reason)
    }
  }

  private func assertUnsupported(
    _ base: String,
    local: String? = nil,
    remote: String? = nil,
    reason: MarkdownThreeWayMergeUnsupportedReason
  ) {
    switch service.analyze(base: base, local: local ?? base, remote: remote ?? base) {
    case .ready:
      XCTFail("Expected unsupported result")
    case .unsupported(let actual):
      XCTAssertEqual(actual, reason)
    }
  }
}

private enum TestFailure: Error {
  case unexpectedUnsupported(MarkdownThreeWayMergeUnsupportedReason)
}
