import Foundation
import PublishingAICore
import XCTest

final class AIPublishingQuickPromptTests: XCTestCase {
  func testAllQuickPromptGroupsActionsAndPromptsExposeMetadata() {
    for group in AIPublishingQuickPromptGroup.allCases {
      XCTAssertEqual(group.id, group.rawValue)
      XCTAssertFalse(group.displayName.isEmpty)
      XCTAssertFalse(group.detail.isEmpty)
      XCTAssertFalse(group.systemImage.isEmpty)
    }

    for action in AIPublishingChatQuickAction.allCases {
      XCTAssertEqual(action.id, action.rawValue)
      XCTAssertFalse(action.displayName.isEmpty)
      XCTAssertFalse(action.systemImage.isEmpty)
      XCTAssertFalse(action.prompt.isEmpty)
    }

    var seenGroups = Set<AIPublishingQuickPromptGroup>()
    for prompt in AIPublishingQuickPrompt.allCases {
      XCTAssertEqual(prompt.id, prompt.rawValue)
      XCTAssertFalse(prompt.displayName.isEmpty)
      XCTAssertFalse(prompt.systemImage.isEmpty)
      XCTAssertFalse(prompt.prompt.isEmpty)
      seenGroups.insert(prompt.group)
    }
    XCTAssertEqual(seenGroups, Set(AIPublishingQuickPromptGroup.allCases))

    let section = AIPublishingQuickPromptSection(
      group: .writing,
      prompts: [.continueWriting, .outline]
    )
    XCTAssertEqual(section.id, AIPublishingQuickPromptGroup.writing.id)
    XCTAssertEqual(section.prompts.count, 2)
  }
}
