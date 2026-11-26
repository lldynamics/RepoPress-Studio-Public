import CryptoKit
import Foundation
import XCTest

@testable import PublishingWorkbenchCore

final class RemoteRepositoryPublishServiceAccessAndCreationTests:
  RemoteRepositoryPublishServiceTestCase
{
  func testAccessCheckReportsWritableGitHubRepository() async throws {
    let transport = SequencedRemoteRepositoryTransport(responses: [
      response(
        json:
          #"{"full_name":"owner/site","default_branch":"main","permissions":{"push":true,"maintain":false,"admin":false}}"#,
        headers: [
          "X-OAuth-Scopes": "repo, workflow",
          "X-Accepted-OAuth-Scopes": "repo",
        ]
      )
    ])
    let service = RemoteRepositoryPublishService(transport: transport)
    var profile = SiteProfile.defaultProfile
    profile.repoOwner = "owner"
    profile.repoName = "site"

    let check = try await service.checkAccess(profile: profile, token: "token")

    XCTAssertEqual(check.provider, .github)
    XCTAssertEqual(check.repositoryName, "owner/site")
    XCTAssertEqual(check.apiBaseURL, "https://api.github.com")
    XCTAssertEqual(check.defaultBranch, "main")
    XCTAssertEqual(check.targetBranch, "main")
    XCTAssertEqual(check.publishStrategy, .reviewRequest)
    XCTAssertTrue(check.canRead)
    XCTAssertTrue(check.canWrite)
    XCTAssertEqual(
      check.permissionSummary,
      CoreL10n.format(
        "GitHub repository permissions: push=%@, maintain=%@, admin=%@; active=%@.",
        "true",
        "false",
        "false",
        "push"
      )
    )
    XCTAssertEqual(
      check.tokenScopeSummary,
      CoreL10n.format("GitHub OAuth scopes: %@; accepted: %@.", "repo, workflow", "repo")
    )
    XCTAssertTrue(check.minimumWritePermission.contains("Contents: Read and write"))
    XCTAssertTrue(check.minimumWritePermission.contains("Pull requests: Read and write"))
    XCTAssertTrue(check.message.contains("PR 创建权限需在实际创建时验证"))
  }

  func testAccessEvidenceDoesNotRetainCredentialReflectedByEitherProvider() async throws {
    let credential = ["fixture", UUID().uuidString].joined(separator: "-")
    for provider in [RepositoryProvider.github, .gitlab] {
      let key = provider == .github ? "full_name" : "path_with_namespace"
      let data = try JSONSerialization.data(withJSONObject: [
        key: "owner/\(credential)", "default_branch": "branch/\(credential)",
        "permissions": ["push": true],
      ])
      let transport = SequencedRemoteRepositoryTransport(responses: [
        RemoteRepositoryTransportResponse(
          statusCode: 200, data: data,
          headers: ["X-OAuth-Scopes": "repo, \(credential)", "X-Accepted-OAuth-Scopes": credential])
      ])
      var profile = provider == .github ? githubProfileForDeletion() : gitLabProfileForDeletion()
      profile.repositoryProvider = provider
      let check = try await RemoteRepositoryPublishService(transport: transport)
        .checkAccess(profile: profile, token: credential)
      let encoded = String(decoding: try JSONEncoder().encode(check), as: UTF8.self)
      XCTAssertFalse(encoded.contains(credential))
      if provider == .github {
        XCTAssertEqual(check.tokenScopeSummary, CoreL10n.format("GitHub OAuth scopes: %@.", "repo"))
      }
    }
  }

  func testEncodedCredentialReflectionsDoNotReachAccessEvidenceOrPersistedCaches() async throws {
    let root = try TestWorkbenchFactory.temporaryDirectoryURL(prefix: "EncodedAccessEvidence")
    defer { try? FileManager.default.removeItem(at: root) }
    var profiles: [SiteProfile] = []
    var checks: [UUID: RemoteRepositoryAccessCheck] = [:]
    var allReflectedForms = Set<String>()
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.withoutEscapingSlashes]
    // "abc" covers short opaque tokens; the second fixture distinguishes the
    // standard and URL-safe Base64 alphabets and includes removable padding.
    for credential in ["abc", ">>>??"] {
      let bytes = Array(credential.utf8)
      let percentUppercase = bytes.map { String(format: "%%%02X", $0) }.joined()
      let percentLowercase = bytes.map { String(format: "%%%02x", $0) }.joined()
      let partialPercent = bytes.enumerated().map { index, byte in
        index.isMultiple(of: 2) ? String(format: "%%%02X", byte) : String(UnicodeScalar(byte))
      }.joined()
      let base64 = Data(bytes).base64EncodedString()
      let base64URL = base64.replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
      let nestedPercent = percentUppercase.replacingOccurrences(of: "%", with: "%25")
      let percentWrappedBase64 = base64.utf8.map { String(format: "%%%02X", $0) }.joined()
      let percentWrappedBase64URL = base64URL.utf8.map { String(format: "%%%02X", $0) }.joined()
      let reflectedForms = Set([
        credential, percentUppercase, percentLowercase, partialPercent, nestedPercent,
        base64, base64.replacingOccurrences(of: "=", with: ""),
        base64URL, base64URL.replacingOccurrences(of: "=", with: ""),
        percentWrappedBase64, percentWrappedBase64URL,
      ])
      allReflectedForms.formUnion(reflectedForms)
      for provider in [RepositoryProvider.github, .gitlab] {
        for form in reflectedForms.sorted() {
          // Exercise each representation independently. Malformed neighboring
          // escapes must not disable detection of valid embedded encodings.
          let reflectedText = "%ZZ/" + form + "/%"
          let key = provider == .github ? "full_name" : "path_with_namespace"
          let permissions: [String: Any] =
            provider == .github
            ? ["push": true] : ["project_access": ["access_level": 30]]
          let data = try JSONSerialization.data(withJSONObject: [
            key: "owner/\(reflectedText)", "default_branch": "branch/\(reflectedText)",
            "permissions": permissions,
          ])
          let transport = SequencedRemoteRepositoryTransport(responses: [
            RemoteRepositoryTransportResponse(
              statusCode: 200, data: data,
              headers: [
                "X-OAuth-Scopes": "repo, \(reflectedText)",
                "X-Accepted-OAuth-Scopes": reflectedText,
              ])
          ])
          var profile =
            provider == .github ? githubProfileForDeletion() : gitLabProfileForDeletion()
          profile.id = UUID()
          var check = try await RemoteRepositoryPublishService(transport: transport)
            .checkAccess(profile: profile, token: credential)
          // Native workspace dates preserve whole seconds. Use an exact fixture
          // so round-trip equality tests evidence rather than date precision.
          check.checkedAt = Date(timeIntervalSince1970: 1_700_000_000)
          XCTAssertTrue(check.canRead)
          XCTAssertTrue(check.canWrite)
          let context = "provider=\(provider), reflection=\(form)"
          XCTAssertFalse(check.repositoryName.contains(form), context)
          XCTAssertFalse(check.defaultBranch?.contains(form) ?? false, context)
          XCTAssertNil(try encoder.encode(check).range(of: Data(form.utf8)), context)
          profiles.append(profile)
          checks[profile.id] = check
        }
      }
    }
    // Persist all cases together once, then prove that both actual cache
    // representations retain the sanitized evidence across the disk round trip.
    let activeProfile = try XCTUnwrap(profiles.first)
    let activeCheck = try XCTUnwrap(checks[activeProfile.id])
    let persistence = WorkbenchPersistence(fileURL: root.appendingPathComponent("workbench.json"))
    _ = try persistence.save(
      WorkbenchSnapshot(
        profiles: profiles, activeProfileID: activeProfile.id, drafts: [], releaseRecords: [],
        remoteRepositoryAccessCheck: activeCheck, remoteRepositoryAccessCheckByProfileID: checks))
    let persistedBytes = try Data(contentsOf: persistence.fileURL)
    let restored = try XCTUnwrap(persistence.load())
    XCTAssertEqual(restored.remoteRepositoryAccessCheck, activeCheck)
    XCTAssertEqual(restored.remoteRepositoryAccessCheckByProfileID, checks)
    for form in allReflectedForms.sorted() {
      XCTAssertNil(persistedBytes.range(of: Data(form.utf8)), "Persisted reflection: \(form)")
    }
  }

  func testCredentialSanitizationPreservesLegitimateProviderMetadataAndPermissions() async throws {
    // Preserve the original diagnostic spelling: safe percent sequences need
    // not become decoded Unicode or control characters during credential checks.
    let legitimateBranches = [
      "release/%ZZ-reviewed", "release/%61-other", "release/版本-😀",
      "release/%E7%89%88%E6%9C%AC-reviewed", "release/%00%0A%0D-reviewed",
    ]
    for provider in [RepositoryProvider.github, .gitlab] {
      for branch in legitimateBranches {
        let key = provider == .github ? "full_name" : "path_with_namespace"
        let permissions: [String: Any] =
          provider == .github
          ? ["push": true, "maintain": false, "admin": false]
          : ["project_access": ["access_level": 30]]
        let data = try JSONSerialization.data(withJSONObject: [
          key: "owner/ordinary-site", "default_branch": branch,
          "permissions": permissions,
        ])
        let transport = SequencedRemoteRepositoryTransport(responses: [
          RemoteRepositoryTransportResponse(
            statusCode: 200, data: data,
            headers: ["X-OAuth-Scopes": "repo, workflow", "X-Accepted-OAuth-Scopes": "repo"])
        ])
        let profile = provider == .github ? githubProfileForDeletion() : gitLabProfileForDeletion()
        let check = try await RemoteRepositoryPublishService(transport: transport)
          .checkAccess(profile: profile, token: "abc")
        XCTAssertEqual(check.repositoryName, "owner/ordinary-site")
        XCTAssertEqual(check.defaultBranch, branch)
        XCTAssertEqual(check.targetBranch, "main")
        XCTAssertTrue(check.canRead)
        XCTAssertTrue(check.canWrite)
        if provider == .github {
          XCTAssertEqual(
            check.permissionSummary,
            CoreL10n.format(
              "GitHub repository permissions: push=%@, maintain=%@, admin=%@; active=%@.",
              "true", "false", "false", "push"))
          XCTAssertEqual(
            check.tokenScopeSummary,
            CoreL10n.format("GitHub OAuth scopes: %@; accepted: %@.", "repo, workflow", "repo"))
        } else {
          XCTAssertEqual(
            check.permissionSummary,
            CoreL10n.format(
              "GitLab access level: project=%@ (%@), group=%@ (%@), effective=%@ (%@).",
              "30", "Developer", "0", "No access", "30", "Developer"))
          XCTAssertNil(check.tokenScopeSummary)
        }
      }
    }
  }

  func testConfiguredRepositoryIdentitySurvivesEncodedCredentialCollisionWithoutTrustingMismatch()
    async throws
  {
    for provider in [RepositoryProvider.github, .gitlab] {
      for repositoryName in ["YWJj", "%61%62%63"] {
        var profile = provider == .github ? githubProfileForDeletion() : gitLabProfileForDeletion()
        profile.repoOwner = "owner"
        profile.repoName = repositoryName
        let mismatchingRepository = "owner/unconfigured-\(repositoryName)"
        let key = provider == .github ? "full_name" : "path_with_namespace"
        let permissions: [String: Any] =
          provider == .github
          ? ["push": true] : ["project_access": ["access_level": 30]]
        let responses = try [profile.repositoryDisplayName, mismatchingRepository].map { identity in
          RemoteRepositoryTransportResponse(
            statusCode: 200,
            data: try JSONSerialization.data(withJSONObject: [
              key: identity, "default_branch": "main", "permissions": permissions,
            ]), headers: [:])
        }
        let transport = SequencedRemoteRepositoryTransport(responses: responses)
        let service = RemoteRepositoryPublishService(transport: transport)
        let matchingCheck = try await service.checkAccess(profile: profile, token: "abc")
        // Publish and preview consumers compare this identity with the configured
        // profile. A coincidental encoding must not disable a matching repository.
        XCTAssertEqual(matchingCheck.repositoryName, profile.repositoryDisplayName)
        XCTAssertTrue(matchingCheck.canWrite)
        let mismatchingCheck = try await service.checkAccess(profile: profile, token: "abc")
        // A configured identity cannot authorize substituting it for a different
        // remote identity that reflects an encoded credential.
        XCTAssertNotEqual(mismatchingCheck.repositoryName, profile.repositoryDisplayName)
        XCTAssertNotEqual(mismatchingCheck.repositoryName, mismatchingRepository)
        XCTAssertFalse(mismatchingCheck.repositoryName.contains(repositoryName))
        XCTAssertFalse(mismatchingCheck.repositoryName.contains("abc"))
      }
    }
  }

  func testGitLabNumericPermissionEvidenceCannotRetainOpaqueCredential() async throws {
    let opaqueValue = 1_234_567_890
    let credential = String(opaqueValue)
    let data = try JSONSerialization.data(withJSONObject: [
      "path_with_namespace": "group/site", "default_branch": "main",
      "permissions": ["project_access": ["access_level": opaqueValue]],
    ])
    let transport = SequencedRemoteRepositoryTransport(responses: [
      RemoteRepositoryTransportResponse(statusCode: 200, data: data, headers: [:])
    ])
    let check = try await RemoteRepositoryPublishService(transport: transport)
      .checkAccess(profile: gitLabProfileForDeletion(), token: credential)
    XCTAssertTrue(check.canWrite)
    XCTAssertFalse(
      String(decoding: try JSONEncoder().encode(check), as: UTF8.self).contains(credential))
  }

  func testScopeHeaderDropsFreeTextAndUnknownValuesWithoutChangingWriteEvidence() async throws {
    let transport = SequencedRemoteRepositoryTransport(responses: [
      response(
        json: #"{"full_name":"owner/site","default_branch":"main","permissions":{"push":true}}"#,
        headers: ["X-OAuth-Scopes": "repo, arbitrary-secret, workflow, repo, workflow\\nInjected"])
    ])
    let check = try await RemoteRepositoryPublishService(transport: transport)
      .checkAccess(profile: githubProfileForDeletion(), token: "fixture")
    XCTAssertEqual(
      check.tokenScopeSummary, CoreL10n.format("GitHub OAuth scopes: %@.", "repo, workflow"))
    XCTAssertTrue(check.canWrite)
  }

  func testAccessCheckReportsNormalizedGitLabAPIBaseURL() async throws {
    let transport = SequencedRemoteRepositoryTransport(responses: [
      response(
        json:
          #"{"path_with_namespace":"group/site","default_branch":"main","permissions":{"project_access":{"access_level":30}}}"#
      )
    ])
    let service = RemoteRepositoryPublishService(transport: transport)
    var profile = SiteProfile.defaultProfile
    profile.repositoryProvider = .gitlab
    profile.repositoryBaseURL = "https://gitlab.com"
    profile.repoOwner = "group"
    profile.repoName = "site"

    let check = try await service.checkAccess(profile: profile, token: "token")

    XCTAssertEqual(check.provider, .gitlab)
    XCTAssertEqual(check.repositoryName, "group/site")
    XCTAssertEqual(check.apiBaseURL, "https://gitlab.com/api/v4")
    XCTAssertEqual(check.defaultBranch, "main")
    XCTAssertEqual(check.targetBranch, "main")
    XCTAssertEqual(check.publishStrategy, .reviewRequest)
    XCTAssertTrue(check.canRead)
    XCTAssertTrue(check.canWrite)
    XCTAssertEqual(
      check.permissionSummary,
      CoreL10n.format(
        "GitLab access level: project=%@ (%@), group=%@ (%@), effective=%@ (%@).",
        "30",
        "Developer",
        "0",
        "No access",
        "30",
        "Developer"
      )
    )
    XCTAssertNil(check.tokenScopeSummary)
    XCTAssertTrue(check.minimumWritePermission.contains("Developer(30)"))
  }

  func testAccessCheckRejectsHTTPBaseURLBeforeSendingGitHubToken() async {
    let transport = SequencedRemoteRepositoryTransport(responses: [])
    let service = RemoteRepositoryPublishService(transport: transport)
    var profile = SiteProfile.defaultProfile
    profile.repositoryProvider = .github
    profile.repositoryBaseURL = "http://api.github.example"
    profile.repoOwner = "owner"
    profile.repoName = "site"

    do {
      _ = try await service.checkAccess(profile: profile, token: "secret-token")
      XCTFail("Expected an insecure base URL error")
    } catch {
      XCTAssertEqual(
        error as? RemoteRepositoryPublishError,
        .insecureBaseURL
      )
      XCTAssertTrue(error.localizedDescription.contains("HTTPS"))
    }

    let requests = await transport.capturedRequests()
    XCTAssertTrue(requests.isEmpty)
  }

  func testAccessCheckRejectsHTTPBaseURLBeforeSendingGitLabToken() async {
    let transport = SequencedRemoteRepositoryTransport(responses: [])
    let service = RemoteRepositoryPublishService(transport: transport)
    var profile = SiteProfile.defaultProfile
    profile.repositoryProvider = .gitlab
    profile.repositoryBaseURL = "http://gitlab.example"
    profile.repoOwner = "group"
    profile.repoName = "site"

    do {
      _ = try await service.checkAccess(profile: profile, token: "secret-token")
      XCTFail("Expected an insecure base URL error")
    } catch {
      XCTAssertEqual(
        error as? RemoteRepositoryPublishError,
        .insecureBaseURL
      )
      XCTAssertTrue(error.localizedDescription.contains("发送 Token"))
    }

    let requests = await transport.capturedRequests()
    XCTAssertTrue(requests.isEmpty)
  }

  func testAccessCheckRejectsCredentialedQueryAndFragmentBaseURLs() async {
    let transport = SequencedRemoteRepositoryTransport(responses: [])
    let service = RemoteRepositoryPublishService(transport: transport)
    let insecureURLs = [
      "https://user:password@api.example.com",
      "https://api.example.com?redirect=https://other.example",
      "https://api.example.com#fragment",
    ]

    for baseURL in insecureURLs {
      var profile = SiteProfile.defaultProfile
      profile.repositoryBaseURL = baseURL
      profile.repoOwner = "owner"
      profile.repoName = "site"
      do {
        _ = try await service.checkAccess(profile: profile, token: "secret-token")
        XCTFail("Expected insecure base URL rejection")
      } catch {
        XCTAssertEqual(error as? RemoteRepositoryPublishError, .insecureBaseURL)
        XCTAssertFalse(error.localizedDescription.contains("password"))
      }
    }

    let requests = await transport.capturedRequests()
    XCTAssertTrue(requests.isEmpty)
  }

  func testAccessCheckDecodesLegacyPayloadWithoutPermissionDiagnostics() throws {
    let data = """
      {
        "provider": "github",
        "repositoryName": "owner/site",
        "apiBaseURL": "https://api.github.com",
        "defaultBranch": "main",
        "canRead": true,
        "canWrite": false,
        "message": "GitHub Token 可读取仓库，但未确认写入权限。"
      }
      """.data(using: .utf8)!

    let check = try JSONDecoder().decode(RemoteRepositoryAccessCheck.self, from: data)

    XCTAssertEqual(check.repositoryName, "owner/site")
    XCTAssertFalse(check.canWrite)
    XCTAssertEqual(check.permissionSummary, CoreL10n.text("未确认写入权限。"))
    XCTAssertEqual(check.minimumWritePermission, CoreL10n.text("需要仓库写入权限。"))
    XCTAssertNil(check.tokenScopeSummary)
    XCTAssertNil(check.checkedAt)
    XCTAssertFalse(check.isFresh())
  }

  func testRemoteAPIHTTPErrorDescriptionsIncludeActionableTokenAndPermissionGuidance() async throws
  {
    let githubTransport = SequencedRemoteRepositoryTransport(responses: [
      response(
        statusCode: 403,
        json:
          #"{"message":"Resource not accessible by personal access token","documentation_url":"https://docs.github.com/rest"}"#
      )
    ])
    let githubService = RemoteRepositoryPublishService(transport: githubTransport)
    var githubProfile = SiteProfile.defaultProfile
    githubProfile.repositoryProvider = .github
    githubProfile.repoOwner = "owner"
    githubProfile.repoName = "site"

    do {
      _ = try await githubService.checkAccess(profile: githubProfile, token: "github-token")
      XCTFail("Expected GitHub permission failure")
    } catch {
      let message = error.localizedDescription
      XCTAssertTrue(message.contains("HTTP 403"))
      XCTAssertTrue(message.contains("Contents: Read and write"))
      XCTAssertTrue(message.contains("Resource not accessible by personal access token"))
      XCTAssertTrue(message.contains("https://docs.github.com/rest"))
    }

    let gitLabTransport = SequencedRemoteRepositoryTransport(responses: [
      response(statusCode: 401, json: #"{"message":"401 Unauthorized"}"#)
    ])
    let gitLabService = RemoteRepositoryPublishService(transport: gitLabTransport)
    var gitLabProfile = SiteProfile.defaultProfile
    gitLabProfile.repositoryProvider = .gitlab
    gitLabProfile.repositoryBaseURL = "https://gitlab.com"
    gitLabProfile.repoOwner = "group"
    gitLabProfile.repoName = "site"

    do {
      _ = try await gitLabService.checkAccess(profile: gitLabProfile, token: "gitlab-token")
      XCTFail("Expected GitLab token failure")
    } catch {
      let message = error.localizedDescription
      XCTAssertTrue(message.contains("HTTP 401"))
      XCTAssertTrue(message.contains("GitHub/GitLab"))
      XCTAssertTrue(message.contains("401 Unauthorized"))
    }
  }

  func testRemoteAPIHTTPErrorBodyIsBoundedAndRedactsRequestToken() async {
    let token = "github-super-secret-token-123456789"
    let body =
      #"{"message":"Bearer \#(token)","token":"\#(token)","detail":""#
      + String(repeating: "x", count: 4_000)
      + #""}"#
    let transport = SequencedRemoteRepositoryTransport(responses: [
      response(statusCode: 500, json: body)
    ])
    let service = RemoteRepositoryPublishService(transport: transport)
    var profile = SiteProfile.defaultProfile
    profile.repositoryProvider = .github
    profile.repoOwner = "owner"
    profile.repoName = "site"

    do {
      _ = try await service.checkAccess(profile: profile, token: token)
      XCTFail("Expected sanitized remote API failure")
    } catch let error as RemoteRepositoryPublishError {
      guard case .httpStatus(500, let sanitizedBody) = error else {
        XCTFail("Expected HTTP failure, got \(error)")
        return
      }
      XCTAssertFalse(sanitizedBody.contains(token))
      XCTAssertTrue(sanitizedBody.contains("[REDACTED]"))
      XCTAssertTrue(sanitizedBody.contains("远端响应已截断"))
      XCTAssertLessThan(sanitizedBody.count, 2_100)
    } catch {
      XCTFail("Expected RemoteRepositoryPublishError, got \(error)")
    }
  }

  func testCreatesGitHubUserRepositoryWhenOwnerMatchesTokenUser() async throws {
    let transport = SequencedRemoteRepositoryTransport(responses: [
      response(json: #"{"login":"owner"}"#),
      response(
        json:
          #"{"full_name":"owner/site","default_branch":"main","ssh_url":"git@github.com:owner/site.git","clone_url":"https://github.com/owner/site.git","html_url":"https://github.com/owner/site","private":false}"#
      ),
    ])
    let service = RemoteRepositoryPublishService(transport: transport)
    var profile = SiteProfile.defaultProfile
    profile.repoOwner = "owner"
    profile.repoName = "site"
    profile.name = "Personal Site"

    let result = try await service.createRepository(
      profile: profile,
      token: "github-token",
      privateRepository: false
    )

    XCTAssertEqual(result.provider, .github)
    XCTAssertEqual(result.repositoryName, "owner/site")
    XCTAssertEqual(result.defaultBranch, "main")
    XCTAssertEqual(result.sshURL, "git@github.com:owner/site.git")
    XCTAssertEqual(result.htmlURL, "https://github.com/owner/site")
    XCTAssertFalse(result.privateRepository)

    let requests = await transport.capturedRequests()
    XCTAssertEqual(requests.map(\.httpMethod), ["GET", "POST"])
    XCTAssertEqual(requests[0].url?.path, "/user")
    XCTAssertEqual(requests[1].url?.path, "/user/repos")
    XCTAssertEqual(requests[1].value(forHTTPHeaderField: "Authorization"), "Bearer github-token")

    let body = try jsonBody(requests[1])
    XCTAssertEqual(body["name"] as? String, "site")
    XCTAssertEqual(body["description"] as? String, "Personal Site")
    XCTAssertEqual(body["private"] as? Bool, false)
    XCTAssertEqual(body["auto_init"] as? Bool, false)
  }

  func testCreatesGitHubOrganizationRepositoryAsPrivateByDefault() async throws {
    let transport = SequencedRemoteRepositoryTransport(responses: [
      response(json: #"{"login":"me"}"#),
      response(
        json:
          #"{"full_name":"org/site","ssh_url":"git@github.com:org/site.git","clone_url":"https://github.com/org/site.git","html_url":"https://github.com/org/site","private":true}"#
      ),
    ])
    let service = RemoteRepositoryPublishService(transport: transport)
    var profile = SiteProfile.defaultProfile
    profile.repoOwner = "org"
    profile.repoName = "site"

    let result = try await service.createRepository(
      profile: profile,
      token: "github-token"
    )

    XCTAssertEqual(result.repositoryName, "org/site")
    XCTAssertEqual(result.sshURL, "git@github.com:org/site.git")
    XCTAssertTrue(result.privateRepository)

    let requests = await transport.capturedRequests()
    XCTAssertEqual(requests.map(\.httpMethod), ["GET", "POST"])
    XCTAssertEqual(requests[0].url?.path, "/user")
    XCTAssertEqual(requests[1].url?.path, "/orgs/org/repos")
    let body = try jsonBody(requests[1])
    XCTAssertEqual(body["name"] as? String, "site")
    XCTAssertEqual(body["private"] as? Bool, true)
  }

  func testCreatesGitLabGroupProject() async throws {
    let transport = SequencedRemoteRepositoryTransport(responses: [
      response(json: #"{"id":42,"full_path":"group/subgroup"}"#),
      response(
        json:
          #"{"path_with_namespace":"group/subgroup/site","default_branch":"main","ssh_url_to_repo":"git@gitlab.com:group/subgroup/site.git","http_url_to_repo":"https://gitlab.com/group/subgroup/site.git","web_url":"https://gitlab.com/group/subgroup/site","visibility":"private"}"#
      ),
    ])
    let service = RemoteRepositoryPublishService(transport: transport)
    var profile = SiteProfile.defaultProfile
    profile.repositoryProvider = .gitlab
    profile.repositoryBaseURL = "https://gitlab.com"
    profile.repoOwner = "group/subgroup"
    profile.repoName = "site"
    profile.name = "Personal Site"

    let result = try await service.createRepository(
      profile: profile,
      token: "gitlab-token",
      privateRepository: true
    )

    XCTAssertEqual(result.provider, .gitlab)
    XCTAssertEqual(result.repositoryName, "group/subgroup/site")
    XCTAssertEqual(result.defaultBranch, "main")
    XCTAssertEqual(result.sshURL, "git@gitlab.com:group/subgroup/site.git")
    XCTAssertEqual(result.cloneURL, "https://gitlab.com/group/subgroup/site.git")
    XCTAssertEqual(result.htmlURL, "https://gitlab.com/group/subgroup/site")
    XCTAssertTrue(result.privateRepository)

    let requests = await transport.capturedRequests()
    XCTAssertEqual(requests.map(\.httpMethod), ["GET", "POST"])
    XCTAssertEqual(percentEncodedPath(requests[0].url), "/api/v4/groups/group%2Fsubgroup")
    XCTAssertEqual(percentEncodedPath(requests[1].url), "/api/v4/projects")
    XCTAssertEqual(requests[1].value(forHTTPHeaderField: "PRIVATE-TOKEN"), "gitlab-token")

    let body = try jsonBody(requests[1])
    XCTAssertEqual(body["name"] as? String, "site")
    XCTAssertEqual(body["path"] as? String, "site")
    XCTAssertEqual(body["description"] as? String, "Personal Site")
    XCTAssertEqual(body["visibility"] as? String, "private")
    XCTAssertEqual(body["namespace_id"] as? Int, 42)
    XCTAssertEqual(body["initialize_with_readme"] as? Bool, false)
  }

  func testCreateRepositoryRequiresRepositoryName() async throws {
    let service = RemoteRepositoryPublishService(
      transport: SequencedRemoteRepositoryTransport(responses: [])
    )
    var profile = SiteProfile.defaultProfile
    profile.repoOwner = "owner"
    profile.repoName = " "

    do {
      _ = try await service.createRepository(profile: profile, token: "github-token")
      XCTFail("Expected missing repository name error")
    } catch let error as RemoteRepositoryPublishError {
      XCTAssertEqual(error, .missingRepositoryName)
    }
  }

}
