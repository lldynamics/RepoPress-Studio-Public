import XCTest

@testable import PersonalSitePublisherMac
@testable import PublishingAICore

final class AIModelSelectionPresentationTests: XCTestCase {
  func testOnlyExplicitProviderNonChatMetadataExcludesACandidate() {
    let models = [
      AIModelDescriptor(id: "unknown", isChat: false, metadataSource: .heuristic),
      AIModelDescriptor(id: "embedding", isChat: false, metadataSource: .provider),
      AIModelDescriptor(id: "chat", isChat: true, metadataSource: .provider),
    ]
    XCTAssertEqual(
      AIModelSelectionPresentation.candidates(from: models).map(\.id), ["chat", "unknown"])
  }

  func testCandidateOrderUsesIDsAndDoesNotTreatServerOrderAsRecommendation() {
    let models = [
      AIModelDescriptor(id: "z-model"), AIModelDescriptor(id: "a-model"),
      AIModelDescriptor(id: "z-model"), AIModelDescriptor(id: "   "),
    ]
    XCTAssertEqual(
      AIModelSelectionPresentation.candidates(from: models).map(\.id),
      ["a-model", "z-model"])
    XCTAssertEqual(models.first?.id, "z-model")
  }

  func testProviderNonChatMetadataWinsOverDuplicateHeuristicsInEitherOrder() {
    let heuristic = AIModelDescriptor(id: "same", isChat: true, metadataSource: .heuristic)
    let provider = AIModelDescriptor(id: "same", isChat: false, metadataSource: .provider)
    XCTAssertTrue(AIModelSelectionPresentation.candidates(from: [heuristic, provider]).isEmpty)
    XCTAssertTrue(AIModelSelectionPresentation.candidates(from: [provider, heuristic]).isEmpty)
  }
}
