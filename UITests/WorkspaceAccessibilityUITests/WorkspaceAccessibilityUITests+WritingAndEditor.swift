import AppKit
import Foundation
import XCTest
import XCUIAutomation

extension WorkspaceAccessibilityUITests {
  func testEditorStatisticsRecoverAcrossArticleSwitchAndLargePaste() throws {
    launchApplication(surface: "writing", screenshotContentSize: CGSize(width: 1440, height: 900))
    let window = application.windows.firstMatch
    let editor = element(identifier: "markdown-document-editor")
    let statistics = element(identifier: "markdown-editor-statistics")
    XCTAssertTrue(editor.waitForExistence(timeout: 10))
    XCTAssertTrue(statistics.waitForExistence(timeout: 5))
    func count() -> Int? {
      guard let value = statistics.value as? String else { return nil }
      let prefix = value.prefix { $0.isNumber || $0 == "," }
      return Int(prefix.replacingOccurrences(of: ",", with: ""))
    }
    func waitForCount(_ expected: Int? = nil) {
      let ready = XCTNSPredicateExpectation(
        predicate: NSPredicate { _, _ in
          guard let actual = count() else { return false }
          return expected.map { actual == $0 } ?? (actual > 0)
        }, object: statistics)
      XCTAssertEqual(
        XCTWaiter.wait(for: [ready], timeout: 15), .completed,
        "Statistics must describe the selected body: \(statistics.value ?? "missing")")
    }
    waitForCount()
    let firstTitle = try XCTUnwrap(element(identifier: "markdown-article-title").value as? String)
    let firstCount = try XCTUnwrap(count())
    let secondTitle = firstTitle == "RepoPress Studio 发布流程" ? "私密客户复盘草稿" : "RepoPress Studio 发布流程"
    let second = writingDraftRow(title: secondTitle, in: window)
    XCTAssertTrue(second.waitForExistence(timeout: 5))
    second.click()
    XCTAssertEqual(element(identifier: "markdown-article-title").value as? String, secondTitle)
    waitForCount()
    let secondCount = try XCTUnwrap(count())
    XCTAssertNotEqual(firstCount, secondCount, "These fixture articles have different word counts.")
    let first = writingDraftRow(title: firstTitle, in: window)
    XCTAssertTrue(first.waitForExistence(timeout: 5))
    first.click()
    waitForCount(firstCount)

    let previousSource = try XCTUnwrap(editor.value as? String)
    let inserted = "\n" + String(repeating: "alpha ", count: 1_000)
    let viewport = window.scrollViews.containing(.textView, identifier: editor.identifier)
      .firstMatch
    XCTAssertTrue(viewport.waitForExistence(timeout: 5))
    try focusEditorForPaste(editor, viewport: viewport, window: window)
    application.typeKey(.downArrow, modifierFlags: [.command])
    let restorePasteboard = try preservePasteboard(with: inserted)
    defer { restorePasteboard() }
    application.typeKey("v", modifierFlags: [.command])
    let pasted = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "value == %@", previousSource + inserted), object: editor)
    XCTAssertEqual(XCTWaiter.wait(for: [pasted], timeout: 5), .completed)
    waitForCount(firstCount + 1_000)
    let screenshot = XCTAttachment(screenshot: window.screenshot())
    screenshot.name = "editor-statistics-after-article-switch-and-large-paste"
    screenshot.lifetime = .keepAlways
    add(screenshot)
  }

  func testSidebarIdentifiersRemainUniqueAcrossWritingAndLibrary() throws {
    launchApplication(surface: "writing")

    let persistentIdentifiers = [
      "workspace-sidebar",
      "workspace-primary-navigation-rail",
      "workspace-sidebar-rss",
      "workspace-sidebar-library",
      "workspace-sidebar-sync",
      "workspace-sidebar-writing",
      "workspace-sidebar-images",
    ]
    let writingIdentifiers = [
      "writing-create-article",
      "writing-create-menu",
      "writing-draft-search",
      "writing-draft-list",
    ]

    for identifier in persistentIdentifiers + writingIdentifiers {
      assertUniqueIdentifier(identifier)
    }

    select("workspace-sidebar-library", revealing: "knowledge-source-list")

    for identifier in persistentIdentifiers + [
      "workspace-sidebar-library",
      "workspace-sidebar-rss",
      "knowledge-source-list",
      "knowledge-source-search",
    ] {
      assertUniqueIdentifier(identifier)
    }
  }

  func testFivePrimaryRoutesRevealTheirDestinationsDirectly() throws {
    launchApplication(
      surface: "sync-api-publish",
      screenshotContentSize: CGSize(width: 1080, height: 720)
    )
    let window = application.windows.firstMatch
    XCTAssertGreaterThanOrEqual(window.frame.width, 960)
    XCTAssertLessThan(window.frame.width, 1180, "Expected compact Inspector band: \(window.frame)")

    // At 1080pt the context sidebar normally fits. The sync fixture replaces
    // it with the publish inspector on the next run loop, after the toolbar
    // can already be queried. Toggle only from that settled starting state.
    let checks = window.descendants(matching: .any)
      .matching(identifier: "workspace-publish-inspector").firstMatch
    let sidebar = window.descendants(matching: .any)
      .matching(identifier: "workspace-sidebar").firstMatch
    let sidebarToggle = window.descendants(matching: .any)
      .matching(identifier: "workspace-sidebar-toggle")
      .firstMatch
    guard bringWorkbenchForward() else { return }
    let ready = waitForUIState(timeout: 10) {
      checks.exists && !sidebar.exists && sidebarToggle.exists && sidebarToggle.isEnabled
        && sidebarToggle.isHittable
    }
    guard ready else {
      XCTFail("Expected the compact publish inspector to yield to the sidebar toggle.")
      return
    }
    sidebarToggle.click()
    XCTAssertTrue(
      waitForUIState(timeout: 10) { sidebar.exists && !checks.exists },
      "The sidebar must replace the compact publish inspector.")

    let routes = [
      (
        section: "workspace-sidebar-rss",
        destination: "rss-reader-workspace"
      ),
      (
        section: "workspace-sidebar-library",
        destination: "knowledge-source-list"
      ),
      (
        section: "workspace-sidebar-sync",
        destination: "repository-workspace"
      ),
      (
        section: "workspace-sidebar-writing",
        destination: "writing-draft-list"
      ),
      (
        section: "workspace-sidebar-images",
        destination: "image-workbench"
      ),
    ]

    for route in routes {
      select(route.section, revealing: route.destination, in: window)
    }
    // Images is its own page; return to the article before capturing its body.
    select("workspace-sidebar-writing", revealing: "writing-draft-list", in: window)

    // At 1080pt the Inspector can be revealed on demand. The context sidebar
    // yields, while the same five-route rail keeps routing in this window.
    let compactWindow = window
    let compactWindowIdentifier = compactWindow.identifier
    XCTAssertFalse(compactWindowIdentifier.isEmpty)
    let editor = compactWindow.descendants(matching: .any)
      .matching(identifier: "markdown-document-editor")
      .firstMatch
    XCTAssertTrue(editor.waitForExistence(timeout: 10))
    let draftBody = try XCTUnwrap(editor.value as? String)

    let inspectorToggle = compactWindow.descendants(matching: .any)
      .matching(identifier: "workspace-inspector-toggle")
      .firstMatch
    XCTAssertTrue(inspectorToggle.waitForExistence(timeout: 10))
    XCTAssertTrue(inspectorToggle.isEnabled)
    inspectorToggle.click()

    let primaryRail = compactWindow.descendants(matching: .any)
      .matching(identifier: "workspace-primary-navigation-rail")
      .firstMatch
    XCTAssertTrue(primaryRail.waitForExistence(timeout: 10))
    // Like select(_:revealing:), bring the app forward before hit-testing: a
    // window from another app covering this one makes the rail unhittable and
    // turns the next click into window activation only.
    application.activate()
    for section in ["rss", "library", "sync", "writing", "images"] {
      let button = compactWindow.buttons
        .matching(identifier: "workspace-sidebar-\(section)")
        .firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 5))
      XCTAssertTrue(
        button.isHittable,
        "Primary \(section) route must be directly hittable. Button \(button.frame), window \(compactWindow.frame)."
      )
    }

    let rssButton = compactWindow.buttons
      .matching(identifier: "workspace-sidebar-rss")
      .firstMatch
    application.activate()
    rssButton.click()
    XCTAssertTrue(
      compactWindow.descendants(matching: .any)
        .matching(identifier: "rss-reader-workspace")
        .firstMatch
        .waitForExistence(timeout: 10),
      "The RSS rail route must open RSS. Rail RSS value \(String(describing: rssButton.value)); window \(compactWindow.debugDescription)"
    )
    XCTAssertEqual(application.windows.count, 1)
    XCTAssertEqual(application.windows.firstMatch.identifier, compactWindowIdentifier)

    let writingButton = compactWindow.buttons
      .matching(identifier: "workspace-sidebar-writing")
      .firstMatch
    application.activate()
    writingButton.click()
    XCTAssertTrue(editor.waitForExistence(timeout: 10))
    XCTAssertEqual(editor.value as? String, draftBody)
  }

  func testFirstRunRepositoryWithArticleOpensRecentArticleForWriting() throws {
    let repositoryRoot = try makeFirstRunRepository(withArticle: true)
    launchFirstRunApplication()
    openFirstRunSetupWizard()
    completeFirstRunRepositorySetup(at: repositoryRoot)

    let handoff = element(identifier: "first-run-writing-handoff")
    XCTAssertTrue(handoff.waitForExistence(timeout: 15))
    XCTAssertTrue(
      element(identifier: "first-run-writing-summary").waitForExistence(timeout: 45),
      application.windows.firstMatch.debugDescription)
    let openRecent = element(identifier: "first-run-open-recent-article")
    XCTAssertTrue(openRecent.waitForExistence(timeout: 5))
    openRecent.click()

    XCTAssertTrue(element(identifier: "writing-draft-list").waitForExistence(timeout: 15))
    let editor = element(identifier: "markdown-document-editor")
    XCTAssertTrue(editor.waitForExistence(timeout: 15))
    XCTAssertTrue((editor.value as? String)?.contains("这是首次设置导入文章。") == true)
  }

  func testFirstRunEmptyRepositoryCreatesFirstArticleForWriting() throws {
    let repositoryRoot = try makeFirstRunRepository(withArticle: false)
    launchFirstRunApplication()
    openFirstRunSetupWizard()
    completeFirstRunRepositorySetup(at: repositoryRoot)

    let handoff = element(identifier: "first-run-writing-handoff")
    XCTAssertTrue(handoff.waitForExistence(timeout: 15))
    XCTAssertTrue(
      element(identifier: "first-run-writing-summary").waitForExistence(timeout: 45),
      application.windows.firstMatch.debugDescription)
    let createArticle = element(identifier: "first-run-create-article")
    XCTAssertTrue(createArticle.waitForExistence(timeout: 5))
    createArticle.click()

    XCTAssertTrue(element(identifier: "writing-draft-list").waitForExistence(timeout: 15))
    XCTAssertTrue(element(identifier: "markdown-document-editor").waitForExistence(timeout: 15))
  }

  func testFirstRunPublishingRehearsalCreatesLocalCommitAfterConfirmation() {
    launchFirstRunApplication()
    openFirstRunSetupWizard()

    let openRehearsal = element(identifier: "first-run-open-publishing-rehearsal")
    XCTAssertTrue(openRehearsal.waitForExistence(timeout: 10))
    openRehearsal.click()
    let editor = element(identifier: "first-publish-rehearsal-editor")
    XCTAssertTrue(editor.waitForExistence(timeout: 5))
    editor.click()
    application.typeKey("a", modifierFlags: [.command])
    pasteLiteral("Rehearsal smoke test")
    XCTAssertEqual(editor.value as? String, "Rehearsal smoke test")

    application.buttons["预览文章"].click()
    let review = application.buttons["审阅 Git 改动"]
    XCTAssertTrue(review.waitForExistence(timeout: 5))
    review.click()
    let diff = element(identifier: "first-publish-rehearsal-diff")
    XCTAssertTrue(
      diff.waitForExistence(timeout: 15), application.windows.firstMatch.debugDescription)

    let publish = application.buttons["模拟发布"]
    publish.click()
    let confirm = application.buttons["确认本地提交"]
    XCTAssertTrue(confirm.waitForExistence(timeout: 5))
    let cancel = application.sheets.buttons["取消"].firstMatch
    XCTAssertTrue(cancel.waitForExistence(timeout: 5))
    cancel.typeKey(.escape, modifierFlags: [])
    assertDisappears(confirm, "Cancelling must dismiss the local commit confirmation.")
    XCTAssertTrue(diff.exists)
    XCTAssertFalse(element(identifier: "first-publish-rehearsal-complete").exists)

    publish.click()
    XCTAssertTrue(confirm.waitForExistence(timeout: 5))
    XCTAssertTrue(confirm.isEnabled)
    confirm.typeKey(.return, modifierFlags: [])
    assertDisappears(confirm, "The confirmed local commit must close its dialog.")
    XCTAssertTrue(
      element(identifier: "first-publish-rehearsal-complete").waitForExistence(timeout: 15),
      application.windows.firstMatch.debugDescription)
    application.buttons["完成"].firstMatch.click()
    XCTAssertTrue(openRehearsal.waitForExistence(timeout: 5))
  }

  func testWritingShortcutsMatchBrowserCommands() throws {
    launchApplication(surface: "writing")
    let editor = element(identifier: "markdown-document-editor")
    XCTAssertTrue(editor.waitForExistence(timeout: 10))
    editor.click()
    application.typeKey(.downArrow, modifierFlags: [.command])
    application.typeKey(.return, modifierFlags: [])
    application.typeKey("k", modifierFlags: [.command])
    let linked = try XCTUnwrap(editor.value as? String)
    XCTAssertTrue(linked.hasSuffix("\n[](https://)"))
    application.typeKey("/", modifierFlags: [.command])
    XCTAssertTrue((editor.value as? String)?.hasSuffix("\n<!-- [](https://) -->") == true)
    application.typeKey("/", modifierFlags: [.command])
    XCTAssertEqual(editor.value as? String, linked)

    application.typeKey("k", modifierFlags: [.command, .shift])
    let palette = element(identifier: "workspace-command-palette")
    XCTAssertTrue(palette.waitForExistence(timeout: 5))
    application.typeKey(.escape, modifierFlags: [])
    assertDisappears(palette)
    application.typeKey("/", modifierFlags: [.command, .option])
    let search = element(identifier: "markdown-shortcut-search")
    XCTAssertTrue(search.waitForExistence(timeout: 5))
    search.click()
    pasteLiteral("键盘审阅")
    XCTAssertTrue(application.staticTexts["⌘↩"].waitForExistence(timeout: 5))
    application.typeKey(.escape, modifierFlags: [])
    assertDisappears(search)
    XCTAssertEqual(editor.value as? String, linked)
  }

  func testMarkdownSlashCommandMenuSupportsKeyboardAndAccessibleCommands() throws {
    launchApplication(surface: "writing")

    let editor = element(identifier: "markdown-document-editor")
    XCTAssertTrue(
      editor.waitForExistence(timeout: 10),
      "The writing demo must expose the Markdown editor to accessibility."
    )
    editor.click()
    application.typeKey(.downArrow, modifierFlags: [.command])
    application.typeKey(.return, modifierFlags: [])
    application.typeText("/")
    XCTAssertTrue(
      (editor.value as? String)?.hasSuffix("\n/") == true,
      "Slash must be entered on the new final line: \(String((editor.value as? String ?? "").suffix(100)))"
    )

    let menu = element(identifier: "markdown-slash-command-menu")
    let heading1 = element(identifier: "markdown-slash-command-h1")
    let slashMenuAppeared = menu.waitForExistence(timeout: 3)
    if !slashMenuAppeared {
      let diagnostic = XCTAttachment(string: application.debugDescription)
      diagnostic.name = "Slash command hierarchy after typing"
      diagnostic.lifetime = .keepAlways
      add(diagnostic)
    }
    XCTAssertTrue(
      slashMenuAppeared,
      "The slash command menu must appear after both body and caret updates settle."
    )
    XCTAssertTrue(heading1.waitForExistence(timeout: 3))
    XCTAssertEqual(heading1.label, "一级标题")
    XCTAssertEqual(heading1.value as? String, "# 大标题")

    application.typeKey(.downArrow, modifierFlags: [])
    application.typeKey(.return, modifierFlags: [])
    XCTAssertFalse(
      menu.waitForExistence(timeout: 2),
      "Return must choose the keyboard-selected slash command and close the menu."
    )
    XCTAssertTrue(
      (editor.value as? String)?.hasSuffix("\n## ") == true,
      "Down then Return must apply the second slash command without inserting a newline."
    )

    application.typeKey(.return, modifierFlags: [])
    application.typeText("/")
    XCTAssertTrue(
      (editor.value as? String)?.hasSuffix("\n## \n/") == true,
      "The next slash must follow the newly inserted empty heading."
    )
    XCTAssertTrue(menu.waitForExistence(timeout: 3))
    application.typeKey(.escape, modifierFlags: [])
    XCTAssertFalse(
      menu.waitForExistence(timeout: 2),
      "Escape must dismiss the slash command menu."
    )
  }

  func testSheetNavigationKeepsThePresentingWindowDraftAfterDismissal() throws {
    launchApplication(surface: "sync-api-publish")
    let window = application.windows.firstMatch
    select("workspace-sidebar-writing", revealing: "writing-draft-list", in: window)

    let firstArticle = writingDraftRow(title: "RepoPress Studio 发布流程", in: window)
    XCTAssertTrue(firstArticle.waitForExistence(timeout: 10))
    firstArticle.click()
    let editor = window.descendants(matching: .any)
      .matching(identifier: "markdown-document-editor")
      .firstMatch
    XCTAssertTrue(editor.waitForExistence(timeout: 10))
    let originalBody = try XCTUnwrap(editor.value as? String)

    application.typeKey("k", modifierFlags: [.shift, .command])
    let palette = element(identifier: "workspace-command-palette")
    XCTAssertTrue(palette.waitForExistence(timeout: 10))
    let paletteQueryField = palette.textFields.firstMatch
    XCTAssertTrue(paletteQueryField.waitForExistence(timeout: 5))
    paletteQueryField.click()
    pasteLiteral("新建文章")
    XCTAssertEqual(paletteQueryField.value as? String, "新建文章")
    let createDraft = palette.descendants(matching: .any)
      .matching(identifier: "workspace-command-palette-result-command:automation:createDraft")
      .firstMatch
    XCTAssertTrue(createDraft.waitForExistence(timeout: 10))
    createDraft.click()
    assertDisappears(palette)
    XCTAssertEqual(
      XCTWaiter.wait(
        for: [
          XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value != %@", originalBody),
            object: editor
          )
        ],
        timeout: 10
      ),
      .completed,
      "A draft created in the palette sheet must remain selected after its parent window regains focus."
    )

    // Start over with a known article, then exercise the sheet result path.
    XCTAssertTrue(firstArticle.waitForExistence(timeout: 10))
    firstArticle.click()
    XCTAssertEqual(
      XCTWaiter.wait(
        for: [
          XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", originalBody),
            object: editor
          )
        ],
        timeout: 10
      ),
      .completed
    )
    application.typeKey("f", modifierFlags: [.option, .command])
    let search = element(identifier: "workspace-command-palette")
    XCTAssertTrue(search.waitForExistence(timeout: 10))
    XCTAssertTrue(element(identifier: "workspace-command-palette-article-scope").exists)
    let queryField = search.textFields["workspace-command-palette-query"]
    XCTAssertTrue(queryField.waitForExistence(timeout: 5))
    queryField.click()
    pasteLiteral("客户复盘")
    XCTAssertEqual(queryField.value as? String, "客户复盘")
    let open = search.buttons.matching(
      NSPredicate(format: "identifier BEGINSWITH %@", "workspace-command-palette-result-article:")
    ).firstMatch
    XCTAssertTrue(open.waitForExistence(timeout: 10))
    XCTAssertEqual(
      XCTWaiter.wait(
        for: [
          XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "enabled == true"),
            object: open
          )
        ],
        timeout: 10
      ),
      .completed,
      "The filtered fixture result must finish its asynchronous search before opening."
    )
    open.click()
    assertDisappears(search)
    XCTAssertEqual(
      XCTWaiter.wait(
        for: [
          XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value != %@", originalBody),
            object: editor
          )
        ],
        timeout: 10
      ),
      .completed,
      "Opening a full-text result must update the presenting window before the sheet closes."
    )
  }

  func testArticlePaletteFindsLiveBodyAndKeepsBatchReplacementSeparate() throws {
    launchApplication(surface: "writing")
    let editor = element(identifier: "markdown-document-editor")
    XCTAssertTrue(editor.waitForExistence(timeout: 10))
    editor.click()
    application.typeKey(.downArrow, modifierFlags: [.command])
    pasteLiteral("\nPaletteBodyOnlyMatch")

    application.typeKey("f", modifierFlags: [.option, .command])
    let palette = element(identifier: "workspace-command-palette")
    XCTAssertTrue(palette.waitForExistence(timeout: 10))
    let query = palette.textFields["workspace-command-palette-query"]
    XCTAssertTrue(query.waitForExistence(timeout: 5))
    query.click()
    pasteLiteral("PaletteBodyOnlyMatch")
    let bodyHit = palette.buttons.matching(
      NSPredicate(
        format: "identifier BEGINSWITH %@ AND identifier CONTAINS %@",
        "workspace-command-palette-result-article:", ":body:"
      )
    ).firstMatch
    XCTAssertTrue(bodyHit.waitForExistence(timeout: 10))
    // The live search posts its results before the selection is synchronized.
    let selected = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "isSelected == true"), object: bodyHit)
    XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 5), .completed)
    query.typeKey(.return, modifierFlags: [])
    assertDisappears(palette)

    application.typeKey("f", modifierFlags: [.option, .command])
    XCTAssertTrue(palette.waitForExistence(timeout: 10))
    element(identifier: "workspace-command-palette-batch-replace").click()
    let batchQuery = element(identifier: "markdown-batch-find-query")
    XCTAssertTrue(batchQuery.waitForExistence(timeout: 10))
    XCTAssertTrue(element(identifier: "markdown-batch-preview-button").exists)
    application.typeKey(.escape, modifierFlags: [])
    assertDisappears(batchQuery)
    XCTAssertTrue(palette.exists)
  }

  /// Focused responsive/accessibility smoke: this deliberately uses the
  /// smallest supported window and a large Dynamic Type size, then exercises
  /// the existing editor keyboard path. It is not a substitute for a manual
  /// VoiceOver run.
  func testWritingMinimumWindowAndAccessibilityTypeKeepsEditorAndToolbarsAccessible() throws {
    launchApplication(
      surface: "writing",
      screenshotContentSize: CGSize(width: 900, height: 620),
      dynamicTypeSize: "accessibility3"
    )

    let window = application.windows.firstMatch
    XCTAssertGreaterThanOrEqual(window.frame.width, 900)
    XCTAssertGreaterThanOrEqual(window.frame.height, 620)

    // Compact workspaces begin with the navigation rail. Exercise the same
    // explicit context-sidebar toggle used by the primary-route regression.
    let sidebarToggle = window.descendants(matching: .any)
      .matching(identifier: "workspace-sidebar-toggle").firstMatch
    XCTAssertTrue(sidebarToggle.waitForExistence(timeout: 10))
    XCTAssertTrue(sidebarToggle.isEnabled)
    if !element(identifier: "workspace-sidebar").exists {
      sidebarToggle.click()
    }
    XCTAssertTrue(element(identifier: "workspace-sidebar").waitForExistence(timeout: 10))

    let requiredIdentifiers = [
      "workspace-sidebar",
      "writing-draft-list",
      "markdown-document-editor",
      "markdown-editor-toolbar",
      "markdown-formatting-toolbar",
      "markdown-editor-floating-toolbar",
      "markdown-editor-settings",
      "markdown-article-title",
      "markdown-article-status",
      "markdown-editor-status-bar",
    ]
    for identifier in requiredIdentifiers {
      assertUniqueIdentifier(identifier)
      let control = element(identifier: identifier)
      XCTAssertFalse(
        control.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        "Accessibility label must not be empty for \(identifier)."
      )
      XCTAssertFalse(control.frame.isEmpty, "Accessibility frame must exist for \(identifier).")
    }

    // A SwiftUI Menu also tags its internal menu element with the identifier,
    // so uniqueness is checked on the menu button that users actually click.
    let menuIdentifiers = [
      "markdown-insert-menu",
      "markdown-format-menu",
      "markdown-article-path-menu",
    ]
    for identifier in menuIdentifiers {
      XCTAssertTrue(
        element(identifier: identifier).waitForExistence(timeout: 10),
        "The \(identifier) menu must be reachable."
      )
      let clickable = [application.menuButtons, application.popUpButtons, application.buttons]
        .map { $0.matching(identifier: identifier) }
      XCTAssertEqual(
        clickable.map(\.count).reduce(0, +), 1,
        "Expected one clickable \(identifier) control."
      )
      let control = clickable.first { $0.count > 0 }?.firstMatch
      // macOS exposes a menu button's name as its title rather than its label.
      let name = [control?.label, control?.title].compactMap { $0 }.joined()
      XCTAssertFalse(
        name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        "Accessibility name must not be empty for \(identifier)."
      )
      XCTAssertFalse(control?.frame.isEmpty ?? true)
    }

    let hasInlineWritingToolIdentifiers = [
      "markdown-outline-button",
      "markdown-editor-more-actions-menu",
    ].allSatisfy { element(identifier: $0).exists }
    let hasInlineWritingToolNames =
      application.buttons["文章大纲"].exists
      && application.menuButtons["更多操作"].exists
    let hasCollapsedWritingTools =
      element(identifier: "markdown-writing-tools-menu").exists
      || application.menuButtons["写作工具"].exists
    XCTAssertTrue(
      hasCollapsedWritingTools || hasInlineWritingToolIdentifiers || hasInlineWritingToolNames,
      "Writing tools must remain accessible inline when they fit or through overflow otherwise."
    )

    if hasCollapsedWritingTools {
      let clickable = [application.menuButtons, application.popUpButtons, application.buttons]
        .map { $0.matching(identifier: "markdown-writing-tools-menu") }
      XCTAssertEqual(
        clickable.map(\.count).reduce(0, +), 1,
        "Expected one clickable collapsed writing-tools menu."
      )
      let writingTools =
        clickable.first { $0.count > 0 }?.firstMatch
        ?? application.menuButtons["写作工具"]
      application.activate()
      writingTools.click()
      if !writingTools.menus.firstMatch.waitForExistence(timeout: 1) {
        application.activate()
        writingTools.click()
      }
      let outline = writingTools.menuItems.matching(identifier: "markdown-outline-button")
        .firstMatch
      XCTAssertTrue(outline.waitForExistence(timeout: 3))
      XCTAssertEqual(outline.title, "文章大纲")
      application.typeKey(.escape, modifierFlags: [])
    } else {
      for (identifier, expectedItem) in [
        ("markdown-editor-ai-actions-menu", "续写"),
        ("markdown-editor-more-actions-menu", "专注模式"),
      ] {
        let clickable = [application.menuButtons, application.popUpButtons, application.buttons]
          .map { $0.matching(identifier: identifier) }
        XCTAssertEqual(
          clickable.map(\.count).reduce(0, +), 1,
          "Expected one clickable \(identifier) control."
        )
        guard let menu = clickable.first(where: { $0.count > 0 })?.firstMatch else {
          XCTFail("The \(identifier) menu is missing from the inline writing tools.")
          continue
        }
        application.activate()
        menu.click()
        XCTAssertTrue(
          application.menuItems[expectedItem].waitForExistence(timeout: 3), expectedItem)
        application.typeKey(.escape, modifierFlags: [])
      }
    }

    let title = element(identifier: "markdown-article-title")
    let metadata = element(identifier: "markdown-article-path-menu")
    let floatingToolbar = element(identifier: "markdown-editor-floating-toolbar")
    XCTAssertLessThanOrEqual(floatingToolbar.frame.maxY, title.frame.minY)
    XCTAssertLessThanOrEqual(floatingToolbar.frame.maxY, metadata.frame.minY)
    XCTAssertLessThanOrEqual(title.frame.maxX, metadata.frame.minX)
    XCTAssertTrue(window.frame.contains(floatingToolbar.frame))
    metadata.click()
    XCTAssertTrue(application.menuItems["复制相对路径"].waitForExistence(timeout: 3))
    XCTAssertTrue(application.menuItems["复制文件名"].exists)
    XCTAssertTrue(application.menuItems["在 Finder 中显示"].exists)
    application.typeKey(.escape, modifierFlags: [])

    let editor = element(identifier: "markdown-document-editor")
    editor.click()
    application.typeKey(XCUIKeyboardKey.tab.rawValue, modifierFlags: [])
    XCTAssertTrue(
      element(identifier: "markdown-formatting-toolbar").waitForExistence(timeout: 3),
      "Tab navigation must keep the formatting toolbar in the accessibility tree."
    )
    application.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(editor.exists, "Escape must not remove the editor from the workspace.")
  }

  func testLargestInterfaceTextScaleKeepsLongTitleToolbarAccessibleInLightAppearance() throws {
    try assertLargestInterfaceTextScaleLayout(appearance: "light", screenshotName: "light")
  }

  func testLargestInterfaceTextScaleKeepsLongTitleToolbarAccessibleInDarkAppearance() throws {
    try assertLargestInterfaceTextScaleLayout(appearance: "dark", screenshotName: "dark")
  }

  func testInterfaceTextScaleCanChangeLiveFromSettingsWithoutReplacingEditorContent() throws {
    try prepareTextScaleRepository()
    launchApplication(
      surface: "writing",
      additionalLaunchArguments: [
        "-workbenchAppearanceModeV1", "light",
      ],
      screenshotContentSize: CGSize(width: 900, height: 620)
    )

    showSettingsWindow()
    let initialSettings = currentSettingsWindow()
    select("settings-tab-appearance", revealing: "appearance-settings", in: initialSettings)
    revealSettingsElement(
      "settings-interface-text-scale-picker", scrollContainerIdentifier: "appearance-settings"
    )
    let initialPicker = element(identifier: "settings-interface-text-scale-picker")
    initialPicker.click()
    application.menuItems["100%"].click()
    initialSettings.buttons[XCUIIdentifierCloseWindow].click()
    assertIdentifierDisappears("settings-content")

    let editor = element(identifier: "markdown-document-editor")
    XCTAssertTrue(editor.waitForExistence(timeout: 10))
    editor.click()
    application.typeKey(.downArrow, modifierFlags: [.command])
    let originalBody = try XCTUnwrap(editor.value as? String)
    let marker = "LiveScale-\(UUID().uuidString)"
    let restorePasteboard = try preservePasteboard(with: marker)
    defer { restorePasteboard() }
    application.typeKey(.return, modifierFlags: [])
    application.typeKey("v", modifierFlags: [.command])
    XCTAssertEqual(
      XCTWaiter.wait(
        for: [
          XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value CONTAINS %@", marker),
            object: editor
          )
        ],
        timeout: 10
      ),
      .completed,
      "The live scale case must append and read back its body marker before opening Settings."
    )
    let bodyBeforeScale = try XCTUnwrap(editor.value as? String)
    XCTAssertTrue(
      bodyBeforeScale.contains(originalBody),
      "The live scale case must preserve the original body while appending its marker."
    )
    let title = element(identifier: "markdown-article-title")
    XCTAssertTrue(title.waitForExistence(timeout: 10))
    let originalTitleHeight = title.frame.height
    XCTAssertGreaterThan(originalTitleHeight, 0)

    showSettingsWindow()
    let settings = currentSettingsWindow()
    select("settings-tab-appearance", revealing: "appearance-settings", in: settings)
    let scalePicker = settings.descendants(matching: .any)
      .matching(identifier: "settings-interface-text-scale-picker")
      .firstMatch
    XCTAssertTrue(scalePicker.waitForExistence(timeout: 10))
    revealSettingsElement(
      "settings-interface-text-scale-picker", scrollContainerIdentifier: "appearance-settings"
    )
    XCTAssertTrue(scalePicker.isHittable)
    scalePicker.click()
    let largest = application.menuItems["150%"]
    XCTAssertTrue(largest.waitForExistence(timeout: 5))
    largest.click()
    XCTAssertEqual(
      XCTWaiter.wait(
        for: [
          XCTNSPredicateExpectation(
            predicate: NSPredicate(
              format: "value CONTAINS %@ OR label CONTAINS %@", "150%", "150%"),
            object: scalePicker
          )
        ],
        timeout: 10
      ),
      .completed,
      "Settings must commit the largest interface text scale selection."
    )

    settings.buttons[XCUIIdentifierCloseWindow].click()
    assertIdentifierDisappears("settings-content")
    XCTAssertEqual(
      XCTWaiter.wait(
        for: [
          XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in title.frame.height > originalTitleHeight + 1 },
            object: title
          )
        ],
        timeout: 10
      ),
      .completed,
      "The workbench title must reflect the live 150% interface text scale."
    )
    XCTAssertEqual(
      editor.value as? String,
      bodyBeforeScale,
      "Changing interface text scale must preserve the complete editor content, including its body marker."
    )
    let liveScreenshot = XCTAttachment(screenshot: application.windows.firstMatch.screenshot())
    liveScreenshot.name = "live-interface-text-scale-preserved-editor"
    liveScreenshot.lifetime = .keepAlways
    add(liveScreenshot)

    // Quit normally so the isolated defaults are flushed before relaunch.
    application.typeKey("q", modifierFlags: [.command])
    XCTAssertTrue(application.wait(for: .notRunning, timeout: 10))
    launchApplication(surface: "writing", screenshotContentSize: CGSize(width: 900, height: 620))
    let restoredTitle = element(identifier: "markdown-article-title")
    XCTAssertTrue(restoredTitle.waitForExistence(timeout: 10))
    let restoredScale = XCTNSPredicateExpectation(
      predicate: NSPredicate { _, _ in restoredTitle.frame.height > originalTitleHeight + 1 },
      object: restoredTitle)
    XCTAssertEqual(XCTWaiter.wait(for: [restoredScale], timeout: 10), .completed)
    XCTAssertGreaterThan(restoredTitle.frame.height, originalTitleHeight + 1)
    showSettingsWindow()
    let restoredSettings = currentSettingsWindow()
    select("settings-tab-appearance", revealing: "appearance-settings", in: restoredSettings)
    let restoredPicker = restoredSettings.descendants(matching: .any)
      .matching(identifier: "settings-interface-text-scale-picker").firstMatch
    XCTAssertTrue(restoredPicker.waitForExistence(timeout: 10))
    XCTAssertEqual(restoredPicker.value as? String, "150%")
    let settingsScreenshot = XCTAttachment(screenshot: restoredSettings.screenshot())
    settingsScreenshot.name = "persisted-interface-text-scale-settings"
    settingsScreenshot.lifetime = .keepAlways
    add(settingsScreenshot)
  }

  func preservePasteboard(with value: String) throws -> () -> Void {
    let pasteboard = NSPasteboard.general
    let originalItems = (pasteboard.pasteboardItems ?? []).map { item in
      item.types.compactMap { type in
        item.data(forType: type).map { (type, $0) }
      }
    }
    pasteboard.clearContents()
    guard pasteboard.setString(value, forType: .string) else {
      throw NSError(
        domain: "WorkspaceAccessibilityUITests",
        code: 1,
        userInfo: [NSLocalizedDescriptionKey: "Could not prepare the test pasteboard."]
      )
    }
    let fixtureChangeCount = pasteboard.changeCount
    return {
      guard pasteboard.changeCount == fixtureChangeCount else { return }
      pasteboard.clearContents()
      let restored = originalItems.map { values in
        let item = NSPasteboardItem()
        for (type, data) in values {
          item.setData(data, forType: type)
        }
        return item
      }
      if !restored.isEmpty {
        pasteboard.writeObjects(restored)
      }
    }
  }

  private func prepareTextScaleRepository() throws {
    let root = knowledgeLibraryRootURL.appendingPathComponent(
      "repository-fixture", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let gitPath = try XCTUnwrap(
      Bundle(for: Self.self).object(forInfoDictionaryKey: "WorkbenchXCUIGitPath") as? String)
    let git = Process()
    git.executableURL = URL(fileURLWithPath: gitPath)
    git.arguments = ["init", "--quiet", root.path]
    git.environment = ProcessInfo.processInfo.environment.merging([
      "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null",
    ]) { _, fixtureValue in fixtureValue }
    try git.run()
    git.waitUntilExit()
    XCTAssertEqual(git.terminationStatus, 0)
  }

  private func assertLargestInterfaceTextScaleLayout(
    appearance: String,
    screenshotName: String,
    file: StaticString = #filePath,
    line: UInt = #line
  ) throws {
    try prepareTextScaleRepository()
    launchApplication(
      surface: "writing",
      additionalLaunchArguments: [
        "-workbenchTextScaleV1", "largest",
        "-workbenchAppearanceModeV1", appearance,
      ],
      screenshotContentSize: CGSize(width: 900, height: 620)
    )

    let window = application.windows.firstMatch
    XCTAssertTrue(window.waitForExistence(timeout: 10), file: file, line: line)
    let titleText = "窄窗口与大字号验收：很长的文章标题需要完整保留，同时检查深浅色与 VoiceOver 的标题导航和工具栏操作"
    let title = element(identifier: "markdown-article-title")
    XCTAssertTrue(title.waitForExistence(timeout: 10), file: file, line: line)
    // Paste through the real field, independent of the current input method.
    // Restore the clipboard only if this test still owns its contents.
    let pasteboard = NSPasteboard.general
    let originalItems = (pasteboard.pasteboardItems ?? []).map { item in
      item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
    }
    pasteboard.clearContents()
    XCTAssertTrue(pasteboard.setString(titleText, forType: .string))
    let fixtureChangeCount = pasteboard.changeCount
    defer {
      if pasteboard.changeCount == fixtureChangeCount {
        pasteboard.clearContents()
        let restored = originalItems.map { values in
          let item = NSPasteboardItem()
          for (type, data) in values { item.setData(data, forType: type) }
          return item
        }
        if !restored.isEmpty { pasteboard.writeObjects(restored) }
      }
    }
    // A newly activated macOS window can move during the initial layout pass.
    // Retry only the idempotent replacement if the first click lost focus.
    for _ in 0..<3 {
      application.activate()
      title.doubleClick()
      application.typeKey("a", modifierFlags: [.command])
      application.typeKey("v", modifierFlags: [.command])
      let updated = XCTNSPredicateExpectation(
        predicate: NSPredicate(format: "value == %@", titleText), object: title
      )
      if XCTWaiter.wait(for: [updated], timeout: 2) == .completed { break }
    }
    XCTAssertEqual(
      title.value as? String,
      titleText,
      "The complete long article title must remain accessible.",
      file: file,
      line: line
    )

    let toolbarIdentifiers = [
      "markdown-editor-toolbar",
      "markdown-formatting-toolbar",
      "markdown-editor-floating-toolbar",
      "markdown-editor-status-bar",
    ]
    let toolbarElements = toolbarIdentifiers.map { identifier -> XCUIElement in
      let control = element(identifier: identifier)
      XCTAssertTrue(control.waitForExistence(timeout: 10), identifier, file: file, line: line)
      XCTAssertFalse(
        control.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        identifier,
        file: file,
        line: line
      )
      XCTAssertFalse(control.frame.isEmpty, identifier, file: file, line: line)
      XCTAssertTrue(
        window.frame.contains(control.frame),
        "\(identifier) must stay inside the workbench window.",
        file: file,
        line: line
      )
      return control
    }
    XCTAssertEqual(toolbarElements.count, toolbarIdentifiers.count, file: file, line: line)
    let path = element(identifier: "markdown-article-path-menu")
    XCTAssertTrue(path.waitForExistence(timeout: 10), file: file, line: line)
    let floatingToolbar = element(identifier: "markdown-editor-floating-toolbar")
    XCTAssertLessThanOrEqual(floatingToolbar.frame.maxY, title.frame.minY, file: file, line: line)
    XCTAssertLessThanOrEqual(floatingToolbar.frame.maxY, path.frame.minY, file: file, line: line)
    XCTAssertLessThanOrEqual(title.frame.maxX, path.frame.minX, file: file, line: line)
    XCTAssertTrue(
      window.frame.contains(title.frame),
      "The long title field must remain inside the workbench window.",
      file: file,
      line: line
    )

    let screenshot = XCTAttachment(screenshot: window.screenshot())
    screenshot.name = "largest-interface-text-scale-\(screenshotName)-900x620"
    screenshot.lifetime = .keepAlways
    add(screenshot)
  }

  func testWritingCreateButtonPreservesLocalAndSiteScopes() throws {
    launchApplication(surface: "writing", screenshotContentSize: CGSize(width: 1440, height: 900))
    let picker = element(identifier: "writing-content-scope")
    XCTAssertTrue(picker.waitForExistence(timeout: 10))
    for (scope, label) in [("仅本地草稿", "新建仅本地草稿"), ("当前站点", "新建站点文章")] {
      picker.click()
      let choice = application.menuItems[scope].firstMatch
      XCTAssertTrue(choice.waitForExistence(timeout: 5))
      choice.click()
      let create = element(identifier: "writing-create-article")
      let ready = XCTNSPredicateExpectation(
        predicate: NSPredicate(format: "label == %@", label), object: create)
      XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 5), .completed)
      create.click()
      let title = element(identifier: "markdown-article-title")
      let expectedTitle = scope == "仅本地草稿" ? "未命名草稿" : "未命名文章"
      let created = XCTNSPredicateExpectation(
        predicate: NSPredicate(format: "value == %@", expectedTitle), object: title)
      XCTAssertEqual(XCTWaiter.wait(for: [created], timeout: 10), .completed)
      XCTAssertEqual(create.label, label)
      XCTAssertEqual(picker.value as? String, scope)
      // The text view exposes the complete source, including the folded Front Matter.
      let editor = element(identifier: "markdown-document-editor")
      let loaded = XCTNSPredicateExpectation(
        predicate: NSPredicate(format: "value CONTAINS %@", expectedTitle), object: editor)
      XCTAssertEqual(XCTWaiter.wait(for: [loaded], timeout: 5), .completed)
      let source = try XCTUnwrap(editor.value as? String)
      let fence = String(source.prefix(while: { !$0.isNewline }))
      XCTAssertTrue(["---", "+++"].contains(fence))
      let closing = try XCTUnwrap(source.range(of: "\n\(fence)\n\n"))
      XCTAssertTrue(source[..<closing.lowerBound].contains(expectedTitle))
      XCTAssertEqual(String(source[closing.upperBound...]), "")
      let capture = XCTAttachment(screenshot: application.windows.firstMatch.screenshot())
      capture.name = "Empty editor hint – \(scope)"
      capture.lifetime = .keepAlways
      add(capture)
    }
  }

  func testWritingSearchChipsKeepTheCaretAndHideOnBlur() throws {
    launchApplication(surface: "writing", screenshotContentSize: CGSize(width: 1440, height: 900))
    let editor = element(identifier: "markdown-document-editor")
    XCTAssertTrue(editor.waitForExistence(timeout: 10))
    editor.click()
    let search = element(identifier: "writing-draft-search")
    let category = element(identifier: "writing-search-category")
    XCTAssertFalse(category.exists)
    search.click()
    for token in ["category", "tag", "exclude", "body"] {
      assertUniqueIdentifier("writing-search-" + token)
    }
    let capture = XCTAttachment(screenshot: application.windows.firstMatch.screenshot())
    capture.name = "Article list search shortcuts"
    capture.lifetime = .keepAlways
    add(capture)
    category.click()
    pasteLiteral("notes")
    XCTAssertEqual(search.value as? String, "category:notes")
    element(identifier: "writing-search-tag").click()
    XCTAssertEqual(search.value as? String, "category:notes tag:")
    element(identifier: "writing-search-exclude").click()
    XCTAssertEqual(search.value as? String, "category:notes -tag:")
    pasteLiteral("old")
    XCTAssertEqual(search.value as? String, "category:notes -tag:old")
    element(identifier: "writing-search-body").click()
    XCTAssertEqual(search.value as? String, "category:notes -tag:old body:")
    pasteLiteral("\"two words\"")
    XCTAssertEqual(search.value as? String, "category:notes -tag:old body:\"two words\"")
    application.typeKey("a", modifierFlags: [.command])
    application.typeKey(.delete, modifierFlags: [])
    editor.click()
    assertDisappears(category)
  }

  func testWritingHomeExpandsRecentArticlesAndReturnsToTheEditor() {
    launchApplication(surface: "writing", screenshotContentSize: CGSize(width: 1440, height: 900))
    let editor = element(identifier: "markdown-document-editor")
    XCTAssertTrue(editor.waitForExistence(timeout: 10))
    let home = element(identifier: "writing-open-home")
    XCTAssertTrue(home.waitForExistence(timeout: 5))
    home.click()
    let all = element(identifier: "writing-home-show-all-recent")
    XCTAssertTrue(all.waitForExistence(timeout: 5))
    all.click()
    let list = element(identifier: "writing-home-all-recent")
    XCTAssertTrue(list.waitForExistence(timeout: 5))
    application.typeKey(.escape, modifierFlags: [])
    assertDisappears(list)
    element(identifier: "writing-home-resume").click()
    XCTAssertTrue(editor.waitForExistence(timeout: 5))
  }

  func testFirstRunOffersAllWritingExperiences() {
    launchFirstRunApplication()
    openFirstRunSetupWizard()
    for mode in ["simple", "blog", "professional"] {
      XCTAssertTrue(
        element(identifier: "first-run-experience-" + mode).waitForExistence(timeout: 5))
    }
  }

  func testWritingLayoutAndInformationKeepSecondaryActionsInContext() throws {
    launchApplication(surface: "writing", screenshotContentSize: CGSize(width: 1440, height: 900))
    XCTAssertTrue(element(identifier: "markdown-document-editor").waitForExistence(timeout: 10))
    let layout = element(identifier: "writing-layout-menu")
    XCTAssertTrue(layout.waitForExistence(timeout: 5))
    layout.click()
    for title in ["写作方式", "标准三栏", "写作与列表", "校对与信息", "发布与检查", "启动布局", "显示选项"] {
      XCTAssertTrue(application.menuItems[title].firstMatch.waitForExistence(timeout: 3), title)
    }
    XCTAssertFalse(application.menuItems["本站图片导入"].firstMatch.exists)
    application.typeKey(.escape, modifierFlags: [])
    let tabs = element(identifier: "workspace-inspector-tabs")
    if !tabs.exists { element(identifier: "workspace-inspector-toggle").click() }
    XCTAssertTrue(tabs.waitForExistence(timeout: 5))
    selectInspectorTab("信息", in: tabs)
    let inspector = element(identifier: "article-inspector")
    let resources = element(identifier: "article-metadata-writing-resources")
    let disclosure = resources.disclosureTriangles["写作与关联"].firstMatch
    XCTAssertTrue(disclosure.waitForExistence(timeout: 5))
    let series = inspector.textFields["系列名称"]
    XCTAssertFalse(series.exists)
    clickScrollableControl(disclosure, in: inspector, disclosureLeadingInset: 26)
    XCTAssertTrue(series.waitForExistence(timeout: 5))
    XCTAssertFalse(inspector.textFields["文章固定链接"].exists)
    clickScrollableControl(disclosure, in: inspector, disclosureLeadingInset: 26)
    assertDisappears(series)
    let imagesToggle = inspector.disclosureTriangles.matching(
      identifier: "article-inspector-group-images"
    ).firstMatch
    XCTAssertTrue(imagesToggle.waitForExistence(timeout: 5))
    XCTAssertTrue(imagesToggle.label.hasPrefix("封面与图片"))
    clickScrollableControl(imagesToggle, in: inspector, disclosureLeadingInset: 26)
    let preset = element(identifier: "article-images-import-preset")
    XCTAssertTrue(preset.waitForExistence(timeout: 5))
    clickScrollableControl(preset, in: inspector)
    XCTAssertTrue(application.menuItems["生成唯一文件名"].firstMatch.waitForExistence(timeout: 5))
    application.typeKey(.escape, modifierFlags: [])
  }

  func testWritingArticleStateCanSwitchBetweenDraftAndReady() throws {
    launchApplication(surface: "writing", screenshotContentSize: CGSize(width: 1440, height: 900))
    let tabs = element(identifier: "workspace-inspector-tabs")
    if !tabs.exists {
      element(identifier: "workspace-inspector-toggle").click()
    }
    XCTAssertTrue(tabs.waitForExistence(timeout: 5))
    selectInspectorTab("信息", in: tabs)
    let inspector = element(identifier: "article-inspector")
    XCTAssertTrue(inspector.waitForExistence(timeout: 5))
    let picker = element(identifier: "article-state-picker")

    for title in ["草稿", "待发布", "草稿"] {
      clickScrollableControl(picker, in: inspector)
      let option = application.menuItems[title].firstMatch
      XCTAssertTrue(option.waitForExistence(timeout: 5))
      XCTAssertTrue(option.isEnabled, "The article state must be selectable: \(title)")
      option.click()
      XCTAssertEqual(
        XCTWaiter.wait(
          for: [
            XCTNSPredicateExpectation(
              predicate: NSPredicate(format: "value == %@", title), object: picker)
          ], timeout: 5),
        .completed
      )
      assertDisappears(option)
    }
    let screenshot = XCTAttachment(screenshot: application.windows.firstMatch.screenshot())
    screenshot.name = "Article state after draft-ready-draft transitions"
    screenshot.lifetime = .keepAlways
    add(screenshot)
  }

  func testWritingSecondaryControlsKeepKeyboardAccessAndAdvancedMetadataCollapsed() throws {
    launchApplication(surface: "writing", screenshotContentSize: CGSize(width: 1440, height: 900))

    let editor = element(identifier: "markdown-document-editor")
    XCTAssertTrue(editor.waitForExistence(timeout: 10))
    // Park the pointer in the editor: no status-bar hover or overflow menu
    // opening may be needed to install either keyboard command.
    editor.click()
    XCTAssertTrue(
      element(identifier: "markdown-cursor-position-button").waitForExistence(timeout: 5))
    XCTAssertFalse(element(identifier: "markdown-version-history-button").exists)

    application.typeKey("l", modifierFlags: [.command])
    let lineField = element(identifier: "markdown-go-to-line-field")
    XCTAssertTrue(
      lineField.waitForExistence(timeout: 5),
      "Command-L must open Go to Line before the first status-bar hover."
    )
    XCTAssertTrue(lineField.isHittable, "The hidden anchor must still present a usable popover.")
    lineField.click()
    application.typeKey("a", modifierFlags: [.command])
    lineField.typeText("2")
    application.typeKey(.return, modifierFlags: [])
    assertDisappears(lineField)

    application.typeKey("l", modifierFlags: [.command])
    XCTAssertTrue(lineField.waitForExistence(timeout: 5))
    XCTAssertEqual(
      lineField.value as? String, "2",
      "Reopening Go to Line must reflect the submitted cursor position."
    )
    application.buttons["取消"].click()
    assertDisappears(lineField)

    let statusBar = element(identifier: "markdown-editor-status-bar")
    let writingWindow = application.windows.firstMatch
    let statusFrame = statusBar.frame
    let windowFrame = writingWindow.frame
    let statusCenter = CGPoint(x: statusFrame.midX, y: statusFrame.midY)
    XCTAssertFalse(statusFrame.isEmpty)
    XCTAssertTrue(windowFrame.insetBy(dx: 1, dy: 1).contains(statusCenter))
    for stage in ["before", "after"] {
      if stage == "after" {
        writingWindow.coordinate(withNormalizedOffset: .zero).withOffset(
          CGVector(dx: statusCenter.x - windowFrame.minX, dy: statusCenter.y - windowFrame.minY)
        ).hover()
      }
      let screenshot = XCTAttachment(screenshot: application.screenshot())
      screenshot.name = "Status bar \(stage) coordinate hover"
      screenshot.lifetime = .keepAlways
      add(screenshot)
      let hierarchy = XCTAttachment(
        string: "Status frame: \(statusFrame); window frame: \(windowFrame)\n"
          + "Mouse location (AppKit screen coordinates): \(NSEvent.mouseLocation)\n"
          + "Screen frames (AppKit screen coordinates): \(NSScreen.screens.map(\.frame))\n"
          + "Frontmost bundle: \(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "<nil>"); "
          + "PID: \(NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0)\n"
          + "Status isHittable: \(statusBar.isHittable)\n"
          + application.debugDescription
      )
      hierarchy.name = "Status hierarchy \(stage) coordinate hover"
      hierarchy.lifetime = .keepAlways
      add(hierarchy)
    }
    let cursor = element(identifier: "markdown-cursor-position-button")
    XCTAssertTrue(cursor.waitForExistence(timeout: 5))
    XCTAssertEqual(cursor.value as? String, "行 2，列 1")
    editor.hover()
    XCTAssertTrue(cursor.exists)

    let title = try XCTUnwrap(element(identifier: "markdown-article-title").value as? String)
    let originalBody = try XCTUnwrap(editor.value as? String)
    let duplicateHeading = "# \(title)\n"
    // The native editor exposes its complete source, including folded Front
    // Matter. Preserve that prefix while removing only the first body H1.
    let headingRange = try XCTUnwrap(originalBody.range(of: duplicateHeading))
    let sourcePrefix = originalBody[..<headingRange.lowerBound]
    XCTAssertTrue(sourcePrefix.hasPrefix("+++") || sourcePrefix.hasPrefix("---"))
    let duplicateNotice = element(identifier: "markdown-duplicate-body-title-notice")
    XCTAssertTrue(duplicateNotice.waitForExistence(timeout: 5))
    element(identifier: "markdown-remove-duplicate-body-title").click()
    var bodyWithoutHeading = originalBody
    bodyWithoutHeading.removeSubrange(headingRange)
    XCTAssertEqual(
      XCTWaiter.wait(
        for: [
          XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", bodyWithoutHeading), object: editor)
        ], timeout: 5),
      .completed,
      "Removing the duplicate title must preserve every character after the opening H1."
    )
    XCTAssertEqual(element(identifier: "markdown-article-title").value as? String, title)
    assertDisappears(duplicateNotice)
    editor.click()
    application.typeKey("z", modifierFlags: [.command])
    XCTAssertEqual(
      XCTWaiter.wait(
        for: [
          XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", originalBody), object: editor)
        ], timeout: 5),
      .completed,
      "Native Undo must restore the exact original body."
    )
    XCTAssertEqual(element(identifier: "markdown-article-title").value as? String, title)
    XCTAssertTrue(duplicateNotice.waitForExistence(timeout: 5))

    application.typeKey("h", modifierFlags: [.command, .option, .control])
    let history = element(identifier: "data-management-drafts-task")
    XCTAssertTrue(
      history.waitForExistence(timeout: 5),
      "The article history shortcut must work without opening More Actions."
    )
    XCTAssertTrue(history.staticTexts[title].exists, "History must target the edited article.")
    element(identifier: "data-management-drafts-task-close").click()
    assertDisappears(history)

    let tabs = element(identifier: "workspace-inspector-tabs")
    if !tabs.exists {
      element(identifier: "workspace-inspector-toggle").click()
    }
    XCTAssertTrue(tabs.waitForExistence(timeout: 5))
    selectInspectorTab("信息", in: tabs)
    let inspector = element(identifier: "article-inspector")
    XCTAssertTrue(inspector.waitForExistence(timeout: 5))
    let publishDates = inspector.datePickers.matching(
      NSPredicate(format: "label CONTAINS %@", "文章发布时间")
    )
    XCTAssertEqual(publishDates.count, 0, "Publication settings start collapsed.")
    let commonMetadata = [
      element(identifier: "article-state-picker"),
      inspector.textFields["分类"],
      inspector.textFields["标签"],
      inspector.textFields["文章摘要"],
    ]
    for field in commonMetadata {
      XCTAssertTrue(field.waitForExistence(timeout: 5))
      XCTAssertFalse(field.frame.isEmpty)
    }
    for (previous, next) in zip(commonMetadata, commonMetadata.dropFirst()) {
      XCTAssertLessThan(
        previous.frame.minY, next.frame.minY,
        "Common metadata must appear in state, categories, tags, summary order."
      )
    }
    let advanced = element(identifier: "article-metadata-advanced")
    XCTAssertTrue(advanced.waitForExistence(timeout: 5))
    let slug = inspector.textFields["文章固定链接"]
    XCTAssertFalse(slug.exists, "Slug must remain inside the initially collapsed Advanced group.")
    XCTAssertFalse(element(identifier: "article-publish-reminder").exists)
    let advancedLabel = advanced.disclosureTriangles["发布与高级设置"].firstMatch
    XCTAssertTrue(advancedLabel.waitForExistence(timeout: 5))
    let inspectorScroll = inspector
    clickScrollableControl(advancedLabel, in: inspectorScroll, disclosureLeadingInset: 26)
    XCTAssertTrue(slug.waitForExistence(timeout: 5))
    XCTAssertEqual(publishDates.count, 1, "The article publication date must have one date picker.")
    XCTAssertFalse(publishDates.firstMatch.frame.isEmpty)
    XCTAssertLessThan(inspector.textFields["文章摘要"].frame.minY, publishDates.firstMatch.frame.minY)
    XCTAssertTrue(element(identifier: "article-publish-reminder").waitForExistence(timeout: 5))
    XCTAssertTrue(slug.isEnabled)
    let editedSlug = "writing-ui-folded-slug"
    slug.click()
    application.typeKey("a", modifierFlags: [.command])
    let slugInputScreenshot = XCTAttachment(screenshot: application.screenshot())
    slugInputScreenshot.name = "Slug field before replacement input"
    slugInputScreenshot.lifetime = .keepAlways
    add(slugInputScreenshot)
    let slugInputHierarchy = XCTAttachment(string: application.debugDescription)
    slugInputHierarchy.name = "Slug hierarchy before replacement input"
    slugInputHierarchy.lifetime = .keepAlways
    add(slugInputHierarchy)
    pasteLiteral(editedSlug)
    let slugEditAppeared = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "value == %@", editedSlug), object: slug
    )
    XCTAssertEqual(XCTWaiter.wait(for: [slugEditAppeared], timeout: 5), .completed)
    // Fold directly without Return or an intermediate focus change: removing
    // the focused field must commit its pending edit before it disappears.
    clickScrollableControl(advancedLabel, in: inspectorScroll, disclosureLeadingInset: 26)
    assertDisappears(slug)
    XCTAssertEqual(publishDates.count, 0)
    assertDisappears(element(identifier: "article-publish-reminder"))
    clickScrollableControl(advancedLabel, in: inspectorScroll, disclosureLeadingInset: 26)
    XCTAssertTrue(slug.waitForExistence(timeout: 5))
    XCTAssertEqual(slug.value as? String, editedSlug)
    clickScrollableControl(advancedLabel, in: inspectorScroll, disclosureLeadingInset: 26)
    assertDisappears(slug)

    let saveStatus = element(identifier: "markdown-editor-save-status")
    XCTAssertTrue(saveStatus.waitForExistence(timeout: 5))
    let changesSaved = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "value CONTAINS %@", "已保存"), object: saveStatus
    )
    XCTAssertEqual(
      XCTWaiter.wait(for: [changesSaved], timeout: 15), .completed,
      "Editing and folding Slug must finish saving the isolated fixture."
    )
    XCTAssertFalse(element(identifier: "markdown-editor-save-failure").exists)

    // Query clickable controls only: SwiftUI also gives its internal menu
    // container the same identifier as the visible AI menu button.
    let aiMenus = [application.menuButtons, application.popUpButtons, application.buttons]
      .map { $0.matching(identifier: "markdown-editor-ai-actions-menu") }
    XCTAssertEqual(aiMenus.map(\.count).reduce(0, +), 1)
    let aiMenu = try XCTUnwrap(aiMenus.first { $0.count > 0 }?.firstMatch)
    aiMenu.click()
    let configure = application.menuItems.matching(identifier: "markdown-ai-configure-action")
      .firstMatch
    XCTAssertTrue(configure.waitForExistence(timeout: 5))
    XCTAssertTrue(
      configure.isEnabled, "The no-key fixture must offer an actionable configuration entry.")
    let openAIMenu = application.menus
      .containing(.menuItem, identifier: "markdown-ai-configure-action").firstMatch
    XCTAssertTrue(openAIMenu.waitForExistence(timeout: 5))
    let menuGroups = ["选区", "全文", "发布"].map { name in
      openAIMenu.descendants(matching: .any)
        .matching(NSPredicate(format: "label == %@ OR title == %@", name, name)).firstMatch
    }
    for group in menuGroups {
      XCTAssertTrue(group.waitForExistence(timeout: 5))
    }
    let groupedActions = [
      ["改写", "翻译"],
      ["续写", "内容审查", "引用资料"],
      ["补全文章信息…", "社交文案", "发布资产包"],
    ]
    for (index, titles) in groupedActions.enumerated() {
      for actionTitle in titles {
        let action = openAIMenu.menuItems[actionTitle]
        XCTAssertTrue(action.waitForExistence(timeout: 5), actionTitle)
        if !["改写", "翻译"].contains(actionTitle) {
          XCTAssertFalse(action.isEnabled, "Missing credentials must disable \(actionTitle).")
        }
        XCTAssertGreaterThan(action.frame.minY, menuGroups[index].frame.minY)
        if index + 1 < menuGroups.count {
          XCTAssertLessThan(action.frame.minY, menuGroups[index + 1].frame.minY)
        }
      }
    }
    let selectionSubmenus = [
      ("改写", ["自然", "读者友好", "正式", "轻松", "技术", "润色", "扩写", "压缩", "简化", "摘要", "删减冗余"]),
      ("翻译", ["选区翻译中文", "选区翻译英文"]),
    ]
    for (submenuTitle, leafTitles) in selectionSubmenus {
      let navigation = openAIMenu.menuItems[submenuTitle]
      navigation.hover()
      let submenu = navigation.menus.firstMatch
      XCTAssertTrue(submenu.waitForExistence(timeout: 5), submenuTitle)
      for leafTitle in leafTitles {
        let leaf = submenu.menuItems.matching(
          NSPredicate(format: "title == %@ OR label == %@", leafTitle, leafTitle)
        ).firstMatch
        XCTAssertTrue(leaf.waitForExistence(timeout: 5), leafTitle)
        XCTAssertFalse(leaf.isEnabled, "Missing credentials must disable \(leafTitle).")
      }
    }
    configure.click()
    XCTAssertTrue(element(identifier: "settings-content").waitForExistence(timeout: 10))
    XCTAssertTrue(element(identifier: "settings-ai-key-input").waitForExistence(timeout: 5))
    currentSettingsWindow().buttons[XCUIIdentifierCloseWindow].click()
    assertIdentifierDisappears("settings-content")
  }

  func testWritingFloatingToolbarStaysWithinEditorAndKeepsPathActionsReachable() throws {
    launchApplication(surface: "writing", screenshotContentSize: CGSize(width: 1440, height: 820))
    let toolbar = element(identifier: "markdown-editor-floating-toolbar")
    let editor = element(identifier: "markdown-document-editor")
    let title = element(identifier: "markdown-article-title")
    let path = element(identifier: "markdown-article-path-menu")
    XCTAssertTrue(toolbar.waitForExistence(timeout: 10))
    XCTAssertTrue(editor.exists)
    XCTAssertLessThan(toolbar.frame.width, editor.frame.width)
    XCTAssertGreaterThanOrEqual(toolbar.frame.minX, editor.frame.minX)
    XCTAssertLessThanOrEqual(toolbar.frame.maxX, editor.frame.maxX)
    XCTAssertLessThanOrEqual(toolbar.frame.maxY, title.frame.minY)
    XCTAssertLessThanOrEqual(toolbar.frame.maxY, path.frame.minY)
    XCTAssertLessThanOrEqual(title.frame.maxX, path.frame.minX)
    let pathOrigin = path.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    pathOrigin.click()
    if !path.menus.firstMatch.waitForExistence(timeout: 1) {
      pathOrigin.click()
    }
    for action in ["复制相对路径", "复制绝对路径", "复制文件名", "在 Finder 中显示"] {
      XCTAssertTrue(path.menuItems[action].waitForExistence(timeout: 3), action)
    }
    application.typeKey(.escape, modifierFlags: [])
  }

  func testWritingFocusIsSharedByShortcutToolbarAndEditorMenu() throws {
    launchApplication(surface: "writing", screenshotContentSize: CGSize(width: 1440, height: 820))
    let focus = element(identifier: "workspace-writing-focus")
    let rail = "workspace-primary-navigation-rail"
    let list = "writing-draft-list"
    let inspector = "workspace-inspector"
    for identifier in [rail, list, inspector] { assertIdentifierExists(identifier) }
    application.activate()
    application.typeKey("f", modifierFlags: [.command, .shift])
    for identifier in [rail, list, inspector] { assertIdentifierDisappears(identifier) }
    assertIdentifierExists("markdown-document-editor")
    focus.click()
    for identifier in [rail, list, inspector] { assertIdentifierExists(identifier) }

    element(identifier: "markdown-editor-more-actions-menu").click()
    let toggle = application.menuItems.matching(identifier: "markdown-focus-mode-toggle").firstMatch
    XCTAssertTrue(toggle.waitForExistence(timeout: 3))
    toggle.click()
    for identifier in [rail, list, inspector] { assertIdentifierDisappears(identifier) }
    application.typeKey("f", modifierFlags: [.command, .shift])
    for identifier in [rail, list, inspector] { assertIdentifierExists(identifier) }

    element(identifier: "workspace-inspector-toggle").click()
    assertIdentifierDisappears(inspector)
    focus.click()
    assertIdentifierDisappears(rail)
    focus.click()
    assertIdentifierExists(list)
    XCTAssertFalse(element(identifier: inspector).exists)
  }

  func testWritingInspectorYieldsToTypingAndNarrowingBeforeArticleList() throws {
    // Use the same writing workspace as the narrow-window case below.
    // The "writing" screenshot preset forces a compact inspector override.
    launchApplication(
      surface: "seo-social-preview", screenshotContentSize: CGSize(width: 1440, height: 820))
    let window = application.windows.firstMatch
    // The trailing title-bar area can contain the publish action.
    activateWindow(window)
    let inspector = element(identifier: "workspace-inspector")
    let editor = element(identifier: "markdown-document-editor")
    XCTAssertEqual(window.frame.width, 1440, accuracy: 2)
    XCTAssertTrue(element(identifier: "writing-draft-list").waitForExistence(timeout: 10))
    XCTAssertTrue(inspector.waitForExistence(timeout: 10))
    let wideScreenshot = XCTAttachment(screenshot: window.screenshot())
    wideScreenshot.name = "writing-layout-1440"
    wideScreenshot.lifetime = .keepAlways
    add(wideScreenshot)
    let originalEditorWidth = editor.frame.width
    editor.click()
    editor.typeText("1234567890")
    assertIdentifierDisappears("workspace-inspector")
    XCTAssertTrue(
      (editor.value as? String)?.contains("1234567890") == true,
      "Collapsing the Inspector during typing must preserve the complete entered text."
    )
    XCTAssertTrue(element(identifier: "writing-draft-list").exists)
    XCTAssertGreaterThan(editor.frame.width, originalEditorWidth + 200)

    element(identifier: "workspace-inspector-toggle").click()
    XCTAssertTrue(inspector.waitForExistence(timeout: 10))
    // Anchor the drag to a visible toolbar control. The window's center
    // can be covered even when its top edge and resize handle are clear.
    let toggle = element(identifier: "workspace-inspector-toggle")
    let anchor = toggle.coordinate(withNormalizedOffset: .zero)
    let source = anchor.screenPoint
    let edge = anchor.withOffset(
      CGVector(dx: window.frame.maxX - 1 - source.x, dy: window.frame.minY + 90 - source.y))
    edge.hover()
    edge.click(
      forDuration: 0.25,
      thenDragTo: edge.withOffset(CGVector(dx: 1180 - window.frame.width, dy: 0)))
    let resized = XCTNSPredicateExpectation(
      predicate: NSPredicate { _, _ in abs(window.frame.width - 1180) <= 2 }, object: window)
    XCTAssertEqual(XCTWaiter.wait(for: [resized], timeout: 5), .completed)
    XCTAssertEqual(window.frame.width, 1180, accuracy: 2)
    assertIdentifierDisappears("workspace-inspector")
    XCTAssertTrue(element(identifier: "writing-draft-list").exists)
    let narrowScreenshot = XCTAttachment(screenshot: window.screenshot())
    narrowScreenshot.name = "writing-layout-1180"
    narrowScreenshot.lifetime = .keepAlways
    add(narrowScreenshot)

    element(identifier: "workspace-inspector-toggle").click()
    XCTAssertTrue(inspector.waitForExistence(timeout: 10))
    XCTAssertFalse(element(identifier: "writing-draft-list").exists)
  }

  func testNarrowWritingInspectorRevealImmediatelyReplacesArticleList() throws {
    launchApplication(
      surface: "seo-social-preview", screenshotContentSize: CGSize(width: 1180, height: 820))
    let window = application.windows.firstMatch
    // The trailing title-bar area can contain the publish action.
    activateWindow(window)
    let inspectorToggle = element(identifier: "workspace-inspector-toggle")
    XCTAssertTrue(inspectorToggle.waitForExistence(timeout: 10))
    XCTAssertTrue(element(identifier: "writing-draft-list").exists)
    XCTAssertFalse(element(identifier: "workspace-inspector").exists)

    inspectorToggle.click()
    assertIdentifierExists("workspace-inspector")
    assertIdentifierDisappears("writing-draft-list")
    XCTAssertEqual(inspectorToggle.value as? String, "信息")
    XCTAssertEqual(window.frame.width, 1180, accuracy: 2)

    inspectorToggle.click()
    assertIdentifierDisappears("workspace-inspector")
    assertIdentifierExists("writing-draft-list")
    XCTAssertEqual(window.frame.width, 1180, accuracy: 2)
  }

  func testEditorAppearanceButtonOpensTheEditorSettingsPage() throws {
    launchApplication(surface: "writing")
    let appearanceButton = element(identifier: "markdown-editor-settings")
    XCTAssertTrue(appearanceButton.waitForExistence(timeout: 10))
    XCTAssertTrue(appearanceButton.isHittable)
    appearanceButton.click()
    assertIdentifierExists("editor-comfort-popover")
    for control in [
      "font-style", "font-size", "line-spacing", "body-width", "warm-paper", "paragraph-focus",
      "live-block-previews", "more",
    ] {
      assertIdentifierExists("editor-comfort-\(control)")
    }
    XCTAssertFalse(element(identifier: "editor-settings").exists)
    let preview = element(identifier: "editor-comfort-live-block-previews")
    let original = String(describing: try XCTUnwrap(preview.value))
    preview.click()
    XCTAssertNotEqual(String(describing: try XCTUnwrap(preview.value)), original)
    preview.click()
    XCTAssertEqual(String(describing: try XCTUnwrap(preview.value)), original)
    element(identifier: "editor-comfort-more").click()

    assertIdentifierExists("editor-settings")
    assertIdentifierDisappears("editor-comfort-popover")
    assertUniqueIdentifier("editor-font-size")
    XCTAssertFalse(element(identifier: "editor-typewriter-mode").exists)
    XCTAssertFalse(element(identifier: "editor-paragraph-spotlight").exists)
    XCTAssertFalse(element(identifier: "editor-current-paragraph-highlight").exists)
  }

  func testRSSReaderUsesTheMainWorkspaceFramework() throws {
    launchApplication(surface: "writing")
    let windowCountBeforeSelection = application.windows.count
    let inspectorToggle = element(identifier: "workspace-inspector-toggle")
    XCTAssertTrue(
      inspectorToggle.waitForExistence(timeout: 10),
      "The shared Inspector toggle was unavailable before opening RSS."
    )
    if !element(identifier: "workspace-inspector").exists {
      inspectorToggle.click()
      XCTAssertTrue(
        element(identifier: "workspace-inspector").waitForExistence(timeout: 10),
        "The shared Inspector did not open before the RSS route change."
      )
    }

    select(
      "workspace-sidebar-rss",
      revealing: "rss-article-list"
    )

    for identifier in [
      "workspace-sidebar",
      "workspace-primary-navigation-rail",
      "workspace-sidebar-rss",
      "rss-reader-sidebar",
      "rss-reader-workspace",
      "rss-article-list",
    ] {
      assertUniqueIdentifier(identifier)
    }
    XCTAssertTrue(
      element(identifier: "rss-library-inspector-panel").waitForExistence(timeout: 10),
      "Selecting RSS must keep the shared Inspector open and route it to RSS content."
    )

    let articleRow = application.descendants(matching: .any)
      .matching(NSPredicate(format: "identifier BEGINSWITH %@", "rss-article-row-"))
      .firstMatch
    XCTAssertTrue(
      articleRow.waitForExistence(timeout: 10),
      "The RSS fixture article was unavailable."
    )
    articleRow
      .coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
      .click()
    assertUniqueIdentifier("rss-reader-detail")

    XCTAssertEqual(
      application.windows.count,
      windowCountBeforeSelection,
      "Selecting RSS must reuse the main workspace instead of opening another window."
    )
  }

  private func focusEditorForPaste(
    _ editor: XCUIElement, viewport: XCUIElement, window: XCUIElement
  ) throws {
    application.activate()
    let visibleEditor = editor.frame.intersection(viewport.frame)
      .intersection(window.frame).insetBy(dx: 20, dy: 20)
    XCTAssertFalse(visibleEditor.isEmpty)
    // A text view can extend far outside its clip view. Click inside the
    // visible text column and confirm that the test bundle owns the keyboard.
    let origin = window.coordinate(withNormalizedOffset: .zero)
    let screenOrigin = origin.screenPoint
    origin.withOffset(
      CGVector(
        dx: visibleEditor.minX + visibleEditor.width * 0.25 - screenOrigin.x,
        dy: visibleEditor.midY - screenOrigin.y)
    ).click()
    let expectedAppID = try XCTUnwrap(Bundle(url: try runtimeAppURL())?.bundleIdentifier)
    let foreground = XCTNSPredicateExpectation(
      predicate: NSPredicate { _, _ in
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier == expectedAppID
      }, object: application)
    let foregroundResult = XCTWaiter.wait(for: [foreground], timeout: 5)
    let focusEvidence = XCTAttachment(
      string: """
        Expected app: \(expectedAppID)
        Frontmost app: \(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "nil")
        XCTest app state: \(application.state.rawValue)
        Window: \(window.frame)
        Editor: \(editor.frame)
        Scroll viewport: \(viewport.frame)
        Visible input rectangle: \(visibleEditor)
        """)
    focusEvidence.name = "Editor input focus and geometry"
    focusEvidence.lifetime = .keepAlways
    add(focusEvidence)
    XCTAssertEqual(foregroundResult, .completed, "The test app must receive the paste keystrokes.")
  }

  func testSavedLongArticleReopensAndAcceptsFirstWheelScroll() throws {
    let repositoryRoot = knowledgeLibraryRootURL.appendingPathComponent(
      "long-article-zola", isDirectory: true)
    try FileManager.default.createDirectory(
      at: repositoryRoot.appendingPathComponent("content/posts"), withIntermediateDirectories: true)
    try "base_url = \"https://example.invalid\"\ntitle = \"Long article acceptance\"\n".write(
      to: repositoryRoot.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
    try initializeAcceptanceRepository(at: repositoryRoot)
    launchApplication(surface: nil)
    completeDataRootSetupIfNeeded()
    openFirstRunSetupWizard()
    completeFirstRunRepositorySetup(at: repositoryRoot, replacingExistingRepository: false)
    XCTAssertTrue(element(identifier: "first-run-writing-summary").waitForExistence(timeout: 45))
    let createArticle = element(identifier: "first-run-create-article")
    XCTAssertTrue(createArticle.waitForExistence(timeout: 5))
    createArticle.click()
    let editor = element(identifier: "markdown-document-editor")
    XCTAssertTrue(editor.waitForExistence(timeout: 10))
    let marker = "ColdReopen-\(UUID().uuidString)"
    let longBody =
      ([marker] + (1...1_600).map { "Paragraph \($0): saved long article scroll fixture." }
      + ["End-\(marker)"]).joined(separator: "\n\n")

    let editorScroll = application.scrollViews.containing(
      .textView, identifier: "markdown-document-editor"
    ).firstMatch
    XCTAssertTrue(editorScroll.waitForExistence(timeout: 5))
    try focusEditorForPaste(editor, viewport: editorScroll, window: application.windows.firstMatch)
    let restorePasteboard = try preservePasteboard(with: longBody)
    defer { restorePasteboard() }
    let pasteboard = NSPasteboard.general
    let fixtureChangeCount = pasteboard.changeCount
    application.typeKey("a", modifierFlags: [.command])
    application.typeKey("v", modifierFlags: [.command])
    let pasted = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "value CONTAINS %@", "End-\(marker)"), object: editor)
    let pasteResult = XCTWaiter.wait(for: [pasted], timeout: 5)
    let pastedValue = editor.value as? String ?? ""
    let pasteEvidence = XCTAttachment(
      string: """
        Clipboard still owned by fixture: \(pasteboard.changeCount == fixtureChangeCount)
        Clipboard matches intended body: \(pasteboard.string(forType: .string) == longBody)
        Frontmost app: \(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "nil")
        Actual editor UTF-16 length: \(pastedValue.utf16.count)
        Expected body UTF-16 length: \(longBody.utf16.count)
        End marker present: \(pastedValue.contains("End-\(marker)"))
        Actual editor suffix: \(String(pastedValue.suffix(256)))
        """)
    pasteEvidence.name = "Long article actual paste result"
    pasteEvidence.lifetime = .keepAlways
    add(pasteEvidence)
    XCTAssertEqual(pasteResult, .completed)
    XCTAssertTrue((editor.value as? String)?.contains("End-\(marker)") == true)
    application.typeKey(.upArrow, modifierFlags: [.command])
    application.typeKey("s", modifierFlags: [.command])
    let inspector = element(identifier: "article-inspector")
    if !inspector.exists { element(identifier: "workspace-inspector-toggle").click() }
    XCTAssertTrue(inspector.waitForExistence(timeout: 10))
    let joinProject = element(identifier: "metadata-add-draft-to-project")
    if !joinProject.exists {
      let advanced = element(identifier: "article-metadata-advanced")
      let disclosure = advanced.disclosureTriangles["发布与高级设置"].firstMatch
      XCTAssertTrue(disclosure.waitForExistence(timeout: 5))
      clickScrollableControl(disclosure, in: inspector, disclosureLeadingInset: 26)
    }
    XCTAssertTrue(joinProject.waitForExistence(timeout: 10))
    clickScrollableControl(joinProject, in: inspector)
    let saved = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "value CONTAINS %@", "已保存"),
      object: element(identifier: "markdown-editor-save-status"))
    XCTAssertEqual(XCTWaiter.wait(for: [saved], timeout: 15), .completed)
    let projectDocuments =
      (FileManager.default.enumerator(
        at: repositoryRoot, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
      .filter { $0.pathExtension == "md" }
    XCTAssertEqual(projectDocuments.count, 1)
    let projectDocument = try XCTUnwrap(projectDocuments.first)
    XCTAssertTrue(
      try String(contentsOf: projectDocument, encoding: .utf8).contains("End-\(marker)"))
    let savedGitStatus = try acceptanceGit(["status", "--porcelain"], at: repositoryRoot)
    XCTAssertFalse(savedGitStatus.isEmpty, "Saving the new article must leave a local Git change.")
    let baselineCommit = try acceptanceGit(["rev-parse", "HEAD"], at: repositoryRoot)
    application.terminate()

    // Reuse the same isolated home, with demo mode disabled on both launches.
    application.launch()
    application.activate()
    let reopenedEditor = element(identifier: "markdown-document-editor")
    XCTAssertTrue(reopenedEditor.waitForExistence(timeout: 20))
    XCTAssertTrue((reopenedEditor.value as? String)?.contains("End-\(marker)") == true)
    let scrollView = application.scrollViews.containing(
      .any, identifier: "markdown-document-editor"
    ).firstMatch
    XCTAssertTrue(scrollView.waitForExistence(timeout: 5))
    let scrollBar = scrollView.scrollBars.firstMatch
    XCTAssertTrue(
      scrollBar.waitForExistence(timeout: 5),
      "The reopened long article must expose its scroller immediately.")
    XCTAssertNotNil(scrollBar.value)
    let initialScrollValue = String(describing: scrollBar.value)
    let before = XCTAttachment(screenshot: application.screenshot())
    before.name = "Saved long article immediately after relaunch"
    before.lifetime = .keepAlways
    add(before)
    scrollView.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.75))
      .scroll(byDeltaX: 0, deltaY: -320)
    let moved = XCTNSPredicateExpectation(
      predicate: NSPredicate { _, _ in
        scrollBar.value != nil && String(describing: scrollBar.value) != initialScrollValue
      }, object: scrollBar)
    XCTAssertEqual(XCTWaiter.wait(for: [moved], timeout: 5), .completed)
    let after = XCTAttachment(screenshot: application.screenshot())
    after.name = "Saved long article after first wheel scroll"
    after.lifetime = .keepAlways
    add(after)
    XCTAssertEqual(try acceptanceGit(["rev-parse", "HEAD"], at: repositoryRoot), baselineCommit)
    try commitAcceptanceRepository(at: repositoryRoot, evidenceName: "Long article local Git state")
    let relativePath = String(projectDocument.path.dropFirst(repositoryRoot.path.count + 1))
    XCTAssertTrue(
      try acceptanceGit(["show", "HEAD:\(relativePath)"], at: repositoryRoot)
        .contains("End-\(marker)"))
  }
}
