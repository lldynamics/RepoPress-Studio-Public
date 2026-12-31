import AppKit
import Foundation
import XCTest
import XCUIAutomation

@MainActor
final class WorkspaceAccessibilityUITests: XCTestCase {
  var application: XCUIApplication!
  var knowledgeLibraryRootURL: URL!
  var screenshotRuntimeRootURL: URL!

  // XCUI types physical keys. Compose fixture strings through the actual paste
  // command so an IME cannot leave marked text or rewrite path punctuation.
  func pasteLiteral(_ value: String, file: StaticString = #filePath, line: UInt = #line) {
    do {
      let restore = try preservePasteboard(with: value)
      defer { restore() }
      application.typeKey("v", modifierFlags: [.command])
    } catch {
      XCTFail("Could not paste the fixture: \(error)", file: file, line: line)
    }
  }

  override func setUpWithError() throws {
    continueAfterFailure = false

    let appURL = try runtimeAppURL()
    application = XCUIApplication(url: appURL)
    let temporaryTestDataRoot = testDataRoot()
    knowledgeLibraryRootURL =
      temporaryTestDataRoot
      .appendingPathComponent("PersonalSitePublisherMac-AccessibilityUITests", isDirectory: true)
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(
      at: knowledgeLibraryRootURL,
      withIntermediateDirectories: true
    )
    screenshotRuntimeRootURL =
      knowledgeLibraryRootURL
      .appendingPathComponent("runtime", isDirectory: true)
    try FileManager.default.createDirectory(
      at: screenshotRuntimeRootURL.appendingPathComponent("tmp", isDirectory: true),
      withIntermediateDirectories: true
    )
    // CFFIXED_USER_HOME starts empty. Give preferences a writable home across
    // application relaunches within this test, including live text scaling.
    try FileManager.default.createDirectory(
      at: screenshotRuntimeRootURL.appendingPathComponent("Library/Preferences", isDirectory: true),
      withIntermediateDirectories: true
    )
  }

  override func tearDownWithError() throws {
    if let application {
      if (testRun?.failureCount ?? 0) > 0, application.state != .notRunning {
        let hierarchy = application.debugDescription
        print("Failure accessibility hierarchy:\n\(hierarchy)")
        let attachment = XCTAttachment(string: hierarchy)
        attachment.name = "Failure accessibility hierarchy"
        attachment.lifetime = .keepAlways
        add(attachment)
        if application.windows.firstMatch.exists {
          let screenshot = XCTAttachment(screenshot: application.windows.firstMatch.screenshot())
          screenshot.name = "Failure application window"
          screenshot.lifetime = .keepAlways
          add(screenshot)
        }
      }
      application.terminate()
      guard application.wait(for: .notRunning, timeout: 5) else {
        XCTFail("Test app did not exit; retaining its fixture instead of deleting live data.")
        return
      }
    }
    application = nil
    if let knowledgeLibraryRootURL {
      try? FileManager.default.removeItem(at: knowledgeLibraryRootURL)
    }
    knowledgeLibraryRootURL = nil
    screenshotRuntimeRootURL = nil
  }

  @discardableResult
  func acceptanceGit(_ arguments: [String], at root: URL) throws -> String {
    guard root.path.hasPrefix(knowledgeLibraryRootURL.path + "/") else {
      throw NSError(domain: "RepoPressAcceptanceGit", code: 1)
    }
    let gitPath = try XCTUnwrap(
      Bundle(for: Self.self).object(forInfoDictionaryKey: "WorkbenchXCUIGitPath") as? String)
    let git = Process()
    git.executableURL = URL(fileURLWithPath: gitPath)
    git.currentDirectoryURL = root
    git.arguments =
      [
        "-c", "core.hooksPath=/dev/null", "-c", "commit.gpgsign=false",
        "-c", "user.name=RepoPress Acceptance", "-c", "user.email=acceptance@example.invalid",
      ] + arguments
    var environment = ProcessInfo.processInfo.environment
    for key in ["GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_CONFIG_COUNT"] {
      environment.removeValue(forKey: key)
    }
    environment.merge([
      "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null",
      "GIT_CONFIG_SYSTEM": "/dev/null", "GIT_TERMINAL_PROMPT": "0",
    ]) { _, fixtureValue in fixtureValue }
    git.environment = environment
    let output = Pipe()
    git.standardOutput = output
    git.standardError = output
    try git.run()
    let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    git.waitUntilExit()
    XCTAssertEqual(git.terminationStatus, 0, "Fixture Git \(arguments): \(text)")
    guard git.terminationStatus == 0 else {
      throw NSError(domain: "RepoPressAcceptanceGit", code: Int(git.terminationStatus))
    }
    return text.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  func initializeAcceptanceRepository(at root: URL) throws {
    try acceptanceGit(["init", "--quiet", "--initial-branch=main"], at: root)
    XCTAssertEqual(try acceptanceGit(["rev-parse", "--show-toplevel"], at: root), root.path)
    XCTAssertTrue(try acceptanceGit(["remote"], at: root).isEmpty)
    try acceptanceGit(["add", "--all"], at: root)
    try acceptanceGit(["commit", "--quiet", "-m", "Acceptance baseline"], at: root)
    XCTAssertTrue(try acceptanceGit(["status", "--porcelain"], at: root).isEmpty)
  }

  func commitAcceptanceRepository(at root: URL, evidenceName: String) throws {
    let beforeHead = try acceptanceGit(["rev-parse", "HEAD"], at: root)
    let beforeStatus = try acceptanceGit(["status", "--porcelain"], at: root)
    XCTAssertFalse(beforeStatus.isEmpty)
    XCTAssertTrue(try acceptanceGit(["remote"], at: root).isEmpty)
    try acceptanceGit(["add", "--all"], at: root)
    try acceptanceGit(["commit", "--quiet", "-m", "Acceptance saved article"], at: root)
    let afterHead = try acceptanceGit(["rev-parse", "HEAD"], at: root)
    let afterStatus = try acceptanceGit(["status", "--porcelain"], at: root)
    XCTAssertNotEqual(beforeHead, afterHead)
    XCTAssertTrue(afterStatus.isEmpty)
    let evidence = XCTAttachment(
      string: """
        Test-owned repository: \(root.path)
        Remotes: none
        Baseline HEAD: \(beforeHead)
        Saved file status before fixture commit: \(beforeStatus)
        HEAD after explicit fixture CLI commit: \(afterHead)
        Status after fixture commit: \(afterStatus)
        This verifies local saved-file and Git state, not the product's remote publish action.
        """)
    evidence.name = evidenceName
    evidence.lifetime = .keepAlways
    add(evidence)
  }

  func openSettings() {
    // Foundation may keep its system temporary directory despite a launch
    // TMPDIR override. Give this settings run an explicit fresh workspace so
    // a stale screenshot fixture cannot open a recovery sheet over the UI.
    application.launchEnvironment["PERSONAL_SITE_PUBLISHER_SCREENSHOT_PERSISTENCE_ROOT"] =
      knowledgeLibraryRootURL.appendingPathComponent("settings-workbench", isDirectory: true).path
    launchApplication(surface: "writing")
    showSettingsWindow()

    let settingsWindow = currentSettingsWindow()
    assertIdentifierExists("settings-sidebar", in: settingsWindow)
    assertIdentifierExists("settings-content", in: settingsWindow)
  }

  func showSettingsWindow(
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    application.activate()
    let railSettings = element(identifier: "workspace-rail-settings-button")
    if railSettings.waitForExistence(timeout: 3) {
      railSettings.click()
      if !element(identifier: "settings-content").waitForExistence(timeout: 2) {
        railSettings.click()
      }
      return
    }
    let applicationMenu = application.menuBars.menuBarItems["RepoPress Studio"]
    guard applicationMenu.waitForExistence(timeout: 5) else {
      application.typeKey(",", modifierFlags: [.command])
      return
    }
    applicationMenu.click()

    let menu = applicationMenu.menus.firstMatch
    guard menu.waitForExistence(timeout: 3) else {
      application.typeKey(",", modifierFlags: [.command])
      return
    }
    let settingsMenuItems = menu.menuItems.matching(
      NSPredicate(
        format: "title IN %@",
        ["设置…", "Settings…", "设置...", "Settings..."]
      )
    )
    let settingsMenuItem = settingsMenuItems.firstMatch
    guard settingsMenuItem.waitForExistence(timeout: 5) else {
      XCTFail(
        "The application menu did not expose its Settings action.",
        file: file,
        line: line
      )
      application.typeKey(.escape, modifierFlags: [])
      return
    }
    XCTAssertEqual(
      settingsMenuItems.count,
      1,
      "The application menu must expose exactly one Settings action.",
      file: file,
      line: line
    )
    // Inspect the menu, then use its keyboard equivalent. XCTest can retain
    // an invalid menu hit point while resolving macOS accessibility queries.
    application.typeKey(.escape, modifierFlags: [])
    application.typeKey(",", modifierFlags: [.command])
  }

  func currentSettingsWindow(
    file: StaticString = #filePath,
    line: UInt = #line
  ) -> XCUIElement {
    let settingsWindow = application.windows
      .containing(.any, identifier: "settings-content")
      .firstMatch
    XCTAssertTrue(
      settingsWindow.waitForExistence(timeout: 10),
      "The Settings window containing settings-content was unavailable.",
      file: file,
      line: line
    )
    return settingsWindow
  }

  func assertSettingsWindowBaseline(
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    let settingsWindow = currentSettingsWindow(file: file, line: line)
    XCTAssertGreaterThanOrEqual(
      settingsWindow.frame.width,
      820,
      "The Settings window is narrower than its supported minimum.",
      file: file,
      line: line
    )
    XCTAssertGreaterThanOrEqual(
      settingsWindow.frame.height,
      560,
      "The Settings window is shorter than its supported minimum.",
      file: file,
      line: line
    )
    assertUniqueIdentifier("settings-content", file: file, line: line)
    XCTAssertFalse(
      identifierExists("settings-save-status", in: settingsWindow),
      "Clean Settings must not show an unsaved, failed-save, or recovery status bar.",
      file: file,
      line: line
    )
  }

  func assertIdentifierExists(
    _ identifier: String,
    in root: XCUIElement? = nil,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    let matches: XCUIElementQuery
    if let root {
      matches = root.descendants(matching: .any).matching(identifier: identifier)
    } else {
      matches = application.descendants(matching: .any).matching(identifier: identifier)
    }
    XCTAssertTrue(
      matches.firstMatch.waitForExistence(timeout: 10),
      "No runtime accessibility element was found for \(identifier).",
      file: file,
      line: line
    )
  }

  func identifierExists(
    _ identifier: String,
    in root: XCUIElement
  ) -> Bool {
    root.descendants(matching: .any)
      .matching(identifier: identifier)
      .firstMatch
      .exists
  }

  func forceAccessibilityTraversal(
    in root: XCUIElement,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    do {
      // Freeze the tree before traversing; live index queries become stale
      // when scrolling or dismissing a sheet changes the visible elements.
      var descendants = try root.snapshot().children
      XCTAssertFalse(
        descendants.isEmpty,
        "The Settings accessibility tree was empty.",
        file: file,
        line: line
      )
      while let descendant = descendants.popLast() {
        _ = descendant.identifier
        _ = descendant.label
        descendants.append(contentsOf: descendant.children)
      }
    } catch {
      XCTFail(
        "Could not snapshot the Settings accessibility tree: \(error)", file: file, line: line)
    }
  }

  func revealSettingsElement(
    _ identifier: String,
    scrollContainerIdentifier: String,
    maxScrolls: Int = 16,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    let destination = element(identifier: identifier)
    if destination.exists && destination.isHittable {
      return
    }

    let scrollContainer = element(identifier: scrollContainerIdentifier)
    guard scrollContainer.waitForExistence(timeout: 5) else {
      XCTFail(
        "The Settings scroll container was unavailable while revealing \(identifier).",
        file: file,
        line: line
      )
      return
    }

    for _ in 0..<maxScrolls {
      application.activate()
      // Use bounded macOS wheel events so a fast swipe cannot skip a task card.
      scrollContainer.scroll(byDeltaX: 0, deltaY: -240)
      if destination.exists && destination.isHittable {
        return
      }
    }
    XCTFail(
      "Scrolling Settings did not reveal \(identifier).",
      file: file,
      line: line
    )
  }

  func assertIdentifierDisappears(
    _ identifier: String,
    timeout: TimeInterval = 10,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    let destination = element(identifier: identifier)
    let deadline = Date().addingTimeInterval(timeout)
    while destination.exists && Date() < deadline {
      RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    }
    XCTAssertFalse(
      destination.exists,
      "The accessibility element \(identifier) did not disappear.",
      file: file,
      line: line
    )
  }

  func assertDisappears(
    _ element: XCUIElement,
    _ message: String = "The accessibility element did not disappear.",
    timeout: TimeInterval = 10,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    let expectation = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "exists == false"), object: element)
    XCTAssertEqual(
      XCTWaiter.wait(for: [expectation], timeout: timeout), .completed, message, file: file,
      line: line)
  }

  func launchApplication(
    surface: String?,
    additionalLaunchArguments: [String] = [],
    screenshotContentSize: CGSize? = nil,
    dynamicTypeSize: String? = nil
  ) {
    application.terminate()
    application.launchArguments =
      [
        "-ApplePersistenceIgnoreState", "YES",
        "-NSQuitAlwaysKeepsWindows", "NO",
      ] + additionalLaunchArguments
    if let surface {
      application.launchEnvironment["PERSONAL_SITE_PUBLISHER_SCREENSHOT_DEMO"] = "1"
      application.launchEnvironment["PERSONAL_SITE_PUBLISHER_SCREENSHOT_SURFACE"] = surface
      application.launchEnvironment["PERSONAL_SITE_PUBLISHER_SCREENSHOT_KNOWLEDGE_ROOT"] =
        knowledgeLibraryRootURL.path
      application.launchEnvironment["PERSONAL_SITE_PUBLISHER_SCREENSHOT_UI_TEST"] = "1"
      // Foundation keeps its system temporary directory despite the TMPDIR
      // override below, so the default fixture root would be shared by every
      // run. Keep each test's workbench fixture inside its own data folder.
      let persistenceRootKey = "PERSONAL_SITE_PUBLISHER_SCREENSHOT_PERSISTENCE_ROOT"
      if application.launchEnvironment[persistenceRootKey] == nil {
        application.launchEnvironment[persistenceRootKey] =
          knowledgeLibraryRootURL
          .appendingPathComponent("screenshot-fixture", isDirectory: true)
          .path
      }
      application.launchEnvironment["PERSONAL_SITE_PUBLISHER_SCREENSHOT_UI_TEST_REPOSITORY_ROOT"] =
        knowledgeLibraryRootURL
        .appendingPathComponent("repository-fixture", isDirectory: true)
        .path
    } else {
      for key in [
        "PERSONAL_SITE_PUBLISHER_SCREENSHOT_DEMO",
        "PERSONAL_SITE_PUBLISHER_SCREENSHOT_SURFACE",
        "PERSONAL_SITE_PUBLISHER_SCREENSHOT_KNOWLEDGE_ROOT",
        "PERSONAL_SITE_PUBLISHER_SCREENSHOT_UI_TEST",
        "PERSONAL_SITE_PUBLISHER_SCREENSHOT_UI_TEST_REPOSITORY_ROOT",
      ] {
        application.launchEnvironment.removeValue(forKey: key)
      }
    }
    if let screenshotContentSize {
      application.launchEnvironment[
        "PERSONAL_SITE_PUBLISHER_SCREENSHOT_CONTENT_WIDTH"
      ] = String(Double(screenshotContentSize.width))
      application.launchEnvironment[
        "PERSONAL_SITE_PUBLISHER_SCREENSHOT_CONTENT_HEIGHT"
      ] = String(Double(screenshotContentSize.height))
    } else {
      application.launchEnvironment.removeValue(
        forKey: "PERSONAL_SITE_PUBLISHER_SCREENSHOT_CONTENT_WIDTH"
      )
      application.launchEnvironment.removeValue(
        forKey: "PERSONAL_SITE_PUBLISHER_SCREENSHOT_CONTENT_HEIGHT"
      )
    }
    if let dynamicTypeSize {
      application.launchEnvironment[
        "PERSONAL_SITE_PUBLISHER_SCREENSHOT_DYNAMIC_TYPE_SIZE"
      ] = dynamicTypeSize
    } else {
      application.launchEnvironment.removeValue(
        forKey: "PERSONAL_SITE_PUBLISHER_SCREENSHOT_DYNAMIC_TYPE_SIZE"
      )
    }
    // Settings task sheets may refresh or prune automatic backup fixtures on
    // appearance. Keep all Foundation preferences and temporary demo data in
    // this test-owned directory so opening a sheet cannot touch user data.
    application.launchEnvironment["CFFIXED_USER_HOME"] = screenshotRuntimeRootURL.path
    application.launchEnvironment["HOME"] = screenshotRuntimeRootURL.path
    application.launchEnvironment["TMPDIR"] =
      screenshotRuntimeRootURL
      .appendingPathComponent("tmp", isDirectory: true)
      .path
    application.launch()
    application.activate()

    XCTAssertTrue(
      application.windows.firstMatch.waitForExistence(timeout: 15),
      "The main workbench window did not appear for the \(surface ?? "non-screenshot") surface."
    )
  }

  func completeDataRootSetupIfNeeded() {
    let sidebar = element(identifier: "workspace-sidebar")
    let setup = element(identifier: "workbench-data-root-setup")
    let readyOrSetup = XCTNSPredicateExpectation(
      predicate: NSPredicate { _, _ in sidebar.exists || setup.exists }, object: application)
    XCTAssertEqual(XCTWaiter.wait(for: [readyOrSetup], timeout: 20), .completed)
    let writeLocal = element(identifier: "first-run-write-local-draft")
    if setup.exists && writeLocal.exists {
      assertUniqueIdentifier("first-run-write-local-draft")
      XCTAssertTrue(writeLocal.isEnabled)
      writeLocal.click()
    } else if setup.exists {
      assertUniqueIdentifier("workbench-data-root-use-recommended")
      let recommended = element(identifier: "workbench-data-root-use-recommended")
      XCTAssertTrue(recommended.isEnabled)
      recommended.typeKey(.return, modifierFlags: [])
    }
    XCTAssertTrue(sidebar.waitForExistence(timeout: 20), application.debugDescription)
  }

  func waitForSavedDraft() {
    let saved = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "value CONTAINS %@", "已保存"),
      object: element(identifier: "markdown-editor-save-status"))
    XCTAssertEqual(XCTWaiter.wait(for: [saved], timeout: 15), .completed)
    XCTAssertFalse(element(identifier: "markdown-editor-save-failure").exists)
  }

  func launchFirstRunApplication() {
    application.launchEnvironment["PERSONAL_SITE_PUBLISHER_SCREENSHOT_PERSISTENCE_ROOT"] =
      knowledgeLibraryRootURL.appendingPathComponent("workbench", isDirectory: true).path
    launchApplication(surface: "writing")
  }

  func openFirstRunSetupWizard() {
    application.activate()
    let helpMenu = application.menuBars.menuBarItems["帮助"]
    XCTAssertTrue(helpMenu.waitForExistence(timeout: 10))
    clickMenuCommand("打开设置向导…", in: helpMenu)
    XCTAssertTrue(element(identifier: "first-run-choose-blog-folder").waitForExistence(timeout: 10))
  }

  func completeFirstRunRepositorySetup(
    at repositoryRoot: URL, replacingExistingRepository: Bool = true
  ) {
    let chooseRepository = element(identifier: "first-run-choose-blog-folder")
    XCTAssertTrue(chooseRepository.waitForExistence(timeout: 5))
    XCTAssertTrue(chooseRepository.isHittable)
    chooseRepository.click()
    // The native picker is a nested sheet on current macOS, with its own
    // stable AppKit identifier; the setup wizard is the outer sheet.
    let panel = application.sheets.matching(identifier: "open-panel").firstMatch
    XCTAssertTrue(panel.waitForExistence(timeout: 10))
    application.typeKey("g", modifierFlags: [.command, .shift])
    let locationField = panel.textFields.matching(identifier: "PathTextField").firstMatch
    XCTAssertTrue(locationField.waitForExistence(timeout: 5))
    locationField.click()
    application.typeKey("a", modifierFlags: [.command])
    pasteLiteral(repositoryRoot.path)
    XCTAssertEqual(locationField.value as? String, repositoryRoot.path)
    application.typeKey(.return, modifierFlags: [])

    let currentFolder = panel.popUpButtons.matching(identifier: "where popup").firstMatch
    let selectButton = panel.buttons.matching(identifier: "OKButton").firstMatch
    let folderSelected = XCTNSPredicateExpectation(
      predicate: NSPredicate { _, _ in
        !locationField.exists
          && currentFolder.value as? String == repositoryRoot.lastPathComponent
          && selectButton.exists && selectButton.isEnabled
      },
      object: panel
    )
    XCTAssertEqual(
      XCTWaiter.wait(for: [folderSelected], timeout: 10), .completed,
      "The picker must navigate to the test repository and enable confirmation.\n\(panel.debugDescription)"
    )
    selectButton.click()
    let pickerDismissed = XCTNSPredicateExpectation(
      predicate: NSPredicate { _, _ in !panel.exists }, object: panel)
    XCTAssertEqual(
      XCTWaiter.wait(for: [pickerDismissed], timeout: 10), .completed,
      "The folder picker must close after selecting the repository."
    )

    // Selecting a repository detects its configuration and advances to the rules step.
    let rules = element(identifier: "first-run-content-rules")
    let finish = application.buttons["完成并开始写作"]
    let rulesReady = XCTNSPredicateExpectation(
      predicate: NSPredicate { _, _ in rules.exists && finish.exists && finish.isEnabled },
      object: finish
    )
    XCTAssertEqual(
      XCTWaiter.wait(for: [rulesReady], timeout: 30), .completed,
      "Repository detection must open the rules step and enable its finish button."
    )
    XCTAssertTrue(
      application.staticTexts["Zola"].exists, "The selected fixture must be detected as Zola.")
    finish.click()

    if !replacingExistingRepository {
      XCTAssertTrue(element(identifier: "first-run-writing-handoff").waitForExistence(timeout: 15))
      XCTAssertFalse(application.buttons["应用并开始写作"].firstMatch.exists)
      return
    }
    let alert = application.alerts.firstMatch
    let apply: XCUIElement
    if alert.waitForExistence(timeout: 3) {
      apply = alert.buttons["应用并开始写作"]
    } else {
      let sheet = application.sheets.firstMatch
      XCTAssertTrue(sheet.waitForExistence(timeout: 10))
      apply = sheet.buttons["应用并开始写作"]
    }
    XCTAssertTrue(
      apply.waitForExistence(timeout: 10),
      "The confirmation surface must contain one scoped apply button."
    )
    XCTAssertTrue(apply.isEnabled)
    // The nested system confirmation sheet can move when the picker closes.
    // Invoke its default action only after verifying the scoped button.
    apply.typeKey(.return, modifierFlags: [])
    assertDisappears(apply)
  }

  func makeFirstRunRepository(withArticle: Bool) throws -> URL {
    let root = knowledgeLibraryRootURL.appendingPathComponent(
      withArticle ? "first-run-zola-article" : "first-run-zola-empty",
      isDirectory: true
    )
    let content = root.appendingPathComponent("content", isDirectory: true)
    try FileManager.default.createDirectory(at: content, withIntermediateDirectories: true)
    try "base_url = \"https://example.com\"\ntitle = \"首次设置站点\"\n".write(
      to: root.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8
    )
    if withArticle {
      let yearDirectory = content.appendingPathComponent("2026", isDirectory: true)
      try FileManager.default.createDirectory(at: yearDirectory, withIntermediateDirectories: true)
      try "+++\ntitle = \"首次设置文章\"\ndate = 2026-09-21\n+++\n\n这是首次设置导入文章。\n".write(
        to: yearDirectory.appendingPathComponent("first.md"), atomically: true, encoding: .utf8
      )
      // Demo articles use a fixed 2030 timestamp. Keep this fixture newer so
      // "open recent" exercises the article imported by this test.
      try FileManager.default.setAttributes(
        [.modificationDate: Date(timeIntervalSince1970: 2_000_000_000)],
        ofItemAtPath: yearDirectory.appendingPathComponent("first.md").path)
    }
    return root
  }

  func makeImageBatchRepository() throws -> (article: URL, images: [URL], imageData: Data) {
    let root = knowledgeLibraryRootURL.appendingPathComponent(
      "repository-fixture", isDirectory: true)
    let content = root.appendingPathComponent("content/posts/2026", isDirectory: true)
    let imageDirectory = root.appendingPathComponent("static/images/batch-ui", isDirectory: true)
    for directory in [content, imageDirectory] {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    // /usr/bin/git invokes xcrun, which the sandboxed test runner cannot use.
    // Xcode supplies the executable from the selected developer toolchain.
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

    let imageData = try XCTUnwrap(
      Data(
        base64Encoded: [
          "iVBORw0KGgoAAAANSUhEUgAAAGAAAAAwCAYAAADuFn/PAAAAAXNSR0IArs4c6QAAAERlWElm",
          "TU0AKgAAAAgAAYdpAAQAAAABAAAAGgAAAAAAA6ABAAMAAAABAAEAAKACAAQAAAABAAAAYK",
          "ADAAQAAAABAAAAMAAAAACRIJCFAAAA6klEQVR4Ae3XwQkCURTF0FHsQ+3MzrQztRIFC3iz",
          "+gTkuH1ChsQLzuFyf302n8zAMSMD/wwIEP8QBBAgNhDjLUCA2ECMtwABYgMx3gIEiA3E",
          "eAsQIDYQ4y1AgNhAjLcAAWIDMd4CBIgNxHgLECA2EOMtQIDYQIy3AAFiAzHeAgSIDcR4",
          "CxAgNhDjLUCA2ECMt4A4wGmP/7yd977iPhi4Pt7DddssYNSz/ijAescjQYBRz/qjAOsd",
          "jwQBRj3rjwKsdzwSBBj1rD/uvgfs/Y9d/4j/TbCAuK8AAsQGYrwFCBAbiPEWIEBsIMZ/",
          "ATxuB6TxZQ2xAAAAAElFTkSuQmCC",
        ].joined()))
    let images = ["selected.png", "untouched.png", "unregistered.png"].map {
      imageDirectory.appendingPathComponent($0)
    }
    for image in images { try imageData.write(to: image) }
    let article = content.appendingPathComponent("image-batch-fixture.md")
    try """
    +++
    title = "Image batch fixture"
    date = 2026-01-01
    draft = true
    +++

    # Image batch fixture

    ![](/images/batch-ui/selected.png)

    ![](/images/batch-ui/untouched.png)

    """.write(to: article, atomically: true, encoding: .utf8)
    return (article, images, imageData)
  }

  func toggleAIInspectorForUITest(
    _ toolbarButton: XCUIElement,
    shouldBePresented: Bool
  ) {
    application.activate()
    // Exercise the toolbar itself. A system-wide shortcut registered by another
    // application can intercept the key event and cover the tested window.
    if shouldBePresented {
      toolbarButton.click()
    } else {
      element(identifier: "workspace-inspector-toggle").click()
    }

    let inspector = element(identifier: "ai-assistant-inspector")
    let expectedState = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "exists == %@", NSNumber(value: shouldBePresented)),
      object: inspector
    )
    XCTAssertEqual(
      XCTWaiter.wait(for: [expectedState], timeout: 5),
      .completed,
      "The AI toolbar click must change the Inspector to the requested presentation state."
    )
  }

  func writingDraftRow(title: String, in window: XCUIElement) -> XCUIElement {
    let list = window.descendants(matching: .any).matching(identifier: "writing-draft-list")
      .firstMatch
    return list.descendants(matching: .any)
      .matching(NSPredicate(format: "label BEGINSWITH %@", "\(title) ·")).firstMatch
  }

  // AX can expose a control before it can receive an event. Poll the current
  // query, not a saved index from an earlier toolbar or menu layout.
  func waitForUIState(timeout: TimeInterval, _ ready: () -> Bool) -> Bool {
    let deadline = ContinuousClock.now + .seconds(timeout)
    while !ready() {
      guard ContinuousClock.now < deadline else { return false }
      RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }
    return true
  }

  func bringWorkbenchForward(file: StaticString = #filePath, line: UInt = #line) -> Bool {
    let state = application.state
    if state == .runningForeground { return true }
    // activate() would relaunch a crashed app and invalidate the window checks.
    guard state != .notRunning else {
      XCTFail("The workbench exited during the interaction.", file: file, line: line)
      return false
    }
    application.activate()
    guard application.wait(for: .runningForeground, timeout: 5) else {
      XCTFail("The workbench did not become the foreground application.", file: file, line: line)
      return false
    }
    return true
  }

  // Capture windows can overlap exactly. Select their distinct titles in the
  // Window menu and verify identity instead of relying on the system shortcut.
  func activateWindow(_ window: XCUIElement) {
    let targetID = window.identifier
    XCTAssertFalse(targetID.isEmpty)
    guard bringWorkbenchForward() else { return }
    if application.windows.firstMatch.identifier != targetID {
      let windowTitle = window.title
      XCTAssertFalse(windowTitle.isEmpty)
      clickMenuCommand(windowTitle, in: application.menuBars.menuBarItems["窗口"])
    }
    let frontmost = XCTNSPredicateExpectation(
      predicate: NSPredicate { _, _ in
        self.application.state == .runningForeground
          && self.application.windows.firstMatch.identifier == targetID
      }, object: application)
    XCTAssertEqual(
      XCTWaiter.wait(for: [frontmost], timeout: 5), .completed,
      "The presenting window must be frontmost before interacting with its controls.")
  }

  func selectInspectorTab(_ title: String, in tabs: XCUIElement) {
    XCTAssertTrue(tabs.waitForExistence(timeout: 5))
    // Large interface text replaces the segmented control with a native
    // menu. Exercise the actual control without changing the saved scale.
    if tabs.elementType == .popUpButton {
      tabs.click()
      let item = application.menuItems[title].firstMatch
      XCTAssertTrue(item.waitForExistence(timeout: 5))
      item.click()
    } else {
      let option = tabs.radioButtons[title]
      XCTAssertTrue(option.waitForExistence(timeout: 5))
      option.click()
    }
  }

  func openAssistantFromMenu() {
    let menu = application.menuBars.menuBarItems["AI"]
    clickMenuCommand("打开 AI 助手", in: menu)
  }

  func clickMenuCommand(
    _ title: String, in menu: XCUIElement, submenu: String? = nil,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    // AppKit can rebuild the menu while focus changes. Reacquire the path
    // only before sending Return. Never repeat a dispatched command.
    for _ in 0..<2 {
      guard bringWorkbenchForward(file: file, line: line) else { return }
      guard openMenuBarItem(menu) else { continue }
      var parent = menu
      if let submenu {
        let branches = menu.menuItems.matching(NSPredicate(format: "title == %@", submenu))
        let branch = branches.firstMatch
        guard branch.waitForExistence(timeout: 5), branches.count == 1,
          highlight(branch, in: menu, menuBarItem: menu)
        else { continue }
        // Hover may have opened the submenu already. A second click can
        // close it before the native picker command is reached.
        let child = branch.menuItems.matching(NSPredicate(format: "title == %@", title)).firstMatch
        let submenuOpen = waitForUIState(timeout: 0.5) {
          child.exists && (child.isHittable || child.isSelected)
        }
        if !submenuOpen {
          guard application.state == .runningForeground, menu.isSelected, branch.isSelected else {
            continue
          }
          application.typeKey(.rightArrow, modifierFlags: [])
        }
        parent = branch
      }
      let matches = parent.menuItems.matching(NSPredicate(format: "title == %@", title))
      let action = matches.firstMatch
      guard action.waitForExistence(timeout: 5), matches.count == 1,
        waitForUIState(timeout: 10, { action.exists && action.isEnabled }),
        highlight(action, in: parent, menuBarItem: menu)
      else { continue }
      application.typeKey(.return, modifierFlags: [])
      return
    }
    XCTFail("Could not select the unique enabled menu command: \(title)", file: file, line: line)
  }

  private func openMenuBarItem(_ menu: XCUIElement) -> Bool {
    guard menu.waitForExistence(timeout: 5), menu.isEnabled else { return false }
    // A focused editor can insert or remove Format as the menu opens.
    // Track the actual highlighted menu and row instead of a stale hit point.
    if !menu.isSelected { menu.click() }
    for _ in 0..<4 {
      guard application.state == .runningForeground else { return false }
      if menu.isSelected { return true }
      let selected = application.menuBars.menuBarItems.matching(
        NSPredicate(format: "isSelected == true")
      ).firstMatch
      if selected.waitForExistence(timeout: 0.5) {
        if menu.isSelected { return true }
        let direction: XCUIKeyboardKey =
          selected.frame.midX < menu.frame.midX
          ? .rightArrow : .leftArrow
        application.typeKey(direction, modifierFlags: [])
      } else {
        menu.click()
      }
    }
    return menu.isSelected
  }

  private func highlight(
    _ action: XCUIElement, in menu: XCUIElement, menuBarItem: XCUIElement? = nil
  ) -> Bool {
    func canNavigate() -> Bool {
      application.state == .runningForeground && (menuBarItem?.isSelected ?? true)
        && action.exists && action.isEnabled
    }
    guard canNavigate() else { return false }
    if !action.isSelected && action.isHittable && !action.frame.isEmpty {
      action.hover()
      // Selection follows the pointer asynchronously. Sending Down too
      // early steps past the intended row.
      _ = waitForUIState(timeout: 0.5) { !action.exists || action.isSelected }
    }
    for _ in 0..<max(1, menu.menuItems.count) {
      guard canNavigate() else { return false }
      if action.isSelected { return true }
      application.typeKey(.downArrow, modifierFlags: [])
    }
    return canNavigate() && action.isSelected
  }

  func activateOpenMenuItem(
    _ action: XCUIElement, in menu: XCUIElement, file: StaticString = #filePath, line: UInt = #line
  ) {
    guard highlight(action, in: menu) else {
      XCTFail("Menu command was not selectable.", file: file, line: line)
      return
    }
    application.typeKey(.return, modifierFlags: [])
  }

  /// Opens the article checks through the toolbar's publish menu.
  func showPublishChecks() {
    // SwiftUI can put the same identifier on the button and its inner menu.
    let controls = [application.menuButtons, application.popUpButtons, application.buttons]
      .map { $0.matching(identifier: "workspace-publish-menu").firstMatch }
    let title = "查看发布检查"
    let predicate = NSPredicate(format: "title == %@ OR label == %@", title, title)
    func button() -> XCUIElement? {
      controls.first { $0.exists && $0.isEnabled && $0.isHittable }
    }
    guard bringWorkbenchForward() else { return }
    guard waitForUIState(timeout: 10, { button() != nil }), let menu = button() else {
      XCTFail("The publish menu button is not ready.")
      return
    }
    // A detached AppKit popup may appear under the app instead of the button.
    // Ignore hidden items and only accept one target in the live menu.
    let scoped = menu.menuItems.matching(predicate)
    let detached = application.menuItems.matching(predicate)
    func currentItem() -> XCUIElement? {
      for matches in [scoped, detached] where matches.count == 1 {
        let item = matches.firstMatch
        if item.isHittable || item.isSelected { return item }
      }
      return nil
    }
    for attempt in 0..<3 {
      guard bringWorkbenchForward() else { return }
      if attempt == 0 || currentItem() == nil {
        guard menu.exists && menu.isEnabled && menu.isHittable else { continue }
        menu.click()
      }
      guard waitForUIState(timeout: 2, { currentItem()?.isEnabled == true }),
        let item = currentItem(), highlight(item, in: menu)
      else { continue }
      application.typeKey(.return, modifierFlags: [])
      return
    }
    XCTFail("The publish menu did not present the article checks command.")
  }

  /// Both publish actions open one sheet: a confirmation, the blocking
  /// checks, or an explanation. Closing it must never publish.
  func closePublishSheet() {
    let sheet = application.sheets.firstMatch
    XCTAssertTrue(sheet.waitForExistence(timeout: 20), "A publish action must open its sheet.")
    let close = sheet.buttons.matching(
      NSPredicate(format: "label IN %@", ["取消", "完成", "关闭"])
    ).firstMatch
    XCTAssertTrue(close.waitForExistence(timeout: 5))
    close.click()
    assertDisappears(sheet, "Closing the publish sheet must not start a publish.")
  }

  func clickVisibleDrawerControl(_ control: XCUIElement) {
    clickScrollableControl(control, in: element(identifier: "publish-drawer-scroll-content"))
  }

  func revealScrollableControl(_ control: XCUIElement, in scrollView: XCUIElement) {
    application.activate()
    XCTAssertTrue(scrollView.waitForExistence(timeout: 5))
    XCTAssertFalse(control.frame.isEmpty)
    let window = application.windows.firstMatch
    func viewport() -> CGRect {
      window.frame.intersection(scrollView.frame).insetBy(dx: 8, dy: 8)
    }
    var stalled = 0
    var polarity: CGFloat = 1
    for _ in 0..<16 {
      let visible = viewport()
      let center = CGPoint(x: control.frame.midX, y: control.frame.midY)
      if visible.contains(center) { break }
      // Nested lists can consume the wheel at the center of a sheet. Use
      // its margin when stuck and verify the direction from real movement.
      let distance = center.y - visible.midY
      let step = min(250, abs(distance))
      let location = stalled == 0
        ? CGVector(dx: 0.5, dy: 0.5)
        : CGVector(dx: stalled.isMultiple(of: 2) ? 0.15 : 0.97, dy: 0.75)
      scrollView.coordinate(withNormalizedOffset: location)
        .scroll(byDeltaX: 0, deltaY: (distance > 0 ? -step : step) * polarity)
      let movement = control.frame.midY - center.y
      stalled = abs(movement) < 1 ? stalled + 1 : 0
      if movement * distance > 0 { polarity *= -1 }
    }
    XCTAssertTrue(
      viewport().contains(CGPoint(x: control.frame.midX, y: control.frame.midY)),
      "Control \(control.identifier) at \(control.frame) outside \(viewport())")
  }

  func clickScrollableControl(
    _ control: XCUIElement, in scrollView: XCUIElement, disclosureLeadingInset: CGFloat = 8
  ) {
    revealScrollableControl(control, in: scrollView)
    let window = application.windows.firstMatch
    // Native DisclosureGroup labels can extend beyond the chevron hit target.
    // Click the chevron while retaining the visible-viewport requirement.
    let leftAligned = control.elementType == .disclosureTriangle || control.elementType == .checkBox
    let point = CGPoint(
      x: leftAligned ? control.frame.minX + min(disclosureLeadingInset, control.frame.width / 2)
        : control.frame.midX,
      y: control.frame.midY)
    let origin = window.coordinate(withNormalizedOffset: .zero)
    let screenOrigin = origin.screenPoint
    origin.withOffset(
      CGVector(dx: point.x - screenOrigin.x, dy: point.y - screenOrigin.y)
    ).click()
  }

  func assertUniqueIdentifier(
    _ identifier: String,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    let matches = application.descendants(matching: .any).matching(identifier: identifier)
    XCTAssertTrue(
      matches.firstMatch.waitForExistence(timeout: 10),
      "No runtime accessibility element was found for \(identifier).",
      file: file,
      line: line
    )
    XCTAssertEqual(
      matches.count,
      1,
      "Expected exactly one runtime accessibility element for \(identifier), but found \(matches.count).",
      file: file,
      line: line
    )
  }

  func select(
    _ controlIdentifier: String,
    revealing destinationIdentifier: String,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    let destination = element(identifier: destinationIdentifier)
    for _ in 0..<3 {
      application.activate()
      let control = element(identifier: controlIdentifier)
      guard control.waitForExistence(timeout: 5) else {
        continue
      }
      control.click()
      if destination.waitForExistence(timeout: 5) {
        return
      }
    }
    XCTFail(
      "Selecting \(controlIdentifier) did not reveal \(destinationIdentifier).",
      file: file,
      line: line
    )
  }

  func select(
    _ controlIdentifier: String,
    revealing destinationIdentifier: String,
    in window: XCUIElement,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    let destination = window.descendants(matching: .any)
      .matching(identifier: destinationIdentifier)
      .firstMatch
    let control = window.descendants(matching: .any)
      .matching(identifier: controlIdentifier)
      .firstMatch
    XCTAssertTrue(
      control.waitForExistence(timeout: 5),
      "No window-local control exists for \(controlIdentifier).", file: file, line: line)
    control.click()
    XCTAssertTrue(
      destination.waitForExistence(timeout: 5),
      "Selecting \(controlIdentifier) did not reveal \(destinationIdentifier) in its own window.",
      file: file,
      line: line
    )
  }

  func revealByScrolling(
    _ identifier: String,
    maxSwipes: Int = 8,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    let destination = element(identifier: identifier)
    let window = application.windows.firstMatch
    guard window.waitForExistence(timeout: 5) else {
      XCTFail(
        "The app window was unavailable while revealing \(identifier).",
        file: file,
        line: line
      )
      return
    }
    // Offscreen SwiftUI sections may briefly remain in the AX snapshot while
    // their lazy child controls are being discarded. Bring the requested
    // section into the viewport before asserting its descendants.
    let scrollContainer = repositoryScrollContainer(in: window)
    if scrollToReveal(
      [destination], in: scrollContainer, window: window, maxSteps: maxSwipes
    ) != nil {
      return
    }
    let targetFrame = destination.exists ? String(describing: destination.frame) : "not found"
    let diagnostic = XCTAttachment(
      string:
        "Target: \(identifier) frame=\(targetFrame) exists=\(destination.exists)\nWindow: \(window.frame)\nViewport: \(scrollContainer.frame)\n\(application.debugDescription)"
    )
    diagnostic.name = "Scroll lookup failure - \(identifier)"
    diagnostic.lifetime = .keepAlways
    add(diagnostic)
    XCTFail(
      "Scrolling did not reveal \(identifier).",
      file: file,
      line: line
    )
  }

  func revealAnyByScrolling(
    _ identifiers: [String],
    maxSwipes: Int = 8,
    file: StaticString = #filePath,
    line: UInt = #line
  ) -> String? {
    let window = application.windows.firstMatch
    guard window.waitForExistence(timeout: 5) else {
      XCTFail(
        "The app window was unavailable while revealing one of \(identifiers).",
        file: file,
        line: line
      )
      return nil
    }
    let candidates = identifiers.map(element(identifier:))
    let scrollContainer = repositoryScrollContainer(in: window)
    if let revealed = scrollToReveal(
      candidates, in: scrollContainer, window: window, maxSteps: maxSwipes),
      let index = candidates.firstIndex(where: { $0 == revealed })
    {
      return identifiers[index]
    }
    let candidateState = zip(identifiers, candidates).map { identifier, candidate in
      "\(identifier) frame=\(candidate.frame) exists=\(candidate.exists)"
    }.joined(separator: "\n")
    let diagnostic = XCTAttachment(
      string:
        "Targets:\n\(candidateState)\nWindow: \(window.frame)\nViewport: \(scrollContainer.frame)\n\(application.debugDescription)"
    )
    diagnostic.name = "Scroll lookup failure - any target"
    diagnostic.lifetime = .keepAlways
    add(diagnostic)
    XCTFail(
      "Scrolling did not reveal any of \(identifiers).",
      file: file,
      line: line
    )
    return nil
  }

  func repositoryScrollContainer(in window: XCUIElement) -> XCUIElement {
    // History replaces the overview and wraps its own scroll view. Scrolling
    // the window center can hit a nested list or an unrelated column.
    for identifier in ["repository-section-release-history", "repository-workspace"] {
      let section = window.descendants(matching: .any).matching(identifier: identifier).firstMatch
      guard section.exists else { continue }
      if section.elementType == .scrollView { return section }
      let viewport = section.scrollViews.firstMatch
      return viewport.exists ? viewport : section
    }
    return window
  }

  func scrollToReveal(
    _ candidates: [XCUIElement],
    in scrollContainer: XCUIElement,
    window: XCUIElement,
    maxSteps: Int
  ) -> XCUIElement? {
    func viewport() -> CGRect {
      window.frame.intersection(scrollContainer.frame).insetBy(dx: 4, dy: 4)
    }

    func visibleCandidate() -> XCUIElement? {
      let currentViewport = viewport()
      return candidates.first { candidate in
        candidate.exists
          && !candidate.frame.isEmpty
          && currentViewport.intersects(candidate.frame)
      }
    }

    func scrollDeltaTowardCandidate() -> CGFloat? {
      let currentViewport = viewport()
      guard !currentViewport.isEmpty else { return nil }
      let offscreenCandidates = candidates.compactMap { candidate -> (XCUIElement, CGRect)? in
        guard candidate.exists, !candidate.frame.isEmpty else { return nil }
        return (candidate, candidate.frame)
      }
      guard
        let candidate = offscreenCandidates.min(by: {
          abs($0.1.midY - currentViewport.midY) < abs($1.1.midY - currentViewport.midY)
        })?.1
      else {
        return nil
      }
      if candidate.maxY <= currentViewport.minY {
        return min(220, max(40, currentViewport.minY - candidate.maxY + 4))
      }
      if candidate.minY >= currentViewport.maxY {
        return -min(220, max(40, candidate.minY - currentViewport.maxY + 4))
      }
      return nil
    }

    if let visible = visibleCandidate() { return visible }
    let initialDelta = scrollDeltaTowardCandidate() ?? -220
    let initialDirection: CGFloat = initialDelta < 0 ? -1 : 1
    // Try the observed direction first. A lazy section can disappear from AX
    // while it is remounted, so make only one bounded return pass if that
    // direction did not expose it.
    for direction in [initialDirection, -initialDirection] {
      for step in 0..<maxSteps {
        if let visible = visibleCandidate() { return visible }
        let delta = scrollDeltaTowardCandidate() ?? direction * 220
        guard delta * direction > 0 else { break }
        application.activate()
        let location = CGVector(dx: step.isMultiple(of: 2) ? 0.15 : 0.97, dy: 0.75)
        scrollContainer.coordinate(withNormalizedOffset: location)
          .scroll(byDeltaX: 0, deltaY: delta)
      }
    }
    return visibleCandidate()
  }

  func elementCount(identifier: String) -> Int {
    application.descendants(matching: .any).matching(identifier: identifier).count
  }

  func element(identifier: String) -> XCUIElement {
    application.descendants(matching: .any).matching(identifier: identifier).firstMatch
  }

  func waitForHittableElement(
    timeout: TimeInterval,
    query: () -> XCUIElementQuery
  ) -> XCUIElement? {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if let element = query().allElementsBoundByIndex.first(where: {
        $0.exists && $0.isHittable
      }) {
        return element
      }
      RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }
    return query().allElementsBoundByIndex.first(where: {
      $0.exists && $0.isHittable
    })
  }

  func runtimeAppURL() throws -> URL {
    let configuredPath =
      ProcessInfo.processInfo.environment["WORKBENCH_XCUI_APP_PATH"]
      ?? Bundle(for: Self.self).object(forInfoDictionaryKey: "WorkbenchXCUIAppPath") as? String
    let appURL: URL
    if let configuredPath, !configuredPath.isEmpty {
      appURL = URL(fileURLWithPath: configuredPath, isDirectory: true).standardizedFileURL
    } else {
      appURL =
        URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("dist/RepoPress Studio.app", isDirectory: true)
        .standardizedFileURL
    }
    guard FileManager.default.fileExists(atPath: appURL.path) else {
      XCTFail("Packaged workbench app does not exist: \(appURL.path)")
      throw CocoaError(.fileNoSuchFile)
    }
    return appURL
  }

  private func testDataRoot() -> URL {
    let configuredRuntimeHomes = [
      ProcessInfo.processInfo.environment["PERSONAL_SITE_PUBLISHER_RUNTIME_HOME"],
      Bundle(for: Self.self).object(forInfoDictionaryKey: "PersonalSitePublisherRuntimeHome")
        as? String,
    ].compactMap { $0 }
    if let runtimeHome = configuredRuntimeHomes.first(where: { !$0.isEmpty && $0.hasPrefix("/") }) {
      return URL(fileURLWithPath: runtimeHome, isDirectory: true)
        .appendingPathComponent("AccessibilityUITestData", isDirectory: true)
    }
    return FileManager.default.temporaryDirectory
  }
}
