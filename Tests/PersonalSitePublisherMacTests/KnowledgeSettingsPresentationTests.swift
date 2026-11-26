import XCTest

@testable import PersonalSitePublisherMac

final class KnowledgeSettingsPresentationTests: XCTestCase {
  func testSettingsTabsAreCompleteAcrossSiteAndApplicationGroups() {
    XCTAssertEqual(
      SettingsTab.siteSettings,
      [.defaultRules, .token]
    )
    XCTAssertEqual(
      SettingsTab.applicationSettings,
      [.appearance, .editor, .ai, .rss, .dataManagement]
    )
    let groupedTabs = SettingsTab.siteSettings + SettingsTab.applicationSettings
    XCTAssertEqual(SettingsTab.allCases.count, 7)
    XCTAssertEqual(Set(groupedTabs), Set(SettingsTab.allCases))
    XCTAssertEqual(groupedTabs.count, SettingsTab.visibleTabs.count)
    XCTAssertEqual(Set(groupedTabs), Set(SettingsTab.visibleTabs))
    XCTAssertEqual(Set(groupedTabs.map(\.id)).count, groupedTabs.count)
    XCTAssertTrue(SettingsTab.siteSettings.allSatisfy(\.isSiteScoped))
    XCTAssertTrue(SettingsTab.applicationSettings.allSatisfy { !$0.isSiteScoped })

    XCTAssertEqual(SettingsTab.defaultRules.title, "内容与路径")
    XCTAssertEqual(SettingsTab.token.title, "发布配置")
    XCTAssertEqual(SettingsTab.ai.title, "AI 与写作")
    XCTAssertEqual(SettingsTab.appearance.title, "通用与外观")
    XCTAssertEqual(SettingsTab.appearance.systemImage, "paintpalette")
    XCTAssertFalse(SettingsTab.appearance.isSiteScoped)
    XCTAssertEqual(SettingsTab.editor.title, "编辑器偏好")
    XCTAssertEqual(SettingsTab.editor.systemImage, "pencil.line")
    XCTAssertFalse(SettingsTab.editor.isSiteScoped)
    XCTAssertEqual(SettingsTab.rss.title, "RSS 阅读")
    XCTAssertEqual(SettingsTab.dataManagement.title, "数据与备份")
    XCTAssertFalse(SettingsTab.rss.isSiteScoped)
  }

  func testSettingsTabIDsRemainStableAndScopeAccurate() {
    let expectedIDs: [SettingsTab: String] = [
      .defaultRules: "defaultRules",
      .token: "token",
      .ai: "ai",
      .appearance: "appearance",
      .editor: "editor",
      .rss: "rss",
      .dataManagement: "dataManagement",
    ]

    for tab in SettingsTab.allCases {
      XCTAssertEqual(tab.id, expectedIDs[tab])
      XCTAssertEqual(tab.isSiteScoped, SettingsTab.siteSettings.contains(tab))
    }
  }

  func testMergedSettingsKeepLegacyRequestedTabIDsUsable() {
    XCTAssertNil(SettingsTab.tab(forRequestedID: "language"))
    XCTAssertEqual(SettingsTab.tab(forRequestedID: "storage"), .dataManagement)
    XCTAssertEqual(SettingsTab.tab(forRequestedID: "defaultRules"), .defaultRules)
    XCTAssertEqual(SettingsTab.tab(forRequestedID: "siteAI"), .ai)
    XCTAssertNil(SettingsTab.tab(forRequestedID: "removed-tab"))
  }

  func testSettingsDestinationParsesStructuredSectionRequests() {
    XCTAssertEqual(SettingsDestination(requestedID: "rules.paths"), .rules(.paths))
    XCTAssertEqual(SettingsDestination(requestedID: "token.repository"), .token(.repository))
    XCTAssertEqual(SettingsDestination(requestedID: "token.deployment"), .token(.deployment))
    XCTAssertEqual(SettingsDestination(requestedID: "token.analytics"), .tab(.token))
    XCTAssertEqual(SettingsDestination(requestedID: "ai.connection"), .ai(.connection))
    XCTAssertEqual(SettingsDestination(requestedID: "ai.credentials"), .ai(.credentials))
    XCTAssertEqual(SettingsDestination(requestedID: "ai.writingStyle"), .ai(.writingStyle))
    XCTAssertEqual(SettingsDestination(requestedID: "data.drafts"), .data(.drafts))
    XCTAssertEqual(SettingsDestination(requestedID: "data.backup"), .data(.backup))
    XCTAssertEqual(SettingsDestination(requestedID: "data.migration"), .data(.migration))
  }

  func testSettingsDestinationMapsSectionsToTheirTopLevelTab() {
    XCTAssertEqual(SettingsDestination.rules(.paths).tab, .defaultRules)
    XCTAssertEqual(SettingsDestination.token(.deployment).tab, .token)
    XCTAssertEqual(SettingsDestination.ai(.writingStyle).tab, .ai)
    XCTAssertEqual(SettingsDestination.data(.backup).tab, .dataManagement)
  }

  func testSettingsSelectionDefaultsToPublishingAndRestoresCanonicalTabs() {
    XCTAssertEqual(SettingsNavigation.initialTab(lastViewedTabID: nil), .token)
    XCTAssertEqual(SettingsNavigation.initialTab(lastViewedTabID: ""), .token)
    XCTAssertEqual(
      SettingsNavigation.initialTab(lastViewedTabID: "removed-tab"), .token)
    XCTAssertEqual(SettingsNavigation.initialTab(lastViewedTabID: "ai"), .ai)
    XCTAssertEqual(SettingsNavigation.initialTab(lastViewedTabID: "privacy"), .appearance)
    XCTAssertEqual(SettingsNavigation.initialTab(lastViewedTabID: "configurationStatus"), .token)
  }

  func testDataManagementCollectsCrossCuttingSections() {
    XCTAssertEqual(
      DataManagementSection.allCases,
      [.drafts, .backup, .migration]
    )
    XCTAssertEqual(DataManagementSection.drafts.title, "草稿生命周期")
    XCTAssertEqual(DataManagementSection.backup.title, "备份与恢复")
    XCTAssertEqual(DataManagementSection.migration.title, "内容迁移")
  }

  func testSettingsLayoutMetricsKeepCompactWindowUsable() {
    XCTAssertEqual(WorkbenchSettingsMetrics.minimumWidth, 960)
    XCTAssertEqual(WorkbenchSettingsMetrics.minimumHeight, 640)
    XCTAssertEqual(WorkbenchSettingsMetrics.sidebarWidth, 300)
    XCTAssertEqual(
      SettingsTab.appearance.contentMaxWidth,
      WorkbenchSettingsMetrics.focusedContentWidth
    )
    XCTAssertEqual(
      SettingsTab.ai.contentMaxWidth,
      WorkbenchSettingsMetrics.detailedContentWidth
    )
    for tab in SettingsTab.siteSettings {
      XCTAssertEqual(tab.contentMaxWidth, .infinity, "Site settings should fill the workspace")
    }
    XCTAssertGreaterThan(
      WorkbenchSettingsMetrics.minimumWidth - WorkbenchSettingsMetrics.sidebarWidth,
      600
    )
  }
}
