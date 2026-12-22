import AppKit
import Foundation
import XCTest
import XCUIAutomation

extension WorkspaceAccessibilityUITests {
  func testTaskCenterBackupStatusOpensBackupSettings() throws {
    launchApplication(surface: "writing")
    let taskCenter = element(identifier: "workspace-task-center-toggle")
    XCTAssertTrue(taskCenter.waitForExistence(timeout: 10))
    taskCenter.click()

    XCTAssertTrue(element(identifier: "workspace-backup-status-copy").waitForExistence(timeout: 10))
    let settings = element(identifier: "workspace-backup-status-open-settings")
    XCTAssertTrue(settings.waitForExistence(timeout: 5))
    settings.click()
    XCTAssertTrue(
      element(identifier: "data-management-backup-task").waitForExistence(timeout: 10),
      "The task center should open the backup settings task."
    )
  }

  func testUnifiedInspectorSwitchesToolbarDestinations() throws {
    launchApplication(surface: "writing")

    let mainWindow = application.windows.firstMatch
    guard
      let publishButton = waitForHittableElement(
        timeout: 10,
        query: {
          mainWindow.descendants(matching: .any)
            .matching(identifier: "workspace-prepare-publish")
        }),
      let aiButton = waitForHittableElement(
        timeout: 10,
        query: {
          mainWindow.descendants(matching: .any)
            .matching(identifier: "ai-assistant-toolbar-button")
        }),
      let inspectorButton = waitForHittableElement(
        timeout: 10,
        query: {
          mainWindow.descendants(matching: .any)
            .matching(identifier: "workspace-inspector-toggle")
        })
    else {
      XCTFail("The primary toolbar actions must all remain directly clickable.")
      return
    }

    let taskCenterButton = mainWindow.descendants(matching: .any)
      .matching(identifier: "workspace-task-center-toggle")
      .firstMatch
    let sidebarButton = mainWindow.descendants(matching: .any)
      .matching(identifier: "workspace-sidebar-toggle")
      .firstMatch
    let profileMenu = mainWindow.descendants(matching: .any)
      .matching(identifier: "workspace-profile-menu")
      .firstMatch
    let commandSearch = mainWindow.descendants(matching: .any)
      .matching(identifier: "workspace-command-search")
      .firstMatch
    let previewButton = mainWindow.descendants(matching: .any)
      .matching(identifier: "workspace-preview")
      .firstMatch
    XCTAssertTrue(
      sidebarButton.waitForExistence(timeout: 10),
      "The sidebar toggle must lead the native toolbar."
    )
    XCTAssertTrue(
      taskCenterButton.waitForExistence(timeout: 10),
      "The task center must stay directly available at the bottom of the primary rail."
    )
    XCTAssertTrue(
      commandSearch.waitForExistence(timeout: 10),
      "The command search must remain between the workspace context and action groups."
    )
    XCTAssertTrue(
      profileMenu.waitForExistence(timeout: 10),
      "The active site selector must remain in the leading toolbar group."
    )
    XCTAssertTrue(
      previewButton.waitForExistence(timeout: 10),
      "The combined preview control must remain visible even when browser preview is unavailable."
    )
    XCTAssertLessThan(sidebarButton.frame.midX, profileMenu.frame.midX)
    XCTAssertLessThan(profileMenu.frame.midX, commandSearch.frame.midX)
    XCTAssertLessThan(commandSearch.frame.midX, previewButton.frame.midX)
    XCTAssertLessThan(taskCenterButton.frame.midX, profileMenu.frame.midX)
    XCTAssertLessThan(previewButton.frame.midX, aiButton.frame.midX)
    XCTAssertLessThan(aiButton.frame.midX, inspectorButton.frame.midX)
    XCTAssertLessThan(inspectorButton.frame.midX, publishButton.frame.midX)
    XCTAssertFalse(
      identifierExists("workspace-open-settings", in: mainWindow),
      "Settings opens from the app menu (⌘,), not a toolbar button."
    )

    showPublishChecks()
    XCTAssertTrue(
      element(identifier: "workspace-publish-inspector").waitForExistence(timeout: 10),
      "The publish menu must open the publish checks."
    )

    aiButton.click()
    assertIdentifierDisappears("workspace-publish-inspector")
    XCTAssertTrue(
      element(identifier: "ai-assistant-inspector").waitForExistence(timeout: 10),
      "The AI toolbar action must replace, rather than sit behind, the publish checks."
    )

    showPublishChecks()
    XCTAssertTrue(
      element(identifier: "workspace-publish-inspector").waitForExistence(timeout: 10),
      "Publish checks must remain available after leaving the AI Inspector."
    )

    inspectorButton.click()
    assertIdentifierDisappears("workspace-inspector")
    showPublishChecks()
    XCTAssertTrue(element(identifier: "workspace-inspector-tabs").waitForExistence(timeout: 10))
    let tabs = element(identifier: "workspace-inspector-tabs")
    selectInspectorTab("信息", in: tabs)
    XCTAssertTrue(element(identifier: "article-inspector").waitForExistence(timeout: 10))

    showPublishChecks()
    XCTAssertTrue(
      element(identifier: "workspace-publish-inspector").waitForExistence(timeout: 10),
      "Publish checks must remain available after leaving the article Inspector."
    )

    showSettingsWindow()
    XCTAssertTrue(
      element(identifier: "settings-content").waitForExistence(timeout: 10),
      "The app menu Settings action must open the standard Settings window."
    )
    XCTAssertFalse(
      identifierExists("settings-return-to-workbench", in: application),
      "App preferences must not replace the main workspace."
    )
  }

  func testNativeToolbarControlsKeepTheirOwnAccessibilityNames() throws {
    launchApplication(surface: "writing")

    let expectedNames: [(identifier: String, labels: Set<String>)] = [
      ("workspace-sidebar-toggle", ["隐藏侧栏", "显示侧栏"]),
      ("workspace-command-search", ["全局搜索"]),
      ("workspace-preview", ["预览"]),
      ("workspace-task-center-toggle", ["任务", "任务中心"]),
      ("workspace-prepare-publish", ["发布这篇", "更新文章"]),
    ]

    for (identifier, labels) in expectedNames {
      let control = element(identifier: identifier)
      XCTAssertTrue(
        control.waitForExistence(timeout: 10),
        "The native toolbar must expose \(identifier)."
      )
      XCTAssertTrue(
        labels.contains(control.label),
        "\(identifier) must retain one of \(labels) instead of inheriting an adjacent toolbar control; found \(control.label)."
      )
    }
    let screenshot = XCTAttachment(screenshot: application.screenshot())
    screenshot.name = "native-toolbar-independent-controls"
    screenshot.lifetime = .keepAlways
    add(screenshot)
  }

  func testCommandPaletteNavigationRestoresThePresentingWindowSection() throws {
    launchApplication(surface: "writing")

    let commandSearch = element(identifier: "workspace-command-search")
    XCTAssertTrue(commandSearch.waitForExistence(timeout: 10))

    commandSearch.click()
    let palette = element(identifier: "workspace-command-palette")
    XCTAssertTrue(
      palette.waitForExistence(timeout: 10),
      "The command palette must be presented as a native sheet before navigation."
    )

    let images = element(
      identifier: "workspace-command-palette-result-command:workspace:images"
    )
    XCTAssertTrue(images.waitForExistence(timeout: 10))
    images.click()
    XCTAssertFalse(
      palette.waitForExistence(timeout: 2),
      "Selecting a command palette workspace result must dismiss its sheet."
    )
    XCTAssertTrue(
      element(identifier: "image-workbench").waitForExistence(timeout: 10),
      "The presenting window must restore as the Images workspace after the sheet resigns key status."
    )

    commandSearch.click()
    XCTAssertTrue(palette.waitForExistence(timeout: 10))
    let library = element(
      identifier: "workspace-command-palette-result-command:workspace:library"
    )
    XCTAssertTrue(library.waitForExistence(timeout: 10))
    library.click()
    XCTAssertTrue(
      element(identifier: "knowledge-source-list").waitForExistence(timeout: 10),
      "The same non-key-sheet path must retain a pending Library section for the presenting window."
    )
  }

  func testSettingsSidebarVisitsEveryPageWithOneContentRoot() throws {
    openSettings()
    let applicationPages = [
      (tab: "ai", content: "ai-settings"),
      (tab: "dataManagement", content: "data-management-settings"),
      (tab: "appearance", content: "appearance-settings"),
      (tab: "editor", content: "editor-settings"),
      (tab: "rss", content: "rss-maintenance-settings"),
    ]
    let sitePages = [
      (tab: "defaultRules", content: "default-rule-settings"),
      (tab: "token", content: "token-settings"),
    ]

    let settingsWindow = currentSettingsWindow()
    let windowCount = application.windows.count
    let allPages = applicationPages + sitePages
    for page in allPages {
      assertUniqueIdentifier("settings-tab-\(page.tab)")
    }
    assertSettingsWindowBaseline()
    visitSettingsPages(allPages, in: settingsWindow)
    XCTAssertEqual(application.windows.count, windowCount)

    let mainWindow = application.windows
      .containing(.any, identifier: "workspace-command-search")
      .firstMatch
    XCTAssertTrue(
      mainWindow.exists, "The main workspace must remain available while Settings is open.")
    XCTAssertFalse(identifierExists("settings-content", in: mainWindow))
    settingsWindow.buttons[XCUIIdentifierCloseWindow].click()
    assertIdentifierDisappears("settings-content")
    XCTAssertTrue(
      mainWindow.exists, "Closing Settings must preserve the original workspace window.")
  }

  private func visitSettingsPages(
    _ pages: [(tab: String, content: String)],
    in settingsWindow: XCUIElement
  ) {
    let contentIdentifiers = pages.map { $0.content }
    for page in pages {
      select(
        "settings-tab-\(page.tab)",
        revealing: page.content
      )
      assertUniqueIdentifier("settings-content")
      assertUniqueIdentifier(page.content)
      XCTAssertEqual(
        identifierExists("settings-profile-bar", in: settingsWindow),
        ["defaultRules", "token"].contains(page.tab),
        "Only pages with current-site settings should expose a site switcher."
      )
      if page.tab == "editor" {
        XCTAssertTrue(
          settingsWindow.sliders["字号"].waitForExistence(timeout: 10),
          "The editor preferences slider must retain its accessible name."
        )
      }

      let visibleContentRoots = contentIdentifiers.filter {
        identifierExists($0, in: settingsWindow)
      }
      XCTAssertEqual(
        visibleContentRoots,
        [page.content],
        "Selecting \(page.tab) must expose exactly one settings page root."
      )
    }
  }

  func testSettingsSharedConnectionAndMovedSearchKeepTheirScopes() throws {
    openSettings()
    // Shared connection editing and the current site's connection choice share one page.
    let settingsWindow = currentSettingsWindow()
    let windowCount = application.windows.count
    select("settings-tab-ai", revealing: "ai-settings")
    // The fixture has no configured provider credentials. Its shared
    // connections are presented under the incomplete configurations filter.
    let incomplete = element(identifier: "settings-ai-manage-incomplete-connections")
    XCTAssertTrue(incomplete.waitForExistence(timeout: 5))
    incomplete.click()
    assertIdentifierExists("settings-ai-managed-connection-picker", in: settingsWindow)

    let search = element(identifier: "settings-search-field")
    search.click()
    pasteLiteral("连接选择")
    XCTAssertEqual(search.value as? String, "连接选择")
    let siteConnection = element(identifier: "settings-search-result-ai.siteConnection")
    XCTAssertTrue(siteConnection.waitForExistence(timeout: 10))
    siteConnection.click()
    assertIdentifierExists("ai-settings", in: settingsWindow)
    assertIdentifierExists("settings-site-ai-connection-picker", in: settingsWindow)
    XCTAssertEqual(application.windows.count, windowCount)

    search.click()
    search.typeKey(.escape, modifierFlags: [])
    let cleared = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "value == %@", ""), object: search)
    XCTAssertEqual(XCTWaiter.wait(for: [cleared], timeout: 5), .completed)
    search.click()
    pasteLiteral("全局预设")
    XCTAssertEqual(search.value as? String, "全局预设")
    let result = element(identifier: "settings-search-result-appearance.defaults")
    XCTAssertTrue(result.waitForExistence(timeout: 10))
    result.click()
    assertIdentifierExists("editor-settings", in: settingsWindow)
    assertIdentifierExists("settings-global-front-matter-preset", in: settingsWindow)
    let presetVisible = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "hittable == true"),
      object: element(identifier: "settings-global-front-matter-preset")
    )
    XCTAssertEqual(
      XCTWaiter.wait(for: [presetVisible], timeout: 5), .completed,
      "The moved search result must scroll the global preset into the visible viewport."
    )
    XCTAssertFalse(identifierExists("settings-profile-bar", in: settingsWindow))
  }

  func testAIConnectionReconfigurationRequiresConfirmationAndKeepsCancelledSettings() throws {
    openSettings()
    select("settings-tab-ai", revealing: "ai-settings")

    let address = element(identifier: "settings-ai-base-url")
    let model = element(identifier: "settings-ai-selected-model")
    XCTAssertTrue(address.waitForExistence(timeout: 10))
    XCTAssertTrue(model.waitForExistence(timeout: 10))
    let originalAddress = try XCTUnwrap(address.value as? String)
    let originalModel = try XCTUnwrap(model.value as? String)

    let preset = element(identifier: "settings-ai-provider-preset")
    preset.click()
    XCTAssertTrue(application.menuItems["DeepSeek"].waitForExistence(timeout: 5))
    application.menuItems["DeepSeek"].click()
    let confirmation = element(identifier: "settings-ai-reconfigure-confirmation")
    XCTAssertTrue(confirmation.waitForExistence(timeout: 10))
    XCTAssertTrue(element(identifier: "settings-ai-reconfigure-sites").exists)
    element(identifier: "settings-ai-reconfigure-cancel").click()
    assertDisappears(confirmation, timeout: 5)
    XCTAssertEqual(address.value as? String, originalAddress)
    XCTAssertEqual(model.value as? String, originalModel)

    preset.click()
    XCTAssertTrue(application.menuItems["DeepSeek"].waitForExistence(timeout: 5))
    application.menuItems["DeepSeek"].click()
    XCTAssertTrue(confirmation.waitForExistence(timeout: 10))
    element(identifier: "settings-ai-reconfigure-confirm").click()
    assertDisappears(confirmation, timeout: 5)
    let updatedModel = try XCTUnwrap(model.value as? String)
    XCTAssertFalse(updatedModel.isEmpty)
    XCTAssertNotEqual(updatedModel, originalModel)
    XCTAssertFalse(address.exists, "Official endpoint controls should start collapsed.")

    let advanced = element(identifier: "settings-ai-provider-advanced")
    XCTAssertTrue(advanced.waitForExistence(timeout: 5))
    XCTAssertEqual(String(describing: advanced.value ?? ""), "0")
    // Use the observed window coordinates to avoid XCTest scrolling this
    // already visible Form row's virtualized parent before sending the event.
    let settingsWindow = currentSettingsWindow()
    let disclosureScreenshot = XCTAttachment(screenshot: settingsWindow.screenshot())
    disclosureScreenshot.name = "ai-provider-advanced-before-expansion"
    disclosureScreenshot.lifetime = .keepAlways
    add(disclosureScreenshot)
    settingsWindow.coordinate(withNormalizedOffset: .zero).withOffset(
      CGVector(
        dx: advanced.frame.midX - settingsWindow.frame.minX,
        dy: advanced.frame.midY - settingsWindow.frame.minY
      )
    ).click()
    XCTAssertEqual(String(describing: advanced.value ?? ""), "1")
    XCTAssertTrue(address.waitForExistence(timeout: 5))
    XCTAssertEqual(address.value as? String, "https://api.deepseek.com")
  }

  func testSavingAIKeyAndContinuingLeavesRemoteConsentPending() throws {
    openSettings()
    select("settings-tab-ai", revealing: "ai-settings")

    let keyInput = element(identifier: "settings-ai-key-input")
    XCTAssertTrue(keyInput.waitForExistence(timeout: 10))
    keyInput.click()
    pasteLiteral("fixture-api-key-not-real")
    let saveAndContinue = element(identifier: "settings-ai-key-save-continue")
    XCTAssertTrue(saveAndContinue.waitForExistence(timeout: 5))
    XCTAssertTrue(saveAndContinue.isEnabled)
    XCTAssertTrue(saveAndContinue.isHittable)
    let settingsWindow = currentSettingsWindow()
    settingsWindow.coordinate(withNormalizedOffset: .zero).withOffset(
      CGVector(
        dx: saveAndContinue.frame.midX - settingsWindow.frame.minX,
        dy: saveAndContinue.frame.midY - settingsWindow.frame.minY
      )
    ).click()

    XCTAssertTrue(application.staticTexts["已保存 API Key"].waitForExistence(timeout: 10))
    XCTAssertTrue(application.buttons["同意并启用此 AI 服务"].exists)
    XCTAssertFalse(application.buttons["撤销授权"].exists)
    XCTAssertFalse(application.staticTexts["已允许发送"].exists)
    XCTAssertFalse(application.staticTexts["当前服务与模型已通过连接验证。可以开始使用 AI 功能。"].exists)
  }

  func testDataManagementSheetsOpenAndCloseWithoutRunningTheirActions() throws {
    openSettings()
    select(
      "settings-tab-dataManagement",
      revealing: "data-management-settings"
    )

    let settingsWindow = currentSettingsWindow()
    forceAccessibilityTraversal(in: settingsWindow)

    let tasks = [
      (
        button: "data-management-task-drafts",
        root: "data-management-drafts-task",
        close: "data-management-drafts-task-close"
      ),
      (
        button: "data-management-task-storage",
        root: "data-management-storage-task",
        close: "data-management-storage-task-close"
      ),
      (
        button: "data-management-task-backup",
        root: "data-management-backup-task",
        close: "data-management-backup-task-close"
      ),
      (
        button: "data-management-task-migration",
        root: "data-management-migration-task",
        close: "data-management-migration-task-cancel"
      ),
    ]

    for task in tasks {
      revealSettingsElement(
        task.button,
        scrollContainerIdentifier: "data-management-settings"
      )
      assertUniqueIdentifier(task.button)

      // Deliberately open only the task container and use its dedicated close
      // control. Never touch backup, restore, cleanup, or migration actions.
      let button = element(identifier: task.button)
      XCTAssertTrue(button.isHittable)
      button.click()

      XCTAssertTrue(
        application.sheets.firstMatch.waitForExistence(timeout: 10),
        "Opening \(task.button) did not present a Settings sheet."
      )
      assertUniqueIdentifier(task.root)
      assertUniqueIdentifier(task.close)

      let close = element(identifier: task.close)
      XCTAssertTrue(close.isHittable)
      close.click()
      assertIdentifierDisappears(task.root)
      assertIdentifierExists("data-management-settings", in: settingsWindow)
      forceAccessibilityTraversal(in: settingsWindow)
    }
  }

  func testSettingsRestoresLastTopLevelPageAfterWindowReopens() throws {
    openSettings()
    select(
      "settings-tab-appearance",
      revealing: "appearance-settings"
    )
    select(
      "settings-tab-editor",
      revealing: "editor-settings"
    )

    let settingsWindow = currentSettingsWindow()
    let closeButton = settingsWindow.buttons[XCUIIdentifierCloseWindow]
    XCTAssertTrue(
      closeButton.waitForExistence(timeout: 5),
      "The Settings window close button was unavailable."
    )
    closeButton.click()
    assertIdentifierDisappears("settings-content")

    application.terminate()
    application.launch()
    XCTAssertTrue(
      application.windows.firstMatch.waitForExistence(timeout: 15),
      "The main workbench window did not return after relaunch."
    )
    showSettingsWindow()
    let reopenedSettingsWindow = currentSettingsWindow()
    assertIdentifierExists("settings-content", in: reopenedSettingsWindow)
    assertUniqueIdentifier("settings-tab-editor")
    assertIdentifierExists("editor-settings", in: reopenedSettingsWindow)
    XCTAssertFalse(
      identifierExists("appearance-settings", in: reopenedSettingsWindow),
      "Reopening Settings must not replace the restored top-level page."
    )
    assertSettingsWindowBaseline()
  }
}
