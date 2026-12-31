import XCTest

@testable import PersonalSitePublisherMac

final class SettingsNavigationTargetTests: XCTestCase {
  func testRetiredPageAndPreviewLinksResolveToRetainedAnchors() throws {
    let aliases: [String: SettingsSubsection] = [
      "configurationStatus": .tokenRepository,
      "configurationReadiness": .tokenRepository,
      "status.repo": .tokenRepository,
      "status.health": .tokenRepository,
      "privacy": .privacyMasking,
      "privacy.masking": .privacyMasking,
      "privacy.maskingToggle": .privacyMasking,
      "privacy.status": .privacyMasking,
      "privacyStatus": .privacyMasking,
      "privacyMasking": .privacyMasking,
      "privacy.quickHide": .privacyMasking,
      "editor.preview": .editorTypography,
      "appearance.interfaceDensity": .appearanceTheme,
    ]
    for (id, subsection) in aliases {
      XCTAssertEqual(SettingsRoute.requestedID(id), .subsection(subsection), id)
      let target = try XCTUnwrap(
        SettingsNavigationTarget.requestedID(id, shouldOpenAIKeyConnection: { false }))
      XCTAssertEqual(target.route, .subsection(subsection), id)
      XCTAssertEqual(target.destination.tab, subsection.tab, id)
      XCTAssertTrue(SettingsSubsection.sections(for: target.route.tab).contains(subsection), id)
      XCTAssertEqual(SettingsRoute.restored(lastViewedID: id), .subsection(subsection), id)
      XCTAssertEqual(SettingsNavigation.initialTab(lastViewedTabID: id), subsection.tab, id)
    }
    XCTAssertEqual(SettingsRoute.restored(lastViewedID: "privacy"), .subsection(.privacyMasking))
    XCTAssertEqual(
      SettingsRoute.restored(lastViewedID: "configurationStatus"),
      .subsection(.tokenRepository))
    XCTAssertEqual(
      SettingsNavigationSession(selectedRoute: .subsection(.configurationReadiness)).selectedRoute,
      .subsection(.tokenRepository))
    XCTAssertEqual(
      SettingsNavigationSession(
        selectedRoute: SettingsRoute.restored(lastViewedID: "privacy.status")
      ).selectedRoute,
      .subsection(.privacyMasking))
    XCTAssertEqual(
      SettingsNavigationSession(selectedRoute: .subsection(.editorPreview)).selectedRoute,
      .subsection(.editorTypography))
  }

  func testRequestedIDsKeepExistingRoutesAndHealthFocus() {
    let paths = SettingsNavigationTarget.requestedID(
      "rules.paths",
      shouldOpenAIKeyConnection: { false }
    )
    XCTAssertEqual(paths?.destination, .rules(.paths))
    XCTAssertEqual(paths?.route, .subsection(.rulesPaths))
    XCTAssertEqual(paths?.healthDestination, .defaultRules)

    let token = SettingsNavigationTarget.requestedID(
      "token.repository",
      shouldOpenAIKeyConnection: { false }
    )
    XCTAssertEqual(token?.destination, .token(.repository))
    XCTAssertEqual(token?.route, .subsection(.tokenRepository))
    XCTAssertEqual(token?.healthDestination, .repositoryToken)

    XCTAssertNil(
      SettingsNavigationTarget.requestedID(
        "language",
        shouldOpenAIKeyConnection: { false }
      )
    )
  }

  func testAIKeyCompatibilityOnlyRedirectsWhenKeyIsMissing() {
    let missingKey = SettingsNavigationTarget.requestedID(
      "ai.credentials",
      shouldOpenAIKeyConnection: { true }
    )
    XCTAssertEqual(missingKey?.destination, .ai(.connection))
    XCTAssertEqual(missingKey?.route, .subsection(.aiConnection))
    XCTAssertEqual(missingKey?.healthDestination, .aiKey)

    let existingKey = SettingsNavigationTarget.requestedID(
      "ai.credentials",
      shouldOpenAIKeyConnection: { false }
    )
    XCTAssertEqual(existingKey?.destination, .ai(.credentials))
    XCTAssertEqual(existingKey?.route, .subsection(.aiConnection))
    XCTAssertNil(existingKey?.healthDestination)
  }

  func testNonAICredentialsAndUnknownIDsDoNotInspectAIState() {
    var connectionChecks = 0
    let checkConnection = {
      connectionChecks += 1
      return true
    }
    XCTAssertNil(
      SettingsNavigationTarget.requestedID(
        "unknown-route",
        shouldOpenAIKeyConnection: checkConnection
      )
    )
    XCTAssertEqual(
      SettingsNavigationTarget.requestedID(
        "data.backup",
        shouldOpenAIKeyConnection: checkConnection
      )?.route,
      .subsection(.dataBackup)
    )
    XCTAssertEqual(connectionChecks, 0)
  }

  func testMovedSearchResultsAndRequestsAgreeOnTheirNewPage() throws {
    for id in ["appearance.defaults", "ai.writingStyle"] {
      let item = try XCTUnwrap(SettingsSearchIndex.allItems.first { $0.id == id })
      let searchTarget = SettingsNavigationTarget.searchItem(item)
      let requestTarget = try XCTUnwrap(
        SettingsNavigationTarget.requestedID(id, shouldOpenAIKeyConnection: { false })
      )
      XCTAssertEqual(searchTarget.route, requestTarget.route)
      if id == "appearance.defaults" {
        XCTAssertEqual(searchTarget.destination, .articleDefaults)
        XCTAssertEqual(requestTarget.destination, .articleDefaults)
      }
      XCTAssertEqual(searchTarget.destination.tab, searchTarget.route.tab)
      XCTAssertEqual(requestTarget.destination.tab, requestTarget.route.tab)
    }
  }

  func testSearchResultUsesItsFocusedSubsection() throws {
    let item = try XCTUnwrap(
      SettingsSearchIndex.allItems.first(where: { $0.id == "data.backup" })
    )
    let target = SettingsNavigationTarget.searchItem(item)
    XCTAssertEqual(target.destination, .data(.backup))
    XCTAssertEqual(target.route, .subsection(.dataBackup))
    XCTAssertNil(target.healthDestination)
  }
}
