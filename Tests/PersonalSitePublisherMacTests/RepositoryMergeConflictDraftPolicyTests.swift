import AppKit
import PublishingGitCore
import XCTest

@testable import PersonalSitePublisherMac

final class RepositoryMergeConflictDraftPolicyTests: XCTestCase {
  func testSideChoicesPrepareExactTextWithoutResolving() {
    let conflict = makeConflict(final: "working")

    XCTAssertEqual(
      RepositoryMergeConflictDraftPolicy.preparedText(for: .ours, conflict: conflict),
      "local\n"
    )
    XCTAssertEqual(
      RepositoryMergeConflictDraftPolicy.preparedText(for: .theirs, conflict: conflict),
      "remote\n"
    )
  }

  func testManualMergeNeverConcatenatesDiff3ConflictSides() {
    let conflict = makeConflict(
      final: """
        before
        <<<<<<< HEAD
        local
        ||||||| base
        old
        =======
        remote
        >>>>>>> origin/main
        after
        """
    )

    let prepared = RepositoryMergeConflictDraftPolicy.preparedText(
      for: .manualMerge,
      conflict: conflict
    )

    XCTAssertNil(prepared)
    XCTAssertTrue(
      RepositoryMergeConflictPolicy.containsConflictMarkers(
        RepositoryMergeConflictDraftPolicy.initialText(for: conflict)
      )
    )
  }

  func testManualMergeAcceptsOnlyAnAlreadyMarkerFreeWorkingTreeVersion() {
    let conflict = makeConflict(final: "carefully merged\n")

    XCTAssertEqual(
      RepositoryMergeConflictDraftPolicy.preparedText(for: .manualMerge, conflict: conflict),
      "carefully merged\n"
    )
  }

  func testMalformedMarkersRemainVisibleForManualResolution() {
    let conflict = makeConflict(final: "<<<<<<< HEAD\nunterminated")

    XCTAssertEqual(
      RepositoryMergeConflictDraftPolicy.initialText(for: conflict),
      "<<<<<<< HEAD\nunterminated"
    )
  }

  func testMarkdownSetextHeadingDividerIsNotTreatedAsAConflictMarker() {
    XCTAssertFalse(
      RepositoryMergeConflictPolicy.containsConflictMarkers(
        "A valid Markdown heading\n=======\n"
      )
    )
  }

  func testMissingSideIsUnavailableInsteadOfBecomingEmptyFile() {
    let conflict = RepositoryMergeConflict(
      repositoryPath: "content/post.md",
      base: .text("base\n"),
      ours: .missing(),
      theirs: .text("remote\n"),
      final: .text("remote\n")
    )

    XCTAssertNil(
      RepositoryMergeConflictDraftPolicy.preparedText(for: .ours, conflict: conflict)
    )
    XCTAssertEqual(
      RepositoryMergeConflictDraftPolicy.preparedText(for: .theirs, conflict: conflict),
      "remote\n"
    )
  }

  func testReconciledSheetConflictClearsWhenConflictDisappearsAndUpdatesWhenPresent() {
    let conflict = makeConflict(final: "first\n")
    let updatedConflict = makeConflict(final: "second\n")
    let updatedSession = RepositoryMergeConflictSession(
      rootPath: "/tmp/repo",
      conflicts: [updatedConflict]
    )
    let emptySession = RepositoryMergeConflictSession(rootPath: "/tmp/repo", conflicts: [])
    var next = updatedConflict
    next.repositoryPath = "content/remaining.md"
    let refreshed = RepositoryMergeConflictSession(rootPath: "/tmp/repo", conflicts: [next])
    XCTAssertEqual(
      RepositoryMergeConflictDraftPolicy.reconciledSheetConflict(
        conflict, in: refreshed, advanceIfResolved: true), next)
    XCTAssertNil(
      RepositoryMergeConflictDraftPolicy.reconciledSheetConflict(conflict, in: refreshed))
    XCTAssertNil(
      RepositoryMergeConflictDraftPolicy.reconciledSheetConflict(
        nil, in: refreshed, advanceIfResolved: true))

    XCTAssertEqual(
      RepositoryMergeConflictDraftPolicy.reconciledSheetConflict(conflict, in: updatedSession),
      updatedConflict
    )
    XCTAssertNil(
      RepositoryMergeConflictDraftPolicy.reconciledSheetConflict(conflict, in: emptySession)
    )
    XCTAssertNil(
      RepositoryMergeConflictDraftPolicy.reconciledSheetConflict(nil, in: updatedSession)
    )
  }

  @MainActor
  func testCommandPaletteInputGuardRespectsMarkedIMEText() {
    let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 40))
    XCTAssertTrue(WorkspaceCommandPaletteInputGuard.shouldMoveSelection(firstResponder: textView))
    XCTAssertTrue(WorkspaceCommandPaletteInputGuard.shouldMoveSelection(firstResponder: NSView()))
    XCTAssertTrue(WorkspaceCommandPaletteInputGuard.shouldMoveSelection(firstResponder: nil))

    textView.setMarkedText(
      "wenzhang",
      selectedRange: NSRange(location: 8, length: 0),
      replacementRange: NSRange(location: 0, length: 0)
    )
    XCTAssertFalse(WorkspaceCommandPaletteInputGuard.shouldMoveSelection(firstResponder: textView))

    textView.unmarkText()
    XCTAssertTrue(WorkspaceCommandPaletteInputGuard.shouldMoveSelection(firstResponder: textView))
  }

  private func makeConflict(final: String) -> RepositoryMergeConflict {
    RepositoryMergeConflict(
      repositoryPath: "content/post.md",
      base: .text("base\n"),
      ours: .text("local\n"),
      theirs: .text("remote\n"),
      final: .text(final)
    )
  }
}
