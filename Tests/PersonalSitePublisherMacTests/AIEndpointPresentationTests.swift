import PublishingAICore
import XCTest

@testable import PersonalSitePublisherMac

final class AIEndpointPresentationTests: XCTestCase {
  @MainActor
  func testEmptyDraftIsNeutralButNonemptyErrorsRemainVisible() {
    let invalid = AIConnectionEndpointValidation.invalidURL
    XCTAssertNil(
      AIProviderEndpointPresentation.visibleBaseURLValidationMessage(
        draft: " \n", validation: invalid))
    XCTAssertEqual(
      AIProviderEndpointPresentation.visibleBaseURLValidationMessage(
        draft: "bad address", validation: invalid),
      invalid.message
    )
    let insecure = AIConnectionEndpointValidation.insecureCredentialURL
    XCTAssertEqual(
      AIProviderEndpointPresentation.visibleBaseURLValidationMessage(
        draft: "http://example.com", validation: insecure),
      insecure.message
    )
    XCTAssertNil(
      AIProviderEndpointPresentation.visibleBaseURLValidationMessage(
        draft: "https://example.com", validation: .ready))
  }
}
