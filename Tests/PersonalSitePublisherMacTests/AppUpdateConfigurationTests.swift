import XCTest

@testable import PersonalSitePublisherMac

final class AppUpdateConfigurationTests: XCTestCase {
  func testAboutPanelShowsMarketingVersionAndBuildProvenance() {
    let presentation = AppAboutPresentation(
      infoDictionary: [
        "CFBundleShortVersionString": "1.0.1",
        "CFBundleVersion": "14",
        "PersonalSitePublisherSourceRevision": "1234567890abcdef",
        "PersonalSitePublisherSourceState": "dirty",
      ]
    )

    XCTAssertEqual(
      presentation.panelOptions[.applicationVersion] as? String,
      "1.0.1"
    )
    XCTAssertEqual(
      presentation.panelOptions[.version] as? String,
      presentation.identity.diagnosticDetails
    )
    XCTAssertTrue(presentation.identity.diagnosticDetails.contains("14"))
    XCTAssertTrue(presentation.identity.diagnosticDetails.contains("1234567890ab-dirty"))
    XCTAssertEqual(presentation.panelOptions[.applicationName] as? String, "RepoPress Studio")
  }

  func testExplicitBuildMetadataControlsTestLabel() {
    let release: [String: Any] = ["PersonalSitePublisherBuildConfiguration": "Release"]
    XCTAssertFalse(AppBuildIdentity(infoDictionary: release).isTestBuild)
    XCTAssertEqual(AppBuildIdentity(infoDictionary: release).applicationTitle, "RepoPress Studio")
    XCTAssertTrue(
      AppBuildIdentity(infoDictionary: ["PersonalSitePublisherBuildConfiguration": "Debug"])
        .isTestBuild)
    XCTAssertTrue(
      AppBuildIdentity(infoDictionary: ["PersonalSitePublisherScreenshotCaptureBuild": true])
        .isTestBuild)
    XCTAssertTrue(AppBuildIdentity(infoDictionary: release, isCandidate: true).isTestBuild)
    XCTAssertFalse(
      AppBuildIdentity(infoDictionary: ["CFBundleIdentifier": "com.example.custom"]).isTestBuild)
    XCTAssertEqual(
      AppBuildIdentity(infoDictionary: release, isCandidate: true).applicationTitle,
      "RepoPress Studio [TEST]")
  }

  func testSourceIdentityDistinguishesCleanDirtyAndUnverifiedInputs() {
    let revision = "abcdef0123456789abcdef0123456789abcdef0123"
    for (state, expected) in [
      ("clean", "abcdef012345"),
      ("dirty", "abcdef012345-dirty"),
      ("unknown", "abcdef012345-unverified"),
    ] {
      let identity = AppBuildIdentity(infoDictionary: [
        "PersonalSitePublisherSourceRevision": revision,
        "PersonalSitePublisherSourceState": state,
      ])
      XCTAssertEqual(identity.sourceIdentity, expected)
    }
  }

  func testMissingOrInvalidProvenanceStaysExplicitlyUnknown() {
    let identity = AppBuildIdentity(infoDictionary: [:])
    XCTAssertEqual(identity.marketingVersion, "development")
    XCTAssertEqual(identity.buildNumber, "unknown")
    XCTAssertEqual(identity.sourceIdentity, "unknown")
    XCTAssertEqual(
      AppBuildIdentity(infoDictionary: [
        "PersonalSitePublisherSourceRevision": "not-a-revision",
        "PersonalSitePublisherSourceState": "clean",
      ]).sourceIdentity,
      "unknown")
    XCTAssertEqual(
      AppBuildIdentity(infoDictionary: [
        "CFBundleShortVersionString": " 1.0.1 ", "CFBundleVersion": " 14 ",
      ]).buildNumber,
      "14")
  }

  func testRequiresHTTPSFeedAndPublicKey() {
    XCTAssertFalse(AppUpdateConfiguration(infoDictionary: [:]).isReady)
    XCTAssertFalse(
      AppUpdateConfiguration(
        infoDictionary: [
          "SUFeedURL": "http://updates.example.com/appcast.xml",
          "SUPublicEDKey": "public-key",
        ]
      ).isReady
    )
    XCTAssertFalse(
      AppUpdateConfiguration(
        infoDictionary: ["SUFeedURL": "https://updates.example.com/appcast.xml"]
      ).isReady
    )
  }

  func testAcceptsSecureConfiguredFeed() {
    let configuration = AppUpdateConfiguration(
      infoDictionary: [
        "SUFeedURL": "https://updates.example.com/stable/appcast.xml",
        "SUPublicEDKey": "public-key",
        "RepoPressUpdateChannel": "beta",
      ]
    )

    XCTAssertTrue(configuration.isReady)
    XCTAssertEqual(configuration.channel, "beta")
  }

  func testDefaultsToStableChannel() {
    let configuration = AppUpdateConfiguration(
      infoDictionary: [
        "SUFeedURL": "https://updates.example.com/appcast.xml",
        "SUPublicEDKey": "public-key",
      ]
    )

    XCTAssertEqual(configuration.channel, "stable")
  }

  func testUnknownChannelFallsBackToStable() {
    let configuration = AppUpdateConfiguration(
      infoDictionary: [
        "SUFeedURL": "https://updates.example.com/appcast.xml",
        "SUPublicEDKey": "public-key",
        "RepoPressUpdateChannel": "nightly",
      ]
    )

    XCTAssertEqual(configuration.channel, "stable")
  }
}

extension AppUpdateConfigurationTests {
  func testBundleConfigurationUsesOnlyItsDeclaredFeedOrCandidateIsolationDefaults() {
    let bundle = Bundle(for: AppUpdateConfigurationTests.self)
    let declared = AppUpdateConfiguration(
      infoDictionary: CandidateWorkspaceIsolation.isActive ? [:] : (bundle.infoDictionary ?? [:]))
    XCTAssertEqual(AppUpdateConfiguration(bundle: bundle), declared)
    XCTAssertFalse(AppUpdateConfiguration(bundle: bundle).isReady)
  }

  @MainActor
  func testUpdateControllerFeedURLDelegateLocksToDeclaredFeed() {
    let configuration = AppUpdateConfiguration(
      infoDictionary: [
        "SUFeedURL": "https://updates.example.com/appcast.xml",
        "SUPublicEDKey": "public-key",
        "RepoPressUpdateChannel": "stable",
      ]
    )
    let controller = AppUpdateController(configuration: configuration, startsUpdater: false)
    XCTAssertEqual(
      controller.effectiveLockedFeedURLString,
      "https://updates.example.com/appcast.xml"
    )
  }

  @MainActor
  func testUpdateControllerClearsStaleFeedURLFromUserDefaultsOnInit() {
    let key = "SUFeedURL"
    let originalValue = UserDefaults.standard.object(forKey: key)
    defer {
      if let originalValue {
        UserDefaults.standard.set(originalValue, forKey: key)
      } else {
        UserDefaults.standard.removeObject(forKey: key)
      }
    }

    UserDefaults.standard.set("https://stale.example.com/appcast.xml", forKey: key)
    let configuration = AppUpdateConfiguration(
      infoDictionary: [
        "SUFeedURL": "https://updates.example.com/appcast.xml",
        "SUPublicEDKey": "public-key",
        "RepoPressUpdateChannel": "stable",
      ]
    )
    let controller = AppUpdateController(configuration: configuration, startsUpdater: false)

    XCTAssertNil(UserDefaults.standard.object(forKey: key))
    XCTAssertEqual(
      controller.effectiveLockedFeedURLString,
      "https://updates.example.com/appcast.xml"
    )
  }
}
