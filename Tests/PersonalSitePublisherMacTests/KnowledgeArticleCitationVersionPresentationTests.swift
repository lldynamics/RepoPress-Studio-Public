import PublishingKnowledgeCore
import XCTest

@testable import PersonalSitePublisherMac

final class KnowledgeArticleCitationVersionPresentationTests: XCTestCase {
  func testOnlyVerifiedDifferentLocalVersionsOfferComparison() {
    let documentID = UUID()
    let previous = revision(documentID: documentID)
    let current = revision(documentID: documentID)
    let document = KnowledgeDocument(
      id: documentID, kind: .article, title: "Source", currentRevisionID: current.id)
    func presentation(_ citedID: UUID?, revisions: [KnowledgeDocumentRevision])
      -> KnowledgeArticleCitationVersionPresentation
    {
      .init(
        snapshot: .init(
          documentID: documentID, citedRevisionID: citedID, document: document, revisions: revisions
        ))
    }
    let different = presentation(previous.id, revisions: [previous, current])
    XCTAssertTrue(different.canCompare)
    XCTAssertTrue(different.citedVersion.contains(String(previous.id.uuidString.prefix(8))))
    XCTAssertFalse(presentation(current.id, revisions: [current]).canCompare)
    XCTAssertFalse(presentation(nil, revisions: [previous, current]).canCompare)
    XCTAssertFalse(presentation(previous.id, revisions: [previous]).canCompare)
    XCTAssertFalse(KnowledgeArticleCitationVersionPresentation(snapshot: nil).canCompare)
  }

  func testUnavailableSourceDoesNotOfferComparisonEvenWithBothRevisionRecords() {
    let documentID = UUID()
    let previous = revision(documentID: documentID)
    let current = revision(documentID: documentID)
    let archived = KnowledgeDocument(
      id: documentID, kind: .article, title: "Archived", isArchived: true,
      currentRevisionID: current.id)
    let snapshot = KnowledgeCitationVersionSnapshot(
      documentID: documentID, citedRevisionID: previous.id,
      document: archived, revisions: [previous, current])
    let presentation = KnowledgeArticleCitationVersionPresentation(snapshot: snapshot)
    XCTAssertFalse(presentation.canCompare)
    XCTAssertNotEqual(
      presentation.status,
      KnowledgeArticleCitationVersionPresentation(snapshot: nil).status)
  }

  func testLoadIdentityChangesForAvailabilityAndAcceptedLibraryRefreshWithoutContentUpdate() {
    let document = KnowledgeDocument(kind: .note, title: "Source")
    let initial = KnowledgeArticleCitationVersionLoadIdentity(
      documentID: document.id, libraryGeneration: 1, document: document, backlinks: [])
    let acceptedRefresh = KnowledgeArticleCitationVersionLoadIdentity(
      documentID: document.id, libraryGeneration: 2, document: document, backlinks: [])
    XCTAssertNotEqual(initial, acceptedRefresh)
    var archivedDocument = document
    archivedDocument.isArchived = true
    let archived = KnowledgeArticleCitationVersionLoadIdentity(
      documentID: document.id, libraryGeneration: 1, document: archivedDocument, backlinks: [])
    XCTAssertNotEqual(initial, archived)
    let independentlyArchivedNote = KnowledgeArticleCitationVersionLoadIdentity(
      documentID: document.id, libraryGeneration: 2, document: nil, backlinks: [])
    XCTAssertNotEqual(initial, independentlyArchivedNote)
  }

  private func revision(documentID: UUID) -> KnowledgeDocumentRevision {
    .init(
      documentID: documentID, originalContentHash: "original", normalizedContentHash: "normalized",
      parserVersion: 1, normalizedStorageReference: "fixture.txt")
  }
}
