import XCTest

@testable import PersonalSitePublisherMac

final class SettingsControlSearchNavigationTests: XCTestCase {
  func testVisibleControlNamesAndCommonSynonymsReachTheirExactControls() throws {
    let queries: [(String, SettingsControl)] = [
      ("外观模式", .appearanceMode),
      ("强调色", .accentColor),
      ("界面字号", .interfaceTextScale),
      ("界面文字大小", .interfaceTextScale),
      ("UI FONT SIZE", .interfaceTextScale),
      ("  interface text size  ", .interfaceTextScale),
      ("正文字体", .editorBodyFont),
      ("编辑器字号", .editorFontSize),
      ("行距", .editorLineSpacing),
      ("正文宽度", .editorBodyWidth),
      ("拼写检查", .editorSpellCheck),
      ("自动补全括号、引号与代码标记", .editorAutomaticPairing),
      ("局部渲染预览", .editorLiveBlockPreviews),
      ("表格预览", .editorLiveBlockPreviews),
      ("公式预览", .editorLiveBlockPreviews),
      ("live block preview", .editorLiveBlockPreviews),
      ("实时分析正文诊断与大纲", .editorRealtimeAnalysis),
      ("后台自动刷新 RSS", .rssBackgroundRefresh),
      ("启用自动清理", .rssAutomaticPruning),
      ("遮挡私密文章内容和路径（标题仍显示）", .privacyMasking),
    ]
    for (query, control) in queries {
      let result = try XCTUnwrap(
        SettingsSearchIndex.search(query: query).first { $0.control == control }, query
      )
      XCTAssertEqual(result.subsection, control.subsection, query)
      XCTAssertEqual(
        SettingsNavigationTarget.searchItem(result).route, .subsection(control.subsection))
    }
    let uiSize = try XCTUnwrap(
      SettingsSearchIndex.allItems.first { $0.control == .interfaceTextScale })
    XCTAssertEqual(uiSize.tab, .appearance)
    XCTAssertFalse(
      SettingsSearchIndex.search(query: "界面字号").contains { $0.id == "editor.typography" })
  }

  func testRemovedDemonstrationControlsAreAbsentFromSearch() {
    XCTAssertFalse(SettingsSearchIndex.allItems.contains { $0.id == "editor.preview" })
    XCTAssertFalse(SettingsSearchIndex.allItems.contains { $0.control == .interfaceDensity })
    XCTAssertEqual(SettingsRoute.requestedID("editor.preview"), .subsection(.editorTypography))
    XCTAssertEqual(
      SettingsRoute.requestedID("appearance.interfaceDensity"), .subsection(.appearanceTheme))
  }

  func testEveryControlAnchorHasOneSearchEntryInItsOwningSection() {
    for control in SettingsControl.allCases where control != .interfaceDensity {
      let entries = SettingsSearchIndex.allItems.filter { $0.control == control }
      XCTAssertEqual(entries.count, 1, "Missing or duplicate entry for \(control)")
      XCTAssertEqual(entries.first?.subsection, control.subsection)
    }
  }

  func testMaskingHasOneSearchResultOnAppearanceWithoutRetiredStatusResults() throws {
    let results = SettingsSearchIndex.search(query: "遮挡")
    XCTAssertEqual(results.count, 1)
    let item = try XCTUnwrap(results.first)
    XCTAssertEqual(item.id, "privacy.maskingToggle")
    XCTAssertEqual(item.tab, .appearance)
    XCTAssertEqual(item.control, .privacyMasking)
    XCTAssertEqual(SettingsNavigationTarget.searchItem(item).route, .subsection(.privacyMasking))
    XCTAssertFalse(SettingsSearchIndex.allItems.contains { $0.id == "privacy.status" })
    XCTAssertFalse(SettingsSearchIndex.allItems.contains { $0.id == "privacy.masking" })
  }

  func testConcreteControlSearchPreservesReturnQueryAndWaitsToStartTheCue() throws {
    var search = SettingsSearchSession()
    search.updateQuery("局部渲染预览")
    let item = try XCTUnwrap(SettingsSearchIndex.search(query: search.query).first)
    search.open(item)
    let highlight = try XCTUnwrap(search.highlight)
    XCTAssertEqual(highlight.control, .editorLiveBlockPreviews)
    XCTAssertNil(search.presentedHighlight)
    XCTAssertTrue(search.canReturnToResults)

    search.presentHighlight(id: UUID())
    XCTAssertNil(search.presentedHighlight)
    search.presentHighlight(id: highlight.id)
    XCTAssertEqual(search.presentedHighlight?.id, highlight.id)
    search.showResults()
    XCTAssertEqual(search.sidebarQuery, "局部渲染预览")
    XCTAssertNil(search.presentedHighlightID)
    // A completion from the old page cannot restart a dismissed cue.
    search.presentHighlight(id: highlight.id)
    XCTAssertNil(search.presentedHighlight)
  }

  func testControlHighlightUsesOnlyItsRowAndClipsToViewport() {
    let highlight = SettingsSearchHighlight(
      subsection: .appearanceTheme, control: .interfaceTextScale
    )
    let frame = highlight.visibleFrame(
      anchorFrames: [.appearanceTheme: CGRect(x: 20, y: 0, width: 560, height: 0)],
      controlFrames: [.interfaceTextScale: CGRect(x: 30, y: -10, width: 540, height: 70)],
      viewport: CGRect(x: 0, y: 0, width: 600, height: 400)
    )
    XCTAssertEqual(frame, CGRect(x: 30, y: 0, width: 540, height: 60))
    // A subsection frame must not masquerade as a not-yet-realized control.
    XCTAssertNil(
      highlight.visibleFrame(
        anchorFrames: [.appearanceTheme: CGRect(x: 20, y: 0, width: 560, height: 0)],
        controlFrames: [.editorLiveBlockPreviews: CGRect(x: 20, y: 0, width: 560, height: 70)],
        viewport: CGRect(x: 0, y: 0, width: 600, height: 400)
      ))
  }

  func testPendingControlLayoutDoesNotCompleteOrReplaceTheRequestedSubsection() throws {
    var navigation = SettingsNavigationSession(selectedRoute: .subsection(.editorAutomation))
    navigation.requestDetailScroll(to: .editorAutomation, control: .editorLiveBlockPreviews)
    let request = try XCTUnwrap(navigation.detailScrollRequest)
    XCTAssertTrue(navigation.beginDetailScroll(request))
    XCTAssertTrue(navigation.completeDetailScroll(request, revealedSubsectionOnly: true))
    XCTAssertEqual(navigation.revealedDetailSubsectionRequestID, request.id)
    XCTAssertNil(navigation.appliedDetailScrollRequestID)
    XCTAssertTrue(navigation.needsDetailScroll)
    XCTAssertFalse(navigation.synchronizeManuallyScrolledSubsection(.editorPreview))
    XCTAssertEqual(navigation.selectedRoute, .subsection(.editorAutomation))

    // Once the row has laid out, the same request can finish its control phase.
    XCTAssertTrue(navigation.beginDetailScroll(request))
    XCTAssertTrue(navigation.completeDetailScroll(request))
    XCTAssertEqual(navigation.appliedDetailScrollRequestID, request.id)
    XCTAssertFalse(navigation.needsDetailScroll)
    XCTAssertFalse(navigation.beginDetailScroll(request))
  }

  func testNewPageInvalidatesAnInFlightControlRequestEvenWhenReturningToTheSameTab() throws {
    var navigation = SettingsNavigationSession(selectedRoute: .subsection(.editorAutomation))
    let firstPageID = navigation.detailPageID
    navigation.requestDetailScroll(to: .editorAutomation, control: .editorLiveBlockPreviews)
    let oldRequest = try XCTUnwrap(navigation.detailScrollRequest)
    XCTAssertTrue(navigation.beginDetailScroll(oldRequest))
    _ = navigation.selectSidebarRoute(.subsection(.appearanceTheme))
    _ = navigation.selectSidebarRoute(.subsection(.editorAutomation))
    XCTAssertNotEqual(navigation.detailPageID, firstPageID)
    XCTAssertFalse(navigation.completeDetailScroll(oldRequest))
    XCTAssertFalse(navigation.beginDetailScroll(oldRequest))
    XCTAssertNil(navigation.revealedDetailSubsectionRequestID)
    XCTAssertNil(navigation.detailScrollRequest?.control)
    XCTAssertTrue(navigation.needsDetailScroll)
  }

  func testMismatchedControlOrPageCannotReplaceTheActiveScrollRequest() throws {
    var navigation = SettingsNavigationSession(selectedRoute: .subsection(.appearanceTheme))
    let originalRequest = try XCTUnwrap(navigation.detailScrollRequest)
    navigation.requestDetailScroll(to: .editorAutomation, control: .editorLiveBlockPreviews)
    XCTAssertEqual(navigation.detailScrollRequest, originalRequest)

    let malformed = SettingsSubsectionScrollRequest(
      subsection: .appearanceTheme, control: .editorLiveBlockPreviews
    )
    XCTAssertNil(malformed.control)
  }

  func testSameTabSubsectionNavigationRetainsPageIdentityButCancelsControlFocus() throws {
    var navigation = SettingsNavigationSession(selectedRoute: .subsection(.editorAutomation))
    let pageID = navigation.detailPageID
    navigation.requestDetailScroll(to: .editorAutomation, control: .editorLiveBlockPreviews)
    let controlRequest = try XCTUnwrap(navigation.detailScrollRequest)
    XCTAssertTrue(navigation.beginDetailScroll(controlRequest))
    _ = navigation.selectSidebarRoute(.subsection(.editorTypography))
    XCTAssertEqual(navigation.detailPageID, pageID)
    XCTAssertNil(navigation.detailScrollRequest?.control)
    XCTAssertFalse(navigation.completeDetailScroll(controlRequest))
  }
}
