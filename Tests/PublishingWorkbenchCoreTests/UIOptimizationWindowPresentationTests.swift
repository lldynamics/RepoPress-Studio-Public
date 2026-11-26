import XCTest

@testable import PublishingWorkbenchCore

@MainActor
final class UIOptimizationWindowPresentationTests: XCTestCase {
  func testInitialPresentationOpensInspectorWithoutOverridingLaterUserChoice() throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("UIOptimizationWindow-\(UUID())")
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(
        fileURL: directory.appendingPathComponent("workspace.json")),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    let presentation = store.rootPresentation
    store.setInspectorPresented(false)

    presentation.prepareInitialWindowPresentation()
    XCTAssertTrue(presentation.isInspectorPresented)

    store.setInspectorPresented(false)
    presentation.prepareInitialWindowPresentation()
    XCTAssertFalse(presentation.isInspectorPresented)
  }

  func testOpeningAnotherWindowDoesNotResetExplicitAssistantVisibility() throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("UIOptimizationWindow-\(UUID())")
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(
        fileURL: directory.appendingPathComponent("workspace.json")),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    let presentation = store.rootPresentation
    presentation.prepareInitialWindowPresentation()
    let draft = try XCTUnwrap(store.selectedDraft)
    XCTAssertTrue(store.ai.openChatWorkspace(for: draft.id))
    XCTAssertTrue(presentation.isAssistantPresented)
    presentation.prepareInitialWindowPresentation()
    XCTAssertTrue(presentation.isAssistantPresented)
  }
}
