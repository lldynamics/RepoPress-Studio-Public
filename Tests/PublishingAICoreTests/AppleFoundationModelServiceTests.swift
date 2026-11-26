import Foundation
import XCTest

@testable import PublishingAICore

final class AppleFoundationModelServiceTests: XCTestCase {
  func testAvailabilitySummariesAndModelIdentifier() {
    XCTAssertEqual(AppleFoundationModelService.modelIdentifier, "apple-foundation-on-device")
    XCTAssertTrue(AppleFoundationModelAvailability.available.isAvailable)
    XCTAssertFalse(AppleFoundationModelAvailability.unavailableUnsupportedOS.isAvailable)
    XCTAssertFalse(AppleFoundationModelAvailability.unavailableDeviceNotEligible.isAvailable)
    XCTAssertFalse(
      AppleFoundationModelAvailability.unavailableAppleIntelligenceNotEnabled.isAvailable)
    XCTAssertFalse(AppleFoundationModelAvailability.unavailableModelNotReady.isAvailable)
    XCTAssertFalse(AppleFoundationModelAvailability.unavailableOther("busy").isAvailable)

    for status: AppleFoundationModelAvailability in [
      .available, .unavailableUnsupportedOS, .unavailableDeviceNotEligible,
      .unavailableAppleIntelligenceNotEnabled, .unavailableModelNotReady,
      .unavailableOther(""), .unavailableOther("custom"),
    ] {
      XCTAssertFalse(status.localizedSummary.isEmpty)
    }

    // Live environment probe must return a valid availability without crashing.
    let current = AppleFoundationModelService().availability()
    XCTAssertFalse(current.localizedSummary.isEmpty)
  }

  func testGenerateTextRejectsEmptyPromptBeforeAccessingModel() async {
    let service = AppleFoundationModelService()
    do {
      _ = try await service.generateText(prompt: "   \n\t ")
      XCTFail("Empty prompt must be rejected")
    } catch let error as AppleFoundationModelError {
      XCTAssertEqual(error, .emptyPrompt)
      XCTAssertNotNil(error.errorDescription)
    } catch {
      XCTFail("Unexpected error: \(error)")
    }
  }
}
