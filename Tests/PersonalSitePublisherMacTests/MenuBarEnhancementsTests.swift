import AppKit
import Foundation
import Network
import PublishingBrowserWorkbenchCore
import PublishingDomainContracts
import PublishingKnowledgeCore
import SwiftUI
import XCTest
import os

@testable import PersonalSitePublisherMac

@MainActor
final class MenuBarEnhancementsTests: XCTestCase {
  func testStudioMenuInsertionBindingAndStatusIconStates() async throws {
    var storedPreference = true
    var writeCount = 0
    let binding = BrowserWorkbenchMenuInsertionBinding.effective(
      preference: Binding(
        get: { storedPreference },
        set: { next in
          storedPreference = next
          writeCount += 1
        }
      ),
      menuOnlyAtLaunch: false
    )
    XCTAssertTrue(binding.wrappedValue)
    binding.wrappedValue = true
    XCTAssertEqual(writeCount, 0)
    binding.wrappedValue = false
    XCTAssertFalse(storedPreference)
    XCTAssertEqual(writeCount, 1)

    let forcedBinding = BrowserWorkbenchMenuInsertionBinding.effective(
      preference: Binding(
        get: { storedPreference },
        set: { next in
          storedPreference = next
          writeCount += 1
        }
      ),
      menuOnlyAtLaunch: true
    )
    XCTAssertTrue(forcedBinding.wrappedValue)
    forcedBinding.wrappedValue = false
    XCTAssertFalse(storedPreference)
    XCTAssertEqual(writeCount, 1)

    let suite = "StudioMenuStatusIconTests." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
    defer { try? FileManager.default.removeItem(at: root) }
    let (coordinator, siteBID) =
      try await WorkbenchLaunchCoordinatorTests
      .makeTwoSiteBrowserLaunchCoordinator(root: root, defaults: defaults)
    let store = try XCTUnwrap(coordinator.store)

    let browser = BrowserWorkbenchController(defaults: defaults)
    defer { browser.stop() }
    XCTAssertEqual(browser.menuBarSystemImage, "square.and.pencil")
    XCTAssertNil(browser.activeWorkbenchAddressURL())

    await browser.connect(coordinator, remote: false, address: "", restoring: true)
    XCTAssertTrue(browser.running)
    XCTAssertEqual(browser.menuBarSystemImage, "globe")
    XCTAssertNotNil(browser.activeWorkbenchAddressURL())

    // Switching site from menu keeps local-only browser service running and rebound.
    browser.selectSiteFromMenu(siteBID, coordinator: coordinator)
    XCTAssertEqual(store.activeProfileID, siteBID)
    XCTAssertTrue(browser.running)
  }

  func testStudioMenuQuickActionsSettingsCopyAddressAndDeviceRename() async throws {
    let suite = "StudioMenuQuickActionsTests." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
    defer { try? FileManager.default.removeItem(at: root) }
    let (coordinator, _) =
      try await WorkbenchLaunchCoordinatorTests
      .makeTwoSiteBrowserLaunchCoordinator(root: root, defaults: defaults)
    let store = try XCTUnwrap(coordinator.store)
    let existingDraftID = try XCTUnwrap(
      store.captureQuickNote(bodyMarkdown: "已有站点笔记", isPrivate: false, selectCreatedDraft: false)
    )

    let reservation = try await startStaticLoopbackHTTPServer(responseData: Data())
    let port = reservation.port
    reservation.listener.cancel()
    let host = "127.0.0.1:\(port)"
    let origin = "http://\(host)"
    let browser = BrowserWorkbenchController(defaults: defaults) { _, _, _ in
      let parameters = NWParameters.tcp
      parameters.requiredLocalEndpoint = .hostPort(
        host: .ipv4(.loopback), port: .init(integerLiteral: port))
      return parameters
    }
    defer { browser.stop() }
    await browser.connect(coordinator, remote: true, address: origin, directHTTP: true)
    XCTAssertEqual(browser.menuBarSystemImage, "laptopcomputer.and.iphone")

    let pairingLink = try XCTUnwrap(browser.pairingURL)
    let code = try XCTUnwrap(pairingLink.fragment?.dropFirst("code=".count))
    let paired = try await postMenuBarJSON(
      origin + "/api/pair", ["code": String(code)], origin: origin)
    XCTAssertEqual(paired.0, 200)
    let bearer = try XCTUnwrap(paired.1["token"] as? String)
    let rememberReply = try await postMenuBarJSON(
      origin + "/api/remember", [:], origin: origin, bearer: bearer)
    XCTAssertEqual(rememberReply.0, 200)
    let deviceInfo = try XCTUnwrap(rememberReply.1["device"] as? [String: String])
    let shortID = try XCTUnwrap(deviceInfo["id"])
    browser.refreshDevices()

    let pasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }
    var macWindowCalls = 0
    var settingsCalls = 0
    var shortcuts: [WorkbenchShortcutRequest] = []

    let ui = EditorAccessibilityFixture(
      BrowserWorkbenchMenu(
        coordinator: coordinator,
        browser: browser,
        pasteboard: pasteboard,
        enqueueShortcut: { shortcuts.append($0) },
        openSettingsAction: { settingsCalls += 1 },
        presentNativeWindow: { macWindowCalls += 1 }
      )
      .defaultAppStorage(defaults),
      width: 360,
      height: 760
    )
    defer { ui.tearDown() }

    try await ui.wait {
      ui.element(identifier: "browser-workbench-site-switcher") != nil
        && ui.element(identifier: "browser-workbench-recent-drafts-menu") != nil
        && ui.element(identifier: "browser-workbench-copy-active-url") != nil
    }
    XCTAssertNotNil(existingDraftID)

    // Copy active workbench URL
    try ui.press(identifier: "browser-workbench-copy-active-url")
    XCTAssertEqual(pasteboard.string(forType: .string), origin)

    // Open Settings action
    try ui.press(identifier: "browser-workbench-open-settings")
    XCTAssertEqual(settingsCalls, 1)

    // New Article shortcut
    try ui.press(identifier: "browser-workbench-new-article")
    XCTAssertEqual(shortcuts, [.newArticle])
    XCTAssertEqual(macWindowCalls, 1)

    // Quick Note inline capture + open created note
    try ui.press(identifier: "browser-workbench-toggle-quick-note")
    try await ui.wait { ui.element(identifier: "browser-workbench-quick-note-input") != nil }
    let input = try XCTUnwrap(ui.element(identifier: "browser-workbench-quick-note-input"))
    try input.enterText("来自 Studio 菜单栏的速记")
    try await ui.wait {
      ui.element(identifier: "browser-workbench-quick-note-submit")?.isAccessibilityEnabled()
        == true
    }
    try ui.press(identifier: "browser-workbench-quick-note-submit")
    try await ui.wait {
      ui.element(identifier: "browser-workbench-open-captured-note") != nil
    }
    try ui.press(identifier: "browser-workbench-open-captured-note")
    XCTAssertEqual(macWindowCalls, 2)
    XCTAssertEqual(shortcuts.count, 2)

    // Device inline rename + dismiss feedback banner
    try ui.press(identifier: "browser-workbench-device-overview")
    let renameButtonID = "browser-workbench-rename-" + shortID
    try await ui.wait { ui.element(identifier: renameButtonID) != nil }
    try ui.press(identifier: renameButtonID)
    let nameFieldID = "browser-workbench-name-input-" + shortID
    try await ui.wait { ui.element(identifier: nameFieldID) != nil }
    try XCTUnwrap(ui.element(identifier: nameFieldID)).enterText("卧室平板")
    try ui.press(identifier: "browser-workbench-save-name-" + shortID)
    try await ui.wait {
      browser.devices.first?.profile.name == "卧室平板"
        && ui.element(identifier: "browser-workbench-dismiss-message") != nil
    }
    try ui.press(identifier: "browser-workbench-dismiss-message")
    try await ui.wait { browser.message == nil }
  }

  func testRSSMenuBarUnreadBadgeStarWebOpenBatchReadAndClipboardActions() async throws {
    XCTAssertNil(RSSMenuBarPeekPresentation.badgeText(for: 0))
    XCTAssertEqual(RSSMenuBarPeekPresentation.badgeText(for: 7), "7")
    XCTAssertEqual(RSSMenuBarPeekPresentation.badgeText(for: 128), "99+")

    let pasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }
    pasteboard.clearContents()
    _ = pasteboard.setString("https://blog.example.com/feed.xml", forType: .string)
    XCTAssertEqual(
      RSSMenuBarPeekPresentation.detectedClipboardURL(from: pasteboard)?.absoluteString,
      "https://blog.example.com/feed.xml"
    )

    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "RSSMenuBarEnhancements-" + UUID().uuidString,
      isDirectory: true
    )
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let suite = "RSSMenuBarEnhancements." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let feedURL = try XCTUnwrap(URL(string: "https://news.example.com/rss.xml"))
    let articleLink = try XCTUnwrap(URL(string: "https://news.example.com/posts/hello"))
    let rssStore = RSSReaderStore(
      fileURL: root.appendingPathComponent("reader.sqlite"),
      fetchOperation: { _, _, _ in
        RSSFeedFetchResult(
          parsedFeed: RSSParsedFeed(
            title: "Example Weekly",
            siteURL: feedURL,
            articles: [
              RSSParsedArticle(
                id: "item-1",
                title: "第一篇未读",
                link: articleLink,
                publishedAt: Date(),
                summaryHTML: "<p>摘要一</p>"
              ),
              RSSParsedArticle(
                id: "item-2",
                title: "第二篇未读",
                link: nil,
                publishedAt: Date().addingTimeInterval(-60),
                summaryHTML: "<p>摘要二</p>"
              ),
            ]
          ),
          responseURL: feedURL,
          etag: nil,
          lastModified: nil,
          notModified: false
        )
      },
      userDefaults: defaults
    )
    _ = try rssStore.addFeed(url: feedURL, title: "Example Weekly")
    await rssStore.refreshAll()
    XCTAssertEqual(rssStore.unreadCount, 2)
    let firstArticleID = try XCTUnwrap(
      rssStore.articleHeaders.first(where: { $0.title == "第一篇未读" })?.id
    )

    let createdNoteID = UUID()
    var workbenchOpens = 0
    var openedExternalURLs: [URL] = []
    var shortcuts: [WorkbenchShortcutRequest] = []

    let ui = EditorAccessibilityFixture(
      RSSMenuBarPeekView(
        rssStore: rssStore,
        openWorkbench: { workbenchOpens += 1 },
        enqueueShortcut: { shortcuts.append($0) },
        quickCaptureWithID: { _, _ in createdNoteID },
        openExternalURL: { url in
          openedExternalURLs.append(url)
          return true
        },
        pasteboard: pasteboard
      )
      .defaultAppStorage(defaults),
      width: 380,
      height: 620
    )
    defer { ui.tearDown() }

    try await ui.wait {
      ui.element(identifier: "rss-menu-bar-clipboard-bar") != nil
        && ui.element(identifier: "rss-menu-bar-star-\(firstArticleID)") != nil
        && ui.element(identifier: "rss-menu-bar-open-web-\(firstArticleID)") != nil
        && ui.element(identifier: "rss-menu-bar-mark-all-read") != nil
    }

    // Clipboard subscribe & save web
    try ui.press(identifier: "rss-menu-bar-clipboard-subscribe")
    try ui.press(identifier: "rss-menu-bar-clipboard-save-web")
    XCTAssertEqual(workbenchOpens, 2)
    XCTAssertEqual(shortcuts.count, 2)

    // Star article 1
    try ui.press(identifier: "rss-menu-bar-star-\(firstArticleID)")
    try await ui.wait { rssStore.articleHeader(id: firstArticleID)?.isStarred == true }

    // Open article 1 in external browser -> also marks read
    try ui.press(identifier: "rss-menu-bar-open-web-\(firstArticleID)")
    XCTAssertEqual(openedExternalURLs, [articleLink])
    try await ui.wait { rssStore.articleHeader(id: firstArticleID)?.readAt != nil }

    // Mark remaining unread items read & undo
    try ui.press(identifier: "rss-menu-bar-mark-all-read")
    try await ui.wait {
      rssStore.unreadCount == 0
        && ui.element(identifier: "rss-menu-bar-undo-batch-read") != nil
    }
    try ui.press(identifier: "rss-menu-bar-undo-batch-read")
    try await ui.wait { rssStore.unreadCount == 1 }

    // Quick capture with ID -> open created note
    let noteInput = try XCTUnwrap(ui.element(identifier: "rss-menu-bar-quick-note-input"))
    try noteInput.enterText("RSS 面板多行灵感")
    try await ui.wait {
      ui.element(identifier: "rss-menu-bar-quick-note-submit")?.isAccessibilityEnabled() == true
    }
    try ui.press(identifier: "rss-menu-bar-quick-note-submit")
    try await ui.wait {
      ui.element(identifier: "rss-menu-bar-open-captured-note") != nil
    }
    try ui.press(identifier: "rss-menu-bar-open-captured-note")
    XCTAssertEqual(shortcuts.last, .openArticle(createdNoteID))
  }

  private func startStaticLoopbackHTTPServer(responseData: Data) async throws -> (
    listener: NWListener, port: UInt16
  ) {
    let parameters = NWParameters.tcp
    parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
    let listener = try NWListener(using: parameters)
    listener.newConnectionHandler = { connection in
      connection.start(queue: .global())
      let head =
        "HTTP/1.1 200 OK\r\nContent-Length: \(responseData.count)\r\nConnection: close\r\n\r\n"
      connection.send(
        content: Data(head.utf8) + responseData,
        completion: .contentProcessed { _ in connection.cancel() }
      )
    }
    let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
      let resumed = OSAllocatedUnfairLock(initialState: true)
      listener.stateUpdateHandler = { state in
        switch state {
        case .ready:
          let shouldResume = resumed.withLock { flag -> Bool in
            guard flag else { return false }
            flag = false
            return true
          }
          if let assigned = listener.port?.rawValue, shouldResume {
            continuation.resume(returning: assigned)
          }
        case .failed(let error):
          let shouldResume = resumed.withLock { flag -> Bool in
            guard flag else { return false }
            flag = false
            return true
          }
          if shouldResume { continuation.resume(throwing: error) }
        default:
          break
        }
      }
      listener.start(queue: .global())
    }
    return (listener, port)
  }

  private func postMenuBarJSON(
    _ urlString: String,
    _ body: [String: Any],
    origin: String,
    bearer: String? = nil
  ) async throws -> (Int, [String: Any]) {
    var request = URLRequest(url: try XCTUnwrap(URL(string: urlString)))
    request.httpMethod = "POST"
    request.timeoutInterval = 5
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue(origin, forHTTPHeaderField: "Origin")
    if let bearer {
      request.setValue("Bearer " + bearer, forHTTPHeaderField: "Authorization")
    }
    request.httpBody = try JSONSerialization.data(withJSONObject: body)
    let (data, response) = try await URLSession.shared.data(for: request)
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    let json = (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    return (status, json)
  }
}
