import Foundation
import XCTest
@testable import PublishingWorkbenchCore

final class WorkbenchFirstRunSetupPolicyTests: XCTestCase {
  @MainActor
  func testRestoresGeneralDraftBackupWithoutDuplicateDefaultProfile() throws {
    let rootURL = try TestWorkbenchFactory.temporaryDirectoryURL(
      prefix: "WorkbenchFirstRunSetupPolicy")
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let persistenceURL = rootURL.appendingPathComponent("workbench.json")
    let persistence = WorkbenchPersistence(fileURL: persistenceURL)

    var backupProfile = SiteProfile.defaultProfile
    backupProfile.name = "General Draft Backup"
    backupProfile.purpose = .generalDraftBackup
    let attachment = DraftAttachment(
      originalFilename: "cover.png", relativePublishPath: "/images/cover.png",
      repositoryPath: "static/images/cover.png", altText: "备份封面", byteSize: 42)
    let draft = ArticleDraft(
      siteProfileID: backupProfile.id, scope: .general, title: "保留的备份文章",
      slug: "preserved-backup", bodyMarkdown: "含有附件的备份正文", attachments: [attachment])
    let snapshot = WorkbenchSnapshot(
      profiles: [backupProfile], activeProfileID: backupProfile.id, drafts: [draft],
      releaseRecords: [])
    XCTAssertEqual(try persistence.save(snapshot), .saved)

    let firstStore = WorkbenchStore(
      persistence: persistence, safeMode: true, freshWorkspaceSeedPolicy: .blank,
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment())
    XCTAssertEqual(firstStore.drafts.first?.bodyMarkdown, draft.bodyMarkdown)
    XCTAssertEqual(firstStore.drafts.first?.attachments, draft.attachments)
    let firstBackup = try XCTUnwrap(firstStore.profiles.first { $0.id == backupProfile.id })
    XCTAssertEqual(firstBackup.id, backupProfile.id)
    XCTAssertEqual(firstBackup.name, backupProfile.name)
    XCTAssertEqual(firstBackup.purpose, backupProfile.purpose)
    XCTAssertEqual(firstBackup.localRepositoryRootPath, backupProfile.localRepositoryRootPath)
    XCTAssertEqual(Set(firstStore.profiles.map(\.id)).count, firstStore.profiles.count)
    XCTAssertEqual(firstStore.profiles.filter { $0.purpose == .publishing }.count, 1)
    XCTAssertNotEqual(firstStore.activeProfileID, backupProfile.id)
    XCTAssertTrue(firstStore.saveCurrentStateSynchronously())

    let savedAfterFirstLoad = try XCTUnwrap(try persistence.load())
    XCTAssertEqual(savedAfterFirstLoad.profiles.count, 2)
    XCTAssertEqual(Set(savedAfterFirstLoad.profiles.map(\.id)).count, 2)
    XCTAssertEqual(savedAfterFirstLoad.drafts.map(\.id), [draft.id])
    XCTAssertEqual(savedAfterFirstLoad.drafts.first?.title, draft.title)
    XCTAssertEqual(savedAfterFirstLoad.drafts.first?.bodyMarkdown, draft.bodyMarkdown)
    XCTAssertEqual(savedAfterFirstLoad.drafts.first?.attachments, [attachment])

    let secondStore = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL), safeMode: true,
      freshWorkspaceSeedPolicy: .blank, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    XCTAssertEqual(secondStore.profiles.count, 2)
    XCTAssertEqual(Set(secondStore.profiles.map(\.id)).count, 2)
    let secondBackup = try XCTUnwrap(secondStore.profiles.first { $0.id == backupProfile.id })
    XCTAssertEqual(secondBackup.id, backupProfile.id)
    XCTAssertEqual(secondBackup.name, backupProfile.name)
    XCTAssertEqual(secondBackup.purpose, backupProfile.purpose)
    XCTAssertEqual(secondBackup.localRepositoryRootPath, backupProfile.localRepositoryRootPath)
    XCTAssertEqual(secondStore.drafts.first?.bodyMarkdown, draft.bodyMarkdown)
    XCTAssertEqual(secondStore.drafts.first?.attachments, [attachment])
    XCTAssertEqual(secondStore.activeProfileID, savedAfterFirstLoad.activeProfileID)
    XCTAssertTrue(secondStore.saveCurrentStateSynchronously())

    let savedAfterSecondLoad = try XCTUnwrap(
      try WorkbenchPersistence(fileURL: persistenceURL).load())
    XCTAssertEqual(savedAfterSecondLoad.profiles.count, 2)
    XCTAssertEqual(Set(savedAfterSecondLoad.profiles.map(\.id)).count, 2)
    XCTAssertEqual(savedAfterSecondLoad.drafts.map(\.id), [draft.id])
    XCTAssertEqual(savedAfterSecondLoad.drafts.first?.title, draft.title)
    XCTAssertEqual(savedAfterSecondLoad.drafts.first?.bodyMarkdown, draft.bodyMarkdown)
    XCTAssertEqual(savedAfterSecondLoad.drafts.first?.attachments, [attachment])
  }

  func testPresentsForUnconfiguredPublishingProfile() {
    XCTAssertTrue(
      WorkbenchFirstRunSetupPolicy.shouldPresent(
        didCompleteSetup: false,
        profile: .defaultProfile,
        isScreenshotDemo: false
      )
    )
  }

  func testDoesNotPresentAfterCompletionOrDuringScreenshotCapture() {
    XCTAssertFalse(
      WorkbenchFirstRunSetupPolicy.shouldPresent(
        didCompleteSetup: true,
        profile: .defaultProfile,
        isScreenshotDemo: false
      )
    )
    XCTAssertFalse(
      WorkbenchFirstRunSetupPolicy.shouldPresent(
        didCompleteSetup: false,
        profile: .defaultProfile,
        isScreenshotDemo: true
      )
    )
  }

  func testDoesNotPresentForConfiguredOrRepositoryFreeProfile() {
    var configured = SiteProfile.defaultProfile
    configured.localRepositoryRootPath = "/tmp/site"
    XCTAssertFalse(
      WorkbenchFirstRunSetupPolicy.shouldPresent(
        didCompleteSetup: false,
        profile: configured,
        isScreenshotDemo: false
      )
    )

    var library = SiteProfile.defaultProfile
    library.purpose = .generalDraftBackup
    XCTAssertFalse(
      WorkbenchFirstRunSetupPolicy.shouldPresent(
        didCompleteSetup: false,
        profile: library,
        isScreenshotDemo: false
      )
    )
  }
}
