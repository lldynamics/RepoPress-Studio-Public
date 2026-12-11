import XCTest
@testable import PersonalSitePublisherMac

final class DataManagementFlowPresentationTests: XCTestCase {
  func testDataManagementUsesFourTaskOrientedEntries() {
    XCTAssertEqual(
      DataManagementTask.allCases,
      [.drafts, .storage, .backup, .migration]
    )
    XCTAssertEqual(
      DataManagementTask.allCases.map(\.title),
      ["草稿与版本", "存储与清理", "备份与恢复", "内容迁移"]
    )
  }

  func testStructuredDataDestinationsLaunchTheExpectedTask() {
    XCTAssertEqual(DataManagementTask(destination: .drafts), .drafts)
    XCTAssertEqual(DataManagementTask(destination: .backup), .backup)
    XCTAssertEqual(DataManagementTask(destination: .migration), .migration)
  }

  func testEveryDataTaskUsesAnIndependentSheet() {
    XCTAssertEqual(
      DataManagementTask.allCases.map(\.presentation),
      [.sheet, .sheet, .sheet, .sheet]
    )
  }

  func testTaskCardsFitTheNarrowestSettingsContentWithoutEmbeddingWideTaskViews() {
    let narrowestContentWidth =
      WorkbenchSettingsMetrics.minimumWidth
      - WorkbenchSettingsMetrics.sidebarWidth
      - (WorkbenchSpacing.content * 2)

    XCTAssertGreaterThanOrEqual(
      narrowestContentWidth,
      DataManagementLayout.minimumTaskCardWidth
    )
    XCTAssertTrue(DataManagementTask.allCases.allSatisfy { $0.presentation == .sheet })
  }

  func testContentMigrationResponsiveMetricsFitNarrowSettingsContent() {
    let narrowestContentWidth =
      WorkbenchSettingsMetrics.minimumWidth
      - WorkbenchSettingsMetrics.sidebarWidth
      - (WorkbenchSpacing.content * 2)

    XCTAssertGreaterThanOrEqual(
      narrowestContentWidth,
      (ContentMigrationLayout.metricMinimumWidth * 2) + WorkbenchSpacing.card
    )
    XCTAssertLessThan(
      ContentMigrationLayout.emptyStateMinimumHeight,
      WorkbenchSettingsMetrics.minimumHeight
    )
  }
}

extension DataManagementFlowPresentationTests {
  @MainActor
  func testMigrationPreviewExpandsMappingsAndExportsTheEntireReviewedRedirectTable() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let source = root.appendingPathComponent("articles")
    try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    for index in 1...6 {
      let markdown = """
        ---
        title: Article \(index)
        slug: post-\(index)
        permalink: /old-\(index)/
        ---
        ![cover](images/cover-\(index).png)
        """
      try markdown.write(
        to: source.appendingPathComponent("post-\(index).md"), atomically: true, encoding: .utf8)
    }
    let store = SharedInboxIsolationTests.makeStore(at: root.appendingPathComponent("store"))
    let plan = try await store.makeContentMigrationPlan(sourceURL: source)
    XCTAssertEqual(plan.imageMappings.count, 6)
    XCTAssertEqual(plan.redirects.count, 6)
    var copied = ""
    var exported = ""
    let ui = EditorAccessibilityFixture(
      ContentMigrationSupportingSections(
        plan: plan, onCopyRedirects: { copied = plan.redirectTableCSV },
        onExportRedirects: { exported = plan.redirectTableCSV }))
    defer { ui.tearDown() }
    for (expanded, collapsed) in [("显示全部 6 条映射", "收起映射列表"), ("显示全部 6 条重定向", "收起重定向列表")] {
      try ui.press(label: expanded)
      try await ui.wait { ui.element(label: collapsed) != nil }
      try ui.press(label: collapsed)
      try await ui.wait { ui.element(label: expanded) != nil }
    }
    XCTAssertTrue(copied.isEmpty && exported.isEmpty)
    try ui.press(label: "复制 CSV")
    try ui.press(label: "导出 CSV")
    XCTAssertEqual(copied, exported)
    XCTAssertEqual(exported.split(separator: "\n").count, 7)
    XCTAssertTrue(exported.contains("/old-6/,/post-6/"))
  }
}
