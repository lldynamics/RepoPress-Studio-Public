import XCTest

@testable import PublishingWorkbenchCore

@MainActor
final class WorkbenchPersistenceSaveFeedbackTests: XCTestCase {
  func testSaveFeedbackAdvancesOnlyAfterAnUnqualifiedSuccessfulSave() throws {
    let store = try TestWorkbenchFactory.makeStore(prefix: "PersistenceSaveFeedback")
    let before = store.persistenceStatus.successfulSaveSequence
    store.updateActiveProfile { $0.name = "已保存站点" }
    XCTAssertTrue(store.saveCurrentStateSynchronously())
    let afterSave = store.persistenceStatus.successfulSaveSequence
    XCTAssertGreaterThan(afterSave, before)

    store.recordPersistenceSaveFailed(CocoaError(.fileWriteNoPermission))
    XCTAssertEqual(store.persistenceStatus.successfulSaveSequence, afterSave)
    store.recordPersistenceSaveSucceeded(backupWarning: "备份副本失败")
    XCTAssertEqual(store.persistenceStatus.successfulSaveSequence, afterSave)
    store.recordPersistenceSaveSucceeded()
    XCTAssertEqual(store.persistenceStatus.successfulSaveSequence, afterSave + 1)
  }
}
