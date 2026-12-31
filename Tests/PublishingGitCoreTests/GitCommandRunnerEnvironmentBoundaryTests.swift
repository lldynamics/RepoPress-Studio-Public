import Foundation
import XCTest

@testable import PublishingGitCore

final class GitCommandRunnerEnvironmentBoundaryTests: XCTestCase {
  func testInheritedRepositorySelectorsCannotOverrideInspectedMetadata() {
    let inherited = [
      "GIT_EXTERNAL_DIFF": "fixture", "GIT_EXEC_PATH": "fixture", "GIT_PROXY_COMMAND": "fixture",
      "GIT_TEMPLATE_DIR": "fixture", "GIT_ATTR_SOURCE": "fixture", "DYLD_LIBRARY_PATH": "fixture",
      "LD_PRELOAD": "fixture", "GIT_ASKPASS": "fixture", "SSH_ASKPASS": "fixture",
      "GIT_DIR": "/foreign", "GIT_COMMON_DIR": "/foreign-common",
      "GIT_WORK_TREE": "/foreign-worktree", "GIT_CONFIG_GLOBAL": "/foreign-config",
      "GIT_CONFIG_PARAMETERS": "unsafe", "GIT_CONFIG_KEY_9": "core.sshCommand",
      "GIT_CONFIG_VALUE_9": "unsafe", "GIT_INDEX_FILE": "/foreign-index",
      "SSH_AUTH_SOCK": "/trusted-agent", "GIT_SSH_COMMAND": "ssh -F trusted-config",
      "HOME": "/trusted-home",
    ]
    let result = GitCommandRunner.sanitizedInheritedGitEnvironment(inherited)
    XCTAssertEqual(
      result,
      [
        "SSH_AUTH_SOCK": "/trusted-agent",
        "GIT_SSH_COMMAND": "ssh -F trusted-config", "HOME": "/trusted-home",
      ])
  }

  func testCommandAndSCPDiagnosticsHideEntireCredentials() {
    let output = GitCommandRunner.redactedCommandDescription([
      "-c", "http.extraHeader=X-Key: sensitive-value", "-chttp.extraHeader=fixture-two",
      "fetch", "author:one@two@host.example:team/repo",
    ])
    XCTAssertTrue(output.contains("host.example:team/repo"))
    for secret in ["author", "one@", "two@", "sensitive-value", "fixture-two"] {
      XCTAssertFalse(output.contains(secret))
    }
  }

  func testCanonicalParentIsTheGitDiscoveryCeiling() {
    let root = URL(fileURLWithPath: "/tmp/selected-site", isDirectory: true)
    let environment = GitCommandRunner.isolatedGitEnvironment(rootURL: root)
    // Git skips a ceiling equal to its starting directory; stop before inspecting its parent.
    XCTAssertEqual(
      environment["GIT_CEILING_DIRECTORIES"],
      root.resolvingSymlinksInPath().deletingLastPathComponent().path)
    XCTAssertEqual(environment["GIT_DISCOVERY_ACROSS_FILESYSTEM"], "0")
  }

  func testIsolatedEnvironmentEnforcesProxySslVerifyAndCLocale() throws {
    let root = URL(fileURLWithPath: "/tmp/selected-site", isDirectory: true)
    let environment = GitCommandRunner.isolatedGitEnvironment(rootURL: root)
    XCTAssertEqual(environment["LC_ALL"], "C")
    let count = try XCTUnwrap(environment["GIT_CONFIG_COUNT"].flatMap(Int.init))
    XCTAssertGreaterThanOrEqual(count, 12)

    var configured: [String: String] = [:]
    for index in 0..<count {
      let key = try XCTUnwrap(environment["GIT_CONFIG_KEY_\(index)"])
      let value = try XCTUnwrap(environment["GIT_CONFIG_VALUE_\(index)"])
      configured[key] = value
    }
    XCTAssertEqual(configured["http.proxy"], "")
    XCTAssertEqual(configured["https.proxy"], "")
    XCTAssertEqual(configured["http.sslVerify"], "true")
  }
}
