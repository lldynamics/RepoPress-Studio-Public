import PublishingCoreSupport
import PublishingWorkbenchCore
import XCTest

@testable import PersonalSitePublisherMac

final class TokenSettingsFlowPresentationTests: XCTestCase {
  func testProfileChangeCanClearEveryUnsavedCredentialDraft() {
    var drafts = TokenCredentialDrafts(
      repository: "repository-secret",
      deployment: "deployment-secret"
    )

    XCTAssertNotEqual(drafts, TokenCredentialDrafts())

    drafts.clearAll()

    XCTAssertEqual(drafts, TokenCredentialDrafts())
  }

  func testRepositorySummaryDistinguishesFilledValuesFromVerifiedAccess() {
    let profile = SiteProfile(
      name: "Personal Site",
      localRepositoryRootPath: "/tmp/site",
      repoOwner: "octocat",
      repoName: "site",
      branch: "main"
    )

    let presentation = TokenConnectionStatusPresentation.repository(
      profile: profile,
      tokenAvailability: KeychainTokenAvailability(hasToken: true)
    )

    XCTAssertEqual(presentation.title, "仓库目标已填写")
    XCTAssertEqual(presentation.tone, .success)
    XCTAssertTrue(presentation.detail.contains("运行权限检查"))
    XCTAssertFalse(presentation.detail.contains("已验证"))
  }

  func testDeploymentSummaryReportsReadinessWithoutInventingAnOnlineTest() {
    let readiness = DeploymentStatusProviderReadiness(
      provider: .netlify,
      isAPIReady: false,
      canCheckAnyStatus: true,
      configuredSignals: ["站点 URL"],
      missingRequirements: ["Site ID"],
      fallbackMessage: "可检查站点 URL",
      nextStep: "填写 Site ID"
    )

    let presentation = TokenConnectionStatusPresentation.deployment(
      readiness: readiness,
      tokenAvailability: KeychainTokenAvailability(hasToken: false)
    )

    XCTAssertEqual(presentation.tone, .warning)
    XCTAssertTrue(presentation.detail.contains("填写 Site ID"))
    XCTAssertFalse(presentation.detail.contains("在线测试通过"))
  }

  func testDeploymentDefaultsFieldVisibilityFiltersIrrelevantInputsPerProvider() {
    let github = TokenDeploymentDefaultsFieldVisibility(
      provider: .githubPages, statusEndpointURL: ""
    )
    XCTAssertFalse(github.showsProjectID)
    XCTAssertFalse(github.showsAccountID)
    XCTAssertFalse(github.showsStatusEndpointURL)
    XCTAssertFalse(github.showsStatusEndpointUsesToken)

    let gitlab = TokenDeploymentDefaultsFieldVisibility(
      provider: .gitlabPages, statusEndpointURL: ""
    )
    XCTAssertFalse(gitlab.showsProjectID)
    XCTAssertFalse(gitlab.showsAccountID)
    XCTAssertFalse(gitlab.showsStatusEndpointURL)
    XCTAssertFalse(gitlab.showsStatusEndpointUsesToken)

    let netlify = TokenDeploymentDefaultsFieldVisibility(
      provider: .netlify, statusEndpointURL: ""
    )
    XCTAssertTrue(netlify.showsProjectID)
    XCTAssertFalse(netlify.showsAccountID)
    XCTAssertFalse(netlify.showsStatusEndpointURL)
    XCTAssertFalse(netlify.showsStatusEndpointUsesToken)

    let vercel = TokenDeploymentDefaultsFieldVisibility(
      provider: .vercel, statusEndpointURL: ""
    )
    XCTAssertTrue(vercel.showsProjectID)
    XCTAssertTrue(vercel.showsAccountID)
    XCTAssertFalse(vercel.showsStatusEndpointURL)
    XCTAssertFalse(vercel.showsStatusEndpointUsesToken)

    let cloudflareWithSavedEndpoint = TokenDeploymentDefaultsFieldVisibility(
      provider: .cloudflarePages,
      statusEndpointURL: "https://status.example.com"
    )
    XCTAssertTrue(cloudflareWithSavedEndpoint.showsProjectID)
    XCTAssertTrue(cloudflareWithSavedEndpoint.showsAccountID)
    XCTAssertTrue(cloudflareWithSavedEndpoint.showsStatusEndpointURL)
    XCTAssertFalse(cloudflareWithSavedEndpoint.showsStatusEndpointUsesToken)

    let custom = TokenDeploymentDefaultsFieldVisibility(
      provider: .custom, statusEndpointURL: ""
    )
    XCTAssertFalse(custom.showsProjectID)
    XCTAssertFalse(custom.showsAccountID)
    XCTAssertTrue(custom.showsStatusEndpointURL)
    XCTAssertTrue(custom.showsStatusEndpointUsesToken)
  }
}
