import Foundation
import XCTest

@testable import PublishingGitCore

final class GitCommandRunnerEnvironmentBoundaryTests: XCTestCase {
  func testInheritedRepositorySelectorsCannotOverrideInspectedMetadata() {
    let inherited = [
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

  func testCanonicalParentIsTheGitDiscoveryCeiling() {
    let root = URL(fileURLWithPath: "/tmp/selected-site", isDirectory: true)
    let environment = GitCommandRunner.isolatedGitEnvironment(rootURL: root)
    // Git skips a ceiling equal to its starting directory; stop before inspecting its parent.
    XCTAssertEqual(
      environment["GIT_CEILING_DIRECTORIES"],
      root.resolvingSymlinksInPath().deletingLastPathComponent().path)
    XCTAssertEqual(environment["GIT_DISCOVERY_ACROSS_FILESYSTEM"], "0")
  }
}
