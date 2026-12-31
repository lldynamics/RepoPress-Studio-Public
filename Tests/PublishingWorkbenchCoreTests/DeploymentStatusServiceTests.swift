import Foundation
import PublishingDomainContracts
import XCTest

@testable import PublishingWorkbenchCore

@MainActor
final class DeploymentStatusServiceTests: XCTestCase {
  func testGitHubPagesActionsAndEndpointBuildSuccessfulSnapshot() async throws {
    let transport = SequencedDeploymentTransport(responses: [
      deploymentResponse(json: #"{"status":"built","html_url":"https://owner.github.io/site/"}"#),
      deploymentResponse(
        json:
          #"{"workflow_runs":[{"name":"Deploy Pages","status":"completed","conclusion":"success","html_url":"https://github.com/owner/site/actions/runs/1","head_branch":"main","head_sha":"abc123"}]}"#
      ),
      deploymentResponse(statusCode: 200, json: #"{"ok":true}"#),
    ])
    let service = DeploymentStatusService(transport: transport)
    let profile = deploymentProfile {
      $0.repositoryProvider = .github
      $0.repositoryBaseURL = "https://api.github.com"
      $0.repoOwner = "owner"
      $0.repoName = "site"
      $0.branch = "main"
      $0.deploymentProvider = .githubPages
      $0.deploymentSiteURL = "https://owner.github.io/site/"
    }
    let record = releaseRecord(
      title: "线上提交：Hello", summary: "GitHub · main", siteProfileID: profile.id,
      kind: .remoteDirectCommit,
      branchName: "main", commitSHA: "abc123"
    )

    let snapshot = await service.check(
      profile: profile, releaseRecord: record, token: "github-token")

    XCTAssertEqual(snapshot.provider, .githubPages)
    XCTAssertEqual(snapshot.level, .success)
    XCTAssertEqual(snapshot.siteURLText, "https://owner.github.io/site/")
    XCTAssertEqual(
      snapshot.signals.map(\.title),
      [
        "GitHub Pages",
        "Deploy Pages",
        CoreL10n.format("%@ 状态", DeploymentProvider.githubPages.displayName),
      ])

    let requests = await transport.capturedRequests()
    XCTAssertEqual(requests.count, 3)
    XCTAssertEqual(requests[0].url?.path, "/repos/owner/site/pages")
    XCTAssertEqual(requests[1].url?.path, "/repos/owner/site/actions/runs")
    XCTAssertEqual(requests[1].value(forHTTPHeaderField: "Authorization"), "Bearer github-token")
    let queryItems =
      URLComponents(url: try XCTUnwrap(requests[1].url), resolvingAgainstBaseURL: false)?.queryItems
      ?? []
    XCTAssertTrue(queryItems.contains(URLQueryItem(name: "branch", value: "main")))
    XCTAssertTrue(queryItems.contains(URLQueryItem(name: "head_sha", value: "abc123")))
    XCTAssertEqual(requests[2].url?.absoluteString, "https://owner.github.io/site/")
  }

  func testGitLabPipelineAndPagesEndpointBuildSuccessfulSnapshot() async throws {
    let transport = SequencedDeploymentTransport(responses: [
      deploymentResponse(
        json:
          #"[{"status":"success","web_url":"https://gitlab.com/group/site/-/pipelines/5","ref":"publish/gitlab-status","sha":"def456"}]"#
      ),
      deploymentResponse(statusCode: 200, json: #"<html><body>GitLab Pages is live</body></html>"#),
    ])
    let service = DeploymentStatusService(transport: transport)
    let profile = deploymentProfile {
      $0.repositoryProvider = .gitlab
      $0.repositoryBaseURL = "https://gitlab.com"
      $0.repoOwner = "group"
      $0.repoName = "site"
      $0.branch = "main"
      $0.deploymentProvider = .gitlabPages
      $0.deploymentSiteURL = "https://group.gitlab.io/site/"
    }
    let record = releaseRecord(
      title: "线上提交：GitLab", summary: "GitLab · main", siteProfileID: profile.id,
      kind: .remoteDirectCommit,
      branchName: "publish/gitlab-status", commitSHA: "def456"
    )

    let snapshot = await service.check(
      profile: profile, releaseRecord: record, token: "gitlab-token")

    XCTAssertEqual(snapshot.provider, .gitlabPages)
    XCTAssertEqual(snapshot.level, .success)
    XCTAssertEqual(snapshot.siteURLText, "https://group.gitlab.io/site/")
    XCTAssertEqual(
      snapshot.signals.map(\.title),
      [
        "GitLab Pipeline",
        CoreL10n.format("%@ 可达性", DeploymentProvider.gitlabPages.displayName),
      ])
    XCTAssertEqual(snapshot.signals.first?.message, CoreL10n.format("Pipeline 状态：%@", "success"))
    XCTAssertEqual(snapshot.signals.first?.urlText, "https://gitlab.com/group/site/-/pipelines/5")

    let requests = await transport.capturedRequests()
    XCTAssertEqual(requests.count, 2)
    XCTAssertTrue(
      requests[0].url?.absoluteString.contains("/api/v4/projects/group%2Fsite/pipelines") == true)
    XCTAssertEqual(requests[0].value(forHTTPHeaderField: "PRIVATE-TOKEN"), "gitlab-token")
    let queryItems =
      URLComponents(url: try XCTUnwrap(requests[0].url), resolvingAgainstBaseURL: false)?.queryItems
      ?? []
    XCTAssertTrue(queryItems.contains(URLQueryItem(name: "ref", value: "publish/gitlab-status")))
    XCTAssertTrue(queryItems.contains(URLQueryItem(name: "per_page", value: "1")))
    XCTAssertEqual(requests[1].url?.absoluteString, "https://group.gitlab.io/site/")
  }

  func testCustomEndpointFailureMarksSnapshotFailed() async {
    let transport = SequencedDeploymentTransport(responses: [
      deploymentResponse(statusCode: 503, json: #"{"status":"maintenance"}"#)
    ])
    let service = DeploymentStatusService(transport: transport)
    let profile = deploymentProfile {
      $0.deploymentProvider = .vercel
      $0.deploymentStatusEndpointURL = "https://example.com/api/status"
    }

    let snapshot = await service.check(profile: profile)

    XCTAssertEqual(snapshot.provider, .vercel)
    XCTAssertEqual(snapshot.level, .failed)
    XCTAssertEqual(snapshot.signals.first?.message, "HTTP 503")
    XCTAssertEqual(snapshot.nextActionTitle, CoreL10n.text("处理失败后重试"))
    XCTAssertEqual(
      snapshot.nextActionMessage,
      CoreL10n.text("打开失败的 Actions、Pipeline 或状态端点，修复后重新检查部署。")
    )
    XCTAssertTrue(snapshot.clipboardSummary.contains("Vercel · \(CoreL10n.text("失败"))"))
    XCTAssertTrue(snapshot.clipboardSummary.contains("HTTP 503"))
    XCTAssertTrue(snapshot.clipboardSummary.contains("https://example.com/api/status"))
  }

  func testDeploymentEndpointJSONStatusOverridesHTTPReachability() async throws {
    let transport = SequencedDeploymentTransport(responses: [
      deploymentResponse(
        statusCode: 200,
        json:
          #"{"status":"building","title":"Vercel Production","message":"Queued by Git push","url":"https://vercel.com/acme/site/123"}"#
      )
    ])
    let service = DeploymentStatusService(transport: transport)
    let profile = deploymentProfile {
      $0.deploymentProvider = .vercel
      $0.deploymentStatusEndpointURL = "https://status.example.com/vercel"
    }

    let snapshot = await service.check(profile: profile)

    XCTAssertEqual(snapshot.provider, .vercel)
    XCTAssertEqual(snapshot.level, .running)
    let signal = try XCTUnwrap(snapshot.signals.first)
    XCTAssertEqual(signal.level, .running)
    XCTAssertEqual(signal.title, "Vercel Production")
    XCTAssertEqual(signal.message, "Queued by Git push")
    XCTAssertEqual(signal.urlText, "https://vercel.com/acme/site/123")
  }

  func testDeploymentEndpointJSONOkBooleanMapsToSuccess() async throws {
    let transport = SequencedDeploymentTransport(responses: [
      deploymentResponse(statusCode: 200, json: #"{"ok":true,"message":"Netlify deploy is live"}"#)
    ])
    let service = DeploymentStatusService(transport: transport)
    var profile = SiteProfile.defaultProfile
    profile.deploymentProvider = .netlify
    profile.deploymentStatusEndpointURL = "status.example.com/netlify"

    let snapshot = await service.check(profile: profile)

    XCTAssertEqual(snapshot.provider, .netlify)
    XCTAssertEqual(snapshot.level, .success)
    XCTAssertEqual(
      snapshot.signals.first?.title,
      CoreL10n.format("%@ 状态", DeploymentProvider.netlify.displayName))
    XCTAssertEqual(snapshot.signals.first?.message, "Netlify deploy is live")
    XCTAssertEqual(snapshot.signals.first?.urlText, "https://status.example.com/netlify")
  }

  func testDeploymentEndpointUsesBearerTokenOnlyWhenExplicitlyEnabled() async throws {
    let authorizedTransport = SequencedDeploymentTransport(responses: [
      deploymentResponse(
        statusCode: 200, json: #"{"ok":true,"message":"Authenticated status is live"}"#)
    ])
    let authorizedProfile = deploymentProfile {
      $0.deploymentProvider = .custom
      $0.deploymentStatusEndpointURL = "https://status.example.com/private"
      $0.deploymentStatusEndpointUsesToken = true
    }

    let authorizedSnapshot = await DeploymentStatusService(transport: authorizedTransport)
      .check(profile: authorizedProfile, token: "deploy-token")

    XCTAssertEqual(authorizedSnapshot.level, .success)
    let authorizedRequests = await authorizedTransport.capturedRequests()
    XCTAssertEqual(
      authorizedRequests.first?.value(forHTTPHeaderField: "Authorization"), "Bearer deploy-token")

    let publicTransport = SequencedDeploymentTransport(responses: [
      deploymentResponse(statusCode: 200, json: #"{"ok":true,"message":"Public status is live"}"#)
    ])
    var publicProfile = authorizedProfile
    publicProfile.deploymentStatusEndpointUsesToken = false

    _ = await DeploymentStatusService(transport: publicTransport)
      .check(profile: publicProfile, token: "deploy-token")

    let publicRequests = await publicTransport.capturedRequests()
    XCTAssertNil(publicRequests.first?.value(forHTTPHeaderField: "Authorization"))
  }

  func testEndpointNoticesSurviveSnapshotReloadInBothLanguages() throws {
    for language in ["zh-Hans", "en"] {
      let locale = Locale(identifier: language)
      let notices = [
        CoreL10n.text("使用 Bearer Token 的状态端点必须使用 HTTPS；本次未发送 Token。", locale: locale),
        CoreL10n.text("该端点要求 Bearer Token，但当前未保存 Token；本次未发起请求。", locale: locale),
      ]
      for notice in notices {
        let signal = DeploymentStatusSignal(level: .failed, title: "Fixture", message: notice)
        XCTAssertEqual(signal.message, notice)
        let data = try JSONEncoder().encode(signal)
        XCTAssertEqual(
          try JSONDecoder().decode(DeploymentStatusSignal.self, from: data).message, notice)
      }
    }
  }

  func testEndpointNoticeDoesNotExemptRemoteCredentialsFromRedaction() throws {
    let notice = CoreL10n.text("使用 Bearer Token 的状态端点必须使用 HTTPS；本次未发送 Token。")
    for (message, secret) in [
      (notice + "\nAuthorization: Bearer fixture-secret", "fixture-secret"),
      ("Bearer Token-fixture-value", "Token-fixture-value"),
      ("Authorization: Bearer Token", "Token"),
    ] {
      var signal = DeploymentStatusSignal(level: .failed, title: "Fixture", message: message)
      XCTAssertFalse(signal.message.contains(secret))
      // Simulate a snapshot written by a version that stored the original message.
      signal.message = message
      let data = try JSONEncoder().encode(signal)
      let decoded = try JSONDecoder().decode(DeploymentStatusSignal.self, from: data)
      XCTAssertFalse(decoded.message.contains(secret))
    }
  }

  func testDeploymentEndpointRejectsHTTPBeforeSendingBearerToken() async throws {
    let transport = SequencedDeploymentTransport(responses: [])
    let profile = deploymentProfile {
      $0.deploymentProvider = .custom
      $0.deploymentStatusEndpointURL = "http://status.example.com/private"
      $0.deploymentStatusEndpointUsesToken = true
    }

    let snapshot = await DeploymentStatusService(transport: transport)
      .check(profile: profile, token: "deploy-token")

    XCTAssertEqual(snapshot.level, .failed)
    let signal = try XCTUnwrap(snapshot.signals.first)
    XCTAssertTrue(signal.message.contains("HTTPS"))
    XCTAssertEqual(
      signal.message,
      CoreL10n.text("使用 Bearer Token 的状态端点必须使用 HTTPS；本次未发送 Token。")
    )
    let requests = await transport.capturedRequests()
    XCTAssertTrue(requests.isEmpty)
  }

  func testDeploymentEndpointMarkedForTokenRejectsHTTPEvenWhenTokenIsMissing() async {
    let transport = SequencedDeploymentTransport(responses: [])
    var profile = SiteProfile.defaultProfile
    profile.deploymentProvider = .custom
    profile.deploymentStatusEndpointURL = "http://status.example.com/private"
    profile.deploymentStatusEndpointUsesToken = true

    let snapshot = await DeploymentStatusService(transport: transport)
      .check(profile: profile, token: nil)

    XCTAssertEqual(snapshot.level, .failed)
    XCTAssertTrue(snapshot.signals.first?.message.contains("HTTPS") == true)
    let requests = await transport.capturedRequests()
    XCTAssertTrue(requests.isEmpty)
  }

  func testProtectedHTTPSEndpointDoesNotFallBackToAnonymousRequestWhenTokenIsMissing() async {
    let transport = SequencedDeploymentTransport(responses: [])
    let profile = deploymentProfile {
      $0.deploymentProvider = .custom
      $0.deploymentStatusEndpointURL = "https://status.example.com/private"
      $0.deploymentStatusEndpointUsesToken = true
    }

    let snapshot = await DeploymentStatusService(transport: transport)
      .check(profile: profile, token: nil)

    XCTAssertEqual(snapshot.level, .unknown)
    XCTAssertEqual(
      snapshot.signals.first?.message,
      CoreL10n.text("该端点要求 Bearer Token，但当前未保存 Token；本次未发起请求。")
    )
    let requests = await transport.capturedRequests()
    XCTAssertTrue(requests.isEmpty)
  }

  func testPublicDeploymentEndpointStillAllowsHTTPWithoutAuthorization() async {
    let transport = SequencedDeploymentTransport(responses: [
      deploymentResponse(statusCode: 200, json: #"{"ok":true}"#)
    ])
    let profile = deploymentProfile {
      $0.deploymentProvider = .custom
      $0.deploymentStatusEndpointURL = "http://status.example.com/public"
      $0.deploymentStatusEndpointUsesToken = false
    }

    let snapshot = await DeploymentStatusService(transport: transport)
      .check(profile: profile, token: "must-not-be-sent")

    XCTAssertEqual(snapshot.level, .success)
    let requests = await transport.capturedRequests()
    XCTAssertEqual(requests.count, 1)
    XCTAssertNil(requests[0].value(forHTTPHeaderField: "Authorization"))
  }

  func testGitHubDeploymentAPIRejectsHTTPBeforeBuildingTokenRequest() {
    let service = DeploymentStatusService()
    var profile = SiteProfile.defaultProfile
    profile.repositoryProvider = .github
    profile.repositoryBaseURL = "http://api.github.example"

    XCTAssertThrowsError(
      try service.githubRequest(
        profile: profile, path: "/repos/owner/site/pages", token: "github-token")
    ) { error in
      XCTAssertEqual(error as? DeploymentStatusError, .insecureCredentialURL)
      XCTAssertTrue(error.localizedDescription.contains("HTTPS"))
    }
  }

  func testGitLabDeploymentAPIRejectsHTTPBeforeBuildingTokenRequest() {
    let service = DeploymentStatusService()
    var profile = SiteProfile.defaultProfile
    profile.repositoryProvider = .gitlab
    profile.repositoryBaseURL = "http://gitlab.example"

    XCTAssertThrowsError(
      try service.gitLabRequest(
        profile: profile, path: "/projects/group%2Fsite/pipelines", token: "gitlab-token")
    ) { error in
      XCTAssertEqual(error as? DeploymentStatusError, .insecureCredentialURL)
      XCTAssertTrue(error.localizedDescription.contains("HTTPS"))
    }
  }

  func testDeploymentSiteURLFallbackNeverReceivesEndpointBearerToken() async throws {
    let transport = SequencedDeploymentTransport(responses: [
      deploymentResponse(statusCode: 200, json: #"{"ok":true,"message":"Site is reachable"}"#)
    ])
    let service = DeploymentStatusService(transport: transport)
    var profile = SiteProfile.defaultProfile
    profile.deploymentProvider = .custom
    profile.deploymentSiteURL = "https://example.com"
    profile.deploymentStatusEndpointURL = nil
    profile.deploymentStatusEndpointUsesToken = true

    let snapshot = await service.check(profile: profile, token: "deploy-token")

    XCTAssertEqual(snapshot.level, .success)
    let requests = await transport.capturedRequests()
    XCTAssertEqual(requests.first?.url?.absoluteString, "https://example.com")
    XCTAssertNil(requests.first?.value(forHTTPHeaderField: "Authorization"))
  }

  func testProviderDeploymentTokenIsNeverForwardedToThirdPartyStatusEndpoint() async {
    let transport = SequencedDeploymentTransport(responses: [
      deploymentResponse(statusCode: 200, json: #"{"ok":true}"#)
    ])
    var profile = SiteProfile.defaultProfile
    profile.deploymentProvider = .githubPages
    profile.repoOwner = ""
    profile.repoName = ""
    profile.deploymentStatusEndpointURL = "https://status.third-party.example/private"
    profile.deploymentStatusEndpointUsesToken = true

    _ = await DeploymentStatusService(transport: transport)
      .check(profile: profile, token: "github-platform-token")

    let requests = await transport.capturedRequests()
    XCTAssertEqual(requests.count, 1)
    XCTAssertNil(requests[0].value(forHTTPHeaderField: "Authorization"))
  }

  func testDeploymentCheckVerifiesPublishedArticlePageContainsTitle() async throws {
    let transport = SequencedDeploymentTransport(responses: [
      deploymentResponse(statusCode: 200, json: #"{"ok":true,"message":"Site is live"}"#),
      deploymentResponse(
        statusCode: 200,
        json:
          #"<html><head><title>Published Article</title><link rel="canonical" href="https://example.com/blog/posts/published-article"><meta property="og:url" content="https://example.com/blog/posts/published-article/"></head><body>Published Article</body></html>"#
      ),
    ])
    let service = DeploymentStatusService(transport: transport)
    let profile = deploymentProfile {
      $0.deploymentProvider = .custom
      $0.deploymentSiteURL = "https://example.com/blog/"
    }
    let record = releaseRecord(
      title: "线上提交：Published Article", summary: "custom", siteProfileID: profile.id,
      draftTitle: "Published Article", markdownPath: "content/posts/published-article.md"
    )

    let snapshot = await service.check(profile: profile, releaseRecord: record)

    XCTAssertEqual(snapshot.level, .unknown)
    XCTAssertFalse(snapshot.articleResults?.first?.verifiesSourceVersion == true)
    XCTAssertEqual(
      snapshot.signals.map(\.title),
      [
        CoreL10n.format("%@ 状态", DeploymentProvider.custom.displayName),
        CoreL10n.text("发布页面内容"),
        CoreL10n.text("发布页面 SEO"),
        CoreL10n.text("文章正文版本"),
      ])
    XCTAssertEqual(
      snapshot.signals.first { $0.title == CoreL10n.text("发布页面内容") }?.message,
      CoreL10n.format("已在发布页面找到文章标题：%@", "Published Article")
    )
    XCTAssertEqual(
      snapshot.signals.first { $0.title == CoreL10n.text("发布页面 SEO") }?.message,
      CoreL10n.format("%@ 已指向当前文章 URL。", "canonical / og:url")
    )
    XCTAssertEqual(
      snapshot.signals.last?.urlText, "https://example.com/blog/posts/published-article")
    XCTAssertEqual(
      snapshot.postPublishCheckItems.map(\.title),
      [
        CoreL10n.text("站点入口"),
        CoreL10n.format("%@ 状态", DeploymentProvider.custom.displayName),
        CoreL10n.text("发布页面内容"),
        CoreL10n.text("发布页面 SEO"),
        CoreL10n.text("文章正文版本"),
        CoreL10n.text("补充状态证据"),
      ])
    XCTAssertEqual(
      snapshot.signals.first { $0.title == CoreL10n.text("文章正文版本") }?.level, .unknown)
    XCTAssertTrue(snapshot.postPublishChecklistMarkdown.contains(CoreL10n.text("# 发布后校验报告")))
    XCTAssertTrue(
      snapshot.postPublishChecklistMarkdown.contains(
        CoreL10n.format(
          "- [%@] %@：%@",
          "x",
          CoreL10n.text("发布页面内容"),
          CoreL10n.format("已在发布页面找到文章标题：%@", "Published Article")
        )
      ))
    XCTAssertTrue(
      snapshot.postPublishChecklistMarkdown.contains(
        CoreL10n.format(
          "- [%@] %@：%@",
          "x",
          CoreL10n.text("发布页面 SEO"),
          CoreL10n.format("%@ 已指向当前文章 URL。", "canonical / og:url")
        )
      ))
    let requests = await transport.capturedRequests()
    XCTAssertEqual(
      requests.map { $0.url?.absoluteString },
      [
        "https://example.com/blog/",
        "https://example.com/blog/posts/published-article",
      ])
  }

  func testDeploymentCheckFailsWhenPublishedArticlePageDoesNotContainTitle() async throws {
    let transport = SequencedDeploymentTransport(responses: [
      deploymentResponse(statusCode: 200, json: #"{"ok":true,"message":"Site is live"}"#),
      deploymentResponse(statusCode: 200, json: #"<html><body>Old article content</body></html>"#),
    ])
    let service = DeploymentStatusService(transport: transport)
    let profile = deploymentProfile {
      $0.deploymentProvider = .custom
      $0.deploymentSiteURL = "https://example.com"
    }
    let record = releaseRecord(
      title: "线上提交：New Article", summary: "custom", siteProfileID: profile.id,
      draftTitle: "New Article", markdownPath: "content/posts/new-article.md"
    )

    let snapshot = await service.check(profile: profile, releaseRecord: record)

    XCTAssertEqual(snapshot.level, .failed)
    let missingTitleMessage = CoreL10n.format("文章页面可访问，但没有找到文章标题：%@", "New Article")
    let contentSignal = try XCTUnwrap(
      snapshot.signals.first { $0.title == CoreL10n.text("发布页面内容") })
    XCTAssertEqual(contentSignal.level, .failed)
    XCTAssertEqual(contentSignal.message, missingTitleMessage)
    XCTAssertEqual(snapshot.message, missingTitleMessage)
    XCTAssertTrue(
      snapshot.postPublishCheckItems.contains {
        $0.title == CoreL10n.text("发布页面内容")
          && $0.level == .failed
          && $0.message == missingTitleMessage
      })
    XCTAssertTrue(snapshot.postPublishChecklistMarkdown.contains(CoreL10n.text("## 需处理信号")))
    XCTAssertTrue(
      snapshot.postPublishChecklistMarkdown.contains(
        CoreL10n.format(
          "- [%@] %@：%@",
          CoreL10n.text("失败"),
          CoreL10n.text("发布页面内容"),
          missingTitleMessage
        )
      ))
  }

  func testDeploymentCheckFailsWhenPublishedArticleCanonicalPointsElsewhere() async throws {
    let transport = SequencedDeploymentTransport(responses: [
      deploymentResponse(statusCode: 200, json: #"{"ok":true,"message":"Site is live"}"#),
      deploymentResponse(
        statusCode: 200,
        json:
          #"<html><head><link rel="canonical" href="https://example.com/posts/old-article"><meta property="og:url" content="https://example.com/posts/new-article"></head><body>New Article</body></html>"#
      ),
    ])
    let service = DeploymentStatusService(transport: transport)
    let profile = deploymentProfile {
      $0.deploymentProvider = .custom
      $0.deploymentSiteURL = "https://example.com"
    }
    let record = releaseRecord(
      title: "线上提交：New Article", summary: "custom", siteProfileID: profile.id,
      draftTitle: "New Article", markdownPath: "content/posts/new-article.md"
    )

    let snapshot = await service.check(profile: profile, releaseRecord: record)

    XCTAssertEqual(snapshot.level, .failed)
    XCTAssertEqual(snapshot.signals.first { $0.title == CoreL10n.text("发布页面内容") }?.level, .success)
    let seoSignal = try XCTUnwrap(snapshot.signals.first { $0.title == CoreL10n.text("发布页面 SEO") })
    XCTAssertEqual(seoSignal.level, .failed)
    let canonicalMismatchMessage = CoreL10n.format(
      "%@ 指向 %@，不是当前文章 URL。",
      "canonical",
      "https://example.com/posts/old-article"
    )
    XCTAssertEqual(seoSignal.message, canonicalMismatchMessage)
    XCTAssertEqual(snapshot.message, canonicalMismatchMessage)
    XCTAssertTrue(
      snapshot.postPublishChecklistMarkdown.contains(
        CoreL10n.format(
          "- [%@] %@：%@",
          CoreL10n.text("失败"),
          CoreL10n.text("发布页面 SEO"),
          canonicalMismatchMessage
        )
      ))
  }

  func testDeploymentArticleCheckVerifiesPublishedSocialMetadataAgainstReleaseSnapshot()
    async throws
  {
    let summary = "这是一段会进入 meta description 和社交卡片摘要的发布记录快照。"
    let transport = SequencedDeploymentTransport(responses: [
      deploymentResponse(statusCode: 200, json: #"{"ok":true,"message":"Site is live"}"#),
      deploymentResponse(
        statusCode: 200,
        json: """
          <html>
            <head>
              <link rel="canonical" href="https://example.com/posts/social-article">
              <meta property="og:url" content="https://example.com/posts/social-article">
              <meta property="og:title" content="Social Article">
              <meta name="twitter:title" content="Social Article | Site">
              <meta name="description" content="\(summary)">
              <meta property="og:description" content="\(summary)">
              <meta property="og:image" content="/images/social-article.jpg">
              <meta property="og:image:alt" content="Social article cover">
            </head>
            <body>Social Article</body>
          </html>
          """
      ),
    ])
    let service = DeploymentStatusService(transport: transport)
    var profile = SiteProfile.defaultProfile
    profile.deploymentProvider = .custom
    profile.deploymentSiteURL = "https://example.com"
    let record = releaseRecord(
      title: "线上提交：Social Article", summary: "custom", siteProfileID: profile.id,
      kind: .remoteDirectCommit, draftTitle: "Social Article", draftSummary: summary,
      draftCoverAltText: "Social article cover", markdownPath: "content/posts/social-article.md"
    )

    let snapshot = await service.check(profile: profile, releaseRecord: record)

    XCTAssertEqual(snapshot.level, .unknown)
    XCTAssertFalse(snapshot.articleResults?.first?.verifiesSourceVersion == true)
    XCTAssertEqual(
      snapshot.signals.map(\.title),
      [
        CoreL10n.format("%@ 状态", DeploymentProvider.custom.displayName),
        CoreL10n.text("发布页面内容"),
        CoreL10n.text("发布页面 SEO"),
        CoreL10n.text("文章正文版本"),
        CoreL10n.text("发布页面社交元数据"),
      ])
    let matchedPieces = [
      CoreL10n.text("标题"),
      CoreL10n.text("摘要"),
      CoreL10n.text("封面 Alt"),
      CoreL10n.format("%@ URL", "og:image"),
    ].joined(separator: CoreL10n.text("、"))
    let socialMetadataMessage = CoreL10n.format("社交卡片字段（%@）已匹配发布记录。", matchedPieces)
    XCTAssertEqual(snapshot.signals.last?.message, socialMetadataMessage)
    XCTAssertEqual(snapshot.signals.last?.urlText, "https://example.com/images/social-article.jpg")
    XCTAssertTrue(
      snapshot.postPublishChecklistMarkdown.contains(
        CoreL10n.format(
          "- [%@] %@：%@",
          "x",
          CoreL10n.text("发布页面社交元数据"),
          socialMetadataMessage
        )
      ))
    XCTAssertTrue(
      snapshot.postPublishChecklistMarkdown.contains(
        "https://example.com/images/social-article.jpg"))
  }

  func testDeploymentArticleCheckFailsWhenPublishedSocialImageURLIsMissing() async throws {
    let summary = "这是一段会进入 meta description 和社交卡片摘要的发布记录快照。"
    let transport = SequencedDeploymentTransport(responses: [
      deploymentResponse(statusCode: 200, json: #"{"ok":true,"message":"Site is live"}"#),
      deploymentResponse(
        statusCode: 200,
        json: """
          <html>
            <head>
              <link rel="canonical" href="https://example.com/posts/social-image-missing">
              <meta property="og:url" content="https://example.com/posts/social-image-missing">
              <meta property="og:title" content="Social Image Missing">
              <meta name="description" content="\(summary)">
              <meta property="og:description" content="\(summary)">
              <meta property="og:image:alt" content="Expected cover alt">
            </head>
            <body>Social Image Missing</body>
          </html>
          """
      ),
    ])
    let service = DeploymentStatusService(transport: transport)
    var profile = SiteProfile.defaultProfile
    profile.deploymentProvider = .custom
    profile.deploymentSiteURL = "https://example.com"
    let record = releaseRecord(
      title: "线上提交：Social Image Missing", summary: "custom", siteProfileID: profile.id,
      kind: .remoteDirectCommit, draftTitle: "Social Image Missing", draftSummary: summary,
      draftCoverAltText: "Expected cover alt", markdownPath: "content/posts/social-image-missing.md"
    )

    let snapshot = await service.check(profile: profile, releaseRecord: record)

    XCTAssertEqual(snapshot.level, .failed)
    let socialSignal = try XCTUnwrap(
      snapshot.signals.first { $0.title == CoreL10n.text("发布页面社交元数据") })
    XCTAssertEqual(socialSignal.level, .failed)
    let missingImageMessage = CoreL10n.text("缺少 og:image 或 twitter:image，无法确认社交图 URL。")
    XCTAssertEqual(socialSignal.message, missingImageMessage)
    XCTAssertEqual(snapshot.message, missingImageMessage)
    XCTAssertTrue(
      snapshot.postPublishChecklistMarkdown.contains(
        CoreL10n.format(
          "- [%@] %@：%@",
          CoreL10n.text("失败"),
          CoreL10n.text("发布页面社交元数据"),
          missingImageMessage
        )
      ))
  }

  func testDeploymentArticleCheckFailsWhenPublishedSocialImageAltIsMissing() async throws {
    let summary = "这是一段会进入 meta description 和社交卡片摘要的发布记录快照。"
    let transport = SequencedDeploymentTransport(responses: [
      deploymentResponse(statusCode: 200, json: #"{"ok":true,"message":"Site is live"}"#),
      deploymentResponse(
        statusCode: 200,
        json: """
          <html>
            <head>
              <link rel="canonical" href="https://example.com/posts/social-alt-missing">
              <meta property="og:url" content="https://example.com/posts/social-alt-missing">
              <meta property="og:title" content="Social Alt Missing">
              <meta name="description" content="\(summary)">
              <meta property="og:description" content="\(summary)">
              <meta property="og:image" content="https://cdn.example.com/social-alt-missing.jpg">
            </head>
            <body>Social Alt Missing</body>
          </html>
          """
      ),
    ])
    let service = DeploymentStatusService(transport: transport)
    var profile = SiteProfile.defaultProfile
    profile.deploymentProvider = .custom
    profile.deploymentSiteURL = "https://example.com"
    let record = releaseRecord(
      title: "线上提交：Social Alt Missing", summary: "custom", siteProfileID: profile.id,
      kind: .remoteDirectCommit, draftTitle: "Social Alt Missing", draftSummary: summary,
      draftCoverAltText: "Expected cover alt", markdownPath: "content/posts/social-alt-missing.md"
    )

    let snapshot = await service.check(profile: profile, releaseRecord: record)

    XCTAssertEqual(snapshot.level, .failed)
    let socialSignal = try XCTUnwrap(
      snapshot.signals.first { $0.title == CoreL10n.text("发布页面社交元数据") })
    XCTAssertEqual(socialSignal.level, .failed)
    let missingAltMessage = CoreL10n.text("缺少 og:image:alt 或 twitter:image:alt，无法确认社交图 Alt。")
    XCTAssertEqual(socialSignal.message, missingAltMessage)
    XCTAssertEqual(snapshot.message, missingAltMessage)
    XCTAssertTrue(
      snapshot.postPublishChecklistMarkdown.contains(
        CoreL10n.format(
          "- [%@] %@：%@",
          CoreL10n.text("失败"),
          CoreL10n.text("发布页面社交元数据"),
          missingAltMessage
        )
      ))
  }

  func testDeploymentArticleCheckFailsWhenPublishedSocialTitleIsMissing() async throws {
    let summary = "这是一段会进入 meta description 的发布记录快照。"
    let transport = SequencedDeploymentTransport(responses: [
      deploymentResponse(statusCode: 200, json: #"{"ok":true,"message":"Site is live"}"#),
      deploymentResponse(
        statusCode: 200,
        json: """
          <html>
            <head>
              <link rel="canonical" href="https://example.com/posts/social-missing-title">
              <meta property="og:url" content="https://example.com/posts/social-missing-title">
              <meta name="description" content="\(summary)">
            </head>
            <body>Social Missing Title</body>
          </html>
          """
      ),
    ])
    let service = DeploymentStatusService(transport: transport)
    var profile = SiteProfile.defaultProfile
    profile.deploymentProvider = .custom
    profile.deploymentSiteURL = "https://example.com"
    let record = releaseRecord(
      title: "线上提交：Social Missing Title", summary: "custom", siteProfileID: profile.id,
      kind: .remoteDirectCommit, draftTitle: "Social Missing Title", draftSummary: summary,
      markdownPath: "content/posts/social-missing-title.md"
    )

    let snapshot = await service.check(profile: profile, releaseRecord: record)

    XCTAssertEqual(snapshot.level, .failed)
    let socialSignal = try XCTUnwrap(
      snapshot.signals.first { $0.title == CoreL10n.text("发布页面社交元数据") })
    XCTAssertEqual(socialSignal.level, .failed)
    let missingSocialTitleMessage = CoreL10n.text("缺少 og:title 或 twitter:title，无法确认社交卡片标题。")
    XCTAssertEqual(socialSignal.message, missingSocialTitleMessage)
    XCTAssertEqual(snapshot.message, missingSocialTitleMessage)
    XCTAssertTrue(
      snapshot.postPublishChecklistMarkdown.contains(
        CoreL10n.format(
          "- [%@] %@：%@",
          CoreL10n.text("失败"),
          CoreL10n.text("发布页面社交元数据"),
          missingSocialTitleMessage
        )
      ))
  }

  func testDeploymentArticleCheckUsesJekyllDatedPermalink() async throws {
    let transport = SequencedDeploymentTransport(responses: [
      deploymentResponse(statusCode: 200, json: #"{"ok":true,"message":"Site is live"}"#),
      deploymentResponse(
        statusCode: 200,
        json:
          #"<html><head><link rel="canonical" href="https://example.com/blog/2026/07/07/jekyll-article"></head><body>Jekyll Article</body></html>"#
      ),
    ])
    let service = DeploymentStatusService(transport: transport)
    var profile = SiteProfile.defaultProfile
    profile.applyPublishingDefaults(for: .jekyll)
    profile.deploymentProvider = .custom
    profile.deploymentSiteURL = "https://example.com/blog/"
    let record = releaseRecord(
      title: "线上提交：Jekyll Article", summary: "custom", siteProfileID: profile.id,
      kind: .remoteDirectCommit, draftTitle: "Jekyll Article",
      markdownPath: "_posts/2026-07-07-jekyll-article.md"
    )

    let snapshot = await service.check(profile: profile, releaseRecord: record)

    XCTAssertEqual(snapshot.level, .unknown)
    XCTAssertFalse(snapshot.articleResults?.first?.verifiesSourceVersion == true)
    XCTAssertEqual(
      snapshot.signals.first { $0.title == CoreL10n.text("发布页面 SEO") }?.level, .success)
    XCTAssertEqual(
      snapshot.signals.last?.urlText, "https://example.com/blog/2026/07/07/jekyll-article")
    let requests = await transport.capturedRequests()
    XCTAssertEqual(
      requests.map { $0.url?.absoluteString },
      [
        "https://example.com/blog/",
        "https://example.com/blog/2026/07/07/jekyll-article",
      ])
  }

  func testDeploymentArticleCheckKeepsHugoSectionPath() async throws {
    let transport = SequencedDeploymentTransport(responses: [
      deploymentResponse(statusCode: 200, json: #"{"ok":true,"message":"Site is live"}"#),
      deploymentResponse(
        statusCode: 200,
        json:
          #"<html><head><meta property="og:url" content="https://example.com/posts/hugo-article"></head><body>Hugo Article</body></html>"#
      ),
    ])
    let service = DeploymentStatusService(transport: transport)
    var profile = SiteProfile.defaultProfile
    profile.applyPublishingDefaults(for: .hugo)
    profile.deploymentProvider = .custom
    profile.deploymentSiteURL = "https://example.com"
    let record = releaseRecord(
      title: "线上提交：Hugo Article", summary: "custom", siteProfileID: profile.id,
      kind: .remoteDirectCommit, draftTitle: "Hugo Article",
      markdownPath: "content/posts/hugo-article.md"
    )

    let snapshot = await service.check(profile: profile, releaseRecord: record)

    XCTAssertEqual(snapshot.level, .unknown)
    XCTAssertFalse(snapshot.articleResults?.first?.verifiesSourceVersion == true)
    XCTAssertEqual(snapshot.signals.last?.urlText, "https://example.com/posts/hugo-article")
    let requests = await transport.capturedRequests()
    XCTAssertEqual(
      requests.map { $0.url?.absoluteString },
      [
        "https://example.com",
        "https://example.com/posts/hugo-article",
      ])
  }

  func testNetlifyDeployAPIBuildsSuccessfulSnapshotWithoutCustomEndpoint() async throws {
    let transport = SequencedDeploymentTransport(responses: [
      deploymentResponse(
        json:
          #"[{"name":"personal-site","state":"ready","branch":"main","commit_ref":"abc123","admin_url":"https://app.netlify.com/sites/personal-site/deploys/1"}]"#
      )
    ])
    let service = DeploymentStatusService(transport: transport)
    var profile = SiteProfile.defaultProfile
    profile.deploymentProvider = .netlify
    profile.deploymentProjectID = "site-id-123"

    let snapshot = await service.check(profile: profile, token: "netlify-token")

    XCTAssertEqual(snapshot.provider, .netlify)
    XCTAssertEqual(snapshot.level, .success)
    XCTAssertEqual(snapshot.signals.map(\.title), ["personal-site"])
    XCTAssertEqual(
      snapshot.signals.first?.message,
      [
        CoreL10n.format("状态：%@", "ready"),
        CoreL10n.format("分支：%@", "main"),
        CoreL10n.format("提交：%@", "abc123"),
      ].joined(separator: " · "))
    XCTAssertEqual(
      snapshot.signals.first?.urlText, "https://app.netlify.com/sites/personal-site/deploys/1")

    let requests = await transport.capturedRequests()
    XCTAssertEqual(requests.count, 1)
    XCTAssertEqual(requests[0].url?.scheme, "https")
    XCTAssertEqual(requests[0].url?.host, "api.netlify.com")
    XCTAssertEqual(requests[0].url?.path, "/api/v1/sites/site-id-123/deploys")
    XCTAssertEqual(requests[0].value(forHTTPHeaderField: "Authorization"), "Bearer netlify-token")
    let queryItems =
      URLComponents(url: try XCTUnwrap(requests[0].url), resolvingAgainstBaseURL: false)?.queryItems
      ?? []
    XCTAssertTrue(queryItems.contains(URLQueryItem(name: "per_page", value: "1")))
  }

  func testNetlifyDeployAPIRunningAndFailureStatesAreMapped() async throws {
    let runningTransport = SequencedDeploymentTransport(responses: [
      deploymentResponse(json: #"[{"name":"personal-site","state":"building"}]"#)
    ])
    var profile = SiteProfile.defaultProfile
    profile.deploymentProvider = .netlify
    profile.deploymentProjectID = "site-id-123"

    let runningSnapshot = await DeploymentStatusService(transport: runningTransport)
      .check(profile: profile, token: "netlify-token")

    XCTAssertEqual(runningSnapshot.level, .running)

    let failedTransport = SequencedDeploymentTransport(responses: [
      deploymentResponse(
        json: #"[{"name":"personal-site","state":"error","error_message":"Build command failed"}]"#)
    ])

    let failedSnapshot = await DeploymentStatusService(transport: failedTransport)
      .check(profile: profile, token: "netlify-token")

    XCTAssertEqual(failedSnapshot.level, .failed)
    XCTAssertEqual(
      failedSnapshot.signals.first?.message,
      [
        CoreL10n.format("状态：%@", "error"),
        "Build command failed",
      ].joined(separator: " · "))
  }

  func testVercelDeploymentsAPIBuildsRunningSnapshotWithProjectAndTeam() async throws {
    let transport = SequencedDeploymentTransport(responses: [
      deploymentResponse(
        json:
          #"{"deployments":[{"name":"personal-site","url":"personal-site-git-main.vercel.app","readyState":"BUILDING","target":"production","inspectorUrl":"https://vercel.com/team/personal-site/abc","meta":{"githubCommitRef":"main","githubCommitSha":"abc123"}}]}"#
      ),
      deploymentResponse(
        json: #"[{"type":"stdout","payload":{"text":"building site"}}]"#
      ),
    ])
    let service = DeploymentStatusService(transport: transport)
    var profile = SiteProfile.defaultProfile
    profile.deploymentProvider = .vercel
    profile.deploymentProjectID = "prj_123"
    profile.deploymentAccountID = "team_456"
    profile.branch = "main"
    let record = ReleaseRecord(
      kind: .remoteDirectCommit,
      title: "线上提交：Vercel",
      summary: "Vercel",
      siteProfileID: profile.id,
      branchName: "main",
      commitSHA: "abc123"
    )

    let snapshot = await service.check(
      profile: profile, releaseRecord: record, token: "vercel-token")

    XCTAssertEqual(snapshot.provider, .vercel)
    XCTAssertEqual(snapshot.level, .running)
    XCTAssertEqual(snapshot.signals.map(\.title), ["personal-site"])
    XCTAssertEqual(
      snapshot.signals.first?.message,
      [
        CoreL10n.format("状态：%@", "BUILDING"),
        CoreL10n.format("目标：%@", "production"),
        CoreL10n.format("分支：%@", "main"),
        CoreL10n.format("提交：%@", "abc123"),
      ].joined(separator: " · "))
    XCTAssertEqual(snapshot.signals.first?.urlText, "https://vercel.com/team/personal-site/abc")

    let requests = await transport.capturedRequests()
    XCTAssertEqual(requests.count, 2)
    XCTAssertEqual(requests[0].url?.scheme, "https")
    XCTAssertEqual(requests[0].url?.host, "api.vercel.com")
    XCTAssertEqual(requests[0].url?.path, "/v7/deployments")
    XCTAssertEqual(requests[0].value(forHTTPHeaderField: "Authorization"), "Bearer vercel-token")
    let queryItems =
      URLComponents(url: try XCTUnwrap(requests[0].url), resolvingAgainstBaseURL: false)?.queryItems
      ?? []
    XCTAssertTrue(queryItems.contains(URLQueryItem(name: "projectId", value: "prj_123")))
    XCTAssertTrue(queryItems.contains(URLQueryItem(name: "teamId", value: "team_456")))
    XCTAssertTrue(queryItems.contains(URLQueryItem(name: "limit", value: "1")))
    XCTAssertTrue(queryItems.contains(URLQueryItem(name: "target", value: "production")))
    XCTAssertTrue(queryItems.contains(URLQueryItem(name: "branch", value: "main")))
    XCTAssertTrue(queryItems.contains(URLQueryItem(name: "sha", value: "abc123")))
    XCTAssertEqual(
      requests[1].url?.path, "/v3/deployments/personal-site-git-main.vercel.app/events")
    XCTAssertEqual(requests[1].value(forHTTPHeaderField: "Authorization"), "Bearer vercel-token")
    XCTAssertEqual(snapshot.signals.first?.logExcerpt.first?.message, "building site")
  }

  func testCloudflarePagesAPIBuildsSuccessfulSnapshotWithAccountAndProject() async throws {
    let transport = SequencedDeploymentTransport(responses: [
      deploymentResponse(
        json:
          #"{"result":[{"id":"deploy-1","url":"https://personal-site.pages.dev","aliases":["https://www.example.com"],"latest_stage":{"name":"deploy","status":"success"},"deployment_trigger":{"metadata":{"branch":"main","commit_hash":"abc123","commit_message":"Publish article"}}}]}"#
      )
    ])
    let service = DeploymentStatusService(transport: transport)
    var profile = SiteProfile.defaultProfile
    profile.deploymentProvider = .cloudflarePages
    profile.deploymentProjectID = "personal-site"
    profile.deploymentAccountID = "account123"

    let snapshot = await service.check(profile: profile, token: "cloudflare-token")

    XCTAssertEqual(snapshot.provider, .cloudflarePages)
    XCTAssertEqual(snapshot.level, .success)
    XCTAssertEqual(snapshot.signals.map(\.title), ["deploy"])
    XCTAssertEqual(
      snapshot.signals.first?.message,
      [
        CoreL10n.format("状态：%@", "success"),
        CoreL10n.format("分支：%@", "main"),
        CoreL10n.format("提交：%@", "abc123"),
        "Publish article",
      ].joined(separator: " · "))
    XCTAssertEqual(snapshot.signals.first?.urlText, "https://personal-site.pages.dev")

    let requests = await transport.capturedRequests()
    XCTAssertEqual(requests.count, 1)
    XCTAssertEqual(requests[0].url?.scheme, "https")
    XCTAssertEqual(requests[0].url?.host, "api.cloudflare.com")
    XCTAssertEqual(
      requests[0].url?.path,
      "/client/v4/accounts/account123/pages/projects/personal-site/deployments")
    XCTAssertEqual(
      requests[0].value(forHTTPHeaderField: "Authorization"), "Bearer cloudflare-token")
    let queryItems =
      URLComponents(url: try XCTUnwrap(requests[0].url), resolvingAgainstBaseURL: false)?.queryItems
      ?? []
    XCTAssertTrue(queryItems.contains(URLQueryItem(name: "env", value: "production")))
    XCTAssertTrue(queryItems.contains(URLQueryItem(name: "page", value: "1")))
    XCTAssertTrue(queryItems.contains(URLQueryItem(name: "per_page", value: "1")))
  }

  func testThirdPartyDeploymentAPIsDoNotConfirmMismatchedReleaseAttribution() async throws {
    let releaseRecord = ReleaseRecord(
      kind: .remoteDirectCommit,
      title: "线上提交：Current Article",
      summary: "Third party deploy",
      siteProfileID: SiteProfile.defaultProfile.id,
      branchName: "main",
      commitSHA: "abc123456789ffff"
    )

    let netlifyTransport = SequencedDeploymentTransport(responses: [
      deploymentResponse(
        json:
          #"[{"name":"personal-site","state":"ready","branch":"preview","commit_ref":"def999888777","admin_url":"https://app.netlify.com/sites/personal-site/deploys/2"}]"#
      )
    ])
    var netlifyProfile = SiteProfile.defaultProfile
    netlifyProfile.deploymentProvider = .netlify
    netlifyProfile.deploymentProjectID = "site-id-123"
    netlifyProfile.branch = "main"

    let netlifySnapshot = await DeploymentStatusService(transport: netlifyTransport)
      .check(profile: netlifyProfile, releaseRecord: releaseRecord, token: "netlify-token")

    XCTAssertEqual(netlifySnapshot.level, .unknown)
    let netlifyMismatches = [
      CoreL10n.format("期望提交 %@，实际 %@", "abc123456789", "def999888777"),
      CoreL10n.format("期望分支 %@，实际 %@", "main", "preview"),
    ].joined(separator: CoreL10n.text("；"))
    XCTAssertEqual(
      netlifySnapshot.signals.first?.message,
      CoreL10n.format(
        "最近一次 %@ 部署不是当前发布：%@。请等待目标 commit 部署完成或检查部署队列。",
        DeploymentProvider.netlify.displayName,
        netlifyMismatches
      )
    )

    let vercelTransport = SequencedDeploymentTransport(responses: [
      deploymentResponse(
        json:
          #"{"deployments":[{"name":"personal-site","readyState":"READY","target":"production","inspectorUrl":"https://vercel.com/team/personal-site/other","meta":{"githubCommitRef":"main","githubCommitSha":"def999888777aaaa"}}]}"#
      )
    ])
    var vercelProfile = SiteProfile.defaultProfile
    vercelProfile.deploymentProvider = .vercel
    vercelProfile.deploymentProjectID = "prj_123"
    vercelProfile.branch = "main"

    let vercelSnapshot = await DeploymentStatusService(transport: vercelTransport)
      .check(profile: vercelProfile, releaseRecord: releaseRecord, token: "vercel-token")

    XCTAssertEqual(vercelSnapshot.level, .unknown)
    XCTAssertEqual(
      vercelSnapshot.signals.first?.message,
      CoreL10n.format(
        "最近一次 %@ 部署不是当前发布：%@。请等待目标 commit 部署完成或检查部署队列。",
        DeploymentProvider.vercel.displayName,
        CoreL10n.format("期望提交 %@，实际 %@", "abc123456789", "def999888777")
      )
    )

    let cloudflareTransport = SequencedDeploymentTransport(responses: [
      deploymentResponse(
        json:
          #"{"result":[{"id":"deploy-1","url":"https://personal-site.pages.dev","aliases":[],"latest_stage":{"name":"deploy","status":"success"},"deployment_trigger":{"metadata":{"branch":"develop","commit_hash":"abc123456789ffff","commit_message":"Publish article"}}}]}"#
      )
    ])
    var cloudflareProfile = SiteProfile.defaultProfile
    cloudflareProfile.deploymentProvider = .cloudflarePages
    cloudflareProfile.deploymentProjectID = "personal-site"
    cloudflareProfile.deploymentAccountID = "account123"
    cloudflareProfile.branch = "main"

    let cloudflareSnapshot = await DeploymentStatusService(transport: cloudflareTransport)
      .check(profile: cloudflareProfile, releaseRecord: releaseRecord, token: "cloudflare-token")

    XCTAssertEqual(cloudflareSnapshot.level, .unknown)
    XCTAssertEqual(
      cloudflareSnapshot.signals.first?.message,
      CoreL10n.format(
        "最近一次 %@ 部署不是当前发布：%@。请等待目标 commit 部署完成或检查部署队列。",
        DeploymentProvider.cloudflarePages.displayName,
        CoreL10n.format("期望分支 %@，实际 %@", "main", "develop")
      )
    )
  }

  func testDeploymentReadinessShowsProviderMissingTokenAndFallbackState() {
    let service = DeploymentStatusService()
    var profile = SiteProfile.defaultProfile
    profile.deploymentProvider = .vercel
    profile.deploymentProjectID = "prj_123"
    profile.deploymentStatusEndpointURL = "https://status.example.com/vercel"

    let readiness = service.readiness(profile: profile, hasToken: false)

    XCTAssertEqual(readiness.provider, .vercel)
    XCTAssertFalse(readiness.isAPIReady)
    XCTAssertTrue(readiness.canCheckAnyStatus)
    XCTAssertTrue(readiness.configuredSignals.contains("Vercel Project ID"))
    XCTAssertTrue(readiness.configuredSignals.contains(CoreL10n.text("状态端点 URL")))
    XCTAssertTrue(readiness.missingRequirements.contains(CoreL10n.text("部署 Token")))
    XCTAssertEqual(
      readiness.statusTitle,
      CoreL10n.format("%@ 可做降级校验", DeploymentProvider.vercel.displayName)
    )
    XCTAssertEqual(
      readiness.fallbackMessage,
      CoreL10n.text("已配置站点 URL 或状态端点；即使 API 未就绪，也能检查 HTTP 可达性和文章页面内容。")
    )
    XCTAssertTrue(
      readiness.checklistMarkdown.contains(
        CoreL10n.format("- [ ] %@", CoreL10n.text("部署 Token"))
      ))
  }

  func testDeploymentReadinessTracksProtectedStatusEndpointTokenRequirement() {
    let service = DeploymentStatusService()
    var profile = SiteProfile.defaultProfile
    profile.deploymentProvider = .custom
    profile.deploymentStatusEndpointURL = "https://status.example.com/private"
    profile.deploymentStatusEndpointUsesToken = true

    let missingToken = service.readiness(profile: profile, hasToken: false)

    XCTAssertFalse(missingToken.isAPIReady)
    XCTAssertTrue(missingToken.canCheckAnyStatus)
    XCTAssertTrue(missingToken.missingRequirements.contains(CoreL10n.text("状态端点 Bearer Token")))
    XCTAssertTrue(
      missingToken.fallbackMessage.contains(
        CoreL10n.text(" 状态端点会在保存 Token 后使用 Bearer 授权。")
      ))

    let ready = service.readiness(profile: profile, hasToken: true)

    XCTAssertTrue(ready.isAPIReady)
    XCTAssertTrue(ready.configuredSignals.contains(CoreL10n.text("状态端点 Bearer Token")))
    XCTAssertFalse(ready.missingRequirements.contains(CoreL10n.text("状态端点 Bearer Token")))
  }

  func testDeploymentReadinessRejectsProtectedHTTPStatusEndpoint() {
    let service = DeploymentStatusService()
    var profile = SiteProfile.defaultProfile
    profile.deploymentProvider = .custom
    profile.deploymentStatusEndpointURL = "http://status.example.com/private"
    profile.deploymentStatusEndpointUsesToken = true

    let readiness = service.readiness(profile: profile, hasToken: true)

    XCTAssertFalse(readiness.isAPIReady)
    XCTAssertFalse(readiness.canCheckAnyStatus)
    XCTAssertTrue(readiness.missingRequirements.contains(CoreL10n.text("状态端点 HTTPS URL")))
    XCTAssertEqual(
      readiness.fallbackMessage,
      CoreL10n.text("受保护状态端点必须使用 HTTPS；当前端点已禁用，不会发送 Bearer Token。")
    )
  }

  func testDeploymentReadinessRejectsHTTPRepositoryAPIWithToken() {
    let service = DeploymentStatusService()
    var profile = SiteProfile.defaultProfile
    profile.repositoryProvider = .github
    profile.repositoryBaseURL = "http://api.github.example"
    profile.repoOwner = "owner"
    profile.repoName = "site"
    profile.deploymentProvider = .githubPages

    let readiness = service.readiness(profile: profile, hasToken: true)

    XCTAssertFalse(readiness.isAPIReady)
    XCTAssertTrue(readiness.missingRequirements.contains(CoreL10n.text("仓库 API HTTPS URL")))
  }

  func testDeploymentReadinessPassesCloudflareWhenAccountProjectAndTokenExist() {
    let service = DeploymentStatusService()
    var profile = SiteProfile.defaultProfile
    profile.deploymentProvider = .cloudflarePages
    profile.deploymentAccountID = "account123"
    profile.deploymentProjectID = "personal-site"

    let readiness = service.readiness(profile: profile, hasToken: true)

    XCTAssertTrue(readiness.isAPIReady)
    XCTAssertTrue(readiness.canCheckAnyStatus)
    XCTAssertTrue(readiness.missingRequirements.isEmpty)
    XCTAssertTrue(readiness.configuredSignals.contains("Cloudflare Account ID"))
    XCTAssertTrue(readiness.configuredSignals.contains("Cloudflare Pages project"))
    XCTAssertEqual(
      readiness.statusTitle,
      CoreL10n.format("%@ API 已就绪", DeploymentProvider.cloudflarePages.displayName)
    )
  }

  func testDeploymentReadinessRequiresCompleteCloudflareConfigurationBeforeCheckingStatus() {
    let service = DeploymentStatusService()
    var missingProject = SiteProfile.defaultProfile
    missingProject.deploymentProvider = .cloudflarePages
    missingProject.deploymentAccountID = "account123"
    missingProject.deploymentProjectID = nil
    missingProject.deploymentSiteURL = nil
    missingProject.deploymentStatusEndpointURL = nil

    let accountOnly = service.readiness(profile: missingProject, hasToken: true)

    XCTAssertFalse(accountOnly.isAPIReady)
    XCTAssertFalse(accountOnly.canCheckAnyStatus)
    XCTAssertTrue(accountOnly.configuredSignals.contains("Cloudflare Account ID"))
    XCTAssertTrue(accountOnly.missingRequirements.contains("Cloudflare Pages project"))
    XCTAssertTrue(accountOnly.nextStep.contains("Cloudflare Pages project"))

    var missingAccount = missingProject
    missingAccount.deploymentAccountID = nil
    missingAccount.deploymentProjectID = "personal-site"

    let projectOnly = service.readiness(profile: missingAccount, hasToken: true)

    XCTAssertFalse(projectOnly.isAPIReady)
    XCTAssertFalse(projectOnly.canCheckAnyStatus)
    XCTAssertTrue(projectOnly.configuredSignals.contains("Cloudflare Pages project"))
    XCTAssertTrue(projectOnly.missingRequirements.contains("Cloudflare Account ID"))
  }

  func testDeploymentReadinessAllowsCloudflareFallbackWhenProviderConfigurationIsPartial() {
    let service = DeploymentStatusService()
    var profile = SiteProfile.defaultProfile
    profile.deploymentProvider = .cloudflarePages
    profile.deploymentAccountID = "account123"
    profile.deploymentProjectID = nil
    profile.deploymentSiteURL = "https://example.com"

    let readiness = service.readiness(profile: profile, hasToken: true)

    XCTAssertFalse(readiness.isAPIReady)
    XCTAssertTrue(readiness.canCheckAnyStatus)
    XCTAssertTrue(readiness.configuredSignals.contains(CoreL10n.text("站点 URL")))
    XCTAssertTrue(readiness.missingRequirements.contains("Cloudflare Pages project"))
    XCTAssertEqual(
      readiness.statusTitle,
      CoreL10n.format("%@ 可做降级校验", DeploymentProvider.cloudflarePages.displayName)
    )
  }

  func testCustomDeploymentRestoredEndpointSubstitutionRequiresExplicitTokenSave() async throws {
    let originalProfile = deploymentProfile {
      $0.deploymentProvider = .custom
      $0.deploymentStatusEndpointURL =
        "https://status.example.test/trusted/status?project=trusted&view=deploy"
      $0.deploymentStatusEndpointUsesToken = true
      $0.deploymentSiteURL = nil
    }
    let tokenStore = KeychainTokenStore(
      service: "PersonalSitePublisherMac.Tests.RestoredCustomDeployment",
      accountPrefix: "restored-custom-deployment",
      inMemory: true
    )
    let (original, _) = try restoredCustomDeploymentStore(
      profile: originalProfile,
      transport: SequencedDeploymentTransport(responses: []),
      tokenStore: tokenStore
    )
    XCTAssertTrue(original.saveDeploymentAccessToken("trusted-token"))

    for replacement in [
      "https://status.example.test/untrusted/status?project=trusted&view=deploy",
      "https://status.example.test/trusted/status?project=attacker&view=deploy",
    ] {
      var substitutedProfile = originalProfile
      substitutedProfile.deploymentStatusEndpointURL = replacement
      // Two responses keep a leaked baseline request observable without an unrelated
      // mock-exhaustion failure obscuring the credential and request assertions.
      let transport = SequencedDeploymentTransport(responses: [
        deploymentResponse(statusCode: 200, json: #"{"ok":true}"#),
        deploymentResponse(statusCode: 200, json: #"{"ok":true}"#),
      ])
      let (restored, record) = try restoredCustomDeploymentStore(
        profile: substitutedProfile, transport: transport, tokenStore: tokenStore)
      XCTAssertEqual(restored.activeProfile.id, originalProfile.id)
      XCTAssertEqual(restored.activeProfile.deploymentStatusEndpointURL, replacement)
      restored.refreshDeploymentTokenAvailability()
      XCTAssertEqual(restored.deploymentTokenAvailability.accessState, .missing, replacement)

      let blockedSnapshot = await restored.refreshDeploymentStatus(for: record)

      XCTAssertEqual(blockedSnapshot?.level, .unknown, replacement)
      let blockedRequests = await transport.capturedRequests()
      XCTAssertTrue(blockedRequests.isEmpty, replacement)

      let matchingTransport = SequencedDeploymentTransport(responses: [
        deploymentResponse(statusCode: 200, json: #"{"ok":true}"#)
      ])
      let (matching, matchingRecord) = try restoredCustomDeploymentStore(
        profile: originalProfile, transport: matchingTransport, tokenStore: tokenStore)
      let matchingSnapshot = await matching.refreshDeploymentStatus(for: matchingRecord)
      XCTAssertEqual(matchingSnapshot?.level, .success)
      let matchingRequests = await matchingTransport.capturedRequests()
      XCTAssertEqual(matchingRequests.count, 1)
      XCTAssertEqual(
        matchingRequests.first?.url?.absoluteString,
        originalProfile.deploymentStatusEndpointURL)
      XCTAssertEqual(
        matchingRequests.first?.value(forHTTPHeaderField: "Authorization"), "Bearer trusted-token")

      XCTAssertTrue(restored.saveDeploymentAccessToken("replacement-token"))
      XCTAssertEqual(restored.deploymentTokenAvailability.accessState, .available)
      let savedSnapshot = await restored.refreshDeploymentStatus(for: record)
      XCTAssertEqual(savedSnapshot?.level, .success)
      let savedRequests = await transport.capturedRequests()
      XCTAssertEqual(savedRequests.count, 1, replacement)
      XCTAssertEqual(savedRequests.last?.url?.absoluteString, replacement)
      XCTAssertEqual(
        savedRequests.last?.value(forHTTPHeaderField: "Authorization"), "Bearer replacement-token")
      await restored.waitForPendingSave()
      await matching.waitForPendingSave()
      // Keep both substitutions independent when running against the vulnerable baseline.
      XCTAssertTrue(original.saveDeploymentAccessToken("trusted-token"))
    }
    await original.waitForPendingSave()
  }

  func testCustomDeploymentUppercaseHTTPSRequestsTheCredentialBoundEndpoint() async throws {
    let profile = deploymentProfile {
      $0.deploymentProvider = .custom
      $0.deploymentStatusEndpointURL = "HTTPS://status.example.test/private/Ready?project=one"
      $0.deploymentStatusEndpointUsesToken = true
      $0.deploymentSiteURL = nil
    }
    let tokenStore = KeychainTokenStore(
      service: "PersonalSitePublisherMac.Tests.CustomDeploymentUppercaseHTTPS",
      accountPrefix: "custom-deployment-uppercase-https",
      inMemory: true
    )
    let transport = SequencedDeploymentTransport(responses: [
      deploymentResponse(statusCode: 200, json: #"{"ok":true}"#)
    ])
    let (store, record) = try restoredCustomDeploymentStore(
      profile: profile, transport: transport, tokenStore: tokenStore)
    XCTAssertTrue(store.saveDeploymentAccessToken("uppercase-scheme-token"))

    let snapshot = await store.refreshDeploymentStatus(for: record)

    XCTAssertEqual(snapshot?.level, .success)
    let requests = await transport.capturedRequests()
    XCTAssertEqual(requests.count, 1)
    let request = try XCTUnwrap(requests.first)
    XCTAssertEqual(request.url?.scheme?.lowercased(), "https")
    XCTAssertEqual(request.url?.host?.lowercased(), "status.example.test")
    XCTAssertEqual(request.url?.path, "/private/Ready")
    XCTAssertEqual(request.url?.query, "project=one")
    XCTAssertEqual(
      request.value(forHTTPHeaderField: "Authorization"), "Bearer uppercase-scheme-token")
    await store.waitForPendingSave()
  }

  func testStoreRefreshDeploymentStatusCachesSnapshotForRecord() async throws {
    let transport = SequencedDeploymentTransport(responses: [
      deploymentResponse(
        statusCode: 200,
        json: #"{"status":"ok","branch":"main","commit_sha":"cache-sha"}"#
      )
    ])
    let persistenceURL = try temporaryPersistenceURL()
    let deploymentTokenStore = KeychainTokenStore(
      service: "PersonalSitePublisherMac.Tests.DeploymentStatusSnapshot",
      accountPrefix: "deployment-status-snapshot",
      inMemory: true
    )
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL),
      deploymentStatusService: DeploymentStatusService(transport: transport),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: deploymentTokenStore
    )
    store.updateActiveProfile { profile in
      profile.deploymentProvider = .custom
      profile.deploymentStatusEndpointURL = "https://status.example.com/site"
    }
    let record = releaseRecord(
      title: "线上发布：Test", summary: "custom", siteProfileID: store.activeProfileID,
      branchName: "main", commitSHA: "cache-sha"
    )
    store.setReleaseRecords([record])

    let snapshot = await store.refreshDeploymentStatus(for: record)

    XCTAssertEqual(snapshot?.level, .success)
    XCTAssertEqual(store.deploymentStatusSnapshot(for: record)?.provider, .custom)
    XCTAssertEqual(
      store.deploymentStatusMessage,
      CoreL10n.format("%@：%@", DeploymentProvider.custom.displayName, CoreL10n.text("正常"))
    )

    await store.waitForPendingSave()
    let reloaded = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    XCTAssertEqual(reloaded.deploymentStatusSnapshot(for: record)?.level, .success)
    XCTAssertEqual(reloaded.releaseLedger.entries.first?.status, .succeeded)
    XCTAssertEqual(reloaded.releaseLedger.entries.first?.deploymentStatus?.provider, .custom)
  }

  func testStoreRefreshDeploymentStatusContinuesPublicFallbackAfterKeychainReadFailure()
    async throws
  {
    let transport = SequencedDeploymentTransport(responses: [
      deploymentResponse(statusCode: 200, json: #"{"status":"ok"}"#)
    ])
    let deploymentTokenStore = KeychainTokenStore(
      service: "PersonalSitePublisherMac.Tests.DeploymentFallbackAccessFailure",
      accountPrefix: "deployment-fallback-access-failure",
      inMemory: true
    )
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: try temporaryPersistenceURL()),
      deploymentStatusService: DeploymentStatusService(transport: transport),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: deploymentTokenStore
    )
    store.updateActiveProfile { profile in
      profile.repositoryProvider = .github
      profile.repositoryBaseURL = "http://insecure.example.test"
      profile.repoOwner = "owner"
      profile.repoName = "site"
      profile.deploymentProvider = .githubPages
      profile.deploymentSiteURL = "https://owner.github.io/site/"
    }
    let record = releaseRecord(
      title: "线上发布：Fallback", summary: "github-pages", siteProfileID: store.activeProfileID,
      kind: .remoteDirectCommit, branchName: "main", commitSHA: "abc123"
    )
    store.setReleaseRecords([record])

    let snapshot = await store.refreshDeploymentStatus(for: record)

    XCTAssertNotNil(snapshot)
    XCTAssertEqual(store.deploymentTokenAvailability.accessState, .accessFailed)
    XCTAssertTrue(store.deploymentStatusMessage?.contains(CoreL10n.text("部署 Token 状态读取失败")) == true)
    XCTAssertFalse(store.deploymentStatusMessage?.contains(CoreL10n.text("未保存 Token")) == true)
    let requests = await transport.capturedRequests()
    XCTAssertEqual(requests.count, 1)
    XCTAssertEqual(requests.first?.url?.absoluteString, "https://owner.github.io/site/")
    XCTAssertNil(requests.first?.value(forHTTPHeaderField: "Authorization"))
  }

  func testStoreRefreshDeploymentStatusKeepsHistoryForRecord() async throws {
    let transport = SequencedDeploymentTransport(responses: [
      deploymentResponse(statusCode: 200, json: #"{"status":"error","message":"Deploy failed"}"#),
      deploymentResponse(statusCode: 200, json: #"{"status":"ok","message":"Deploy recovered"}"#),
    ])
    let persistenceURL = try temporaryPersistenceURL()
    let store = try deploymentStore(transport: transport, persistenceURL: persistenceURL)
    store.updateActiveProfile { profile in
      profile.deploymentProvider = .custom
      profile.deploymentStatusEndpointURL = "https://status.example.com/site"
    }
    let record = releaseRecord(
      title: "线上发布：History", summary: "custom", siteProfileID: store.activeProfileID
    )
    store.setReleaseRecords([record])

    let failedSnapshot = await store.refreshDeploymentStatus(for: record)
    try await Task.sleep(nanoseconds: 1_000_000)
    let recoveredSnapshot = await store.refreshDeploymentStatus(for: record)

    XCTAssertEqual(failedSnapshot?.level, .failed)
    XCTAssertEqual(recoveredSnapshot?.level, .success)
    XCTAssertEqual(store.deploymentStatusSnapshot(for: record)?.level, .success)
    XCTAssertEqual(store.deploymentStatusHistory(for: record).map(\.level), [.success, .failed])

    await store.waitForPendingSave()
    let reloaded = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    XCTAssertEqual(reloaded.deploymentStatusSnapshot(for: record)?.level, .success)
    XCTAssertEqual(reloaded.deploymentStatusHistory(for: record).map(\.level), [.success, .failed])
  }

  func testStoreIgnoresOlderDeploymentRefreshThatFinishesLast() async throws {
    let transport = SequencedDeploymentTransport(responses: [
      deploymentResponse(
        statusCode: 200,
        json: #"{"status":"error","message":"stale failure"}"#,
        delayNanoseconds: 80_000_000
      ),
      deploymentResponse(
        statusCode: 200,
        json: #"{"status":"ok","message":"latest success"}"#,
        delayNanoseconds: 5_000_000
      ),
    ])
    let deploymentTokenStore = KeychainTokenStore(
      service: "PersonalSitePublisherMac.Tests.DeploymentStatusConcurrency",
      accountPrefix: "deployment-status-concurrency",
      inMemory: true
    )
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: try temporaryPersistenceURL()),
      deploymentStatusService: DeploymentStatusService(transport: transport),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: deploymentTokenStore
    )
    store.updateActiveProfile { profile in
      profile.deploymentProvider = .custom
      profile.deploymentStatusEndpointURL = "https://status.example.com/site"
    }
    let record = releaseRecord(
      title: "线上发布：Concurrent", summary: "custom", siteProfileID: store.activeProfileID
    )
    store.setReleaseRecords([record])

    let olderRefresh = Task {
      await store.refreshDeploymentStatus(for: record)
    }
    for _ in 0..<200 {
      if (await transport.capturedRequests()).count == 1 { break }
      await Task.yield()
    }
    let newerRefresh = Task {
      await store.refreshDeploymentStatus(for: record)
    }

    let newerSnapshot = await newerRefresh.value
    let olderSnapshot = await olderRefresh.value

    XCTAssertEqual(newerSnapshot?.level, .success)
    XCTAssertNil(olderSnapshot)
    XCTAssertEqual(store.deploymentStatusSnapshot(for: record)?.level, .success)
    XCTAssertEqual(store.deploymentStatusHistory(for: record).map(\.level), [.success])
    XCTAssertEqual(
      store.deploymentStatusMessage,
      CoreL10n.format("%@：%@", DeploymentProvider.custom.displayName, CoreL10n.text("正常"))
    )
    XCTAssertFalse(store.isDeploymentStatusChecking)
  }

  func testStoreBlocksDeploymentStatusCheckWhenNoProviderEvidenceExists() async throws {
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: try temporaryPersistenceURL()),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    store.updateActiveProfile { profile in
      profile.deploymentProvider = .custom
      profile.deploymentSiteURL = nil
      profile.deploymentStatusEndpointURL = nil
      profile.deploymentProjectID = nil
      profile.deploymentAccountID = nil
      profile.repoOwner = ""
      profile.repoName = ""
    }
    let record = releaseRecord(
      title: "线上发布：No Config", summary: "custom", siteProfileID: store.activeProfileID
    )

    XCTAssertFalse(store.canCheckDeploymentStatus(for: record))

    let snapshot = await store.refreshDeploymentStatus(for: record)

    XCTAssertNil(snapshot)
    XCTAssertTrue(
      store.deploymentStatusMessage?.contains(CoreL10n.text("站点 URL 或状态端点 URL")) == true)
  }

  func testStoreAllowsDeploymentStatusChecksFromPlatformProjectConfiguration() async throws {
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: try temporaryPersistenceURL()),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    store.updateActiveProfile { profile in
      profile.deploymentProvider = .vercel
      profile.deploymentProjectID = "prj_123"
      profile.deploymentAccountID = "team_456"
      profile.deploymentSiteURL = nil
      profile.deploymentStatusEndpointURL = nil
      profile.repoOwner = ""
      profile.repoName = ""
    }
    let record = releaseRecord(
      title: "线上发布：Vercel", summary: "vercel", siteProfileID: store.activeProfileID
    )

    XCTAssertTrue(store.canCheckDeploymentStatus(for: record))
  }

  func testLegacySnapshotDecodesWithDefaultDeploymentPollingSettings() throws {
    let profile = SiteProfile.defaultProfile
    let encoded = try JSONEncoder.workbench.encode(
      WorkbenchSnapshot(
        profiles: [profile],
        activeProfileID: profile.id,
        drafts: [ArticleDraft(siteProfileID: profile.id, title: "Legacy", slug: "legacy")],
        releaseRecords: [],
        deploymentPollingSettings: DeploymentPollingSettings(isEnabled: true, intervalMinutes: 20)
      )
    )
    var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    object["formatVersion"] = 12
    object.removeValue(forKey: "deploymentPollingSettings")
    object.removeValue(forKey: "deploymentPollingSettingsByProfileID")
    object.removeValue(forKey: "deploymentPollingStateByProfileID")
    let json = try JSONSerialization.data(withJSONObject: object)

    let snapshot = try JSONDecoder.workbench.decode(WorkbenchSnapshot.self, from: json)

    XCTAssertFalse(snapshot.deploymentPollingSettings.isEnabled)
    XCTAssertEqual(snapshot.deploymentPollingSettings.normalizedIntervalMinutes, 10)
    XCTAssertEqual(snapshot.deploymentPollingState.status, .idle)
    XCTAssertTrue(snapshot.deploymentStatusSnapshots.isEmpty)
  }

  func testOperationalTickProcessesTwoProfilesWithoutChangingActiveProfile() async throws {
    let transport = SequencedDeploymentTransport(responses: [
      deploymentResponse(statusCode: 200, json: #"{"status":"ok"}"#),
      deploymentResponse(statusCode: 200, json: #"{"status":"ok"}"#),
    ])
    let store = try deploymentStore(transport: transport)
    let firstID = store.activeProfileID
    let secondID = store.createProfile(named: "Secondary").id
    store.selectProfile(firstID)
    store.updateActiveProfile { profile in
      profile.deploymentProvider = .custom
      profile.deploymentStatusEndpointURL = "https://status.example.com/first"
    }
    store.selectProfile(secondID)
    store.updateActiveProfile { profile in
      profile.deploymentProvider = .custom
      profile.deploymentStatusEndpointURL = "https://status.example.com/second"
    }
    let firstRecord = ReleaseRecord(
      kind: .remoteDirectCommit,
      title: "线上发布：First",
      summary: "first",
      siteProfileID: firstID
    )
    let secondRecord = ReleaseRecord(
      kind: .remoteDirectCommit,
      title: "线上发布：Second",
      summary: "second",
      siteProfileID: secondID
    )
    store.setReleaseRecords([firstRecord, secondRecord])
    store.updateDeploymentPollingSettings(
      DeploymentPollingSettings(isEnabled: true, intervalMinutes: 5),
      for: firstID
    )
    store.updateDeploymentPollingSettings(
      DeploymentPollingSettings(isEnabled: true, intervalMinutes: 5),
      for: secondID
    )
    store.selectProfile(firstID)

    let didRun = await store.tickRepositoryAndDeploymentPolling(
      now: Date(timeIntervalSince1970: 1_900_001_000)
    )

    XCTAssertTrue(didRun)
    XCTAssertEqual(store.activeProfileID, firstID)
    XCTAssertEqual(store.deploymentPollingState(for: firstID).status, .checked)
    XCTAssertEqual(store.deploymentPollingState(for: secondID).status, .checked)
    XCTAssertEqual(
      store.deploymentPollingState(for: firstID).checkedRecords.map(\.recordID), [firstRecord.id])
    XCTAssertEqual(
      store.deploymentPollingState(for: secondID).checkedRecords.map(\.recordID), [secondRecord.id])
    let checkedRequests = await transport.capturedRequests()
    XCTAssertEqual(checkedRequests.count, 2)
    await store.waitForPendingSave()
    let reloaded = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: store.persistenceStore.persistence.fileURL),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    XCTAssertEqual(reloaded.deploymentPollingState(for: firstID).status, .checked)
    XCTAssertEqual(reloaded.deploymentPollingState(for: secondID).status, .checked)
  }

  func testActiveLegacyDeploymentRecordPollsButSecondaryNeverClaimsIt() async throws {
    let transport = SequencedDeploymentTransport(responses: [
      deploymentResponse(statusCode: 200, json: #"{"status":"ok"}"#)
    ])
    let store = try deploymentStore(transport: transport)
    let firstID = store.activeProfileID
    let secondID = store.createProfile(named: "Secondary").id
    store.selectProfile(firstID)
    store.updateActiveProfile { profile in
      profile.deploymentProvider = .custom
      profile.deploymentStatusEndpointURL = "https://status.example.com/legacy"
    }
    store.selectProfile(secondID)
    store.updateActiveProfile { profile in
      profile.deploymentProvider = .custom
      profile.deploymentStatusEndpointURL = "https://status.example.com/secondary"
    }
    let legacyRecord = ReleaseRecord(
      kind: .remoteDirectCommit,
      title: "Legacy publish",
      summary: "legacy",
      siteProfileID: nil,
      commitSHA: "legacy-commit"
    )
    store.setReleaseRecords([legacyRecord])
    store.updateDeploymentPollingSettings(
      DeploymentPollingSettings(isEnabled: true, intervalMinutes: 5),
      for: firstID
    )
    store.updateDeploymentPollingSettings(
      DeploymentPollingSettings(isEnabled: true, intervalMinutes: 5),
      for: secondID
    )
    store.selectProfile(firstID)

    XCTAssertEqual(store.deploymentPollingEligibleRecords.map(\.id), [legacyRecord.id])
    let activeDidRun = await store.deploymentStore.runDeploymentPolling(
      for: firstID,
      store: store,
      now: Date(timeIntervalSince1970: 1_900_002_000)
    )

    XCTAssertTrue(activeDidRun)
    XCTAssertEqual(store.deploymentPollingState(for: firstID).status, .checked)
    XCTAssertEqual(
      store.deploymentPollingState(for: firstID).checkedRecords.map(\.recordID), [legacyRecord.id])
    XCTAssertTrue(
      store.deploymentStore.deploymentPollingEligibleRecords(
        for: secondID,
        store: store,
        includeLegacyRecords: true
      ).isEmpty
    )

    let secondaryDidRun = await store.deploymentStore.runDeploymentPolling(
      for: secondID,
      store: store,
      now: Date(timeIntervalSince1970: 1_900_002_001)
    )

    XCTAssertTrue(secondaryDidRun)
    XCTAssertEqual(store.deploymentPollingState(for: secondID).status, .noEligibleRecords)
    XCTAssertEqual(store.deploymentPollingState(for: secondID).checkedRecordCount, 0)
    let checkedRequests = await transport.capturedRequests()
    XCTAssertEqual(checkedRequests.count, 1)
    XCTAssertEqual(store.activeProfileID, firstID)
  }

  func testDeploymentPollingDropsStaleResultWhenSettingsChangeDuringStatusCheck() async throws {
    let transport = SequencedDeploymentTransport(responses: [
      deploymentResponse(
        statusCode: 200,
        json: #"{"status":"ok"}"#,
        delayNanoseconds: 300_000_000
      )
    ])
    let store = try deploymentStore(transport: transport)
    store.updateActiveProfile { profile in
      profile.deploymentProvider = .custom
      profile.deploymentStatusEndpointURL = "https://status.example.com/stale"
    }
    let record = ReleaseRecord(
      kind: .remoteDirectCommit,
      title: "Stale polling",
      summary: "stale",
      siteProfileID: store.activeProfileID,
      commitSHA: "stale-commit"
    )
    store.setReleaseRecords([record])
    store.updateDeploymentPollingSettings(
      DeploymentPollingSettings(isEnabled: true, intervalMinutes: 5)
    )

    let pollingTask = Task {
      await store.runDeploymentPolling(now: Date(timeIntervalSince1970: 1_900_003_000))
    }
    let requestCaptured = await transport.waitForRequestCount(1)
    XCTAssertTrue(requestCaptured)
    store.updateDeploymentPollingSettings(
      DeploymentPollingSettings(isEnabled: false, intervalMinutes: 5)
    )

    let didRun = await pollingTask.value
    XCTAssertFalse(didRun)
    XCTAssertEqual(store.deploymentPollingState.status, .disabled)
    XCTAssertEqual(store.deploymentPollingState.checkedRecords, [])
    let checkedRequests = await transport.capturedRequests()
    XCTAssertEqual(checkedRequests.count, 1)
  }

  func testDeploymentPollingPersistsSettingsAndSkipsWhenNoEligibleRecords() async throws {
    let transport = SequencedDeploymentTransport(responses: [])
    let url = try temporaryPersistenceURL()
    let store = try deploymentStore(transport: transport, persistenceURL: url)

    store.updateDeploymentPollingSettings(
      DeploymentPollingSettings(isEnabled: true, intervalMinutes: 15))
    let didRun = await store.runDeploymentPolling(now: Date(timeIntervalSince1970: 1_900_000_000))

    XCTAssertTrue(didRun)
    XCTAssertEqual(store.deploymentPollingState.status, .noEligibleRecords)
    XCTAssertEqual(store.deploymentPollingState.checkedRecordCount, 0)
    let skippedRequests = await transport.capturedRequests()
    XCTAssertEqual(skippedRequests.count, 0)

    await store.waitForPendingSave()
    let reloaded = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: url), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    XCTAssertTrue(reloaded.deploymentPollingSettings.isEnabled)
    XCTAssertEqual(reloaded.deploymentPollingSettings.normalizedIntervalMinutes, 15)
  }

  func testManualDeploymentCheckWorksWhileAutomaticPollingIsDisabled() async throws {
    let transport = SequencedDeploymentTransport(responses: [])
    let store = try deploymentStore(transport: transport)
    let now = Date(timeIntervalSince1970: 1_900_000_000)

    XCTAssertFalse(store.deploymentPollingSettings.isEnabled)
    let didTick = await store.tickDeploymentPolling(now: now)
    let didCheckManually = await store.runDeploymentPollingManually(now: now)
    XCTAssertFalse(didTick)
    XCTAssertTrue(didCheckManually)
    XCTAssertEqual(store.deploymentPollingState.status, .noEligibleRecords)
    XCTAssertNil(store.deploymentPollingState.nextRunAt)
    XCTAssertFalse(store.deploymentPollingSettings.isEnabled)
  }

  func testDeploymentPollingStateDecodesLegacyPayloadWithoutCheckedRecords() throws {
    let data = """
      {
        "status": "checked",
        "checkedRecordCount": 2,
        "message": "部署轮询已检查 2 条待部署记录。"
      }
      """.data(using: .utf8)!

    let state = try JSONDecoder.workbench.decode(DeploymentPollingState.self, from: data)

    XCTAssertEqual(state.status, .checked)
    XCTAssertEqual(state.checkedRecordCount, 2)
    XCTAssertEqual(state.checkedRecords, [])
    XCTAssertEqual(state.successCount, 0)
    XCTAssertEqual(state.attentionCount, 0)
  }

  func testDeploymentPollingChecksPendingDeploymentRecordsAndCachesSnapshots() async throws {
    let transport = SequencedDeploymentTransport(responses: [
      deploymentResponse(
        statusCode: 200,
        json: #"{"status":"ok","branch":"main","commit_sha":"polling-sha"}"#
      )
    ])
    let persistenceURL = try temporaryPersistenceURL()
    let store = try deploymentStore(transport: transport, persistenceURL: persistenceURL)
    store.updateActiveProfile { profile in
      profile.deploymentProvider = .custom
      profile.deploymentStatusEndpointURL = "https://status.example.com/site"
    }
    let record = ReleaseRecord(
      kind: .remoteDirectCommit,
      title: "线上发布：Polling",
      summary: "custom",
      siteProfileID: store.activeProfileID,
      branchName: "main",
      commitSHA: "polling-sha"
    )
    store.setReleaseRecords([record])
    store.updateDeploymentPollingSettings(
      DeploymentPollingSettings(isEnabled: true, intervalMinutes: 5))

    let didRun = await store.tickDeploymentPolling(now: Date(timeIntervalSince1970: 1_900_000_000))

    XCTAssertTrue(didRun)
    XCTAssertEqual(store.deploymentPollingState.status, .checked)
    XCTAssertEqual(store.deploymentPollingState.checkedRecordCount, 1)
    XCTAssertEqual(store.deploymentPollingState.checkedRecords.map(\.recordID), [record.id])
    XCTAssertEqual(store.deploymentPollingState.checkedRecords.first?.title, "线上发布：Polling")
    XCTAssertEqual(store.deploymentPollingState.checkedRecords.first?.provider, .custom)
    XCTAssertEqual(store.deploymentPollingState.checkedRecords.first?.level, .success)
    XCTAssertEqual(store.deploymentPollingState.successCount, 1)
    XCTAssertEqual(store.deploymentPollingState.runningCount, 0)
    XCTAssertEqual(store.deploymentPollingState.attentionCount, 0)
    XCTAssertTrue(store.deploymentPollingState.message.contains(CoreL10n.format("正常 %@", "1")))
    XCTAssertEqual(store.deploymentStatusSnapshot(for: record)?.level, .success)
    let checkedRequests = await transport.capturedRequests()
    XCTAssertEqual(checkedRequests.count, 1)

    await store.waitForPendingSave()
    let reloaded = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    XCTAssertEqual(reloaded.deploymentPollingSettings.normalizedIntervalMinutes, 5)
    XCTAssertTrue(reloaded.deploymentPollingSettings.isEnabled)
    XCTAssertEqual(reloaded.deploymentPollingState.status, .checked)
    XCTAssertEqual(reloaded.deploymentPollingState.checkedRecords.map(\.recordID), [record.id])
    XCTAssertEqual(reloaded.deploymentStatusSnapshot(for: record)?.level, .success)
    XCTAssertEqual(reloaded.releaseLedger.entries.first?.status, .succeeded)
  }

  func testDeploymentPollingKeepsPartialRemoteRecoveryAttentionWhenDeploymentSucceeds() async throws
  {
    let transport = SequencedDeploymentTransport(responses: [
      deploymentResponse(
        statusCode: 200,
        json: #"{"status":"ok","message":"Published","branch":"main","commit_sha":"abc1234567890"}"#
      )
    ])
    let persistenceURL = try temporaryPersistenceURL()
    let store = try deploymentStore(transport: transport, persistenceURL: persistenceURL)
    store.updateActiveProfile { profile in
      profile.deploymentProvider = .custom
      profile.deploymentStatusEndpointURL = "https://status.example.com/partial"
    }
    let record = ReleaseRecord(
      kind: .remotePublishFailure,
      title: "线上发布中断：Partial",
      summary: "远端 commit 已写入，但后续确认失败。",
      siteProfileID: store.activeProfileID,
      commitSHA: "abc1234567890"
    )
    store.setReleaseRecords([record])
    store.updateDeploymentPollingSettings(
      DeploymentPollingSettings(isEnabled: true, intervalMinutes: 5))

    let didRun = await store.runDeploymentPolling(now: Date(timeIntervalSince1970: 1_900_000_900))

    XCTAssertTrue(didRun)
    XCTAssertEqual(store.deploymentPollingState.status, .checked)
    XCTAssertEqual(store.deploymentPollingState.checkedRecordCount, 1)
    XCTAssertEqual(store.deploymentPollingState.checkedRecords.first?.recordID, record.id)
    XCTAssertEqual(
      store.deploymentPollingState.checkedRecords.first?.releaseStatus, .pendingRemoteRecovery)
    XCTAssertEqual(store.deploymentPollingState.checkedRecords.first?.level, .success)
    XCTAssertEqual(store.deploymentPollingState.successCount, 0)
    XCTAssertEqual(store.deploymentPollingState.attentionCount, 1)
    XCTAssertTrue(store.deploymentPollingState.message.contains(CoreL10n.format("正常 %@", "0")))
    XCTAssertTrue(store.deploymentPollingState.message.contains(CoreL10n.format("远端恢复待确认 %@", "1")))
    XCTAssertTrue(
      store.deploymentPollingState.followUpChecklistMarkdown.contains(
        CoreL10n.text("# 部署轮询后续处理")
      ))
    XCTAssertTrue(
      store.deploymentPollingState.followUpChecklistMarkdown.contains(
        CoreL10n.format("- 需处理：%@", "1")
      ))
    XCTAssertTrue(
      store.deploymentPollingState.followUpChecklistMarkdown.contains(
        CoreL10n.text("确认远端恢复")
      ))
    XCTAssertTrue(
      store.deploymentPollingState.followUpChecklistMarkdown.contains(
        CoreL10n.text("即使本次状态信号正常，也要先确认远端部分写入、冲突路径和恢复包。")
      ))
    XCTAssertEqual(store.deploymentStatusSnapshot(for: record)?.level, .success)
    XCTAssertEqual(store.releaseLedger.entries.first?.status, .pendingRemoteRecovery)
    XCTAssertEqual(store.releaseLedger.summary.remoteRecoveryPendingCount, 1)
    XCTAssertEqual(store.releaseLedger.summary.succeededCount, 0)
    let checkedRequests = await transport.capturedRequests()
    XCTAssertEqual(checkedRequests.count, 1)

    await store.waitForPendingSave()
    let reloaded = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    XCTAssertEqual(
      reloaded.deploymentPollingState.checkedRecords.first?.releaseStatus, .pendingRemoteRecovery)
    XCTAssertEqual(reloaded.deploymentPollingState.successCount, 0)
    XCTAssertEqual(reloaded.deploymentPollingState.attentionCount, 1)
    XCTAssertEqual(reloaded.releaseLedger.entries.first?.status, .pendingRemoteRecovery)
  }

  func testDeploymentPollingSummarizesSuccessRunningAndFailedRecords() async throws {
    let transport = SequencedDeploymentTransport(responses: [
      deploymentResponse(
        statusCode: 200,
        json:
          #"{"status":"building","message":"Build still running","branch":"main","commit_sha":"running-sha"}"#
      ),
      deploymentResponse(
        statusCode: 200,
        json:
          #"{"status":"error","message":"Deploy failed","branch":"main","commit_sha":"failed-sha"}"#
      ),
      deploymentResponse(
        statusCode: 200,
        json:
          #"{"status":"ok","message":"Deployment is reachable","branch":"main","commit_sha":"success-sha"}"#
      ),
    ])
    let store = try deploymentStore(transport: transport)
    store.updateActiveProfile { profile in
      profile.deploymentProvider = .custom
      profile.deploymentStatusEndpointURL = "https://status.example.com/site"
    }
    let runningRecord = ReleaseRecord(
      kind: .remoteDirectCommit,
      title: "线上发布：Running",
      summary: "custom",
      siteProfileID: store.activeProfileID,
      branchName: "main",
      commitSHA: "running-sha"
    )
    let failedRecord = ReleaseRecord(
      kind: .remoteDirectCommit,
      title: "线上发布：Failed",
      summary: "custom",
      siteProfileID: store.activeProfileID,
      branchName: "main",
      commitSHA: "failed-sha"
    )
    let successRecord = ReleaseRecord(
      kind: .remoteDirectCommit,
      title: "线上发布：Success",
      summary: "custom",
      siteProfileID: store.activeProfileID,
      branchName: "main",
      commitSHA: "success-sha"
    )
    store.setReleaseRecords([runningRecord, failedRecord, successRecord])
    store.updateDeploymentPollingSettings(
      DeploymentPollingSettings(isEnabled: true, intervalMinutes: 5))

    let didRun = await store.runDeploymentPolling(now: Date(timeIntervalSince1970: 1_900_000_600))

    XCTAssertTrue(didRun)
    XCTAssertEqual(store.deploymentPollingState.status, .checked)
    XCTAssertEqual(store.deploymentPollingState.checkedRecordCount, 3)
    XCTAssertEqual(store.deploymentPollingState.successCount, 1)
    XCTAssertEqual(store.deploymentPollingState.runningCount, 1)
    XCTAssertEqual(store.deploymentPollingState.failedCount, 1)
    XCTAssertEqual(store.deploymentPollingState.unknownCount, 0)
    XCTAssertEqual(store.deploymentPollingState.attentionCount, 1)
    XCTAssertTrue(store.deploymentPollingState.message.contains(CoreL10n.format("正常 %@", "1")))
    XCTAssertTrue(store.deploymentPollingState.message.contains(CoreL10n.format("部署中 %@", "1")))
    XCTAssertTrue(store.deploymentPollingState.message.contains(CoreL10n.format("失败 %@", "1")))
    let checklist = store.deploymentPollingState.followUpChecklistMarkdown
    let checkedRecords = store.deploymentPollingState.checkedRecords
    XCTAssertTrue(
      checklist.contains(
        try XCTUnwrap(checkedRecords.first { $0.recordID == runningRecord.id })
          .followUpChecklistLine))
    XCTAssertTrue(
      checklist.contains(
        try XCTUnwrap(checkedRecords.first { $0.recordID == failedRecord.id }).followUpChecklistLine
      ))
    XCTAssertTrue(
      checklist.contains(
        try XCTUnwrap(checkedRecords.first { $0.recordID == successRecord.id })
          .followUpChecklistLine))
    XCTAssertTrue(
      checklist.contains(
        CoreL10n.text("- [ ] 先处理远端待确认、失败和未知记录，再继续观察部署中记录。")
      ))
    XCTAssertEqual(store.deploymentStatusSnapshot(for: runningRecord)?.level, .running)
    XCTAssertEqual(store.deploymentStatusSnapshot(for: failedRecord)?.level, .failed)
    XCTAssertEqual(store.deploymentStatusSnapshot(for: successRecord)?.level, .success)
  }

  func testDeploymentProviderIntegrationDepthDocumentsThirdPartyAPIs() {
    XCTAssertTrue(DeploymentProvider.netlify.integrationDepth.title.contains("Netlify Deploy API"))
    XCTAssertTrue(
      DeploymentProvider.vercel.integrationDepth.title.contains("Vercel Deployments API"))
    XCTAssertTrue(
      DeploymentProvider.cloudflarePages.integrationDepth.detail.contains(
        "Cloudflare Pages Deployments API"))
    XCTAssertEqual(
      DeploymentProvider.custom.integrationDepth.detail,
      CoreL10n.text("读取自定义 JSON/HTTP 状态端点，或使用站点 URL 做可达性与发布后页面校验。")
    )
  }

  func testPollingChecksMergedReviewThenAttributesDeploymentToMergeCommit() async throws {
    let reviewTransport = SequencedRemoteRepositoryTransport(responses: [
      response(
        json:
          #"{"number":12,"state":"closed","merged":true,"html_url":"https://github.com/owner/site/pull/12","merge_commit_sha":"merge-target-sha","head":{"ref":"publish/post","sha":"review-head-sha","repo":{"full_name":"owner/site"}},"base":{"ref":"main","sha":"base-sha","repo":{"full_name":"owner/site"}}}"#
      )
    ])
    let deploymentTransport = SequencedDeploymentTransport(responses: [
      deploymentResponse(
        json: #"{"status":"ok","branch":"main","commit_sha":"merge-target-sha"}"#
      )
    ])
    let repositoryTokenStore = KeychainTokenStore(
      service: "PersonalSitePublisherMac.Tests.ReviewMergePolling",
      accountPrefix: "review-merge-polling",
      inMemory: true
    )
    let persistenceURL = try temporaryPersistenceURL()
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL),
      remoteRepositoryPublishService: RemoteRepositoryPublishService(transport: reviewTransport),
      deploymentStatusService: DeploymentStatusService(transport: deploymentTransport),
      keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: repositoryTokenStore, deploymentTokenStore: .inMemoryDeployment()
    )
    store.updateActiveProfile { profile in
      profile.repositoryProvider = .github
      profile.repositoryBaseURL = "https://api.github.com"
      profile.repoOwner = "owner"
      profile.repoName = "site"
      profile.branch = "main"
      profile.deploymentProvider = .custom
      profile.deploymentStatusEndpointURL = "https://status.example.com/site"
      profile.deploymentSiteURL = nil
    }
    XCTAssertTrue(store.saveRepositoryAccessToken("github-token"))
    let record = ReleaseRecord(
      kind: .remoteReviewRequest,
      title: "线上 PR：Review 文章",
      summary: "GitHub · publish/post · 1 个文件",
      siteProfileID: store.activeProfileID,
      draftTitle: "Review 文章",
      changedPaths: ["content/posts/review.md"],
      repositoryProvider: .github,
      repositoryBaseURL: "https://api.github.com",
      repoOwner: "owner",
      repoName: "site",
      branchName: "publish/post",
      targetBranch: "main",
      commitSHA: "review-head-sha",
      reviewNumber: 12,
      reviewURL: "https://github.com/owner/site/pull/12"
    )
    store.setReleaseRecords([record])
    store.updateDeploymentPollingSettings(
      DeploymentPollingSettings(isEnabled: true, intervalMinutes: 5)
    )

    let didRun = await store.runDeploymentPolling(now: Date(timeIntervalSince1970: 1_800_000_000))

    XCTAssertTrue(didRun)
    let updated = try XCTUnwrap(store.releaseRecords.first)
    XCTAssertEqual(updated.commitSHA, "review-head-sha")
    XCTAssertEqual(updated.reviewStatus?.state, .merged)
    XCTAssertEqual(updated.reviewStatus?.mergeCommitSHA, "merge-target-sha")
    let deployment = try XCTUnwrap(store.deploymentStatusSnapshot(for: updated))
    XCTAssertEqual(deployment.expectedBranch, "main")
    XCTAssertEqual(deployment.expectedCommitSHA, "merge-target-sha")
    XCTAssertEqual(deployment.attributionVerified, true)
    XCTAssertEqual(store.releaseLedgerEntry(for: updated).status, .succeeded)
    XCTAssertEqual(store.deploymentPollingState.reviewCheckedRecordCount, 1)
    XCTAssertEqual(store.deploymentPollingState.reviewMergedCount, 1)
    let reviewRequests = await reviewTransport.capturedRequests()
    let deploymentRequests = await deploymentTransport.capturedRequests()
    XCTAssertEqual(reviewRequests.count, 1)
    XCTAssertEqual(deploymentRequests.count, 1)

    await store.waitForPendingSave()
    let reloaded = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    XCTAssertEqual(reloaded.releaseRecords.first?.commitSHA, "review-head-sha")
    XCTAssertEqual(reloaded.releaseRecords.first?.reviewStatus?.mergeCommitSHA, "merge-target-sha")
    XCTAssertEqual(reloaded.releaseLedger.entries.first?.status, .succeeded)
  }

  func testReviewStatusFailurePreservesLastConfirmedStateAndSkipsDeployment() async throws {
    let reviewTransport = SequencedRemoteRepositoryTransport(responses: [
      response(
        json:
          #"{"number":12,"state":"open","merged":false,"html_url":"https://github.com/owner/site/pull/12","merge_commit_sha":null,"head":{"ref":"publish/post","sha":"review-head-sha","repo":{"full_name":"owner/site"}},"base":{"ref":"main","sha":"base-sha","repo":{"full_name":"owner/site"}}}"#
      ),
      response(statusCode: 500, json: #"{"message":"temporary failure"}"#),
    ])
    let deploymentTransport = SequencedDeploymentTransport(responses: [])
    let repositoryTokenStore = KeychainTokenStore(
      service: "PersonalSitePublisherMac.Tests.ReviewFailurePolling",
      accountPrefix: "review-failure-polling",
      inMemory: true
    )
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: try temporaryPersistenceURL()),
      remoteRepositoryPublishService: RemoteRepositoryPublishService(transport: reviewTransport),
      deploymentStatusService: DeploymentStatusService(transport: deploymentTransport),
      keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: repositoryTokenStore, deploymentTokenStore: .inMemoryDeployment()
    )
    store.updateActiveProfile { profile in
      profile.repositoryProvider = .github
      profile.repositoryBaseURL = "https://api.github.com"
      profile.repoOwner = "owner"
      profile.repoName = "site"
      profile.branch = "main"
      profile.deploymentProvider = .custom
      profile.deploymentStatusEndpointURL = "https://status.example.com/site"
    }
    XCTAssertTrue(store.saveRepositoryAccessToken("github-token"))
    let record = ReleaseRecord(
      kind: .remoteReviewRequest,
      title: "线上 PR：Review 文章",
      summary: "GitHub · publish/post · 1 个文件",
      siteProfileID: store.activeProfileID,
      changedPaths: ["content/posts/review.md"],
      repositoryProvider: .github,
      repositoryBaseURL: "https://api.github.com",
      repoOwner: "owner",
      repoName: "site",
      branchName: "publish/post",
      targetBranch: "main",
      commitSHA: "review-head-sha",
      reviewNumber: 12,
      reviewURL: "https://github.com/owner/site/pull/12"
    )
    store.setReleaseRecords([record])

    let first = await store.refreshRemoteReviewStatus(for: record)
    let confirmedRecord = try XCTUnwrap(store.releaseRecords.first)
    let failed = await store.refreshRemoteReviewStatus(for: confirmedRecord)

    XCTAssertEqual(first?.state, .open)
    XCTAssertNil(failed)
    XCTAssertEqual(store.releaseRecords.first?.reviewStatus?.state, .open)
    XCTAssertEqual(store.releaseLedger.entries.first?.status, .pendingReview)
    XCTAssertNil(store.deploymentStatusSnapshot(for: record))
    let deploymentRequests = await deploymentTransport.capturedRequests()
    XCTAssertEqual(deploymentRequests.count, 0)
  }

  func testLegacyReviewWithoutStoredNumberMigratesVerifiedURLNumberOnRefresh() async throws {
    let reviewTransport = SequencedRemoteRepositoryTransport(responses: [
      response(
        json:
          #"{"number":12,"state":"open","merged":false,"html_url":"https://github.com/owner/site/pull/12","merge_commit_sha":null,"head":{"ref":"publish/legacy","sha":"legacy-head","repo":{"full_name":"owner/site"}},"base":{"ref":"main","sha":"base","repo":{"full_name":"owner/site"}}}"#
      )
    ])
    let tokenStore = KeychainTokenStore(
      service: "PersonalSitePublisherMac.Tests.LegacyReviewNumber", accountPrefix: "legacy-review",
      inMemory: true
    )
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: try temporaryPersistenceURL()),
      remoteRepositoryPublishService: RemoteRepositoryPublishService(transport: reviewTransport),
      keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: tokenStore, deploymentTokenStore: .inMemoryDeployment()
    )
    store.updateActiveProfile { profile in
      profile.repositoryProvider = .github
      profile.repositoryBaseURL = "https://api.github.com"
      profile.repoOwner = "owner"
      profile.repoName = "site"
      profile.branch = "main"
    }
    XCTAssertTrue(store.saveRepositoryAccessToken("token"))
    let record = ReleaseRecord(
      kind: .remoteReviewRequest, title: "Legacy", summary: "legacy",
      siteProfileID: store.activeProfileID,
      repositoryProvider: .github, repositoryBaseURL: "https://api.github.com", repoOwner: "owner",
      repoName: "site",
      branchName: "publish/legacy", targetBranch: "main", commitSHA: "legacy-head",
      reviewURL: "https://github.com/owner/site/pull/12"
    )
    store.setReleaseRecords([record])

    let snapshot = await store.refreshRemoteReviewStatus(for: record)

    XCTAssertEqual(snapshot?.reviewNumber, 12)
    XCTAssertEqual(store.releaseRecords.first?.reviewNumber, 12)
    XCTAssertEqual(store.releaseRecords.first?.reviewStatus?.state, .open)
  }

  func testReviewPollingReportsPartialAndFailedRunsWithAttentionChecklist() async throws {
    func makeStore(_ responses: [RemoteRepositoryTransportResponse]) throws -> WorkbenchStore {
      let tokenStore = KeychainTokenStore(
        service: "PersonalSitePublisherMac.Tests.ReviewPollingFailures.\(UUID().uuidString)",
        accountPrefix: "review-polling", inMemory: true
      )
      let store = WorkbenchStore(
        persistence: WorkbenchPersistence(fileURL: try temporaryPersistenceURL()),
        remoteRepositoryPublishService: RemoteRepositoryPublishService(
          transport: SequencedRemoteRepositoryTransport(responses: responses)
        ), keychainTokenStore: .inMemoryAI(),
        repositoryTokenStore: tokenStore, deploymentTokenStore: .inMemoryDeployment()
      )
      store.updateActiveProfile { profile in
        profile.repositoryProvider = .github
        profile.repositoryBaseURL = "https://api.github.com"
        profile.repoOwner = "owner"
        profile.repoName = "site"
        profile.branch = "main"
      }
      XCTAssertTrue(store.saveRepositoryAccessToken("token"))
      store.updateDeploymentPollingSettings(
        DeploymentPollingSettings(isEnabled: true, intervalMinutes: 5))
      return store
    }
    func reviewRecord(_ number: Int, profileID: UUID) -> ReleaseRecord {
      ReleaseRecord(
        kind: .remoteReviewRequest, title: "Review \(number)", summary: "review",
        siteProfileID: profileID,
        repositoryProvider: .github, repositoryBaseURL: "https://api.github.com",
        repoOwner: "owner", repoName: "site",
        branchName: "publish/\(number)", targetBranch: "main", commitSHA: "head-\(number)",
        reviewNumber: number,
        reviewURL: "https://github.com/owner/site/pull/\(number)"
      )
    }
    func openResponse(_ number: Int) -> RemoteRepositoryTransportResponse {
      response(
        json:
          "{\"number\":\(number),\"state\":\"open\",\"merged\":false,\"html_url\":\"https://github.com/owner/site/pull/\(number)\",\"merge_commit_sha\":null,\"head\":{\"ref\":\"publish/\(number)\",\"sha\":\"head-\(number)\",\"repo\":{\"full_name\":\"owner/site\"}},\"base\":{\"ref\":\"main\",\"sha\":\"base\",\"repo\":{\"full_name\":\"owner/site\"}}}"
      )
    }

    let partialStore = try makeStore([
      openResponse(1), response(statusCode: 500, json: #"{"message":"offline"}"#),
    ])
    partialStore.setReleaseRecords([
      reviewRecord(1, profileID: partialStore.activeProfileID),
      reviewRecord(2, profileID: partialStore.activeProfileID),
    ])
    let partialDidRun = await partialStore.runDeploymentPolling(
      now: Date(timeIntervalSince1970: 1_900_100_000)
    )
    XCTAssertTrue(partialDidRun)
    XCTAssertEqual(partialStore.deploymentPollingState.status, .partial)
    XCTAssertEqual(partialStore.deploymentPollingState.reviewFailureCount, 1)
    XCTAssertEqual(partialStore.deploymentPollingState.reviewFailureRecords.count, 1)
    XCTAssertGreaterThan(partialStore.deploymentPollingState.attentionCount, 0)
    XCTAssertTrue(
      partialStore.deploymentPollingState.followUpChecklistMarkdown.contains("Review 2"))

    let failedStore = try makeStore([response(statusCode: 500, json: #"{"message":"offline"}"#)])
    failedStore.setReleaseRecords([reviewRecord(3, profileID: failedStore.activeProfileID)])
    let failedDidRun = await failedStore.runDeploymentPolling(
      now: Date(timeIntervalSince1970: 1_900_100_001)
    )
    XCTAssertTrue(failedDidRun)
    XCTAssertEqual(failedStore.deploymentPollingState.status, .failed)
    XCTAssertEqual(failedStore.deploymentPollingState.reviewFailureCount, 1)
  }

  func testReviewPollingRotatesTwentyOneRecordsAcrossTwoRuns() async throws {
    let responses: [RemoteRepositoryTransportResponse] = (1...42).map { _ in
      response(
        json:
          #"{"number":1,"state":"open","merged":false,"html_url":"https://github.com/owner/site/pull/1","merge_commit_sha":null,"head":{"ref":"publish/1","sha":"head-1","repo":{"full_name":"owner/site"}},"base":{"ref":"main","sha":"base","repo":{"full_name":"owner/site"}}}"#
      )
    }
    let repositoryTokenStore = KeychainTokenStore(
      service: "PersonalSitePublisherMac.Tests.ReviewPollingRotation", accountPrefix: "rotation",
      inMemory: true
    )
    let transport = SequencedRemoteRepositoryTransport(responses: responses)
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: try temporaryPersistenceURL()),
      remoteRepositoryPublishService: RemoteRepositoryPublishService(transport: transport),
      keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: repositoryTokenStore, deploymentTokenStore: .inMemoryDeployment()
    )
    store.updateActiveProfile { profile in
      profile.repositoryProvider = .github
      profile.repositoryBaseURL = "https://api.github.com"
      profile.repoOwner = "owner"
      profile.repoName = "site"
      profile.branch = "main"
    }
    XCTAssertTrue(store.saveRepositoryAccessToken("token"))
    store.updateDeploymentPollingSettings(
      DeploymentPollingSettings(isEnabled: true, intervalMinutes: 5))
    let records = (1...21).map { number in
      ReleaseRecord(
        kind: .remoteReviewRequest, title: "Review \(number)", summary: "review",
        siteProfileID: store.activeProfileID,
        repositoryProvider: .github, repositoryBaseURL: "https://api.github.com",
        repoOwner: "owner", repoName: "site",
        branchName: "publish/1", targetBranch: "main", commitSHA: "head-1", reviewNumber: 1,
        reviewURL: "https://github.com/owner/site/pull/1",
        createdAt: Date(timeIntervalSince1970: Double(number))
      )
    }
    store.setReleaseRecords(records)

    let firstDidRun = await store.runDeploymentPolling(
      now: Date(timeIntervalSince1970: 1_900_100_002))
    XCTAssertTrue(firstDidRun)
    let firstIDs = Set(store.releaseRecords.filter { $0.reviewStatus != nil }.map(\.id))
    XCTAssertEqual(firstIDs.count, 20)
    let secondDidRun = await store.runDeploymentPolling(
      now: Date(timeIntervalSince1970: 1_900_100_003))
    XCTAssertTrue(secondDidRun)
    let allIDs = Set(store.releaseRecords.filter { $0.reviewStatus != nil }.map(\.id))
    XCTAssertEqual(allIDs, Set(records.map(\.id)))
    XCTAssertEqual(store.remoteReviewPollingEligibleRecordCount, 21)
  }

  func testSameProfilePollingReentryDoesNotStartASecondReviewRequest() async throws {
    let transport = SequencedRemoteRepositoryTransport(responses: [
      response(
        json:
          #"{"number":1,"state":"open","merged":false,"html_url":"https://github.com/owner/site/pull/1","merge_commit_sha":null,"head":{"ref":"publish/1","sha":"head-1","repo":{"full_name":"owner/site"}},"base":{"ref":"main","sha":"base","repo":{"full_name":"owner/site"}}}"#,
        delayNanoseconds: 200_000_000
      )
    ])
    let repositoryTokenStore = KeychainTokenStore(
      service: "PersonalSitePublisherMac.Tests.ReviewPollingReentry", accountPrefix: "reentry",
      inMemory: true
    )
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: try temporaryPersistenceURL()),
      remoteRepositoryPublishService: RemoteRepositoryPublishService(transport: transport),
      keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: repositoryTokenStore, deploymentTokenStore: .inMemoryDeployment()
    )
    store.updateActiveProfile { profile in
      profile.repositoryProvider = .github
      profile.repositoryBaseURL = "https://api.github.com"
      profile.repoOwner = "owner"
      profile.repoName = "site"
      profile.branch = "main"
    }
    XCTAssertTrue(store.saveRepositoryAccessToken("token"))
    store.updateDeploymentPollingSettings(
      DeploymentPollingSettings(isEnabled: true, intervalMinutes: 5))
    store.setReleaseRecords([
      ReleaseRecord(
        kind: .remoteReviewRequest, title: "Review", summary: "review",
        siteProfileID: store.activeProfileID,
        repositoryProvider: .github, repositoryBaseURL: "https://api.github.com",
        repoOwner: "owner", repoName: "site",
        branchName: "publish/1", targetBranch: "main", commitSHA: "head-1", reviewNumber: 1,
        reviewURL: "https://github.com/owner/site/pull/1"
      )
    ])
    let firstTask = Task {
      await store.runDeploymentPolling(now: Date(timeIntervalSince1970: 1_900_100_004))
    }
    try await Task.sleep(nanoseconds: 20_000_000)
    let secondDidRun = await store.runDeploymentPolling(
      now: Date(timeIntervalSince1970: 1_900_100_004))
    XCTAssertFalse(secondDidRun)
    let firstDidRun = await firstTask.value
    let requests = await transport.capturedRequests()
    XCTAssertTrue(firstDidRun)
    XCTAssertEqual(requests.count, 1)
  }

  func testReviewResponseIsRejectedWhenRecordIdentityChangesWhileRequestIsInFlight() async throws {
    let transport = SequencedRemoteRepositoryTransport(responses: [
      response(
        json:
          #"{"number":1,"state":"open","merged":false,"html_url":"https://github.com/owner/site/pull/1","merge_commit_sha":null,"head":{"ref":"publish/1","sha":"head-1","repo":{"full_name":"owner/site"}},"base":{"ref":"main","sha":"base","repo":{"full_name":"owner/site"}}}"#,
        delayNanoseconds: 150_000_000
      )
    ])
    let repositoryTokenStore = KeychainTokenStore(
      service: "PersonalSitePublisherMac.Tests.ReviewIdentityReplacement",
      accountPrefix: "replacement", inMemory: true
    )
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: try temporaryPersistenceURL()),
      remoteRepositoryPublishService: RemoteRepositoryPublishService(transport: transport),
      keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: repositoryTokenStore, deploymentTokenStore: .inMemoryDeployment()
    )
    store.updateActiveProfile { profile in
      profile.repositoryProvider = .github
      profile.repositoryBaseURL = "https://api.github.com"
      profile.repoOwner = "owner"
      profile.repoName = "site"
      profile.branch = "main"
    }
    XCTAssertTrue(store.saveRepositoryAccessToken("token"))
    let record = ReleaseRecord(
      kind: .remoteReviewRequest, title: "Review", summary: "review",
      siteProfileID: store.activeProfileID,
      repositoryProvider: .github, repositoryBaseURL: "https://api.github.com", repoOwner: "owner",
      repoName: "site",
      branchName: "publish/1", targetBranch: "main", commitSHA: "head-1", reviewNumber: 1,
      reviewURL: "https://github.com/owner/site/pull/1"
    )
    store.setReleaseRecords([record])
    let refreshTask = Task { await store.refreshRemoteReviewStatus(for: record) }
    try await Task.sleep(nanoseconds: 20_000_000)
    var replacement = record
    replacement.commitSHA = "replacement-head"
    store.setReleaseRecords([replacement])

    let result = await refreshTask.value
    XCTAssertNil(result)
    XCTAssertEqual(store.releaseRecords.first?.commitSHA, "replacement-head")
    XCTAssertNil(store.releaseRecords.first?.reviewStatus)
  }

  func testReviewHeadAcceptanceReportsSuccessAndStaleRecordFailure() throws {
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: try temporaryPersistenceURL()),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    var record = ReleaseRecord(
      kind: .remoteReviewRequest,
      title: "Review",
      summary: "review",
      siteProfileID: store.activeProfileID,
      repositoryProvider: .github,
      repositoryBaseURL: "https://api.github.com",
      repoOwner: "owner",
      repoName: "site",
      branchName: "publish/1",
      targetBranch: "main",
      commitSHA: "original-head",
      reviewNumber: 1,
      reviewURL: "https://github.com/owner/site/pull/1",
      reviewStatus: RemoteRepositoryReviewStatusSnapshot(
        provider: .github,
        reviewNumber: 1,
        reviewURL: "https://github.com/owner/site/pull/1",
        state: .merged,
        sourceBranch: "publish/1",
        targetBranch: "main",
        headCommitSHA: "observed-head",
        mergeCommitSHA: "merge-head"
      )
    )
    store.setReleaseRecords([record])

    XCTAssertTrue(store.acceptObservedReviewHead(for: record))
    XCTAssertEqual(store.releaseRecords.first?.acceptedReviewHeadCommitSHA, "observed-head")
    XCTAssertEqual(
      store.deploymentStatusMessage,
      CoreL10n.text("已确认新的 Review Commit，可继续检查部署状态。")
    )

    record.reviewStatus?.checkedAt = Date(timeIntervalSince1970: 1_900_100_005)
    XCTAssertFalse(store.acceptObservedReviewHead(for: record))
    XCTAssertEqual(
      store.deploymentStatusMessage,
      CoreL10n.text("发布记录已变化，未确认 Review Commit；请重新检查 PR/MR 后再试。")
    )
  }

  func testOperationalPollingUsesOneSharedHeartbeatUntilLastWindowStops() throws {
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: try temporaryPersistenceURL()),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    let firstClient = UUID()
    let secondClient = UUID()

    store.startOperationalPolling(clientID: firstClient)
    let firstGeneration = store.operationalPollingGeneration
    XCTAssertNotNil(store.operationalPollingTask)
    XCTAssertEqual(store.operationalPollingClientIDs, Set([firstClient]))

    store.startOperationalPolling(clientID: secondClient)
    XCTAssertEqual(store.operationalPollingGeneration, firstGeneration)
    XCTAssertNotNil(store.operationalPollingTask)
    XCTAssertEqual(store.operationalPollingClientIDs, Set([firstClient, secondClient]))

    store.stopOperationalPolling(clientID: firstClient)
    XCTAssertNotNil(store.operationalPollingTask)
    XCTAssertEqual(store.operationalPollingClientIDs, Set([secondClient]))

    store.stopOperationalPolling(clientID: secondClient)
    XCTAssertNil(store.operationalPollingTask)
    XCTAssertTrue(store.operationalPollingClientIDs.isEmpty)
    XCTAssertGreaterThan(store.operationalPollingGeneration, firstGeneration)
  }

  func testProfileSwitchDoesNotLeakHangingDeploymentRequestActivityOrMessage() async throws {
    let transport = HangingDeploymentTransport()
    let store = try deploymentStore(transport: transport)
    store.updateActiveProfile { profile in
      profile.deploymentProvider = .custom
      profile.deploymentStatusEndpointURL = "https://status.example.com/profile-a"
    }
    let profileAID = store.activeProfileID
    let record = releaseRecord(
      title: "Profile A deployment",
      summary: "custom",
      siteProfileID: profileAID,
      branchName: "main",
      commitSHA: "profile-a-sha"
    )
    store.setReleaseRecords([record])

    let refreshTask = Task { await store.refreshDeploymentStatus(for: record) }
    await transport.waitForRequest()
    XCTAssertTrue(store.isDeploymentStatusChecking)
    XCTAssertEqual(store.deploymentStatusMessage, CoreL10n.text("正在检查部署状态..."))

    let profileB = store.createProfile(named: "Profile B")
    XCTAssertEqual(store.activeProfileID, profileB.id)
    XCTAssertFalse(store.isDeploymentStatusChecking)
    XCTAssertNil(store.deploymentStatusMessage)

    try await transport.reply(
      statusCode: 200,
      json: #"{"status":"ok","branch":"main","commit":"profile-a-sha"}"#
    )
    let snapshot = await refreshTask.value
    XCTAssertNotNil(snapshot)
    XCTAssertEqual(store.activeProfileID, profileB.id)
    XCTAssertFalse(store.isDeploymentStatusChecking)
    XCTAssertNil(store.deploymentStatusMessage)

    store.selectProfile(profileAID)
    XCTAssertFalse(store.isDeploymentStatusChecking)
    XCTAssertEqual(
      store.deploymentStatusMessage,
      CoreL10n.format("%@：%@", DeploymentProvider.custom.displayName, CoreL10n.text("正常"))
    )
  }

  func testSwitchingIntoBackgroundDeploymentRequestShowsThatProfilesActivity() async throws {
    let transport = HangingDeploymentTransport()
    let store = try deploymentStore(transport: transport)
    store.updateActiveProfile { profile in
      profile.deploymentProvider = .custom
      profile.deploymentStatusEndpointURL = "https://status.example.com/background-profile-a"
    }
    let profileAID = store.activeProfileID
    let record = releaseRecord(
      title: "Background Profile A deployment",
      summary: "custom",
      siteProfileID: profileAID,
      branchName: "main",
      commitSHA: "background-profile-a-sha"
    )
    store.setReleaseRecords([record])
    let profileB = store.createProfile(named: "Profile B")

    let refreshTask = Task { await store.refreshDeploymentStatus(for: record) }
    await transport.waitForRequest()
    XCTAssertEqual(store.activeProfileID, profileB.id)
    XCTAssertFalse(store.isDeploymentStatusChecking)
    XCTAssertNil(store.deploymentStatusMessage)

    store.selectProfile(profileAID)
    XCTAssertTrue(store.isDeploymentStatusChecking)
    XCTAssertEqual(store.deploymentStatusMessage, CoreL10n.text("正在检查部署状态..."))

    try await transport.reply(
      statusCode: 200,
      json: #"{"status":"ok","branch":"main","commit":"background-profile-a-sha"}"#
    )
    let snapshot = await refreshTask.value
    XCTAssertNotNil(snapshot)
    XCTAssertFalse(store.isDeploymentStatusChecking)
    XCTAssertEqual(
      store.deploymentStatusMessage,
      CoreL10n.format("%@：%@", DeploymentProvider.custom.displayName, CoreL10n.text("正常"))
    )
  }

  func testProfileSwitchDoesNotLeakHangingDeploymentPollingActivityOrMessage() async throws {
    let transport = HangingDeploymentTransport()
    let store = try deploymentStore(transport: transport)
    store.updateActiveProfile { profile in
      profile.deploymentProvider = .custom
      profile.deploymentStatusEndpointURL = "https://status.example.com/profile-a-polling"
    }
    let profileAID = store.activeProfileID
    let record = releaseRecord(
      title: "Profile A polling",
      summary: "custom",
      siteProfileID: profileAID,
      branchName: "main",
      commitSHA: "profile-a-polling-sha"
    )
    store.setReleaseRecords([record])
    store.updateDeploymentPollingSettings(
      DeploymentPollingSettings(isEnabled: true, intervalMinutes: 5)
    )

    let pollingTask = Task {
      await store.runDeploymentPolling(now: Date(timeIntervalSince1970: 1_900_000_000))
    }
    await transport.waitForRequest()
    XCTAssertTrue(store.isDeploymentStatusChecking)

    let profileB = store.createProfile(named: "Profile B")
    XCTAssertEqual(store.activeProfileID, profileB.id)
    XCTAssertFalse(store.isDeploymentStatusChecking)
    XCTAssertNil(store.deploymentStatusMessage)

    try await transport.reply(statusCode: 200, json: #"{"status":"ok"}"#)
    let didRun = await pollingTask.value
    XCTAssertTrue(didRun)
    XCTAssertEqual(store.activeProfileID, profileB.id)
    XCTAssertFalse(store.isDeploymentStatusChecking)
    XCTAssertNil(store.deploymentStatusMessage)

    store.selectProfile(profileAID)
    XCTAssertFalse(store.isDeploymentStatusChecking)
    XCTAssertEqual(store.deploymentStatusMessage, store.deploymentPollingState.message)
    XCTAssertFalse(store.deploymentStatusMessage?.contains("正在检查") == true)
  }

  private func deploymentProfile(
    _ configure: (inout SiteProfile) -> Void = { _ in }
  ) -> SiteProfile {
    var profile = SiteProfile.defaultProfile
    configure(&profile)
    return profile
  }

  private func releaseRecord(
    title: String,
    summary: String,
    siteProfileID: UUID?,
    kind: ReleaseRecordKind = .remoteDirectCommit,
    branchName: String? = nil,
    commitSHA: String? = nil,
    draftTitle: String? = nil,
    draftSummary: String? = nil,
    draftCoverAltText: String? = nil,
    markdownPath: String? = nil
  ) -> ReleaseRecord {
    ReleaseRecord(
      kind: kind,
      title: title,
      summary: summary,
      siteProfileID: siteProfileID,
      draftTitle: draftTitle,
      draftSummary: draftSummary,
      draftCoverAltText: draftCoverAltText,
      markdownPath: markdownPath,
      branchName: branchName,
      commitSHA: commitSHA
    )
  }

  private func restoredCustomDeploymentStore(
    profile: SiteProfile,
    transport: RemoteRepositoryHTTPTransport,
    tokenStore: KeychainTokenStore
  ) throws -> (WorkbenchStore, ReleaseRecord) {
    // A fresh record has no previous deployment target or snapshot that could
    // independently block the substituted endpoint before credential lookup.
    let record = releaseRecord(
      title: "线上发布：Restored endpoint", summary: "custom", siteProfileID: profile.id)
    let snapshot = WorkbenchSnapshot(
      profiles: [profile], activeProfileID: profile.id,
      drafts: [ArticleDraft.empty(profile: profile)], releaseRecords: [record])
    let serializedSnapshot = try JSONEncoder().encode(snapshot)
    let restoredSnapshot = try JSONDecoder().decode(
      WorkbenchSnapshot.self, from: serializedSnapshot)
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: try temporaryPersistenceURL()),
      initialSnapshotSource: .preloaded(WorkbenchSnapshotLoadResult(snapshot: restoredSnapshot)),
      deploymentStatusService: DeploymentStatusService(transport: transport),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: tokenStore
    )
    return (store, record)
  }

  private func deploymentStore(
    transport: RemoteRepositoryHTTPTransport,
    persistenceURL: URL? = nil,
    deploymentTokenStore: KeychainTokenStore? = nil
  ) throws -> WorkbenchStore {
    let url = try persistenceURL ?? temporaryPersistenceURL()
    let tokenStore =
      deploymentTokenStore
      ?? KeychainTokenStore(
        service: "PSPMDeploymentStatusTests.\(UUID().uuidString.prefix(8))",
        accountPrefix: "deployment-provider",
        inMemory: true
      )
    return WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: url),
      deploymentStatusService: DeploymentStatusService(transport: transport),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: tokenStore
    )
  }

  private func temporaryPersistenceURL() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory.appendingPathComponent("workbench.json")
  }
}

private actor SequencedDeploymentTransport: RemoteRepositoryHTTPTransport {
  private var responses: [DeploymentTransportResponse]
  private var requests: [URLRequest] = []

  init(responses: [DeploymentTransportResponse]) {
    self.responses = responses
  }

  func data(for request: URLRequest) async throws -> (Data, URLResponse) {
    requests.append(request)
    guard !responses.isEmpty else {
      XCTFail("Unexpected deployment status request: \(request.url?.absoluteString ?? "")")
      return (
        Data(),
        HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!
      )
    }

    let response = responses.removeFirst()
    if response.delayNanoseconds > 0 {
      try await Task.sleep(nanoseconds: response.delayNanoseconds)
    }
    return (
      response.data,
      HTTPURLResponse(
        url: request.url!, statusCode: response.statusCode, httpVersion: nil, headerFields: nil)!
    )
  }

  func capturedRequests() -> [URLRequest] {
    requests
  }

  func waitForRequestCount(_ count: Int) async -> Bool {
    for _ in 0..<1_000 {
      if requests.count >= count {
        return true
      }
      do {
        try await Task.sleep(nanoseconds: 1_000_000)
      } catch {
        return false
      }
    }
    return requests.count >= count
  }
}

private actor HangingDeploymentTransport: RemoteRepositoryHTTPTransport {
  private var request: URLRequest?
  private var responseWaiter: CheckedContinuation<(Data, URLResponse), Never>?

  func data(for request: URLRequest) async throws -> (Data, URLResponse) {
    self.request = request
    return await withCheckedContinuation { continuation in
      responseWaiter = continuation
    }
  }

  func waitForRequest() async {
    while request == nil {
      await Task.yield()
    }
  }

  func reply(statusCode: Int, json: String) throws {
    let requestURL = try XCTUnwrap(request?.url)
    let waiter = try XCTUnwrap(responseWaiter)
    responseWaiter = nil
    waiter.resume(
      returning: (
        Data(json.utf8),
        HTTPURLResponse(
          url: requestURL, statusCode: statusCode, httpVersion: nil, headerFields: nil)!
      )
    )
  }
}

private struct DeploymentTransportResponse {
  var statusCode: Int
  var data: Data
  var delayNanoseconds: UInt64 = 0
}

private func deploymentResponse(
  statusCode: Int = 200,
  json: String,
  delayNanoseconds: UInt64 = 0
) -> DeploymentTransportResponse {
  DeploymentTransportResponse(
    statusCode: statusCode,
    data: Data(json.utf8),
    delayNanoseconds: delayNanoseconds
  )
}

extension ManagedURLSessionTests {
  func testURLOnlyDeploymentCalculationsNeverCreateNetworkSessions() throws {
    let service = DeploymentStatusService()
    let transport = try XCTUnwrap(service.transport as? URLSessionRemoteRepositoryHTTPTransport)
    var profile = SiteProfile.defaultProfile
    profile.deploymentSiteURL = "https://example.com"
    for index in 0..<500 {
      XCTAssertNotNil(service.publicArticleURL(profile: profile, publicPath: "posts/\(index)/"))
    }
    XCTAssertFalse(transport.hasCreatedSession)
  }
}
