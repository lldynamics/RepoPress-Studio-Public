import XCTest

@testable import PersonalSitePublisherMac

final class SettingsNavigationSessionTests: XCTestCase {
  func testInitialDeepLinkHasAPendingScrollBeforeThePageAppears() {
    let session = SettingsNavigationSession(selectedRoute: .subsection(.appearanceDefaults))
    XCTAssertEqual(session.selectedRoute.tab, .editor)
    XCTAssertEqual(session.detailScrollRequest?.subsection, .appearanceDefaults)
  }

  func testActiveDestinationNavigationCreatesANewScrollRequestAndCrossPageTransition() throws {
    var session = SettingsNavigationSession(selectedRoute: .subsection(.appearanceTheme))

    let selection = session.selectDestination(.token(.repository), healthDestination: nil)

    XCTAssertEqual(session.selectedRoute, .subsection(.tokenRepository))
    XCTAssertEqual(session.navigationDestination, .token(.repository))
    XCTAssertNil(session.healthDestination)
    XCTAssertTrue(selection.clearsSubsectionAnchors)
    XCTAssertTrue(selection.dismissesSearchHighlight)
    XCTAssertEqual(session.detailScrollRequest?.subsection, .tokenRepository)
  }

  func testSidebarSelectionClearsConsumedFocusAndRepeatingSubsectionCreatesANewRequest() throws {
    var session = SettingsNavigationSession(selectedRoute: .subsection(.tokenRepository))
    _ = session.selectDestination(
      .token(.repository),
      healthDestination: .repositoryToken
    )
    let firstScrollRequestID = try XCTUnwrap(session.detailScrollRequest?.id)
    let firstNavigationRequestID = session.navigationRequestID
    let firstHealthRequestID = session.healthNavigationRequestID

    let selection = session.selectSidebarRoute(.subsection(.tokenRepository))

    XCTAssertNil(session.navigationDestination)
    XCTAssertNil(session.healthDestination)
    XCTAssertNotEqual(session.navigationRequestID, firstNavigationRequestID)
    XCTAssertNotEqual(session.healthNavigationRequestID, firstHealthRequestID)
    XCTAssertNotEqual(session.detailScrollRequest?.id, firstScrollRequestID)
    XCTAssertEqual(session.detailScrollRequest?.subsection, .tokenRepository)
    XCTAssertFalse(selection.clearsSubsectionAnchors)
    XCTAssertTrue(selection.dismissesSearchHighlight)
  }

  func testRepeatingADeepLinkInTheOpenWindowRefreshesFocusAndScroll() {
    var session = SettingsNavigationSession(selectedRoute: .tab(.appearance))
    _ = session.selectDestination(.ai(.credentials), healthDestination: .aiKey)
    let previousNavigationID = session.navigationRequestID
    let previousHealthID = session.healthNavigationRequestID
    let previousScrollID = session.detailScrollRequest?.id

    let selection = session.selectDestination(.ai(.credentials), healthDestination: .aiKey)

    XCTAssertEqual(session.navigationDestination, .ai(.credentials))
    XCTAssertNotEqual(session.navigationRequestID, previousNavigationID)
    XCTAssertNotEqual(session.healthNavigationRequestID, previousHealthID)
    XCTAssertNotEqual(session.detailScrollRequest?.id, previousScrollID)
    XCTAssertFalse(selection.clearsSubsectionAnchors)
    XCTAssertTrue(selection.dismissesSearchHighlight)
  }

  func testManualScrollSynchronizesRouteWithoutReplacingPendingRequests() throws {
    var session = SettingsNavigationSession(selectedRoute: .subsection(.tokenRepository))
    _ = session.selectDestination(.token(.repository), healthDestination: nil)
    let navigationRequestID = session.navigationRequestID
    let healthNavigationRequestID = session.healthNavigationRequestID
    let scrollRequest = try XCTUnwrap(session.detailScrollRequest)
    let detailScrollRequestID = scrollRequest.id
    XCTAssertTrue(session.beginDetailScroll(scrollRequest))
    XCTAssertTrue(session.completeDetailScroll(scrollRequest))

    XCTAssertTrue(session.synchronizeManuallyScrolledSubsection(.tokenDeployment))
    XCTAssertEqual(session.selectedRoute, .subsection(.tokenDeployment))
    XCTAssertEqual(session.navigationRequestID, navigationRequestID)
    XCTAssertEqual(session.healthNavigationRequestID, healthNavigationRequestID)
    XCTAssertEqual(session.detailScrollRequest?.id, detailScrollRequestID)
    XCTAssertFalse(session.synchronizeManuallyScrolledSubsection(.tokenDeployment))
  }

  func testStaleGeometryCannotNavigateBackToThePreviousPage() {
    var session = SettingsNavigationSession(selectedRoute: .tab(.ai))
    _ = session.selectSidebarRoute(.tab(.token))

    XCTAssertFalse(session.synchronizeManuallyScrolledSubsection(.aiAdvanced))
    XCTAssertEqual(session.selectedRoute, .tab(.token))
    XCTAssertEqual(session.detailScrollRequest?.subsection, .tokenRepository)
  }

  func testClickingTypographyKeepsItsSelectionThroughOldBottomAndAnimationObservations() throws {
    var session = SettingsNavigationSession(selectedRoute: .subsection(.appearanceDefaults))
    let previousRequest = try XCTUnwrap(session.detailScrollRequest)
    XCTAssertTrue(session.beginDetailScroll(previousRequest))
    XCTAssertTrue(session.completeDetailScroll(previousRequest))

    _ = session.selectSidebarRoute(.subsection(.editorTypography))
    let typographyRequest = try XCTUnwrap(session.detailScrollRequest)
    XCTAssertFalse(session.synchronizeManuallyScrolledSubsection(.appearanceDefaults))
    XCTAssertTrue(session.beginDetailScroll(typographyRequest))
    XCTAssertFalse(session.needsDetailScroll)
    XCTAssertFalse(session.beginDetailScroll(typographyRequest))
    XCTAssertFalse(session.synchronizeManuallyScrolledSubsection(.editorPreview))
    XCTAssertEqual(session.selectedRoute, .subsection(.editorTypography))

    XCTAssertTrue(session.completeDetailScroll(typographyRequest))
    XCTAssertFalse(session.synchronizeManuallyScrolledSubsection(.editorTypography))
    XCTAssertTrue(session.synchronizeManuallyScrolledSubsection(.editorAssistance))
    XCTAssertEqual(session.selectedRoute, .subsection(.editorAssistance))
    XCTAssertEqual(session.detailScrollRequest, typographyRequest)
    XCTAssertFalse(session.needsDetailScroll)
  }

  func testNewPageInvalidatesAnOldScrollCompletionAndWaitsForItsOwnLayout() throws {
    var session = SettingsNavigationSession(selectedRoute: .subsection(.editorTypography))
    let oldRequest = try XCTUnwrap(session.detailScrollRequest)
    XCTAssertTrue(session.beginDetailScroll(oldRequest))

    let selection = session.selectSidebarRoute(.tab(.token))
    XCTAssertTrue(selection.clearsSubsectionAnchors)
    XCTAssertNil(session.applyingDetailScrollRequestID)
    XCTAssertNil(session.appliedDetailScrollRequestID)
    XCTAssertFalse(session.completeDetailScroll(oldRequest))
    XCTAssertFalse(session.synchronizeManuallyScrolledSubsection(.tokenDeployment))

    let newRequest = try XCTUnwrap(session.detailScrollRequest)
    XCTAssertTrue(session.beginDetailScroll(newRequest))
    XCTAssertTrue(session.completeDetailScroll(newRequest))
    XCTAssertTrue(session.synchronizeManuallyScrolledSubsection(.tokenDeployment))
    XCTAssertEqual(session.selectedRoute, .subsection(.tokenDeployment))
    XCTAssertEqual(session.detailScrollRequest, newRequest)
  }

  func testScrollRequestProgressBelongsToOneWindowSession() throws {
    var first = SettingsNavigationSession(selectedRoute: .subsection(.editorTypography))
    var second = SettingsNavigationSession(selectedRoute: .subsection(.editorTypography))
    let firstRequest = try XCTUnwrap(first.detailScrollRequest)
    XCTAssertTrue(first.beginDetailScroll(firstRequest))
    XCTAssertTrue(first.completeDetailScroll(firstRequest))

    XCTAssertFalse(second.completeDetailScroll(firstRequest))
    XCTAssertFalse(second.synchronizeManuallyScrolledSubsection(.appearanceDefaults))
    XCTAssertTrue(second.needsDetailScroll)
    XCTAssertTrue(first.synchronizeManuallyScrolledSubsection(.appearanceDefaults))
    XCTAssertEqual(second.selectedRoute, .subsection(.editorTypography))
  }
}
