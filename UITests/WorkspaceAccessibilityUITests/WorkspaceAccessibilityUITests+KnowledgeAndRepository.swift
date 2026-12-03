import AppKit
import Foundation
import XCTest
import XCUIAutomation

extension WorkspaceAccessibilityUITests {
  func testNormalRepositoryMetadataPreviewAndSaveRecoverySurviveRelaunch() throws {
    let root = knowledgeLibraryRootURL.appendingPathComponent("normal-zola", isDirectory: true)
    let articleURL = root.appendingPathComponent("content/posts/2026/taxonomy-acceptance.md")
    let gitMarker = root.appendingPathComponent(".git", isDirectory: true)
    let parkedMarker = root.appendingPathComponent(".git-unavailable", isDirectory: true)
    try FileManager.default.createDirectory(
      at: articleURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try "base_url = \"https://example.invalid\"\ntitle = \"Isolated acceptance\"\n".write(
      to: root.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
    let original = """
      +++
      title = "Taxonomy acceptance"
      date = "2026-10-13"
      slug = "taxonomy-acceptance"
      description = "Isolated metadata and recovery acceptance."
      draft = true
      [taxonomies]
      tags = ["essay, long", "keep-tag"] # preserve taxonomy comment
      categories = ["Notes"]
      series = ["keep-series"]
      [extra]
      tags = ["must-stay-extra"]
      custom = "keep-custom"
      +++

      Original acceptance body.

      """
    try original.write(to: articleURL, atomically: true, encoding: .utf8)
    // Make this imported fixture newer than the first-launch unbound draft,
    // so the real "open recent" handoff selects the intended article.
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSince1970: 2_000_000_000)],
      ofItemAtPath: articleURL.path)
    try initializeAcceptanceRepository(at: root)
    let baselineCommit = try acceptanceGit(["rev-parse", "HEAD"], at: root)
    launchApplication(surface: nil)
    completeDataRootSetupIfNeeded()
    openFirstRunSetupWizard()
    completeFirstRunRepositorySetup(at: root, replacingExistingRepository: false)
    XCTAssertTrue(element(identifier: "first-run-writing-summary").waitForExistence(timeout: 45))
    let openRecent = element(identifier: "first-run-open-recent-article")
    XCTAssertTrue(openRecent.waitForExistence(timeout: 10))
    openRecent.click()
    let editor = element(identifier: "markdown-document-editor")
    XCTAssertTrue(editor.waitForExistence(timeout: 15))
    XCTAssertTrue((editor.value as? String)?.contains("Original acceptance body.") == true)
    let inspector = element(identifier: "article-inspector")
    if !inspector.exists { element(identifier: "workspace-inspector-toggle").click() }
    XCTAssertTrue(inspector.waitForExistence(timeout: 10))
    for (label, oldValue, addition) in [
      ("标签", "essay, long", "taxonomy-ui-tag"),
      ("分类", "Notes", "UITest"),
    ] {
      let field = inspector.textFields[label]
      XCTAssertTrue(field.waitForExistence(timeout: 10))
      XCTAssertTrue((field.value as? String)?.contains(oldValue) == true)
      clickScrollableControl(field, in: inspector)
      application.typeText(addition)
      application.typeKey(.return, modifierFlags: [])
      XCTAssertTrue((field.value as? String)?.contains(addition) == true)
    }
    editor.click()
    application.typeKey("s", modifierFlags: [.command])
    waitForSavedDraft()
    let savedMetadata = try String(contentsOf: articleURL, encoding: .utf8)
    XCTAssertTrue(savedMetadata.contains("taxonomy-ui-tag"))
    XCTAssertTrue(savedMetadata.contains("categories = [\"Notes\", \"UITest\"]"))
    for preserved in [
      "\"essay, long\"", "# preserve taxonomy comment", "series = [\"keep-series\"]",
      "[extra]\ntags = [\"must-stay-extra\"]\ncustom = \"keep-custom\"",
    ] { XCTAssertTrue(savedMetadata.contains(preserved), preserved) }
    XCTAssertTrue(
      try acceptanceGit(["status", "--porcelain"], at: root)
        .contains("content/posts/2026/taxonomy-acceptance.md"))
    XCTAssertEqual(try acceptanceGit(["rev-parse", "HEAD"], at: root), baselineCommit)

    // Check rendered Front Matter in the real inspector. This is distinct
    // from browser/site HTML preview, which needs the site's build tool.
    let seoDisclosure = inspector.disclosureTriangles.matching(
      identifier: "article-inspector-group-seo"
    ).firstMatch
    XCTAssertTrue(seoDisclosure.waitForExistence(timeout: 10))
    clickScrollableControl(seoDisclosure, in: inspector, disclosureLeadingInset: 26)
    let frontMatter = inspector.disclosureTriangles.matching(
      NSPredicate(format: "label BEGINSWITH %@", "文章头信息")
    ).firstMatch
    XCTAssertTrue(frontMatter.waitForExistence(timeout: 10))
    clickScrollableControl(frontMatter, in: inspector, disclosureLeadingInset: 26)
    let preview = inspector.staticTexts.matching(
      NSPredicate(
        format:
          "(label CONTAINS %@ AND label CONTAINS %@) OR (value CONTAINS %@ AND value CONTAINS %@)",
        "taxonomy-ui-tag", "keep-custom", "taxonomy-ui-tag", "keep-custom")
    ).firstMatch
    XCTAssertTrue(preview.waitForExistence(timeout: 10))
    let previewScreenshot = XCTAttachment(screenshot: application.screenshot())
    previewScreenshot.name = "Normal article preserved Front Matter preview"
    previewScreenshot.lifetime = .keepAlways
    add(previewScreenshot)

    // Temporarily make only this test's local repository invalid. Production
    // validation must stop the write; restoring the marker must permit retry.
    try FileManager.default.moveItem(at: gitMarker, to: parkedMarker)
    defer {
      if FileManager.default.fileExists(atPath: parkedMarker.path) {
        try? FileManager.default.moveItem(at: parkedMarker, to: gitMarker)
      }
    }
    let marker = "Recovered-\(UUID().uuidString)"
    editor.click()
    application.typeKey(.downArrow, modifierFlags: [.command])
    application.typeKey(.return, modifierFlags: [])
    application.typeText(marker)
    application.typeKey("s", modifierFlags: [.command])
    let failedSave = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "value CONTAINS %@", "保存失败"),
      object: element(identifier: "markdown-editor-save-status"))
    XCTAssertEqual(XCTWaiter.wait(for: [failedSave], timeout: 15), .completed)
    XCTAssertEqual(try String(contentsOf: articleURL, encoding: .utf8), savedMetadata)
    XCTAssertTrue((editor.value as? String)?.contains(marker) == true)
    try FileManager.default.moveItem(at: parkedMarker, to: gitMarker)
    application.typeKey("s", modifierFlags: [.command])
    waitForSavedDraft()
    XCTAssertTrue(try String(contentsOf: articleURL, encoding: .utf8).contains(marker))
    application.terminate()
    application.launch()
    application.activate()
    // This fixture disables macOS window restoration. Reopen the saved article
    // through its real list row to verify persisted content and metadata.
    let savedArticle = writingDraftRow(
      title: "Taxonomy acceptance", in: application.windows.firstMatch)
    XCTAssertTrue(savedArticle.waitForExistence(timeout: 20))
    XCTAssertEqual(
      XCTWaiter.wait(
        for: [
          XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "hittable == true"), object: savedArticle)
        ], timeout: 10), .completed)
    savedArticle.click()
    let restoredArticle = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "value CONTAINS %@", marker), object: editor)
    XCTAssertEqual(XCTWaiter.wait(for: [restoredArticle], timeout: 20), .completed)
    XCTAssertEqual(
      element(identifier: "markdown-article-title").value as? String, "Taxonomy acceptance")
    if !inspector.exists { element(identifier: "workspace-inspector-toggle").click() }
    XCTAssertTrue(inspector.textFields["标签"].waitForExistence(timeout: 10))
    XCTAssertTrue(
      (inspector.textFields["标签"].value as? String)?.contains("taxonomy-ui-tag") == true)
    XCTAssertTrue((inspector.textFields["分类"].value as? String)?.contains("UITest") == true)
    XCTAssertFalse(element(identifier: "markdown-editor-save-failure").exists)
    try commitAcceptanceRepository(at: root, evidenceName: "Metadata recovery local Git state")
    XCTAssertTrue(
      try acceptanceGit(["show", "HEAD:content/posts/2026/taxonomy-acceptance.md"], at: root)
        .contains(marker))
  }

  func testReleaseBundleLaunchesWithoutScreenshotFixture() throws {
    let appURL = try runtimeAppURL()
    let infoPlistURL = appURL.appendingPathComponent("Contents/Info.plist")
    let infoData = try Data(contentsOf: infoPlistURL)
    let info = try XCTUnwrap(
      try PropertyListSerialization.propertyList(from: infoData, format: nil) as? [String: Any]
    )
    let isScreenshotCaptureBuild = try XCTUnwrap(
      info["PersonalSitePublisherScreenshotCaptureBuild"] as? Bool
    )
    guard !isScreenshotCaptureBuild else {
      throw XCTSkip("This regression test only applies to a normal packaged build.")
    }

    launchApplication(surface: nil)

    let dataRootSetup = element(identifier: "workbench-data-root-setup")
    let workspace = element(identifier: "workspace-sidebar")
    let deadline = Date().addingTimeInterval(15)
    while !dataRootSetup.exists && !workspace.exists && Date() < deadline {
      RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    }
    XCTAssertTrue(
      dataRootSetup.exists || workspace.exists,
      "A normal packaged build must expose either first-run setup or the ready workspace without screenshot fixtures."
    )
    XCTAssertEqual(
      application.windows.count,
      1,
      "The non-screenshot launch regression must keep one main application window."
    )
  }

  /// The PR lane deliberately keeps this to one isolated fixture: it proves
  /// that article navigation remains local to each WindowGroup instance,
  /// then stops at final confirmation.
  func testPRSmokeKeepsWindowsIsolatedAndCancelsPublishConfirmation() throws {
    launchApplication(surface: "sync-api-publish")

    let initialWindow = application.windows.firstMatch
    XCTAssertTrue(initialWindow.waitForExistence(timeout: 10))
    let firstWindowIdentifier = initialWindow.identifier
    XCTAssertTrue(
      firstWindowIdentifier.hasPrefix("workbench-capture-"),
      "The fixture must expose a window instance identity.")
    let firstWindow = application.windows.matching(identifier: firstWindowIdentifier).firstMatch
    select("workspace-sidebar-writing", revealing: "writing-draft-list", in: firstWindow)
    let firstArticle = writingDraftRow(title: "RepoPress Studio 发布流程", in: firstWindow)
    XCTAssertTrue(firstArticle.waitForExistence(timeout: 10))
    firstArticle.click()
    let firstEditor = firstWindow.descendants(matching: .any)
      .matching(identifier: "markdown-document-editor")
      .firstMatch
    XCTAssertTrue(firstEditor.waitForExistence(timeout: 10))
    let firstEditorValue = try XCTUnwrap(firstEditor.value as? String)

    application.typeKey("n", modifierFlags: [.command, .shift])
    let secondWindowDeadline = Date().addingTimeInterval(10)
    while application.windows.count < 2 && Date() < secondWindowDeadline {
      RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    }
    XCTAssertEqual(
      application.windows.count, 2, "Shift-Command-N must create one additional workbench window.")
    let secondWindowIdentifier = try XCTUnwrap(
      application.windows.allElementsBoundByIndex.map(\.identifier).first(where: {
        !$0.isEmpty && $0 != firstWindowIdentifier
      }),
      "The second workbench window did not retain a distinct identity."
    )
    let secondWindow = application.windows.matching(identifier: secondWindowIdentifier).firstMatch
    XCTAssertTrue(secondWindow.waitForExistence(timeout: 10))
    secondWindow.click()
    select("workspace-sidebar-writing", revealing: "writing-draft-list", in: secondWindow)
    let secondArticle = writingDraftRow(title: "私密客户复盘草稿", in: secondWindow)
    XCTAssertTrue(secondArticle.waitForExistence(timeout: 10))
    secondArticle.click()
    let secondEditor = secondWindow.descendants(matching: .any)
      .matching(identifier: "markdown-document-editor")
      .firstMatch
    XCTAssertTrue(secondEditor.waitForExistence(timeout: 10))
    XCTAssertNotEqual(
      secondEditor.value as? String,
      firstEditorValue,
      "Selecting an article in the second window must not replace the first window's document."
    )
    XCTAssertEqual(
      firstEditor.value as? String,
      firstEditorValue,
      "The first window must keep its article after the second window changes selection."
    )

    // Capture fixtures use identical window frames. A coordinate click on the
    // first window would hit the frontmost second window instead. With exactly
    // two windows, the system's cycle-window command raises the first one.
    application.typeKey("`", modifierFlags: [.command])
    select("workspace-sidebar-sync", revealing: "repository-workspace", in: firstWindow)
    let preparePublish = firstWindow.descendants(matching: .any)
      .matching(identifier: "workspace-prepare-publish")
      .firstMatch
    let publishMenu = firstWindow.descendants(matching: .any)
      .matching(identifier: "workspace-publish-menu")
      .firstMatch
    XCTAssertTrue(publishMenu.waitForExistence(timeout: 10))
    // The single-article publish button is only shown on Writing; Repository
    // pages expose the publish menu without an inline article publish button.
    XCTAssertFalse(preparePublish.exists)
    XCTAssertFalse(application.sheets.firstMatch.exists)

    let screenshot = XCTAttachment(screenshot: application.screenshot())
    screenshot.name = "pr-isolated-window-smoke"
    screenshot.lifetime = .keepAlways
    add(screenshot)
  }

  func testKnowledgeDetailIdentifiersRemainUniqueAndActionSpecific() throws {
    launchApplication(surface: "knowledge-library")

    let source = element(identifier: "knowledge-source-list")
      .staticTexts
      .matching(
        NSPredicate(
          format: "label BEGINSWITH %@ OR value BEGINSWITH %@",
          "资料库辅助功能演示", "资料库辅助功能演示"
        )
      )
      .firstMatch
    let seedStatusURL = knowledgeLibraryRootURL.appendingPathComponent("fixture-seed-status.txt")
    let sourceAppeared = source.waitForExistence(timeout: 15)
    XCTAssertTrue(
      sourceAppeared,
      "Knowledge fixture: \((try? String(contentsOf: seedStatusURL, encoding: .utf8)) ?? "not started")"
    )
    source.click()

    let detailIdentifiers = [
      "knowledge-library-detail",
      "knowledge-library-detail-title",
      "knowledge-library-reader",
      "knowledge-library-pin-toggle",
      "knowledge-library-actions-menu",
      "knowledge-library-import-button",
      "knowledge-library-content-presentation-picker",
      "knowledge-library-reclean-button",
    ]
    for identifier in detailIdentifiers {
      assertUniqueIdentifier(identifier)
    }

    XCTAssertEqual(
      element(identifier: "knowledge-library-detail-title").label,
      "资料库辅助功能演示",
      "The detail title identifier must remain attached to the selected document title."
    )

    let inspectorToggle = element(identifier: "workspace-inspector-toggle")
    XCTAssertTrue(
      inspectorToggle.waitForExistence(timeout: 10),
      "The knowledge workspace must use the shared Inspector toolbar toggle."
    )
    if inspectorToggle.value as? String == "已隐藏" {
      XCTAssertTrue(inspectorToggle.isEnabled)
      application.activate()
      inspectorToggle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
    }
    XCTAssertTrue(
      element(identifier: "knowledge-library-inspector").waitForExistence(timeout: 10),
      "The shared Inspector must route to the selected knowledge document. "
        + "Workspace inspector: \(element(identifier: "workspace-inspector").exists); "
        + "empty selection: \(application.staticTexts["没有选中的资料"].exists); "
        + "toggle: \(String(describing: inspectorToggle.value))."
    )
    assertUniqueIdentifier("knowledge-library-inspector")
  }

  func testKnowledgeImportAccessibilityAnnouncesCountsAndStalePreviewRecovery() throws {
    let sourceURL = knowledgeLibraryRootURL.appendingPathComponent("accessibility-import.txt")
    try "Synthetic import accessibility fixture, version zero."
      .write(to: sourceURL, atomically: true, encoding: .utf8)
    application.launchEnvironment["PERSONAL_SITE_PUBLISHER_SCREENSHOT_KNOWLEDGE_IMPORT_FIXTURE"] =
      "1"
    launchApplication(surface: "knowledge-library")

    func control(_ identifier: String, in window: XCUIElement) -> XCUIElement {
      window.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    func generatePreview(in window: XCUIElement) throws {
      let openImport = control("workspace-library-import", in: window)
      XCTAssertTrue(openImport.waitForExistence(timeout: 10))
      openImport.click()
      let chooseFiles = window.buttons["选择文件…"]
      XCTAssertTrue(chooseFiles.waitForExistence(timeout: 10))
      chooseFiles.click()
      XCTAssertTrue(window.buttons["确认导入 1 条"].waitForExistence(timeout: 20))
    }

    func completeImport(in window: XCUIElement, expectedCounts: [String]) {
      window.buttons["确认导入 1 条"].click()
      let completion = control("knowledge-import-completion", in: window)
      XCTAssertTrue(completion.waitForExistence(timeout: 20))
      XCTAssertTrue(completion.label.contains("已完成"), completion.debugDescription)
      for count in expectedCounts {
        XCTAssertTrue(completion.label.contains(count), completion.debugDescription)
      }
      let done = window.buttons["完成"]
      XCTAssertTrue(done.waitForExistence(timeout: 5))
      done.click()
      assertDisappears(completion)
    }

    func activateWindow(_ window: XCUIElement) {
      application.activate()
      if application.windows.firstMatch.identifier != window.identifier {
        let windowTitle = window.title
        XCTAssertFalse(windowTitle.isEmpty)
        application.menuBars.menuBarItems["窗口"].click()
        let menuItem = application.menuItems[windowTitle]
        XCTAssertTrue(menuItem.waitForExistence(timeout: 5), windowTitle)
        menuItem.click()
      }
      let frontmost = XCTNSPredicateExpectation(
        predicate: NSPredicate { _, _ in
          self.application.windows.firstMatch.identifier == window.identifier
        }, object: application)
      XCTAssertEqual(
        XCTWaiter.wait(for: [frontmost], timeout: 5), .completed,
        "The intended workbench, including its import sheet, must be frontmost.")
    }

    let firstWindowID = application.windows.firstMatch.identifier
    XCTAssertTrue(firstWindowID.hasPrefix("workbench-capture-"))
    let firstWindow = application.windows.matching(identifier: firstWindowID).firstMatch
    try generatePreview(in: firstWindow)
    completeImport(in: firstWindow, expectedCounts: ["新增 1", "更新 0", "跳过 0"])

    // Create B before opening A's sheet. Both workbenches use this test's
    // isolated library, but each keeps its own real import preview.
    application.typeKey("n", modifierFlags: [.command, .shift])
    let twoWindows = XCTNSPredicateExpectation(
      predicate: NSPredicate { _, _ in self.application.windows.count == 2 }, object: application)
    XCTAssertEqual(XCTWaiter.wait(for: [twoWindows], timeout: 10), .completed)
    let secondWindowID = try XCTUnwrap(
      application.windows.allElementsBoundByIndex.map(\.identifier).first(where: {
        !$0.isEmpty && $0 != firstWindowID
      }))
    let secondWindow = application.windows.matching(identifier: secondWindowID).firstMatch
    select("workspace-sidebar-library", revealing: "knowledge-source-list", in: secondWindow)

    activateWindow(firstWindow)
    try "Synthetic import accessibility fixture, version one."
      .write(to: sourceURL, atomically: true, encoding: .utf8)
    try generatePreview(in: firstWindow)

    activateWindow(secondWindow)
    try "Synthetic import accessibility fixture, version two, updated in the other window."
      .write(to: sourceURL, atomically: true, encoding: .utf8)
    try generatePreview(in: secondWindow)
    completeImport(in: secondWindow, expectedCounts: ["新增 0", "更新 1", "跳过 0"])

    activateWindow(firstWindow)
    firstWindow.buttons["确认导入 1 条"].click()
    let failure = control("knowledge-import-status", in: firstWindow)
    let failed = XCTNSPredicateExpectation(
      predicate: NSPredicate { _, _ in failure.exists && failure.label.contains("失败") },
      object: failure)
    XCTAssertEqual(XCTWaiter.wait(for: [failed], timeout: 20), .completed)
    XCTAssertTrue(failure.label.contains("在预览后已变更或被删除"), failure.debugDescription)
    XCTAssertTrue(failure.label.contains("重新生成导入预览"), failure.debugDescription)
    XCTAssertFalse(control("knowledge-import-completion", in: firstWindow).exists)
  }

  func testKnowledgeWritingTargetSearchAndSelectionPreserveLibraryRoute() throws {
    application.launchEnvironment["PERSONAL_SITE_PUBLISHER_SCREENSHOT_PERSISTENCE_ROOT"] =
      knowledgeLibraryRootURL.appendingPathComponent("workbench", isDirectory: true).path
    launchApplication(surface: "writing")
    if !element(identifier: "workspace-inspector").exists {
      element(identifier: "workspace-inspector-toggle").click()
      XCTAssertTrue(element(identifier: "workspace-inspector").waitForExistence(timeout: 10))
    }
    select("workspace-sidebar-rss", revealing: "rss-article-list")

    let picker = element(identifier: "knowledge-writing-target-picker")
    XCTAssertTrue(picker.waitForExistence(timeout: 15))
    picker.click()
    let search = element(identifier: "knowledge-writing-target-search")
    XCTAssertTrue(search.waitForExistence(timeout: 5))
    let list = element(identifier: "knowledge-writing-target-list")
    let rows = list.buttons.matching(
      NSPredicate(format: "identifier BEGINSWITH %@", "knowledge-writing-target-")
    )
    XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 5))
    let initialCount = rows.count
    XCTAssertGreaterThan(initialCount, 1)

    search.click()
    search.typeText("98765432109876543210")
    XCTAssertTrue(application.staticTexts["没有匹配的文章"].waitForExistence(timeout: 5))
    XCTAssertEqual(rows.count, 0)
    application.typeKey("a", modifierFlags: .command)
    application.typeKey(.delete, modifierFlags: [])
    XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 5))
    XCTAssertEqual(rows.count, initialCount)

    let target = try XCTUnwrap(rows.allElementsBoundByIndex.first(where: { $0.isEnabled }))
    let targetID = target.identifier
    target.click()
    assertIdentifierDisappears("knowledge-writing-target-search")
    XCTAssertTrue(element(identifier: "rss-article-list").exists)

    picker.click()
    let selectedTarget = element(identifier: targetID)
    XCTAssertTrue(selectedTarget.waitForExistence(timeout: 5))
    XCTAssertFalse(selectedTarget.isEnabled)
    element(identifier: "knowledge-return-to-writing").click()
    XCTAssertTrue(element(identifier: "writing-draft-list").waitForExistence(timeout: 5))
    assertIdentifierDisappears("knowledge-writing-target-search")
  }

  func testOperationalSidebarQuickSearchIdentifiersRemainUnique() throws {
    launchApplication(surface: "writing")
    select(
      "workspace-sidebar-sync",
      revealing: "repository-workspace"
    )

    for identifier in [
      "workspace-quick-search",
      "workspace-quick-search-field",
      "repository-sidebar-stage-navigation",
      "repository-sidebar-stage-overview",
      "repository-sidebar-stage-changes",
      "repository-sidebar-stage-history",
      "workspace-quick-search-results",
    ] {
      assertUniqueIdentifier(identifier)
    }

    let searchField = element(identifier: "workspace-quick-search-field")
    searchField.click()
    // Use digits so the test remains independent of the user's active input method.
    // Latin text can stay in an uncommitted Pinyin composition and never update
    // SwiftUI's binding, which makes the conditional clear button look missing.
    searchField.typeText("404")
    assertUniqueIdentifier("workspace-quick-search-clear")

    element(identifier: "workspace-quick-search-clear").click()
    assertUniqueIdentifier("workspace-quick-search-results")
  }

  func testRepositoryWorkspaceIdentifiersRemainUniqueAcrossAllStages() throws {
    // This case inspects the readable-repository dashboard. The generic demo
    // only creates a .git directory, which correctly shows a read-error state.
    let root = knowledgeLibraryRootURL.appendingPathComponent(
      "repository-fixture", isDirectory: true)
    let remote = knowledgeLibraryRootURL.appendingPathComponent("demo-owner/demo-site.git")
    for directory in [root, remote] {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    try acceptanceGit(["init", "--quiet", "--bare", "--initial-branch=main"], at: remote)
    try acceptanceGit(["init", "--quiet", "--initial-branch=main"], at: root)
    try acceptanceGit(["config", "user.name", "RepoPress UI Fixture"], at: root)
    try acceptanceGit(["config", "user.email", "fixture@example.invalid"], at: root)
    try Data("Repository dashboard fixture\n".utf8).write(
      to: root.appendingPathComponent("README.md"))
    try acceptanceGit(["add", "README.md"], at: root)
    try acceptanceGit(["commit", "--quiet", "-m", "Dashboard baseline"], at: root)
    try acceptanceGit(["remote", "add", "origin", remote.path], at: root)
    try acceptanceGit(["push", "--quiet", "origin", "main"], at: root)
    launchApplication(surface: "writing")
    select(
      "workspace-sidebar-sync",
      revealing: "repository-workspace"
    )

    let overviewIdentifiers = [
      "repository-workspace",
      "repository-primary-actions",
      "repository-action-select-folder",
      "repository-action-scan",
      "repository-action-import",
      "repository-action-data-management",
      "repository-action-open-images",
      "repository-next-action",
      "repository-section-summary",
      "repository-section-information",
      "repository-section-git-management",
      "repository-section-online-publish",
      "repository-section-auto-sync",
      "repository-section-local-preview",
      "repository-section-sync-plan",
      "repository-section-path-rules",
    ]
    revealByScrolling("repository-section-more-tools")
    let moreTools = application.disclosureTriangles["repository-section-more-tools"]
    clickScrollableControl(moreTools, in: element(identifier: "repository-workspace"))
    XCTAssertEqual(String(describing: moreTools.value ?? ""), "1")
    for identifier in overviewIdentifiers {
      revealByScrolling(identifier)
      assertUniqueIdentifier(identifier)
    }

    select(
      "repository-sidebar-stage-changes",
      revealing: "repository-section-remote-changes"
    )
    for identifier in [
      "repository-workspace",
      "repository-section-remote-changes",
      "repository-section-local-changes",
    ] {
      assertUniqueIdentifier(identifier)
    }

    select(
      "repository-sidebar-stage-history",
      revealing: "repository-section-release-history"
    )
    let historyIdentifiers = [
      "repository-section-release-history",
      "release-history-header",
      "release-history-action-queue",
      "release-history-records",
      "release-history-copy-ledger",
      "release-history-polling-copy-checklist",
      "release-history-polling-run-now",
    ]
    let releaseHistoryLayoutIdentifier = revealAnyByScrolling([
      "release-history-main-column",
      "release-history-narrow-content",
    ])
    if releaseHistoryLayoutIdentifier == "release-history-main-column" {
      assertUniqueIdentifier("release-history-main-column")
      revealByScrolling("release-history-deployment-column")
      assertUniqueIdentifier("release-history-deployment-column")
      XCTAssertEqual(elementCount(identifier: "release-history-narrow-content"), 0)
    } else if releaseHistoryLayoutIdentifier == "release-history-narrow-content" {
      assertUniqueIdentifier("release-history-narrow-content")
      XCTAssertEqual(elementCount(identifier: "release-history-main-column"), 0)
      XCTAssertEqual(elementCount(identifier: "release-history-deployment-column"), 0)
    }
    for identifier in historyIdentifiers {
      revealByScrolling(identifier)
      assertUniqueIdentifier(identifier)
    }
  }

  func testRepeatedWritingAndRepositoryNavigationRemainsResponsive() throws {
    let root = knowledgeLibraryRootURL.appendingPathComponent(
      "repository-fixture", isDirectory: true)
    let remote = knowledgeLibraryRootURL.appendingPathComponent("demo-owner/demo-site.git")
    for directory in [root, remote] {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    try acceptanceGit(["init", "--quiet", "--bare", "--initial-branch=main"], at: remote)
    try acceptanceGit(["init", "--quiet", "--initial-branch=main"], at: root)
    try acceptanceGit(["config", "user.name", "RepoPress UI Fixture"], at: root)
    try acceptanceGit(["config", "user.email", "fixture@example.invalid"], at: root)
    try Data("Repository navigation fixture\n".utf8).write(
      to: root.appendingPathComponent("README.md"))
    try acceptanceGit(["add", "README.md"], at: root)
    try acceptanceGit(["commit", "--quiet", "-m", "Navigation baseline"], at: root)
    try acceptanceGit(["remote", "add", "origin", remote.path], at: root)
    try acceptanceGit(["push", "--quiet", "origin", "main"], at: root)
    launchApplication(surface: "writing")

    for iteration in 1...3 {
      select("workspace-sidebar-sync", revealing: "repository-workspace")
      assertUniqueIdentifier("workspace-sidebar-sync")
      XCTAssertTrue(
        element(identifier: "repository-section-summary").waitForExistence(timeout: 5),
        "The repository overview did not remain responsive on pass \(iteration)."
      )

      select("workspace-sidebar-writing", revealing: "writing-draft-list")
      assertUniqueIdentifier("workspace-sidebar-writing")
      XCTAssertTrue(
        element(identifier: "writing-draft-list").waitForExistence(timeout: 5),
        "Writing did not become responsive again after repository pass \(iteration)."
      )
    }
  }

  func testArticleRepairReturnsToTheSameArticlePublishChecks() throws {
    launchApplication(surface: "writing")
    let windowID = application.windows.firstMatch.identifier
    let window = application.windows.matching(identifier: windowID).firstMatch
    let editor = window.descendants(matching: .any)
      .matching(identifier: "markdown-document-editor").firstMatch
    XCTAssertTrue(editor.waitForExistence(timeout: 10))
    let originalBody = try XCTUnwrap(editor.value as? String)

    showPublishChecks()
    let header = element(identifier: "publish-drawer-header")
    XCTAssertTrue(header.waitForExistence(timeout: 10))
    let metadataIssue = window.descendants(matching: .any).matching(
      NSPredicate(
        format: "identifier BEGINSWITH %@ AND (label CONTAINS %@ OR label CONTAINS %@)",
        "publish-readiness-action-", "编辑元数据", "修改时间"
      )
    ).firstMatch
    XCTAssertTrue(metadataIssue.waitForExistence(timeout: 10))
    clickVisibleDrawerControl(metadataIssue)
    XCTAssertTrue(element(identifier: "article-publish-repair-bar").waitForExistence(timeout: 10))
    XCTAssertEqual(editor.value as? String, originalBody)
    XCTAssertFalse(application.sheets.firstMatch.exists)

    element(identifier: "article-publish-repair-return").click()
    XCTAssertTrue(header.waitForExistence(timeout: 10))
    assertIdentifierDisappears("article-publish-repair-bar")
    XCTAssertEqual(editor.value as? String, originalBody)
    XCTAssertFalse(application.sheets.firstMatch.exists, "Returning must never start a publish.")
  }

  func testMinimumWindowPublishActionsOpenOneSheetAndCloseWithoutPublishing() throws {
    launchApplication(surface: "writing", screenshotContentSize: CGSize(width: 900, height: 620))
    let editor = element(identifier: "markdown-document-editor")
    XCTAssertTrue(editor.waitForExistence(timeout: 10))
    XCTAssertEqual(application.windows.firstMatch.frame.width, 900, accuracy: 1)
    let originalBody = try XCTUnwrap(editor.value as? String)
    let prepare = element(identifier: "workspace-prepare-publish")
    XCTAssertTrue(prepare.isEnabled)
    prepare.click()
    closePublishSheet()
    XCTAssertEqual(editor.value as? String, originalBody)
    application.typeKey("p", modifierFlags: [.option, .command])
    closePublishSheet()
    XCTAssertEqual(editor.value as? String, originalBody)
    showPublishChecks()
    XCTAssertTrue(
      element(identifier: "workspace-publish-inspector").waitForExistence(timeout: 10))
    assertUniqueIdentifier("publish-drawer-action-publish-current")
    assertUniqueIdentifier("publish-drawer-action-publish-all")
    element(identifier: "workspace-inspector-toggle").click()
    assertIdentifierDisappears("workspace-publish-inspector")
    XCTAssertEqual(editor.value as? String, originalBody)
  }

  func testMinimumWindowPublishRepairClosesItsSheetBeforeOpeningTheRepair() throws {
    launchApplication(surface: "writing", screenshotContentSize: CGSize(width: 900, height: 620))
    let editor = element(identifier: "markdown-document-editor")
    XCTAssertTrue(editor.waitForExistence(timeout: 10))
    XCTAssertEqual(application.windows.firstMatch.frame.width, 900, accuracy: 1)
    let originalBody = try XCTUnwrap(editor.value as? String)
    showPublishChecks()
    XCTAssertTrue(
      element(identifier: "workspace-publish-inspector").waitForExistence(timeout: 10))
    let metadataIssue = application.descendants(matching: .any).matching(
      NSPredicate(
        format: "identifier BEGINSWITH %@ AND (label CONTAINS %@ OR label CONTAINS %@)",
        "publish-readiness-action-", "编辑元数据", "修改时间"
      )
    ).firstMatch
    XCTAssertTrue(metadataIssue.waitForExistence(timeout: 10))
    clickVisibleDrawerControl(metadataIssue)
    assertIdentifierDisappears("workspace-publish-inspector")
    XCTAssertTrue(element(identifier: "article-publish-repair-bar").waitForExistence(timeout: 10))
    XCTAssertTrue(element(identifier: "article-inspector").waitForExistence(timeout: 10))
    XCTAssertFalse(application.sheets.firstMatch.exists)
    element(identifier: "article-publish-repair-return").click()
    XCTAssertTrue(
      element(identifier: "workspace-publish-inspector").waitForExistence(timeout: 10))
    element(identifier: "workspace-inspector-toggle").click()
    assertIdentifierDisappears("workspace-publish-inspector")
    XCTAssertEqual(editor.value as? String, originalBody)
  }

  func testMinimumWindowPublishSheetClosesWithoutPublishing() throws {
    launchApplication(
      surface: "sync-api-publish", screenshotContentSize: CGSize(width: 900, height: 620))
    let window = application.windows.firstMatch
    XCTAssertEqual(window.frame.width, 900, accuracy: 1)
    select("workspace-sidebar-writing", revealing: "markdown-document-editor", in: window)
    application.typeKey("s", modifierFlags: [.control, .command])
    let article = writingDraftRow(title: "RepoPress Studio 发布流程", in: window)
    XCTAssertTrue(article.waitForExistence(timeout: 10))
    article.click()
    let editor = element(identifier: "markdown-document-editor")
    let originalBody = try XCTUnwrap(editor.value as? String)
    let articlePublish = element(identifier: "workspace-prepare-publish")
    XCTAssertTrue(articlePublish.waitForExistence(timeout: 10))
    XCTAssertTrue(articlePublish.isEnabled)
    articlePublish.click()
    closePublishSheet()
    select("workspace-sidebar-sync", revealing: "repository-workspace", in: window)
    let repositoryPublishMenu = element(identifier: "workspace-publish-menu")
    XCTAssertTrue(repositoryPublishMenu.waitForExistence(timeout: 10))
    XCTAssertFalse(element(identifier: "workspace-prepare-publish").exists)
    XCTAssertFalse(application.sheets.firstMatch.exists)
    select("workspace-sidebar-writing", revealing: "markdown-document-editor", in: window)
    XCTAssertEqual(editor.value as? String, originalBody)
  }

  /// Both publish actions run end to end against a real repository whose
  /// origin is a bare repository inside this test's own data directory, so
  /// nothing can reach a hosted site or the user's articles.
  func testPublishThisAndPublishAllConfirmationsCancelWithoutPublishing() throws {
    try runPublishAcceptance(confirmPublication: false)
  }

  func testPublishThisAndPublishAllPushOnlyToTheTestOwnedRemote() throws {
    try runPublishAcceptance(confirmPublication: true)
  }

  func testAheadHistoryCanReviewSingleAndAllWithoutPublishing() throws {
    try runPublishAcceptance(confirmPublication: false, aheadCount: 5)
  }

  private func runPublishAcceptance(confirmPublication: Bool, aheadCount: Int = 0) throws {
    let root = knowledgeLibraryRootURL.appendingPathComponent(
      "repository-fixture", isDirectory: true)
    // The bare remote's owner/name match the demo site's repository identity.
    let remote = knowledgeLibraryRootURL.appendingPathComponent(
      "demo-owner/demo-site.git", isDirectory: true)
    for directory in [root, remote] {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    try acceptanceGit(["init", "--quiet", "--initial-branch=main"], at: root)
    try acceptanceGit(["config", "user.name", "RepoPress Acceptance"], at: root)
    try acceptanceGit(["config", "user.email", "acceptance@example.invalid"], at: root)
    try Data("Publish acceptance fixture\n".utf8).write(
      to: root.appendingPathComponent("README.md"))
    try acceptanceGit(["add", "README.md"], at: root)
    try acceptanceGit(["commit", "--quiet", "-m", "Acceptance baseline"], at: root)
    // Seed a local-only bare origin without executing any push command.
    try acceptanceGit(["clone", "--quiet", "--bare", root.path, remote.path], at: root)
    try acceptanceGit(["remote", "add", "origin", remote.path], at: root)
    try acceptanceGit(["fetch", "--quiet", "origin"], at: root)
    let origin = try acceptanceGit(["remote", "get-url", "--push", "origin"], at: root)
    XCTAssertTrue(origin.hasPrefix(knowledgeLibraryRootURL.path + "/"), origin)
    let remoteBaseline = try acceptanceGit(["rev-parse", "HEAD"], at: root)
    for index in 0..<aheadCount {
      try acceptanceGit(
        ["commit", "--allow-empty", "-m", "Reviewed local history \(index)"], at: root)
    }
    let baseline = try acceptanceGit(["rev-parse", "HEAD"], at: root)

    application.launchEnvironment["PERSONAL_SITE_PUBLISHER_UI_TEST_NO_DEPLOYMENT"] = "1"
    launchApplication(surface: "writing")
    let window = application.windows.firstMatch
    XCTAssertTrue(element(identifier: "markdown-document-editor").waitForExistence(timeout: 10))
    // The demo fixture writes a Zola config, but this runner's PATH has no
    // trusted Zola, so the site build gate would refuse every publish. That
    // gate has its own unit tests; here it is skipped for want of a config.
    try? FileManager.default.removeItem(at: root.appendingPathComponent("config.toml"))
    // A file outside every article must stay local until 发布全部.
    let theme = root.appendingPathComponent("static/acceptance-theme.css")
    try FileManager.default.createDirectory(
      at: theme.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("body { color: #222; }\n".utf8).write(to: theme)

    if !writingDraftRow(title: "RepoPress Studio 发布流程", in: window).waitForExistence(timeout: 5) {
      application.typeKey("s", modifierFlags: [.control, .command])
    }
    // The list may re-render while the demo fixture settles; resolve the row
    // again for each attempt instead of clicking a stale snapshot.
    var selectedArticle = false
    for _ in 0..<3 where !selectedArticle {
      application.activate()
      let article = writingDraftRow(title: "RepoPress Studio 发布流程", in: window)
      guard article.waitForExistence(timeout: 10), article.isHittable else { continue }
      article.click()
      let path = element(identifier: "markdown-article-path-menu")
      selectedArticle =
        XCTWaiter.wait(
          for: [
            XCTNSPredicateExpectation(
              predicate: NSPredicate(
                format: "value CONTAINS %@", "repopress-studio-publishing-flow"),
              object: path)
          ], timeout: 5) == .completed
    }
    XCTAssertTrue(selectedArticle, "The demo article must open before publishing it.")

    element(identifier: "workspace-prepare-publish").click()
    let scopedConfirmation = element(identifier: "publish-worktree-confirmation")
    XCTAssertTrue(scopedConfirmation.waitForExistence(timeout: 60))
    XCTAssertTrue(element(identifier: "publish-worktree-article-summary").exists)
    let targetURL = element(identifier: "publish-worktree-target-url")
    XCTAssertTrue(targetURL.exists)
    let targetURLText =
      (targetURL.value as? String).flatMap { $0.isEmpty ? nil : $0 } ?? targetURL.label
    XCTAssertTrue(targetURLText.contains("待配置"), targetURL.debugDescription)
    XCTAssertTrue(element(identifier: "publish-worktree-content-summary").exists)
    let scopedSummary = element(identifier: "publish-worktree-summary")
    let scopeText = aheadCount > 0 ? "当前未提交文件仍只限于这篇文章" : "只提交这篇文章"
    let scopeDescription = scopedSummary.descendants(matching: .any).matching(
      NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", scopeText, scopeText)
    ).firstMatch
    XCTAssertTrue(scopeDescription.waitForExistence(timeout: 5), scopedSummary.debugDescription)
    let scopedFiles = element(identifier: "publish-worktree-file-list-details")
    XCTAssertTrue(scopedFiles.waitForExistence(timeout: 10))
    clickScrollableControl(
      scopedFiles, in: scopedConfirmation.descendants(matching: .scrollView).firstMatch,
      disclosureLeadingInset: 26)
    if String(describing: scopedFiles.value ?? "") != "1" {
      let screenshot = XCTAttachment(screenshot: application.screenshot())
      screenshot.name = "publish-files-disclosure-not-expanded"
      screenshot.lifetime = .keepAlways
      add(screenshot)
      let hierarchy = XCTAttachment(string: application.debugDescription)
      hierarchy.name = "publish-files-disclosure-hierarchy"
      hierarchy.lifetime = .keepAlways
      add(hierarchy)
    }
    XCTAssertEqual(String(describing: scopedFiles.value ?? ""), "1")
    let fileReview = element(identifier: "publish-worktree-file-review")
    XCTAssertTrue(fileReview.waitForExistence(timeout: 10))
    let articlePath = fileReview.descendants(matching: .any).matching(
      NSPredicate(
        format: "label CONTAINS %@ OR value CONTAINS %@",
        "repopress-studio-publishing-flow", "repopress-studio-publishing-flow")
    ).firstMatch
    XCTAssertNotNil(
      scrollToReveal(
        [articlePath], in: scopedConfirmation.descendants(matching: .scrollView).firstMatch,
        window: window, maxSteps: 8), fileReview.debugDescription)
    attachWindowScreenshot(named: "publish-this-confirmation-no-publish")
    let cancel = scopedConfirmation.buttons["取消"]
    XCTAssertTrue(cancel.waitForExistence(timeout: 5))
    cancel.click()
    assertIdentifierDisappears("publish-worktree-confirmation")
    XCTAssertEqual(try acceptanceGit(["rev-parse", "HEAD"], at: root), baseline)
    XCTAssertEqual(try acceptanceGit(["rev-parse", "refs/heads/main"], at: remote), remoteBaseline)
    XCTAssertTrue(
      try acceptanceGit(["status", "--porcelain", "--untracked-files=all"], at: root)
        .contains("static/acceptance-theme.css"))

    if !confirmPublication {
      attachWindowScreenshot(named: "publish-this-cancelled")
      openPublishAllFromToolbarMenu()
      let allConfirmation = element(identifier: "publish-worktree-confirmation")
      XCTAssertTrue(allConfirmation.waitForExistence(timeout: 60))
      let title = allConfirmation.descendants(matching: .any).matching(
        NSPredicate(format: "value == %@ OR label == %@", "发布全部变更", "发布全部变更")
      ).firstMatch
      XCTAssertTrue(title.waitForExistence(timeout: 5))
      if aheadCount > 0 {
        let history = element(identifier: "publish-worktree-history-acknowledgement")
        XCTAssertTrue(history.waitForExistence(timeout: 5))
        XCTAssertFalse(element(identifier: "publish-worktree-confirm").isEnabled)
        clickScrollableControl(
          history, in: allConfirmation.descendants(matching: .scrollView).firstMatch)
      }
      XCTAssertTrue(element(identifier: "publish-worktree-confirm").isEnabled)
      attachWindowScreenshot(named: "publish-all-confirmation-no-publish")
      allConfirmation.buttons["取消"].click()
      assertIdentifierDisappears("publish-worktree-confirmation")
      XCTAssertEqual(try acceptanceGit(["rev-parse", "HEAD"], at: root), baseline)
      XCTAssertEqual(
        try acceptanceGit(["rev-parse", "refs/heads/main"], at: remote), remoteBaseline)
      XCTAssertTrue(try acceptanceGit(["diff", "--cached", "--name-only"], at: root).isEmpty)
      return
    }

    element(identifier: "workspace-prepare-publish").click()
    let articleCommit = try confirmPublishAndAttachEvidence(
      name: "publish-this", expectedTitle: "发布这篇文章", root: root, remote: remote)
    XCTAssertNotEqual(articleCommit, baseline)
    let articlePaths = try acceptanceGit(
      ["diff", "--name-only", baseline, articleCommit], at: root)
    XCTAssertTrue(
      // The demo article's dated folder follows its publish date.
      articlePaths.contains("/repopress-studio-publishing-flow.md"),
      articlePaths)
    XCTAssertFalse(articlePaths.contains("acceptance-theme.css"), articlePaths)
    XCTAssertTrue(
      try acceptanceGit(["status", "--porcelain", "--untracked-files=all"], at: root)
        .contains("static/acceptance-theme.css"),
      "Publishing one article must leave other changes uncommitted.")

    openPublishAllFromToolbarMenu()
    let allCommit = try confirmPublishAndAttachEvidence(
      name: "publish-all", expectedTitle: "发布全部变更", root: root, remote: remote)
    XCTAssertTrue(
      try acceptanceGit(["diff", "--name-only", articleCommit, allCommit], at: root)
        .contains("static/acceptance-theme.css"))
    XCTAssertTrue(
      try acceptanceGit(["status", "--porcelain", "--untracked-files=all"], at: root).isEmpty)
    let evidence = XCTAttachment(
      string: """
        Test-owned repository: \(root.path)
        Test-owned bare origin: \(origin)
        Baseline: \(baseline)
        发布这篇 commit: \(articleCommit) (\(articlePaths.replacingOccurrences(of: "\n", with: ", ")))
        发布全部 commit: \(allCommit)
        Remote main after both: \(try acceptanceGit(["rev-parse", "refs/heads/main"], at: remote))
        """)
    evidence.name = "publish-actions-git-evidence"
    evidence.lifetime = .keepAlways
    add(evidence)
  }

  private func openPublishAllFromToolbarMenu() {
    let menu = element(identifier: "workspace-publish-menu")
    XCTAssertTrue(menu.waitForExistence(timeout: 10))
    menu.click()
    let item = menu.menuItems["发布全部…"].firstMatch
    XCTAssertTrue(item.waitForExistence(timeout: 5))
    item.click()
  }

  /// Confirms the open publish sheet, waits for its outcome, and returns the
  /// pushed commit after checking the test-owned remote received exactly it.
  private func confirmPublishAndAttachEvidence(
    name: String, expectedTitle: String, root: URL, remote: URL
  ) throws -> String {
    let confirmation = element(identifier: "publish-worktree-confirmation")
    XCTAssertTrue(
      confirmation.waitForExistence(timeout: 60),
      "\(name) must open its confirmation: \(application.debugDescription)")
    // SwiftUI exposes Text content as the static text's value on macOS.
    let title = confirmation.descendants(matching: .any).matching(
      NSPredicate(format: "value == %@ OR label == %@", expectedTitle, expectedTitle)
    ).firstMatch
    XCTAssertTrue(title.waitForExistence(timeout: 5), expectedTitle)
    attachWindowScreenshot(named: "\(name)-confirmation")
    let confirm = element(identifier: "publish-worktree-confirm")
    XCTAssertTrue(confirm.isEnabled)
    confirm.click()
    let outcome = element(identifier: "publish-outcome")
    XCTAssertTrue(outcome.waitForExistence(timeout: 90), "\(name) must report its outcome.")
    let message = element(identifier: "publish-outcome-message")
    let messageText = (message.value as? String).flatMap { $0.isEmpty ? nil : $0 } ?? message.label
    XCTAssertTrue(messageText.contains("Git 推送已确认"), messageText)
    if name == "publish-this" {
      let trackingStatus = element(identifier: "publish-outcome-tracking-status")
      XCTAssertTrue(trackingStatus.waitForExistence(timeout: 10), name)
      let trackingStatusText =
        (trackingStatus.value as? String).flatMap {
          $0.isEmpty ? nil : $0
        } ?? trackingStatus.label
      XCTAssertEqual(trackingStatusText, "已推送，尚未确认上线", trackingStatus.debugDescription)
      let trackingMessage = element(identifier: "publish-outcome-tracking-message")
      XCTAssertTrue(trackingMessage.waitForExistence(timeout: 10), name)
      let trackingMessageText =
        (trackingMessage.value as? String).flatMap {
          $0.isEmpty ? nil : $0
        } ?? trackingMessage.label
      XCTAssertEqual(trackingMessageText, "先补齐 站点 URL 或状态端点 URL。")
      assertUniqueIdentifier("publish-outcome-tracking-progress")
    }
    attachWindowScreenshot(named: "\(name)-outcome")
    element(identifier: "publish-outcome-done").click()
    assertIdentifierDisappears("publish-outcome")
    let head = try acceptanceGit(["rev-parse", "HEAD"], at: root)
    if name == "publish-this" {
      let publishedPaths = try acceptanceGit(["show", "--format=", "--name-only", head], at: root)
      let articlePath = try XCTUnwrap(
        publishedPaths.split(separator: "\n").first {
          $0.hasSuffix("/repopress-studio-publishing-flow.md")
        }.map(String.init))
      select("workspace-sidebar-sync", revealing: "repository-sidebar-stage-history")
      select("repository-sidebar-stage-history", revealing: "repository-section-release-history")
      let actionQueue = element(identifier: "release-history-action-queue")
      XCTAssertTrue(actionQueue.waitForExistence(timeout: 10))
      let staleLocalAction = actionQueue.descendants(matching: .any).matching(
        NSPredicate(
          format: "(label CONTAINS %@ OR value CONTAINS %@)",
          "提交本地写入：RepoPress Studio 发布流程", "提交本地写入：RepoPress Studio 发布流程")
      ).firstMatch
      XCTAssertFalse(
        staleLocalAction.exists, "The confirmed article push must retire its local action.")
      attachWindowScreenshot(named: "publish-this-action-queue")
      XCTAssertTrue(
        revealReleaseTracking(
          commitSHA: head,
          articlePath: articlePath),
        "The release history must expose tracking for this article and commit \(head)."
      )
      select("workspace-sidebar-writing", revealing: "markdown-document-editor")
    }
    XCTAssertEqual(try acceptanceGit(["rev-parse", "refs/heads/main"], at: remote), head)
    return head
  }

  private func attachWindowScreenshot(named name: String) {
    let screenshot = XCTAttachment(screenshot: application.windows.firstMatch.screenshot())
    screenshot.name = name
    screenshot.lifetime = .keepAlways
    add(screenshot)
  }

  /// Release history is date ordered and can lazy-load older cards. Find the
  /// record by its own commit/article metadata before asserting its tracking view.
  private func revealReleaseTracking(commitSHA: String, articlePath: String) -> Bool {
    let window = application.windows.firstMatch
    let scrollContainer = repositoryScrollContainer(in: window)
    let commitPrefix = String(commitSHA.prefix(8))
    for _ in 0..<32 {
      let records = application.descendants(matching: .any).matching(
        NSPredicate(
          format: "identifier MATCHES %@",
          "release-record-[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}")
      ).allElementsBoundByIndex
      for record in records {
        // Debug descriptions may truncate long metadata values. Match the
        // actual AX text inside this exact record, including its full path.
        let metadata = record.descendants(matching: .any)
        let commit = metadata.matching(
          NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", commitPrefix, commitPrefix)
        ).firstMatch
        let article = metadata.matching(
          NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", articlePath, articlePath)
        ).firstMatch
        guard commit.exists, article.exists else { continue }
        let tracking = record.descendants(matching: .any)
          .matching(identifier: "release-article-publish-tracking").firstMatch
        guard tracking.exists else { continue }
        let status = tracking.descendants(matching: .any)
          .matching(identifier: "release-article-publish-tracking-status").firstMatch
        let message = tracking.descendants(matching: .any)
          .matching(identifier: "release-article-publish-tracking-message").firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 5), record.debugDescription)
        XCTAssertTrue(message.waitForExistence(timeout: 5), record.debugDescription)
        XCTAssertEqual(axText(status), "已推送，尚未确认上线")
        XCTAssertFalse(axText(message).isEmpty)
        guard
          scrollToReveal([status], in: scrollContainer, window: window, maxSteps: 12) != nil
        else { continue }
        let viewport = window.frame.intersection(scrollContainer.frame).insetBy(dx: 4, dy: 12)
        for _ in 0..<4 {
          let progressFrame = status.frame.union(message.frame)
          if viewport.contains(progressFrame) { break }
          let delta =
            progressFrame.maxY > viewport.maxY
            ? -(progressFrame.maxY - viewport.maxY + 24)
            : viewport.minY - progressFrame.minY + 24
          scrollContainer.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .scroll(byDeltaX: 0, deltaY: delta)
        }
        XCTAssertTrue(viewport.contains(status.frame.union(message.frame)))
        attachWindowScreenshot(named: "publish-this-tracking-in-history")
        return true
      }
      application.activate()
      scrollContainer.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        .scroll(byDeltaX: 0, deltaY: -280)
    }
    return false
  }

  private func axText(_ element: XCUIElement) -> String {
    let value = (element.value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
    if let value, !value.isEmpty { return value }
    return element.label.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  func testPublishChecksShowTheArticleChecksAndBothPublishActions() throws {
    launchApplication(surface: "sync-api-publish")
    XCTAssertTrue(element(identifier: "repository-workspace").waitForExistence(timeout: 10))
    select(
      "workspace-sidebar-writing", revealing: "markdown-document-editor",
      in: application.windows.firstMatch)
    // This fixture may already show the checks. Avoid opening a redundant
    // native menu whose popup AX tree is intermittently unavailable to XCTest.
    if !element(identifier: "publish-drawer-header").exists {
      showPublishChecks()
    }
    assertUniqueIdentifier("publish-drawer-header")
    assertUniqueIdentifier("article-publication-status")
    let publicationStatus = element(identifier: "article-publication-status")
    XCTAssertEqual(
      XCTWaiter.wait(
        for: [
          XCTNSPredicateExpectation(
            predicate: NSPredicate(
              format: "label == %@ OR value == %@",
              "已推送，尚未确认上线", "已推送，尚未确认上线"),
            object: publicationStatus)
        ], timeout: 5),
      .completed
    )
    XCTAssertEqual(element(identifier: "workspace-prepare-publish").label, "发布这篇")
    let optionalToggle = element(identifier: "publish-drawer-optional-improvements-toggle")
    XCTAssertTrue(optionalToggle.waitForExistence(timeout: 5))
    XCTAssertEqual(optionalToggle.value as? String, "已收起")
    XCTAssertFalse(element(identifier: "publish-drawer-optional-improvements-items").exists)
    for expectedValue in ["已展开", "已收起"] {
      optionalToggle.click()
      XCTAssertEqual(
        XCTWaiter.wait(
          for: [
            XCTNSPredicateExpectation(
              predicate: NSPredicate(format: "value == %@", expectedValue), object: optionalToggle)
          ], timeout: 5),
        .completed
      )
      XCTAssertEqual(
        element(identifier: "publish-drawer-optional-improvements-items").exists,
        expectedValue == "已展开")
    }
    for identifier in [
      "publish-drawer-readiness-checklist",
      "publish-drawer-action-publish-current",
      "publish-drawer-action-publish-all",
    ] {
      assertUniqueIdentifier(identifier)
    }
    let primaryAction = element(identifier: "publish-drawer-action-publish-current")
    let checksScroll = element(identifier: "publish-drawer-scroll-content")
    XCTAssertGreaterThanOrEqual(
      primaryAction.frame.minY, checksScroll.frame.maxY,
      "Both publish actions stay in the fixed footer below the scrolling checks."
    )
    XCTAssertFalse(application.sheets.firstMatch.exists, "Showing checks never starts a publish.")
    let checks = element(identifier: "workspace-publish-inspector")
    for removedTitle in ["发布账户", "变更内容", "高级发布方式", "保存到本地", "分支管理", "部署"] {
      XCTAssertFalse(
        checks.descendants(matching: .staticText)[removedTitle].exists,
        "\(removedTitle) must stay out of the publish checks panel.")
    }
    let screenshot = XCTAttachment(screenshot: application.windows.firstMatch.screenshot())
    screenshot.name = "publish-checks-panel"
    screenshot.lifetime = .keepAlways
    add(screenshot)
  }

  func testAdvancedMetadataCanBeReachedByVisibleInspectorControls() throws {
    launchApplication(surface: "writing", screenshotContentSize: CGSize(width: 1440, height: 900))
    XCTAssertTrue(element(identifier: "markdown-document-editor").waitForExistence(timeout: 10))
    let tabs = element(identifier: "workspace-inspector-tabs")
    if !tabs.exists {
      element(identifier: "workspace-inspector-toggle").click()
    }
    XCTAssertTrue(tabs.waitForExistence(timeout: 5))
    tabs.radioButtons["信息"].click()
    let inspector = element(identifier: "article-inspector")
    XCTAssertTrue(inspector.waitForExistence(timeout: 5))
    let advanced = element(identifier: "article-metadata-advanced")
    XCTAssertTrue(advanced.waitForExistence(timeout: 5))
    let slug = inspector.textFields["文章固定链接"]
    XCTAssertFalse(slug.exists)
    XCTAssertFalse(element(identifier: "article-publish-reminder").exists)
    let disclosure = advanced.disclosureTriangles["高级"].firstMatch
    XCTAssertTrue(disclosure.waitForExistence(timeout: 5))
    clickScrollableControl(disclosure, in: inspector, disclosureLeadingInset: 26)
    XCTAssertTrue(slug.waitForExistence(timeout: 5))
    XCTAssertTrue(slug.isEnabled)
    XCTAssertTrue(element(identifier: "article-publish-reminder").waitForExistence(timeout: 5))
    let originalSlug = slug.value as? String
    let screenshot = XCTAttachment(screenshot: application.windows.firstMatch.screenshot())
    screenshot.name = "advanced-metadata-visible-click-route"
    screenshot.lifetime = .keepAlways
    add(screenshot)
    clickScrollableControl(disclosure, in: inspector, disclosureLeadingInset: 26)
    assertDisappears(slug)
    assertDisappears(element(identifier: "article-publish-reminder"))
    clickScrollableControl(disclosure, in: inspector, disclosureLeadingInset: 26)
    XCTAssertTrue(slug.waitForExistence(timeout: 5))
    XCTAssertEqual(slug.value as? String, originalSlug)
  }

  func testMenuMutationsAndMainWindowRecoveryRemainStable() throws {
    launchApplication(
      surface: "writing",
      additionalLaunchArguments: [
        "-AppleLanguages", "(en)",
        "-AppleLocale", "en_US",
      ]
    )
    application.activate()

    for iteration in 0..<12 {
      application.typeKey(.escape, modifierFlags: [])
      guard
        let fileMenuItem = waitForHittableElement(
          timeout: 15,
          query: {
            application.menuBars.menuBarItems.matching(identifier: "File")
          })
      else {
        XCTFail("File was unavailable during menu stress iteration \(iteration).")
        return
      }
      fileMenuItem.click()
      let fileMenu = fileMenuItem.menus.firstMatch
      guard fileMenu.waitForExistence(timeout: 5) else {
        XCTFail("File did not open during menu stress iteration \(iteration).")
        return
      }
      guard
        let siteRepositoryItem = waitForHittableElement(
          timeout: 5,
          query: {
            application.menuItems.matching(identifier: "Site Repository")
          })
      else {
        XCTFail("Site Repository was unavailable during menu stress iteration \(iteration).")
        return
      }
      siteRepositoryItem.click()

      let siteRepositoryMenu = siteRepositoryItem.menus.firstMatch
      guard siteRepositoryMenu.waitForExistence(timeout: 5) else {
        XCTFail("Site Repository did not open during iteration \(iteration).")
        return
      }
      guard
        let copyCommand = waitForHittableElement(
          timeout: 5,
          query: {
            application.menuItems.matching(identifier: "Copy Suggested Sync Commands")
          })
      else {
        XCTFail("Copy Suggested Sync Commands was unavailable during iteration \(iteration).")
        return
      }
      copyCommand.click()
      XCTAssertNotEqual(
        application.state,
        .notRunning,
        "The app terminated during menu mutation iteration \(iteration)."
      )
    }

    for iteration in 0..<3 {
      let mainWindow = application.windows.firstMatch
      XCTAssertTrue(
        mainWindow.waitForExistence(timeout: 10),
        "The main window was unavailable before recovery iteration \(iteration)."
      )
      let closeButton = mainWindow.buttons[XCUIIdentifierCloseWindow]
      XCTAssertTrue(closeButton.waitForExistence(timeout: 5))
      closeButton.click()

      application.typeKey(.escape, modifierFlags: [])
      guard
        let windowMenuItem = waitForHittableElement(
          timeout: 5,
          query: {
            application.menuBars.menuBarItems.matching(identifier: "Window")
          })
      else {
        XCTFail("Window was unavailable during recovery iteration \(iteration).")
        return
      }
      windowMenuItem.click()
      let windowMenu = windowMenuItem.menus.firstMatch
      guard windowMenu.waitForExistence(timeout: 5) else {
        XCTFail("Window did not open during recovery iteration \(iteration).")
        return
      }
      guard
        let reopenItem = waitForHittableElement(
          timeout: 5,
          query: {
            application.menuItems.matching(identifier: "Show RepoPress Studio")
          })
      else {
        XCTFail("Show RepoPress Studio was unavailable during recovery iteration \(iteration).")
        return
      }
      XCTAssertEqual(
        windowMenu.menuItems.matching(identifier: "Show RepoPress Studio").count,
        1,
        "The recovery command must remain unique."
      )
      reopenItem.click()

      let reopenDeadline = Date().addingTimeInterval(10)
      while !application.windows.firstMatch.isHittable, Date() < reopenDeadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
      }
      XCTAssertTrue(
        application.windows.firstMatch.isHittable,
        "The main window did not recover during iteration \(iteration)."
      )
      XCTAssertNotEqual(application.state, .notRunning)
    }
  }
}
