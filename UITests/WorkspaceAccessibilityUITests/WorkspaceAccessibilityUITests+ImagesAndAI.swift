import AppKit
import Foundation
import XCTest
import XCUIAutomation

extension WorkspaceAccessibilityUITests {
  func testResourceReviewKeepsUnreferencedAssetsUnselectedAndProtectsStylesheetUses() throws {
    let fixture = try makeImageBatchRepository()
    let root = knowledgeLibraryRootURL.appendingPathComponent(
      "repository-fixture", isDirectory: true)
    let cssOnly = root.appendingPathComponent("static/images/batch-ui/css-only.png")
    try fixture.imageData.write(to: cssOnly)
    try ".hero { background: url('/images/batch-ui/css-only.png'); }".write(
      to: root.appendingPathComponent("theme.css"), atomically: true, encoding: .utf8)
    launchApplication(surface: "writing")
    select("workspace-sidebar-images", revealing: "repository-image-search")
    let imageFolder = application.buttons.matching(
      NSPredicate(format: "identifier BEGINSWITH %@", "repository-image-folder-")
    ).firstMatch
    XCTAssertTrue(imageFolder.waitForExistence(timeout: 45))
    let maintenance = application.buttons.matching(
      NSPredicate(format: "label IN %@", ["打开资源维护", "Open resource maintenance"])
    ).firstMatch
    XCTAssertTrue(maintenance.waitForExistence(timeout: 10))
    maintenance.click()

    // Broken links can be the initial filter. Select the cleanup scope
    // explicitly and verify that only the genuinely unused image is offered.
    let candidates = element(identifier: "asset-manager-tile-orphaned")
    XCTAssertTrue(candidates.waitForExistence(timeout: 15))
    XCTAssertEqual(String(describing: candidates.value ?? ""), "1")
    candidates.click()
    let unreferenced = element(
      identifier: "asset-manager-item-static-images-batch-ui-unregistered.png")
    XCTAssertTrue(unreferenced.waitForExistence(timeout: 15))
    let cleanup = element(identifier: "asset-manager-cleanup")
    XCTAssertFalse(cleanup.isEnabled)
    XCTAssertFalse(
      element(identifier: "asset-manager-item-static-images-batch-ui-css-only.png").exists,
      "An asset referenced by a stylesheet must not be offered as a cleanup candidate.")
    unreferenced.click()
    XCTAssertTrue(cleanup.isEnabled, "Selecting the candidate should enable cleanup review.")
    XCTAssertEqual(try Data(contentsOf: cssOnly), fixture.imageData)
  }

  func testImageWorkbenchIdentifiersRemainUniqueAndDoNotOverrideChildControls() throws {
    launchApplication(surface: "writing")
    select("workspace-sidebar-images", revealing: "repository-image-search")

    // SwiftUI coalesces single-child accessibility containers. Verify the
    // workbench and its actual controls, rather than intermediate view wrappers.
    for identifier in [
      "image-workbench",
      "repository-image-folder-search", "repository-image-search",
      "repository-image-display-mode", "repository-image-process-selection",
    ] {
      assertUniqueIdentifier(identifier)
    }
    select("image-sidebar-stage-overview", revealing: "image-workbench-overview")

    for identifier in [
      "workspace-quick-search",
      "image-sidebar-stage-navigation",
      "image-sidebar-stage-overview",
      "image-sidebar-stage-resources",
      "image-workbench",
      "image-workbench-open-folder",
      "image-workbench-open-writing",
      "image-workbench-refresh",
      "image-workbench-overview",
      "image-workbench-actions",
      "image-action-fill-metadata",
      "image-action-optimize-jpeg",
      "image-action-convert-webp",
      "image-action-optimize-svg",
      "image-action-resize-large-images",
    ] {
      assertUniqueIdentifier(identifier)
    }
    XCTAssertFalse(
      element(identifier: "workspace-quick-search-field").exists,
      "The image workspace must not expose an article search field that cannot return image results."
    )

    select(
      "image-sidebar-stage-resources",
      revealing: "repository-image-search"
    )
    for identifier in [
      "image-workbench",
      "repository-image-search",
      "repository-image-process-selection",
    ] {
      assertUniqueIdentifier(identifier)
    }
  }

  func testImageBatchPreviewCancelsAndAppliesOnlyCheckedImages() throws {
    let fixture = try makeImageBatchRepository()
    application.launchEnvironment["PERSONAL_SITE_PUBLISHER_SCREENSHOT_PERSISTENCE_ROOT"] =
      screenshotRuntimeRootURL.appendingPathComponent("workbench", isDirectory: true).path
    launchApplication(surface: "writing")
    // Demo seeding points at this repository but does not import new files.
    // Use the real discovery flow to register the fixture's image references.
    showSettingsWindow()
    assertIdentifierExists("settings-content")
    let settings = currentSettingsWindow()
    select(
      "settings-tab-defaultRules", revealing: "repository-draft-discovery-scan-now", in: settings)
    let scan = settings.buttons
      .matching(identifier: "repository-draft-discovery-scan-now").firstMatch
    XCTAssertTrue(scan.isEnabled)
    clickScrollableControl(scan, in: settings.scrollViews["default-rule-settings"])
    // Startup discovery may have imported the fixture before this manual scan.
    let discoveryFinished = settings.staticTexts.matching(
      NSPredicate(
        format: "label CONTAINS %@ OR value CONTAINS %@ OR label CONTAINS %@ OR value CONTAINS %@",
        "已发现并加入工作台", "已发现并加入工作台", "扫描完成，没有发现", "扫描完成，没有发现"
      )
    ).firstMatch
    XCTAssertTrue(discoveryFinished.waitForExistence(timeout: 30))
    settings.typeKey("w", modifierFlags: [.command])
    let search = element(identifier: "writing-draft-search")
    XCTAssertTrue(search.waitForExistence(timeout: 10))
    search.click()
    pasteLiteral("Image batch fixture")
    let article = writingDraftRow(title: "Image batch fixture", in: application.windows.firstMatch)
    XCTAssertTrue(article.waitForExistence(timeout: 30))
    article.click()
    select("workspace-sidebar-images", revealing: "repository-image-grid")

    let selectedImage = application.buttons.matching(
      NSPredicate(
        format: "identifier BEGINSWITH %@ AND label == %@",
        "repository-image-tile-", "selected.png"
      )
    ).firstMatch
    XCTAssertTrue(selectedImage.waitForExistence(timeout: 15))
    selectedImage.click()
    application.typeKey("a", modifierFlags: [.command])
    let originalArticle = try Data(contentsOf: fixture.article)

    func openPreview() {
      let processMenu = application.menuButtons
        .matching(identifier: "repository-image-process-selection").firstMatch
      XCTAssertTrue(processMenu.waitForExistence(timeout: 10))
      for _ in 0..<3 {
        processMenu.click()
        let fillMetadata = processMenu.menuItems["补全 alt/caption"].firstMatch
        if fillMetadata.waitForExistence(timeout: 2) {
          activateOpenMenuItem(fillMetadata, in: processMenu)
        }
        if element(identifier: "image-batch-preview").waitForExistence(timeout: 3) {
          break
        }
      }
      XCTAssertTrue(element(identifier: "image-batch-preview").waitForExistence(timeout: 10))
    }

    openPreview()
    let preview = element(identifier: "image-batch-preview")
    let affectedImages = preview.descendants(matching: .checkBox).matching(
      NSPredicate(format: "identifier BEGINSWITH %@", "image-batch-preview-item-")
    )
    XCTAssertEqual(affectedImages.count, 2)
    let exclusions = element(identifier: "image-batch-preview-excluded")
    XCTAssertTrue(exclusions.exists)
    XCTAssertTrue(((exclusions.value as? String) ?? exclusions.label).contains("1"))
    let screenshot = XCTAttachment(screenshot: application.windows.firstMatch.screenshot())
    screenshot.name = "Image batch preview with one unregistered file excluded"
    screenshot.lifetime = .keepAlways
    add(screenshot)

    element(identifier: "image-batch-preview-cancel").click()
    XCTAssertEqual(
      XCTWaiter.wait(
        for: [
          XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"), object: preview)
        ],
        timeout: 10
      ), .completed
    )
    XCTAssertEqual(try Data(contentsOf: fixture.article), originalArticle)

    openPreview()
    let reopenedPreview = element(identifier: "image-batch-preview")
    let confirm = element(identifier: "image-batch-preview-confirm")
    element(identifier: "image-batch-preview-exclude-all").click()
    XCTAssertFalse(confirm.isEnabled)
    element(identifier: "image-batch-preview-select-all").click()
    let untouched = reopenedPreview.descendants(matching: .checkBox).matching(
      NSPredicate(
        format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
        "image-batch-preview-item-", "untouched.png"
      )
    ).firstMatch
    XCTAssertTrue(untouched.exists)
    untouched.click()
    XCTAssertTrue(confirm.isEnabled)
    confirm.click()

    let selectedImageWasSaved = XCTNSPredicateExpectation(
      predicate: NSPredicate { _, _ in
        guard let body = try? String(contentsOf: fixture.article, encoding: .utf8) else {
          return false
        }
        return body.contains("/images/batch-ui/selected.png")
          && !body.contains("![](/images/batch-ui/selected.png)")
          && body.contains("![](/images/batch-ui/untouched.png)")
      }, object: nil
    )
    XCTAssertEqual(XCTWaiter.wait(for: [selectedImageWasSaved], timeout: 30), .completed)
    XCTAssertFalse(preview.exists)
    selectedImage.click()
    let caption = element(identifier: "repository-image-caption")
    XCTAssertTrue(caption.waitForExistence(timeout: 10))
    let captionText = try XCTUnwrap(caption.value as? String)
    XCTAssertFalse(captionText.isEmpty)
    XCTAssertNotEqual(captionText, caption.placeholderValue)
    for imageURL in fixture.images {
      XCTAssertEqual(try Data(contentsOf: imageURL), fixture.imageData)
    }
    let resultScreenshot = XCTAttachment(screenshot: application.windows.firstMatch.screenshot())
    resultScreenshot.name = "Image batch result with selected article usage"
    resultScreenshot.lifetime = .keepAlways
    add(resultScreenshot)
  }

  func testImageWorkbenchReturnsToWritingInThePresentingWindow() throws {
    launchApplication(surface: "sync-api-publish")
    let firstWindowIdentifier = application.windows.firstMatch.identifier
    // firstMatch is a live query: opening B can reorder it to point at B.
    // Keep A's identity fixed throughout this two-window interaction.
    let firstWindow = application.windows.matching(identifier: firstWindowIdentifier).firstMatch
    XCTAssertTrue(firstWindowIdentifier.hasPrefix("workbench-capture-"))

    select("workspace-sidebar-writing", revealing: "writing-draft-list", in: firstWindow)
    let firstArticle = writingDraftRow(title: "RepoPress Studio 发布流程", in: firstWindow)
    XCTAssertTrue(firstArticle.waitForExistence(timeout: 10))
    firstArticle.click()
    let firstEditor = firstWindow.descendants(matching: .any)
      .matching(identifier: "markdown-document-editor")
      .firstMatch
    XCTAssertTrue(firstEditor.waitForExistence(timeout: 10))
    let firstEditorValue = try XCTUnwrap(firstEditor.value as? String)

    select("workspace-sidebar-sync", revealing: "repository-workspace", in: firstWindow)
    select("repository-action-open-images", revealing: "repository-image-search", in: firstWindow)
    select("image-sidebar-stage-overview", revealing: "image-workbench-overview", in: firstWindow)
    let imageWorkbench = firstWindow.descendants(matching: .any)
      .matching(identifier: "image-workbench")
      .firstMatch
    XCTAssertTrue(imageWorkbench.waitForExistence(timeout: 10))

    application.typeKey("n", modifierFlags: [.command, .shift])
    let twoWindows = XCTNSPredicateExpectation(
      predicate: NSPredicate { object, _ in
        (object as? XCUIApplication)?.windows.count == 2
      }, object: application)
    XCTAssertEqual(XCTWaiter.wait(for: [twoWindows], timeout: 10), .completed)
    let secondWindowIdentifier = try XCTUnwrap(
      application.windows.allElementsBoundByIndex.map(\.identifier).first(where: {
        !$0.isEmpty && $0 != firstWindowIdentifier
      })
    )
    let secondWindow = application.windows.matching(identifier: secondWindowIdentifier).firstMatch
    XCTAssertTrue(secondWindow.waitForExistence(timeout: 10))
    activateWindow(secondWindow)
    select("workspace-sidebar-writing", revealing: "writing-draft-list", in: secondWindow)
    let secondArticle = writingDraftRow(title: "私密客户复盘草稿", in: secondWindow)
    XCTAssertTrue(secondArticle.waitForExistence(timeout: 10))
    secondArticle.click()
    let secondEditor = secondWindow.descendants(matching: .any)
      .matching(identifier: "markdown-document-editor")
      .firstMatch
    XCTAssertTrue(secondEditor.waitForExistence(timeout: 10))
    let secondEditorValue = try XCTUnwrap(secondEditor.value as? String)

    activateWindow(firstWindow)
    // A's control must route through A's WindowGroup and keep B's article intact.
    let openWriting = try XCTUnwrap(
      waitForHittableElement(timeout: 10) {
        firstWindow.buttons.matching(identifier: "image-workbench-open-writing")
      },
      "The presenting window must expose a hittable writing handoff action."
    )
    XCTAssertTrue(openWriting.isEnabled, "The writing handoff must be actionable in the fixture.")
    openWriting.click()

    XCTAssertTrue(
      firstWindow.descendants(matching: .any)
        .matching(identifier: "writing-draft-list")
        .firstMatch.waitForExistence(timeout: 10),
      "Opening writing from Images must return to the writing section."
    )
    assertDisappears(
      imageWorkbench,
      "Opening writing from Images must dismiss the image workbench in place."
    )
    XCTAssertEqual(
      firstWindow.descendants(matching: .any)
        .matching(identifier: "markdown-document-editor")
        .firstMatch.value as? String,
      firstEditorValue,
      "Returning to Writing must restore the article selected in the presenting window."
    )
    XCTAssertTrue(
      secondWindow.descendants(matching: .any)
        .matching(identifier: "writing-draft-list")
        .firstMatch.waitForExistence(timeout: 10),
      "The other workbench window must remain in its Writing section."
    )
    XCTAssertEqual(
      secondWindow.descendants(matching: .any)
        .matching(identifier: "markdown-document-editor")
        .firstMatch.value as? String,
      secondEditorValue,
      "Returning to Writing in A must not replace the article still selected in B."
    )
    XCTAssertEqual(
      application.windows.count,
      2,
      "The image-to-writing handoff must preserve both existing workbench windows."
    )
  }

  func testContentHealthHasOneProblemListWithFilters() throws {
    launchApplication(surface: "writing")
    select(
      "workspace-sidebar-sync",
      revealing: "repository-workspace"
    )
    select(
      "repository-sidebar-stage-checks",
      revealing: "content-health-workspace"
    )

    for identifier in [
      "workspace-sidebar-writing",
      "workspace-sidebar-library",
      "workspace-sidebar-rss",
      "workspace-sidebar-images",
      "workspace-sidebar-sync",
    ] {
      assertUniqueIdentifier(identifier)
    }
    XCTAssertFalse(
      element(identifier: "workspace-sidebar-contentHealth").exists,
      "Site Checks must remain a Site child route, not a primary sidebar entry."
    )

    for identifier in [
      "repository-sidebar-stage-navigation",
      "repository-sidebar-stage-checks",
      "content-health-workspace",
      "content-health-stage-overview",
      "content-health-count-errors",
      "content-health-count-warnings",
      "content-health-count-maintenance",
      "content-health-count-passed",
      "content-health-search",
      "content-health-recheck",
      "content-health-grouping",
      "content-health-source-filter",
      "content-health-ai-filter",
    ] {
      assertUniqueIdentifier(identifier)
    }

    XCTAssertEqual(application.buttons.matching(identifier: "content-health-count-passed").count, 0)
    let errors = element(identifier: "content-health-count-errors")
    errors.click()
    assertUniqueIdentifier("content-health-count-errors")
    XCTAssertTrue(
      (element(identifier: "content-health-count-errors").value as? String ?? "").contains("已筛选"))
    element(identifier: "content-health-count-errors").click()
    assertUniqueIdentifier("content-health-count-errors")
    XCTAssertTrue(
      (element(identifier: "content-health-count-errors").value as? String ?? "").contains("未筛选"))

    let siteCounts = ["errors", "warnings", "maintenance", "passed"].map {
      (element(identifier: "content-health-count-\($0)").value as? String ?? "")
        .components(separatedBy: "，").first ?? ""
    }
    element(identifier: "content-health-count-maintenance").click()
    assertIdentifierDisappears("content-health-grouping")
    let filteredCounts = ["errors", "warnings", "maintenance", "passed"].map {
      (element(identifier: "content-health-count-\($0)").value as? String ?? "")
        .components(separatedBy: "，").first ?? ""
    }
    XCTAssertEqual(filteredCounts, siteCounts, "List filters must preserve full-site card counts.")
    element(identifier: "content-health-count-maintenance").click()
    assertUniqueIdentifier("content-health-grouping")

    let search = element(identifier: "content-health-search")
    search.click()
    search.typeText("987654321098765432109876543210")
    assertUniqueIdentifier("content-health-all-clear")
    XCTAssertFalse(element(identifier: "content-health-issue-list").exists)
    application.typeKey("a", modifierFlags: [.command])
    application.typeKey(.delete, modifierFlags: [])
    assertUniqueIdentifier("content-health-issue-list")
    let issueButtons = application.buttons.matching(
      NSPredicate(format: "identifier BEGINSWITH %@", "content-health-select-issue-"))
    XCTAssertTrue(issueButtons.firstMatch.waitForExistence(timeout: 10))
    XCTAssertGreaterThanOrEqual(
      issueButtons.count, 2, "The fixture must expose two issues for keyboard traversal.")
    let firstIssue = issueButtons.element(boundBy: 0)
    let secondIssue = issueButtons.element(boundBy: 1)
    firstIssue.click()
    XCTAssertTrue(firstIssue.isSelected)
    assertUniqueIdentifier("content-health-selected-issue-inspector")
    assertUniqueIdentifier("content-health-selected-issue-heading")
    let issueHeading = element(identifier: "content-health-selected-issue-heading")
    let firstTitle = firstIssue.label.replacingOccurrences(of: "选择问题：", with: "")
    XCTAssertTrue(
      issueHeading.label.contains(firstTitle),
      "Heading label \"\(issueHeading.label)\" (value \"\(String(describing: issueHeading.value))\", title \"\(issueHeading.title)\") must name the selected issue \"\(firstTitle)\"."
    )
    let headingDetails = issueHeading.label.replacingOccurrences(of: firstTitle + "，", with: "")
    let metadata = headingDetails.components(separatedBy: "、")
    XCTAssertGreaterThanOrEqual(
      metadata.count, 2, "Heading metadata must include section and source: \(headingDetails)")
    XCTAssertTrue(["错误", "警告", "优化建议", "维护"].contains(metadata.first ?? ""))
    if metadata.count >= 2 {
      XCTAssertTrue(["文章", "站点", "维护"].contains(metadata[1]))
      if metadata[1] == "文章" {
        XCTAssertTrue(headingDetails.contains("篇文章"))
      }
    }
    application.typeKey(.downArrow, modifierFlags: [])
    XCTAssertTrue(secondIssue.isSelected, "Down must move selection to the next issue.")
    XCTAssertFalse(firstIssue.isSelected)
    let secondTitle = secondIssue.label.replacingOccurrences(of: "选择问题：", with: "")
    let headingUpdated = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "label CONTAINS %@", secondTitle), object: issueHeading)
    XCTAssertEqual(XCTWaiter.wait(for: [headingUpdated], timeout: 3), .completed)
    application.typeKey(.upArrow, modifierFlags: [])
    XCTAssertTrue(firstIssue.isSelected)
    XCTAssertFalse(secondIssue.isSelected)

    XCTAssertEqual(
      element(identifier: "repository-sidebar-stage-checks").value as? String,
      "已选中"
    )
    XCTAssertEqual(element(identifier: "workspace-sidebar-sync").value as? String, "已选中")
    XCTAssertEqual(
      element(identifier: "repository-sidebar-stage-overview").value as? String,
      "未选中"
    )

    select(
      "repository-sidebar-stage-overview",
      revealing: "repository-workspace"
    )
    application.typeKey("5", modifierFlags: [.command])
    let checksStage = element(identifier: "repository-sidebar-stage-checks")
    XCTAssertEqual(
      XCTWaiter.wait(
        for: [
          XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", "已选中"), object: checksStage
          )
        ], timeout: 10
      ), .completed
    )

    let screenshot = XCTAttachment(screenshot: application.screenshot())
    screenshot.name = "site-checks-navigation"
    screenshot.lifetime = .keepAlways
    add(screenshot)

    XCTAssertFalse(application.buttons["repository-sidebar-stage-maintenance"].exists)
  }

  func testAIComposerUsesReturnForNewlineAndKeepsCommandReturnOutOfText() throws {
    launchApplication(surface: "writing")

    let mainWindow = application.windows.firstMatch
    guard
      let writingAIEntry = waitForHittableElement(
        timeout: 10,
        query: {
          mainWindow.descendants(matching: .any)
            .matching(identifier: "ai-assistant-toolbar-button")
        })
    else {
      XCTFail("The writing toolbar must expose the AI collaboration entry.")
      return
    }
    writingAIEntry.click()

    let input = mainWindow.descendants(matching: .any)
      .matching(identifier: "ai-assistant-input")
      .firstMatch
    XCTAssertTrue(input.waitForExistence(timeout: 10))
    input.click()
    input.typeText("123")
    application.typeKey(XCUIKeyboardKey.return.rawValue, modifierFlags: [])
    input.typeText("456")

    let multilineDraft = try XCTUnwrap(input.value as? String)
    XCTAssertEqual(
      multilineDraft,
      "123\n456",
      "Plain Return must insert a newline instead of submitting or swallowing the key."
    )
    application.typeKey(XCUIKeyboardKey.return.rawValue, modifierFlags: [.command])
    XCTAssertEqual(
      input.value as? String,
      multilineDraft,
      "Command-Return must stay out of the text system instead of inserting another newline."
    )
  }

  private func assistantTestWindow(
    file: StaticString = #filePath, line: UInt = #line
  ) -> XCUIElement {
    let window = application.windows.firstMatch
    let toolbar = window.descendants(matching: .any)
      .matching(identifier: "ai-assistant-toolbar-button").firstMatch
    let ready = waitForUIState(timeout: 10) {
      window.exists && !window.identifier.isEmpty && toolbar.exists && toolbar.isHittable
    }
    XCTAssertTrue(
      ready, "The writing window and its AI toolbar must be ready.", file: file, line: line)
    // Keep inspecting this instance even if another window moves to the front.
    return application.windows.matching(identifier: window.identifier).firstMatch
  }

  func testAIInspectorMenuOpensAndSelectsInMainWindow() {
    launchApplication(surface: "writing")
    let mainWindow = assistantTestWindow()
    let initialWindowCount = application.windows.count
    let inspector = mainWindow.descendants(matching: .any)
      .matching(identifier: "ai-assistant-inspector").firstMatch
    XCTAssertFalse(inspector.exists)
    openAssistantFromMenu()
    XCTAssertTrue(inspector.waitForExistence(timeout: 10))
    openAssistantFromMenu()
    XCTAssertTrue(inspector.exists, "Repeating the menu command must keep the AI tab open.")
    selectInspectorTab("信息", in: element(identifier: "workspace-inspector-tabs"))
    XCTAssertTrue(element(identifier: "article-inspector").waitForExistence(timeout: 10))
    openAssistantFromMenu()
    XCTAssertTrue(inspector.waitForExistence(timeout: 10))
    element(identifier: "workspace-inspector-toggle").click()
    assertIdentifierDisappears("workspace-inspector")
    openAssistantFromMenu()
    XCTAssertTrue(inspector.waitForExistence(timeout: 10))
    XCTAssertTrue(mainWindow.exists)
    XCTAssertEqual(application.windows.count, initialWindowCount)
  }

  private func pressAssistantShortcut(
    in window: XCUIElement, file: StaticString = #filePath, line: UInt = #line
  ) {
    guard bringWorkbenchForward(file: file, line: line) else { return }
    // Removing the inspector also moves keyboard focus. Wait for the window's
    // command to be available again before sending the real key combination.
    let menu = application.menuBars.menuBarItems["AI"]
    let command = menu.menuItems.matching(
      NSPredicate(format: "title == %@", "打开 AI 助手")
    ).firstMatch
    let toolbar = window.descendants(matching: .any)
      .matching(identifier: "ai-assistant-toolbar-button").firstMatch
    let ready = waitForUIState(timeout: 5) {
      application.state == .runningForeground && window.exists
        && application.windows.firstMatch.identifier == window.identifier
        && toolbar.exists && toolbar.isHittable && toolbar.isEnabled
        && menu.exists && !menu.isSelected && command.exists && command.isEnabled
    }
    guard ready else {
      XCTFail("The current window's AI command did not become ready.", file: file, line: line)
      return
    }
    application.typeKey("a", modifierFlags: [.option, .command])
    XCTAssertEqual(
      application.state, .runningForeground,
      "The workbench lost focus during Option-Command-A. Check for a global shortcut conflict.",
      file: file, line: line)
  }

  func testAIInspectorKeyboardShortcutOpensAndSelectsInMainWindow() {
    launchApplication(surface: "writing")

    let mainWindow = assistantTestWindow()
    let initialWindowCount = application.windows.count
    let inspector = mainWindow.descendants(matching: .any)
      .matching(identifier: "ai-assistant-inspector")
      .firstMatch
    XCTAssertFalse(inspector.exists, "The AI Inspector must start hidden.")

    openAssistantFromMenu()
    XCTAssertTrue(inspector.waitForExistence(timeout: 10))
    element(identifier: "workspace-inspector-toggle").click()
    assertIdentifierDisappears("workspace-inspector")

    pressAssistantShortcut(in: mainWindow)
    guard inspector.waitForExistence(timeout: 10) else {
      XCTFail("Option-Command-A must open the AI Inspector in the current window.")
      return
    }
    XCTAssertTrue(mainWindow.exists)
    XCTAssertEqual(application.windows.count, initialWindowCount)

    pressAssistantShortcut(in: mainWindow)
    XCTAssertTrue(inspector.exists, "Repeating Option-Command-A must keep the AI tab open.")
    let inspectorWidth = element(identifier: "workspace-inspector").frame.width
    XCTAssertEqual(
      inspectorWidth, 420, accuracy: 1, "The unified inspector must open at its 420pt ideal width.")
    selectInspectorTab("信息", in: element(identifier: "workspace-inspector-tabs"))
    XCTAssertTrue(element(identifier: "article-inspector").waitForExistence(timeout: 10))
    XCTAssertEqual(
      element(identifier: "workspace-inspector").frame.width, inspectorWidth, accuracy: 1)
    pressAssistantShortcut(in: mainWindow)
    XCTAssertTrue(inspector.waitForExistence(timeout: 10))
    XCTAssertEqual(
      element(identifier: "workspace-inspector").frame.width, inspectorWidth, accuracy: 1)
    element(identifier: "workspace-inspector-toggle").click()
    assertIdentifierDisappears("workspace-inspector")
    pressAssistantShortcut(in: mainWindow)
    XCTAssertTrue(inspector.waitForExistence(timeout: 10))
    XCTAssertTrue(mainWindow.exists)
    XCTAssertEqual(application.windows.count, initialWindowCount)
  }

  func testAICollaborationInspectorStaysInMainWindowAndPreservesDraft() throws {
    launchApplication(surface: "writing")

    let initialWindowCount = application.windows.count
    let mainWindow = application.windows.firstMatch
    // The trailing title-bar area can contain the publish action.
    activateWindow(mainWindow)
    guard
      let writingAIEntry = waitForHittableElement(
        timeout: 10,
        query: {
          mainWindow.descendants(matching: .any)
            .matching(identifier: "ai-assistant-toolbar-button")
        })
    else {
      XCTFail("The writing toolbar must expose a directly clickable AI collaboration entry.")
      return
    }
    let mainWindowAIInspector = mainWindow.descendants(matching: .any)
      .matching(identifier: "ai-assistant-inspector")
      .firstMatch
    XCTAssertFalse(
      mainWindowAIInspector.exists,
      "The AI Inspector must be absent before the writing-page entry is clicked."
    )
    selectInspectorTab("AI 助手", in: element(identifier: "workspace-inspector-tabs"))
    XCTAssertTrue(mainWindowAIInspector.waitForExistence(timeout: 10))
    element(identifier: "ai-assistant-options").click()
    element(identifier: "ai-assistant-close").click()
    assertIdentifierDisappears("ai-assistant-inspector")
    guard
      let toolbarButton = waitForHittableElement(
        timeout: 10,
        query: {
          mainWindow.descendants(matching: .any)
            .matching(identifier: "ai-assistant-toolbar-button")
        })
    else {
      XCTFail("The main toolbar must keep its AI collaboration entry visible and clickable.")
      return
    }
    guard
      let inspectorToolbarButton = waitForHittableElement(
        timeout: 10,
        query: {
          mainWindow.descendants(matching: .any)
            .matching(identifier: "workspace-inspector-toggle")
        })
    else {
      XCTFail(
        "The main toolbar must keep the original workspace Inspector entry visible and clickable.")
      return
    }
    XCTAssertFalse(
      toolbarButton.frame.intersects(inspectorToolbarButton.frame),
      "The AI and workspace Inspector toolbar entries must remain separate controls."
    )
    XCTAssertGreaterThan(
      inspectorToolbarButton.frame.midX,
      toolbarButton.frame.midX,
      "The workspace Inspector entry must remain immediately after the AI collaboration entry."
    )
    writingAIEntry.click()
    XCTAssertTrue(
      mainWindowAIInspector.waitForExistence(timeout: 10),
      "Clicking the writing-page AI entry must open the Inspector in the main window."
    )
    XCTAssertGreaterThan(
      mainWindowAIInspector.frame.midX,
      mainWindow.frame.midX,
      "The AI collaboration Inspector must occupy the right side of the writing window."
    )

    assertUniqueIdentifier("ai-assistant-inspector")
    for identifier in [
      "ai-assistant-context-menu",
      "ai-assistant-conversation-picker",
      "ai-assistant-input",
      "ai-assistant-send-button",
      "ai-assistant-options",
    ] {
      assertUniqueIdentifier(identifier)
    }
    XCTAssertEqual(
      application.windows.count,
      initialWindowCount,
      "Opening AI collaboration must not create another window."
    )

    let contextMenu = element(identifier: "ai-assistant-context-menu")
    let contextValue = try XCTUnwrap(contextMenu.value as? String)
    let draftTitle = try XCTUnwrap(element(identifier: "markdown-article-title").value as? String)
    XCTAssertTrue(
      contextValue.contains(draftTitle), "The context must identify the current article.")
    contextMenu.click()
    XCTAssertTrue(application.menuItems["写作草稿"].waitForExistence(timeout: 3))
    XCTAssertTrue(application.menuItems["通用聊天"].exists)
    application.typeKey(.escape, modifierFlags: [])

    let sendButton = element(identifier: "ai-assistant-send-button")
    XCTAssertFalse(sendButton.isEnabled, "An empty composer must not be sendable.")

    let input = element(identifier: "ai-assistant-input")
    XCTAssertTrue(input.waitForExistence(timeout: 10))
    input.click()
    if NSTextInputContext.current?.selectedKeyboardInputSource?.hasPrefix("com.apple.keylayout.")
      == true
    {
      input.typeText("offline accessibility check")
    } else {
      pasteLiteral("offline accessibility check")
    }
    XCTAssertEqual(input.value as? String, "offline accessibility check")
    XCTAssertFalse(
      sendButton.isEnabled,
      "The screenshot fixture has no API Key; drafting text must not make Send actionable."
    )
    application.typeKey(XCUIKeyboardKey.tab.rawValue, modifierFlags: [])
    let unsentDraft = try XCTUnwrap(input.value as? String)
    XCTAssertFalse(unsentDraft.isEmpty, "Typing must leave a composer draft to preserve.")

    let tabs = element(identifier: "workspace-inspector-tabs")
    selectInspectorTab("信息", in: tabs)
    XCTAssertTrue(element(identifier: "article-inspector").waitForExistence(timeout: 10))
    toolbarButton.click()
    XCTAssertEqual(element(identifier: "ai-assistant-input").value as? String, unsentDraft)
    element(identifier: "ai-assistant-options").click()
    element(identifier: "ai-assistant-close").click()
    assertIdentifierDisappears("ai-assistant-inspector")
    toolbarButton.click()
    XCTAssertEqual(element(identifier: "ai-assistant-input").value as? String, unsentDraft)

    toggleAIInspectorForUITest(toolbarButton, shouldBePresented: false)
    XCTAssertFalse(
      element(identifier: "ai-assistant-inspector").waitForExistence(timeout: 2),
      "The AI collaboration workspace did not close in place."
    )

    toggleAIInspectorForUITest(toolbarButton, shouldBePresented: true)
    let reopenedInput = element(identifier: "ai-assistant-input")
    XCTAssertTrue(
      reopenedInput.waitForExistence(timeout: 10),
      "The AI collaboration workspace could not be reopened."
    )
    XCTAssertEqual(
      reopenedInput.value as? String,
      unsentDraft,
      "Closing and reopening the Inspector must preserve its unsent draft."
    )
    XCTAssertEqual(
      application.windows.count,
      initialWindowCount,
      "The AI collaboration flow must remain in the main window."
    )
  }
}
