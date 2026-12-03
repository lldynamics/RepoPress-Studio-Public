import XCTest

@testable import PersonalSitePublisherMac

final class SettingsSubsectionNavigationTests: XCTestCase {
  func testPublishingConfigurationOpensAtRepositoryAndLegacyHealthTargetsRepository() {
    XCTAssertEqual(SettingsRoute.tab(.token).subsection, .tokenRepository)
    XCTAssertEqual(
      SettingsSubsection.section(forSearchItemID: "status.health"),
      .tokenRepository
    )
  }

  func testEverySettingsTabHasAtLeastOneFocusedSubsection() {
    for tab in SettingsTab.visibleTabs {
      let sections = SettingsSubsection.sections(for: tab)
      XCTAssertFalse(sections.isEmpty, "Missing subsection for \(tab.id)")
      XCTAssertTrue(sections.allSatisfy { $0.tab == tab })
      XCTAssertEqual(SettingsSubsection.defaultSection(for: tab), sections.first)
    }
  }

  func testSiteSettingsTabsExposeStableSubsections() {
    XCTAssertEqual(
      SettingsSubsection.sections(for: .defaultRules),
      [.rulesBasics, .rulesDiscovery, .rulesFrontMatter, .rulesPaths]
    )
    XCTAssertEqual(
      SettingsSubsection.sections(for: .token),
      [.tokenRepository, .tokenDeployment]
    )
    XCTAssertEqual(
      SettingsSubsection.sections(for: .ai),
      [.aiConnection, .aiAdvanced, .aiSiteConnection, .aiWritingStyle]
    )
  }

  func testMovedSettingsRetainTheirLegacyEntryPoints() {
    XCTAssertEqual(SettingsRoute.requestedID("ai.writingStyle"), .subsection(.aiWritingStyle))
    XCTAssertEqual(SettingsRoute.requestedID("ai.writingStyle")?.tab, .ai)
    XCTAssertEqual(SettingsRoute.requestedID("siteAI"), .tab(.ai))
    XCTAssertEqual(
      SettingsRoute.requestedID("appearance.defaults"), .subsection(.appearanceDefaults))
    XCTAssertEqual(SettingsRoute.requestedID("appearance.defaults")?.tab, .editor)

  }

  func testStructuredDestinationsCoverEveryDeepLinkRoute() {
    let routes: [(SettingsDestination, SettingsSubsection)] = [
      (.articleDefaults, .appearanceDefaults),
      (.rules(.paths), .rulesPaths),
      (.token(.repository), .tokenRepository),
      (.token(.deployment), .tokenDeployment),
      (.ai(.connection), .aiConnection),
      (.ai(.credentials), .aiConnection),
      (.ai(.writingStyle), .aiWritingStyle),
      (.data(.drafts), .dataDrafts),
      (.data(.backup), .dataBackup),
      (.data(.migration), .dataMigration),
    ]

    for (destination, subsection) in routes {
      XCTAssertEqual(SettingsSubsection.section(for: destination), subsection)
      XCTAssertEqual(subsection.tab, destination.tab)
      XCTAssertEqual(SettingsDestination(requestedID: destination.id), destination)
    }
  }

  func testLegacyRequestedIDsResolveToVisibleSubsections() {
    XCTAssertNil(SettingsRoute.requestedID("language"))
    XCTAssertEqual(SettingsRoute.requestedID("storage"), .subsection(.dataStorage))
    XCTAssertEqual(SettingsRoute.requestedID("data"), .tab(.dataManagement))
    XCTAssertEqual(
      SettingsRoute.restored(lastViewedID: "language"), .tab(.token))
    XCTAssertEqual(SettingsRoute.restored(lastViewedID: "storage"), .subsection(.dataStorage))
  }

  func testRestoredRouteFallsBackToOverviewForMissingOrUnknownIDs() {
    XCTAssertEqual(SettingsRoute.restored(lastViewedID: nil), .tab(.token))
    XCTAssertEqual(SettingsRoute.restored(lastViewedID: ""), .tab(.token))
    XCTAssertEqual(SettingsRoute.restored(lastViewedID: "removed-tab"), .tab(.token))
  }

  func testGlobalSearchRoutesToFocusedSubsections() {
    let routes: [String: SettingsSubsection] = [
      "rules.site": .rulesBasics,
      "rules.discovery": .rulesDiscovery,
      "rules.frontMatter": .rulesFrontMatter,
      "rules.paths": .rulesPaths,
      "token.repository": .tokenRepository,
      "token.deployment": .tokenDeployment,
      "ai.provider": .aiConnection,
      "ai.credentials": .aiConnection,
      "ai.advanced": .aiAdvanced,
      "ai.siteConnection": .aiSiteConnection,
      "ai.writingStyle": .aiWritingStyle,
      "data.drafts": .dataDrafts,
      "data.storage": .dataStorage,
      "data.backup": .dataBackup,
      "data.migration": .dataMigration,
      "appearance.launch": .appearanceBehavior,
      "appearance.studioMenuBar": .appearanceBehavior,
      "appearance.menuOnlyLaunch": .appearanceBehavior,
      "appearance.browserDevices": .appearanceBehavior,
      "appearance.updates": .appearanceBehavior,
      "appearance.theme": .appearanceTheme,
      "appearance.interfaceTextScale": .appearanceTheme,
      "appearance.mode": .appearanceTheme,
      "appearance.accent": .appearanceTheme,
      "appearance.modules": .appearanceModules,
      "appearance.defaults": .appearanceDefaults,
      "editor.typography": .editorTypography,
      "editor.bodyFont": .editorTypography,
      "editor.fontSize": .editorTypography,
      "editor.lineSpacing": .editorTypography,
      "editor.bodyWidth": .editorTypography,
      "editor.comfort": .editorAssistance,
      "editor.spellCheck": .editorAssistance,
      "editor.warmPaperBackground": .editorAssistance,
      "editor.automaticPairing": .editorAssistance,
      "editor.tools": .editorAutomation,
      "editor.liveBlockPreviews": .editorAutomation,
      "editor.realtimeAnalysis": .editorAutomation,
      "rss.refresh": .rssRefresh,
      "rss.backgroundRefresh": .rssRefresh,
      "rss.storage": .rssRefresh,
      "rss.automaticPruning": .rssCleanup,
      "rss.translation": .rssReading,
      "rss.governance": .rssReading,
      "rss.markReadAtEnd": .rssReading,
      "rss.privateNetwork": .rssOfflineNetwork,
      "rss.opml": .rssMigration,
      "rss.maintenance": .rssCleanup,
      "privacy.maskingToggle": .privacyMasking,
    ]

    for (itemID, subsection) in routes {
      XCTAssertEqual(SettingsSubsection.section(forSearchItemID: itemID), subsection)
    }

    XCTAssertEqual(Set(routes.keys), Set(SettingsSearchIndex.allItems.map(\.id)))
    for item in SettingsSearchIndex.allItems {
      let subsection = SettingsSubsection.section(forSearchItemID: item.id)
      XCTAssertNotNil(subsection, "Missing subsection for search item \(item.id)")
      XCTAssertEqual(subsection?.tab, item.tab)
    }
    for alias in [
      "status.repo", "status.health",
    ] {
      XCTAssertEqual(SettingsSubsection.section(forSearchItemID: alias), .tokenRepository)
    }
    for alias in [
      "privacy.quickHide", "privacy.masking", "privacy.status", "privacyStatus", "privacyMasking",
    ] {
      XCTAssertEqual(SettingsSubsection.section(forSearchItemID: alias), .privacyMasking)
    }
  }
}
