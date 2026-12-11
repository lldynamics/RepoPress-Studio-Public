import Foundation
import XCTest

@testable import PublishingKnowledgeCore

final class KnowledgeCollectionModelsTests: XCTestCase {
  func testSavedCollectionNormalizesNameDeduplicatesRulesAndRoundTrips() throws {
    let longName = " \n" + String(repeating: "知识", count: 50) + " \t"
    let collection = KnowledgeSavedCollection(
      name: longName,
      rules: [
        .tag("Swift"), .tag("swift"),
        .author("Alice"), .author("alice"),
        .aiPermission(true),
      ],
      matchMode: .any,
      createdAt: Date(timeIntervalSince1970: 1_700_000_000)
    )

    XCTAssertEqual(collection.name.count, 80)
    XCTAssertEqual(collection.rules, [.tag("Swift"), .author("Alice"), .aiPermission(true)])
    XCTAssertEqual(collection.matchMode, .any)
    XCTAssertEqual(
      try JSONDecoder().decode(
        KnowledgeSavedCollection.self, from: JSONEncoder().encode(collection)),
      collection
    )
  }

  func testDocumentSortOrdersEachPersistentFieldAndUsesStableTies() {
    let oldest = document(
      id: UUID(uuidString: "00000000-0000-4000-8000-000000000001")!,
      kind: .book,
      title: "Bravo",
      byteCount: 10,
      importedAt: 10,
      updatedAt: 30
    )
    let middle = document(
      id: UUID(uuidString: "00000000-0000-4000-8000-000000000002")!,
      kind: .image,
      title: "Charlie",
      byteCount: 20,
      importedAt: 20,
      updatedAt: 10
    )
    let newest = document(
      id: UUID(uuidString: "00000000-0000-4000-8000-000000000003")!,
      kind: .article,
      title: "Alpha",
      byteCount: 30,
      importedAt: 30,
      updatedAt: 20
    )
    let sameTitleEarlierID = document(
      id: UUID(uuidString: "00000000-0000-4000-8000-000000000004")!,
      kind: .text,
      title: "Same",
      byteCount: 40,
      importedAt: 40,
      updatedAt: 40
    )
    let sameTitleLaterID = document(
      id: UUID(uuidString: "00000000-0000-4000-8000-000000000005")!,
      kind: .text,
      title: "Same",
      byteCount: 50,
      importedAt: 40,
      updatedAt: 40
    )
    let documents = [oldest, middle, newest, sameTitleLaterID, sameTitleEarlierID]

    XCTAssertEqual(
      KnowledgeDocumentSort(field: .title, direction: .ascending).sorted(documents).map(\.id),
      [newest, oldest, middle, sameTitleEarlierID, sameTitleLaterID].map(\.id)
    )
    XCTAssertEqual(
      KnowledgeDocumentSort(field: .fileSize, direction: .descending).sorted(documents).first?.id,
      sameTitleLaterID.id
    )
    XCTAssertEqual(
      KnowledgeDocumentSort(field: .addedAt, direction: .ascending).sorted(documents).first?.id,
      oldest.id
    )
    XCTAssertEqual(
      KnowledgeDocumentSort(field: .updatedAt, direction: .descending).sorted(documents).first?.id,
      sameTitleEarlierID.id
    )
    XCTAssertEqual(
      Set(KnowledgeDocumentSort(field: .kind, direction: .ascending).sorted(documents).map(\.id)),
      Set(documents.map(\.id))
    )
  }

  func testSearchFilterCombinesScopeSignalAndDeterministicAddedNewestOrdering() {
    let current = document(
      id: UUID(uuidString: "00000000-0000-4000-8000-000000000010")!,
      kind: .article,
      title: "Current",
      byteCount: 1,
      importedAt: 10,
      updatedAt: 10
    )
    let external = document(
      id: UUID(uuidString: "00000000-0000-4000-8000-000000000011")!,
      kind: .article,
      title: "External",
      byteCount: 1,
      importedAt: 20,
      updatedAt: 20
    )
    let currentSemantic = result(document: current, ordinal: 1, signals: [.semantic])
    let externalFullText = result(document: external, ordinal: 0, signals: [.fullText])

    let semanticInCurrentCollection = KnowledgeSearchFilter(
      scope: .currentCollection,
      signal: .semantic,
      sort: .relevance
    )
    XCTAssertEqual(
      semanticInCurrentCollection.filtered([currentSemantic, externalFullText]) {
        $0.id == current.id
      }
      .map(\.id),
      [currentSemantic.id]
    )

    let newestAcrossLibrary = KnowledgeSearchFilter(
      scope: .allLibrary,
      signal: .all,
      sort: .addedNewest
    )
    XCTAssertEqual(
      newestAcrossLibrary.filtered([currentSemantic, externalFullText]) { _ in false }.map(\.id),
      [externalFullText.id, currentSemantic.id]
    )
  }

  func testSelectionEnumsExposeStableIDsAndNonEmptyPresentationMetadata() {
    XCTAssertEqual(
      Set(KnowledgeDocumentKind.allCases.map(\.id)),
      Set(KnowledgeDocumentKind.allCases.map(\.rawValue)))
    XCTAssertTrue(
      KnowledgeDocumentKind.allCases.allSatisfy {
        !$0.displayName.isEmpty && !$0.systemImage.isEmpty
      })
    XCTAssertTrue(
      KnowledgeRetrievalPolicy.allCases.allSatisfy { !$0.displayName.isEmpty && !$0.detail.isEmpty }
    )
    XCTAssertTrue(KnowledgeDocumentSortField.allCases.allSatisfy { !$0.displayName.isEmpty })
    XCTAssertTrue(
      KnowledgeSortDirection.allCases.allSatisfy {
        !$0.displayName.isEmpty && !$0.systemImage.isEmpty
      })
    XCTAssertTrue(
      KnowledgeCorpusRole.allCases.allSatisfy {
        !$0.displayName.isEmpty && !$0.shortDisplayName.isEmpty && !$0.detail.isEmpty
          && !$0.systemImage.isEmpty
      })
    XCTAssertTrue(
      KnowledgeDocumentKindFilter.allCases.allSatisfy {
        !$0.displayName.isEmpty && !$0.systemImage.isEmpty
      })
  }

  func testCorpusRoleResolutionAndKindFilterMatching() {
    XCTAssertEqual(
      KnowledgeCorpusRole.resolve(allowsRemoteAIUse: false, isPinned: false), .personal)
    XCTAssertEqual(KnowledgeCorpusRole.resolve(allowsRemoteAIUse: false, isPinned: true), .personal)
    XCTAssertEqual(
      KnowledgeCorpusRole.resolve(allowsRemoteAIUse: true, isPinned: false), .aiSearchable)
    XCTAssertEqual(KnowledgeCorpusRole.resolve(allowsRemoteAIUse: true, isPinned: true), .core)
    XCTAssertFalse(KnowledgeCorpusRole.personal.allowsRemoteAIUse)
    XCTAssertTrue(KnowledgeCorpusRole.aiSearchable.allowsRemoteAIUse)
    XCTAssertFalse(KnowledgeCorpusRole.aiSearchable.isPinnedToAI)
    XCTAssertTrue(KnowledgeCorpusRole.core.isPinnedToAI)

    XCTAssertTrue(KnowledgeDocumentKindFilter.all.matches(.pdf))
    XCTAssertTrue(KnowledgeDocumentKindFilter.webpage.matches(.webpage))
    XCTAssertFalse(KnowledgeDocumentKindFilter.webpage.matches(.note))
    XCTAssertTrue(KnowledgeDocumentKindFilter.note.matches(.note))
    XCTAssertTrue(KnowledgeDocumentKindFilter.pdf.matches(.pdf))
    XCTAssertTrue(KnowledgeDocumentKindFilter.image.matches(.image))
    XCTAssertTrue(KnowledgeDocumentKindFilter.document.matches(.book))
    XCTAssertTrue(KnowledgeDocumentKindFilter.document.matches(.markdown))
    XCTAssertFalse(KnowledgeDocumentKindFilter.document.matches(.webpage))
  }

  func testNestedFolderTreeHelpersAndBackwardCompatibleDecoding() throws {
    let root = KnowledgeFolder(name: "Alpha Research", defaultCorpusRole: .aiSearchable)
    let child = KnowledgeFolder(name: "Prompt Corpus", parentID: root.id, defaultCorpusRole: .core)
    let grandchild = KnowledgeFolder(name: "Style Notes", parentID: child.id)
    let standalone = KnowledgeFolder(name: "Zulu Archive")
    let all = [grandchild, standalone, child, root]

    let flattened = KnowledgeFolder.flattenedTree(from: all)
    XCTAssertEqual(flattened.map(\.folder.id), [root.id, child.id, grandchild.id, standalone.id])
    XCTAssertEqual(flattened.map(\.depth), [0, 1, 2, 0])
    XCTAssertEqual(flattened.map(\.hasChildren), [true, true, false, false])

    let collapsed = KnowledgeFolder.flattenedTree(from: all, collapsedFolderIDs: [root.id])
    XCTAssertEqual(collapsed.map(\.folder.id), [root.id, standalone.id])

    XCTAssertEqual(
      KnowledgeFolder.descendantFolderIDs(of: root.id, in: all),
      [root.id, child.id, grandchild.id]
    )
    XCTAssertEqual(
      KnowledgeFolder.displayPath(for: grandchild.id, in: all),
      "Alpha Research / Prompt Corpus / Style Notes"
    )
    XCTAssertEqual(KnowledgeFolder.effectiveDefaultCorpusRole(for: grandchild.id, in: all), .core)
    XCTAssertEqual(
      KnowledgeFolder.effectiveDefaultCorpusRole(for: root.id, in: all), .aiSearchable)
    XCTAssertNil(KnowledgeFolder.effectiveDefaultCorpusRole(for: standalone.id, in: all))

    // Legacy folder JSON without parentID or defaultCorpusRole must still decode cleanly.
    let legacyJSON = """
      {"id":"\(root.id.uuidString)","name":"Legacy","createdAt":0,"updatedAt":0}
      """
    let decoded = try JSONDecoder().decode(KnowledgeFolder.self, from: Data(legacyJSON.utf8))
    XCTAssertEqual(decoded.name, "Legacy")
    XCTAssertNil(decoded.parentID)
    XCTAssertNil(decoded.defaultCorpusRole)
  }

  private func document(
    id: UUID,
    kind: KnowledgeDocumentKind,
    title: String,
    byteCount: Int64,
    importedAt: TimeInterval,
    updatedAt: TimeInterval
  ) -> KnowledgeDocument {
    KnowledgeDocument(
      id: id,
      kind: kind,
      title: title,
      sourceByteCount: byteCount,
      importedAt: Date(timeIntervalSince1970: importedAt),
      updatedAt: Date(timeIntervalSince1970: updatedAt)
    )
  }

  private func result(
    document: KnowledgeDocument,
    ordinal: Int,
    signals: Set<KnowledgeRetrievalSignal>
  ) -> KnowledgeSearchResult {
    KnowledgeSearchResult(
      document: document,
      chunk: KnowledgeChunk(
        documentID: document.id,
        revisionID: document.currentRevisionID,
        ordinal: ordinal,
        content: document.title,
        tokenEstimate: 1,
        contentHash: "chunk-\(ordinal)-\(document.id.uuidString)"
      ),
      score: 1,
      signals: signals
    )
  }
}
