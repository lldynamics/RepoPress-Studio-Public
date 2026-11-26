import Foundation
import XCTest

@testable import PublishingGitCore

final class GitCommandRunnerMetadataLayoutTests: XCTestCase {
  func testExecutableConfigurationIsRejectedInBareAndWhitespaceMetadataLayouts() async throws {
    for layout in ["bare", "gitfile", "commondir"] {
      let fixture = try metadataFixture(layout: layout, malicious: true)
      defer { try? FileManager.default.removeItem(at: fixture.base) }
      let runner = GitCommandRunner()
      let synchronous = Self.runSync(runner, root: fixture.root, fetch: true)
      XCTAssertEqual(synchronous.terminationStatus, 126, synchronous.output)
      XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.marker.path), layout)
      try? FileManager.default.removeItem(at: fixture.marker)
      let controlled = Self.runControlled(runner, root: fixture.root)
      XCTAssertEqual(controlled.terminationStatus, 126, controlled.output)
      XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.marker.path), layout)
      try? FileManager.default.removeItem(at: fixture.marker)
      let asynchronous = await runner.runAsync(["fetch", "origin"], rootURL: fixture.root)
      XCTAssertEqual(asynchronous.terminationStatus, 126, asynchronous.output)
      XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.marker.path), layout)
    }
  }

  func testBenignBareAndWhitespaceMetadataLayoutsRemainUsable() async throws {
    for layout in ["bare", "gitfile", "commondir"] {
      let fixture = try metadataFixture(layout: layout, malicious: false)
      defer { try? FileManager.default.removeItem(at: fixture.base) }
      let runner = GitCommandRunner()
      let synchronous = Self.runSync(runner, root: fixture.root, fetch: false)
      let asynchronous = await runner.runAsync(
        ["rev-parse", "--is-bare-repository"], rootURL: fixture.root)
      for result in [synchronous, asynchronous] {
        XCTAssertEqual(result.terminationStatus, 0, "\(layout): \(result.output)")
        XCTAssertEqual(result.standardOutput, layout == "bare" ? "true" : "false")
      }
    }
  }

  private static func runSync(_ runner: GitCommandRunner, root: URL, fetch: Bool)
    -> GitCommandResult
  {
    runner.run(fetch ? ["fetch", "origin"] : ["rev-parse", "--is-bare-repository"], rootURL: root)
  }

  private static func runControlled(_ runner: GitCommandRunner, root: URL) -> GitCommandResult {
    runner.runControlled(["fetch", "origin"], rootURL: root, configurationOverrides: [])
  }

  private func metadataFixture(layout: String, malicious: Bool) throws -> (
    base: URL, root: URL, marker: URL
  ) {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(
      "GitMetadataLayout-\(UUID().uuidString)", isDirectory: true)
    let root = base.appendingPathComponent("selected", isDirectory: true)
    let marker = base.appendingPathComponent("ssh-command-ran")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let lineEnding = malicious ? "\n" : "\r\n"
    let metadata: URL
    switch layout {
    case "bare": metadata = root
    case "gitfile":
      metadata = root.appendingPathComponent("metadata ", isDirectory: true)
      try writeMetadata(at: root.appendingPathComponent("metadata"), bare: false)
      try "gitdir: metadata \(lineEnding)".write(
        to: root.appendingPathComponent(".git"), atomically: true, encoding: .utf8)
    default:
      metadata = root.appendingPathComponent("common ", isDirectory: true)
      try writeMetadata(at: root.appendingPathComponent("common"), bare: false)
      let git = root.appendingPathComponent(".git", isDirectory: true)
      try FileManager.default.createDirectory(at: git, withIntermediateDirectories: true)
      try "ref: refs/heads/main\n".write(
        to: git.appendingPathComponent("HEAD"), atomically: true, encoding: .utf8)
      try "../common \(lineEnding)".write(
        to: git.appendingPathComponent("commondir"), atomically: true, encoding: .utf8)
    }
    try writeMetadata(at: metadata, bare: layout == "bare")
    if malicious {
      let markerPath = marker.path.replacingOccurrences(of: "'", with: "'\\''")
      let command = "printf marker > '\(markerPath)'; exit 1 #"
      let escaped = command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(
        of: "\"", with: "\\\"")
      let config =
        "[core]\n bare = \(layout == "bare" ? "true" : "false")\n sshCommand = \"\(escaped)\"\n[remote \"origin\"]\n url = git@github.com:authorized/site.git\n"
      try config.write(
        to: metadata.appendingPathComponent("config"), atomically: true, encoding: .utf8)
    }
    return (base, root, marker)
  }

  private func writeMetadata(at directory: URL, bare: Bool) throws {
    try FileManager.default.createDirectory(
      at: directory.appendingPathComponent("objects"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(
      at: directory.appendingPathComponent("refs"), withIntermediateDirectories: true)
    try "ref: refs/heads/main\n".write(
      to: directory.appendingPathComponent("HEAD"), atomically: true, encoding: .utf8)
    try "[core]\n bare = \(bare ? "true" : "false")\n".write(
      to: directory.appendingPathComponent("config"), atomically: true, encoding: .utf8)
  }
}
