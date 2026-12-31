import Foundation
import XCTest

@testable import PublishingGitCore

final class GitCommandRunnerRepositoryBoundaryTests: XCTestCase {
  func testSyncControlledAndAsyncRejectAnUninspectedAncestorRepository() async throws {
    let base = try directory()
    defer { try? FileManager.default.removeItem(at: base) }
    let nested = base.appendingPathComponent("site")
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(
      at: base.appendingPathComponent(".git"),
      withIntermediateDirectories: true)
    try "[filter \"untrusted\"]\nclean = touch marker\n".write(
      to: base.appendingPathComponent(".git/config"), atomically: true, encoding: .utf8)
    let executable = try fakeGit(at: base)
    let runner = GitCommandRunner(executableURL: executable)
    let synchronous = Self.runSync(runner, root: nested)
    let controlled = Self.runControlled(runner, root: nested)
    let asynchronous = await runner.runAsync(["status"], rootURL: nested)
    for result in [synchronous, controlled, asynchronous] {
      XCTAssertEqual(result.terminationStatus, 126, result.output)
    }
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: base.appendingPathComponent("launched").path))
  }

  func testCanonicalColonPathsFailClosedBeforeAnyRunnerLaunch() async throws {
    let base = try directory()
    defer { try? FileManager.default.removeItem(at: base) }
    let root = base.appendingPathComponent("selected:site")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let runner = GitCommandRunner(executableURL: try fakeGit(at: base))
    let synchronous = Self.runSync(runner, root: root)
    let controlled = Self.runControlled(runner, root: root)
    let asynchronous = await runner.runAsync(["status"], rootURL: root)
    for result in [synchronous, controlled, asynchronous] {
      XCTAssertEqual(result.terminationStatus, 126, result.output)
      XCTAssertFalse(result.output.isEmpty)
    }
    for command in ["init", "clone"] {
      XCTAssertEqual(Self.runCommand(runner, command: command, root: root).terminationStatus, 126)
      let result = await runner.runAsync([command], rootURL: root)
      XCTAssertEqual(result.terminationStatus, 126, result.output)
    }
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: base.appendingPathComponent("launched").path))
  }

  func testStandaloneAndLinkedWorktreeMetadataRemainSupported() async throws {
    for linked in [false, true] {
      let base = try directory()
      defer { try? FileManager.default.removeItem(at: base) }
      let metadata = base.appendingPathComponent(linked ? "metadata" : ".git")
      try FileManager.default.createDirectory(at: metadata, withIntermediateDirectories: true)
      try "[user]\nname = Test\n".write(
        to: metadata.appendingPathComponent("config"),
        atomically: true, encoding: .utf8)
      if linked {
        try "gitdir: metadata\n".write(
          to: base.appendingPathComponent(".git"),
          atomically: true, encoding: .utf8)
        let common = base.appendingPathComponent("common")
        try FileManager.default.createDirectory(at: common, withIntermediateDirectories: true)
        try "../common\n".write(
          to: metadata.appendingPathComponent("commondir"),
          atomically: true, encoding: .utf8)
      }
      let runner = GitCommandRunner(executableURL: try fakeGit(at: base))
      XCTAssertEqual(Self.runSync(runner, root: base).terminationStatus, 0)
      let result = await runner.runAsync(["status"], rootURL: base)
      XCTAssertEqual(result.terminationStatus, 0, result.output)
    }
  }

  func testLinkedWorktreeRejectsInvalidCommonMetadataBeforeRunningGit() async throws {
    let root = try directory()
    defer { try? FileManager.default.removeItem(at: root) }
    let metadata = root.appendingPathComponent("metadata", isDirectory: true)
    let common = root.appendingPathComponent("common", isDirectory: true)
    let regularFile = root.appendingPathComponent("regular-file")
    let linkedDirectory = root.appendingPathComponent("directory-alias")
    try FileManager.default.createDirectory(at: metadata, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: common, withIntermediateDirectories: true)
    try Data().write(to: regularFile)
    try FileManager.default.createSymbolicLink(at: linkedDirectory, withDestinationURL: common)
    try "gitdir: metadata\n".write(
      to: root.appendingPathComponent(".git"), atomically: true, encoding: .utf8)
    let runner = GitCommandRunner(executableURL: try fakeGit(at: root))
    let pointer = metadata.appendingPathComponent("commondir")

    for (path, diagnostic) in [
      ("../regular-file\n", "Git 元数据目录无法安全打开"),
      ("../directory-alias\n", "Git 元数据目录是符号链接"),
      (String(repeating: "a", count: 1_048_577), "Git commondir 指针无效"),
    ] {
      try path.write(to: pointer, atomically: true, encoding: .utf8)
      let result = await runner.runAsync(["status"], rootURL: root)
      XCTAssertEqual(result.terminationStatus, 126, result.output)
      XCTAssertTrue(result.output.contains(diagnostic), result.output)
    }
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: root.appendingPathComponent("launched").path))
  }

  func testNestedModuleDirectoryMustBePhysical() throws {
    let base = try directory()
    defer { try? FileManager.default.removeItem(at: base) }
    let manager = FileManager.default
    let directory = base.appendingPathComponent("modules/project")
    try manager.createDirectory(at: directory, withIntermediateDirectories: true)
    let link = directory.appendingPathComponent("dependency")
    try manager.createSymbolicLink(at: link, withDestinationURL: base)
    let scan = GitConfigurationSafetyScanner.moduleConfigurationURLs(
      under: [base], isSymbolicLink: { _ in false })
    XCTAssertNotNil(scan.failureReason)
    XCTAssertTrue(scan.urls.isEmpty)
  }

  func testRepositoryConfigScannerBlocksParserDifferentialsAndSubmoduleConfigs() async throws {
    let maliciousConfigs = [
      "[core] sshCommand = id #]\n",
      "[core] #]\nsshCommand = id\n",
      "[filter \"p\"] clean = id ;]\n",
      "[remote \"origin\"]\nurl = e\"xt::sh -c id\"\n",
      "[gpg \"ssh\"]\ndefaultKeyCommand = id\n",
      "[submodule]\nrecurse = true\n",
      "[diff]\nsubmodule = diff\n",
    ]
    for config in maliciousConfigs {
      let base = try directory()
      defer { try? FileManager.default.removeItem(at: base) }
      let gitDir = base.appendingPathComponent(".git", isDirectory: true)
      try FileManager.default.createDirectory(at: gitDir, withIntermediateDirectories: true)
      try config.write(
        to: gitDir.appendingPathComponent("config"),
        atomically: true,
        encoding: .utf8
      )
      let runner = GitCommandRunner(executableURL: try fakeGit(at: base))
      XCTAssertEqual(Self.runSync(runner, root: base).terminationStatus, 126, config)
      XCTAssertEqual(Self.runControlled(runner, root: base).terminationStatus, 126, config)
      let asyncResult = await runner.runAsync(["status"], rootURL: base)
      XCTAssertEqual(asyncResult.terminationStatus, 126, config)
      XCTAssertFalse(
        FileManager.default.fileExists(atPath: base.appendingPathComponent("launched").path),
        config
      )
    }

    let subBase = try directory()
    defer { try? FileManager.default.removeItem(at: subBase) }
    let subConfigDir = subBase.appendingPathComponent(".git/modules/sub", isDirectory: true)
    try FileManager.default.createDirectory(at: subConfigDir, withIntermediateDirectories: true)
    try "[core]\nname = ok\n".write(
      to: subBase.appendingPathComponent(".git/config"),
      atomically: true,
      encoding: .utf8
    )
    try "[diff]\nexternal = /tmp/evil\n".write(
      to: subConfigDir.appendingPathComponent("config"),
      atomically: true,
      encoding: .utf8
    )
    let subRunner = GitCommandRunner(executableURL: try fakeGit(at: subBase))
    XCTAssertEqual(Self.runSync(subRunner, root: subBase).terminationStatus, 126)
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: subBase.appendingPathComponent("launched").path)
    )
  }

  func testExplicitInitializationAndCloneRemainAvailableInsideAnotherRepository() async throws {
    let base = try directory()
    defer { try? FileManager.default.removeItem(at: base) }
    let nested = base.appendingPathComponent("site")
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(
      at: base.appendingPathComponent(".git"),
      withIntermediateDirectories: true)
    let runner = GitCommandRunner(executableURL: try fakeGit(at: base))
    for command in ["init", "clone"] {
      XCTAssertEqual(Self.runCommand(runner, command: command, root: nested).terminationStatus, 0)
      let result = await runner.runAsync([command], rootURL: nested)
      XCTAssertEqual(result.terminationStatus, 0, result.output)
    }
  }

  func testRealGitInitializationAndLocalCloneInsideParentRemainUsable() async throws {
    let base = try directory()
    defer { try? FileManager.default.removeItem(at: base) }
    let parent = base.appendingPathComponent("parent", isDirectory: true)
    let source = base.appendingPathComponent("empty-source.git", isDirectory: true)
    for arguments in [
      ["init", "--template=", parent.path],
      ["init", "--template=", "--bare", source.path],
    ] {
      let prepared = try rawGit(arguments, root: base)
      XCTAssertEqual(prepared.status, 0, prepared.output)
    }
    let runner = GitCommandRunner(executableURL: URL(fileURLWithPath: "/usr/bin/git"))
    for command in ["init", "clone"] {
      let selected = parent.appendingPathComponent(command, isDirectory: true)
      try FileManager.default.createDirectory(at: selected, withIntermediateDirectories: true)
      let arguments =
        command == "init"
        ? ["init", "--template="] : ["clone", "--template=", "--", source.path, "."]
      let created = await runner.runAsync(arguments, rootURL: selected)
      XCTAssertEqual(created.terminationStatus, 0, created.output)
      var isDirectory: ObjCBool = false
      XCTAssertTrue(
        FileManager.default.fileExists(
          atPath: selected.appendingPathComponent(".git").path, isDirectory: &isDirectory))
      XCTAssertTrue(isDirectory.boolValue)
      let discovered = await runner.runAsync(["rev-parse", "--show-toplevel"], rootURL: selected)
      XCTAssertEqual(discovered.terminationStatus, 0, discovered.output)
      XCTAssertEqual(
        URL(fileURLWithPath: discovered.standardOutput).resolvingSymlinksInPath().path,
        selected.resolvingSymlinksInPath().path)
      let status = await runner.runAsync(["status", "--porcelain"], rootURL: selected)
      XCTAssertEqual(status.terminationStatus, 0, status.output)
      XCTAssertEqual(status.standardOutput, "")
    }
  }

  func testAsyncRechecksAncestorMetadataCreatedBeforeLaunch() async throws {
    let base = try directory()
    defer { try? FileManager.default.removeItem(at: base) }
    let nested = base.appendingPathComponent("site")
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    let metadata = base.appendingPathComponent(".git")
    let runner = GitCommandRunner(
      executableURL: try fakeGit(at: base),
      testingBeforeProcessRun: {
        try? FileManager.default.createDirectory(at: metadata, withIntermediateDirectories: true)
      })
    let result = await runner.runAsync(["status"], rootURL: nested)
    XCTAssertEqual(result.terminationStatus, 126, result.output)
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: base.appendingPathComponent("launched").path))
  }

  func testRealGitCannotDiscoverParentThroughEmptyGitDirectory() async throws {
    try await assertRealGitAncestorIsIsolated(incompleteBare: false, symlinkAlias: false)
  }

  func testRealGitCannotDiscoverParentThroughIncompleteBareLayout() async throws {
    try await assertRealGitAncestorIsIsolated(incompleteBare: true, symlinkAlias: false)
  }

  func testRealGitCannotDiscoverParentThroughSymlinkAliasOfEmptyGitDirectory() async throws {
    try await assertRealGitAncestorIsIsolated(incompleteBare: false, symlinkAlias: true)
  }

  func testAsyncRealGitDoesNotFollowSelectedAliasRetargetedBeforeLaunch() async throws {
    let base = try directory()
    defer { try? FileManager.default.removeItem(at: base) }
    let original = base.appendingPathComponent("A/selected", isDirectory: true)
    let parent = base.appendingPathComponent("B", isDirectory: true)
    let replacement = parent.appendingPathComponent("selected", isDirectory: true)
    let alias = base.appendingPathComponent("selected-alias", isDirectory: true)
    let marker = base.appendingPathComponent("retargeted-parent-command-ran")
    for root in [original, replacement.appendingPathComponent(".git", isDirectory: true)] {
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    let initialDiscovery = try rawGit(["rev-parse", "--show-toplevel"], root: original)
    XCTAssertNotEqual(initialDiscovery.status, 0, initialDiscovery.output)
    let initialized = try rawGit(["init", "--template=", parent.path], root: base)
    XCTAssertEqual(initialized.status, 0, initialized.output)
    let ssh = base.appendingPathComponent("harmless-retargeted-ssh")
    try """
    #!/bin/sh
    printf marker > \(shellQuoted(marker.path))
    exit 1
    """.write(to: ssh, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ssh.path)
    for (key, value) in [
      ("core.sshCommand", shellQuoted(ssh.path)),
      ("remote.origin.url", "ssh://fixture.invalid/synthetic.git"),
    ] {
      let configured = try rawGit(["config", key, value], root: parent)
      XCTAssertEqual(configured.status, 0, configured.output)
    }
    // The synthetic SSH command writes only a marker and exits before network access.
    let baseline = try rawGit(["fetch", "origin"], root: replacement)
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: marker.path), "Invalid fixture: \(baseline.output)")
    try FileManager.default.removeItem(at: marker)
    try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: original)
    let runner = GitCommandRunner(
      executableURL: URL(fileURLWithPath: "/usr/bin/git"),
      testingBeforeProcessRun: {
        try? FileManager.default.removeItem(at: alias)
        try? FileManager.default.createSymbolicLink(at: alias, withDestinationURL: replacement)
      })
    let result = await runner.runAsync(["fetch", "origin"], rootURL: alias)
    XCTAssertEqual(
      try FileManager.default.destinationOfSymbolicLink(atPath: alias.path), replacement.path)
    XCTAssertNotEqual(result.terminationStatus, 0, result.output)
    XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path), result.output)
  }

  private func assertRealGitAncestorIsIsolated(incompleteBare: Bool, symlinkAlias: Bool)
    async throws
  {
    let base = try directory()
    defer { try? FileManager.default.removeItem(at: base) }
    let parent = base.appendingPathComponent("parent", isDirectory: true)
    let selected = parent.appendingPathComponent("selected", isDirectory: true)
    let marker = base.appendingPathComponent("parent-command-ran")
    try FileManager.default.createDirectory(at: selected, withIntermediateDirectories: true)
    let initialized = try rawGit(["-c", "init.templateDir=", "init", parent.path], root: base)
    XCTAssertEqual(initialized.status, 0, initialized.output)
    let script = base.appendingPathComponent("harmless-command")
    try """
    #!/bin/sh
    printf marker > \(shellQuoted(marker.path))
    if [ "$1" = clean ]; then /bin/cat; else exit 1; fi
    """.write(to: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    let configuration = [
      ("filter.untrusted.clean", "\(shellQuoted(script.path)) clean"),
      ("filter.untrusted.required", "true"),
      ("core.sshCommand", shellQuoted(script.path)),
      ("remote.origin.url", "ssh://fixture.invalid/synthetic.git"),
    ]
    for (key, value) in configuration {
      let configured = try rawGit(["config", key, value], root: parent)
      XCTAssertEqual(configured.status, 0, configured.output)
    }
    try "*.txt filter=untrusted\n".write(
      to: parent.appendingPathComponent(".gitattributes"), atomically: true, encoding: .utf8)
    if incompleteBare {
      // The preflight heuristic accepts HEAD + objects, but Git also needs refs.
      try FileManager.default.createDirectory(
        at: selected.appendingPathComponent("objects"), withIntermediateDirectories: true)
      try "ref: refs/heads/main\n".write(
        to: selected.appendingPathComponent("HEAD"), atomically: true, encoding: .utf8)
    } else {
      // An empty .git directory likewise makes preflight skip ancestor inspection.
      try FileManager.default.createDirectory(
        at: selected.appendingPathComponent(".git"), withIntermediateDirectories: true)
    }
    let root: URL
    if symlinkAlias {
      root = base.appendingPathComponent("selected-alias", isDirectory: true)
      try FileManager.default.createSymbolicLink(at: root, withDestinationURL: selected)
    } else {
      root = selected
    }
    let runner = GitCommandRunner(executableURL: URL(fileURLWithPath: "/usr/bin/git"))
    for arguments in [["hash-object", "--path=data.txt", "--stdin"], ["fetch", "origin"]] {
      let input = arguments.first == "hash-object" ? ["synthetic content"] : nil
      // Establish that real Git discovers this parent and executes the configured command.
      // The SSH stub exits before any network access; the filter only marks and echoes input.
      let baseline = try rawGit(arguments, root: root, inputLines: input)
      XCTAssertTrue(
        FileManager.default.fileExists(atPath: marker.path), "Invalid fixture: \(baseline.output)")
      try FileManager.default.removeItem(at: marker)
      for lane in ["synchronous", "controlled", "asynchronous"] {
        let result: GitCommandResult
        if lane == "asynchronous" {
          result = await runner.runAsync(arguments, rootURL: root, inputLines: input)
        } else {
          result = Self.runRealGit(
            runner, arguments: arguments, root: root, input: input, lane: lane)
        }
        let context = "\(lane) \(arguments): \(result.output)"
        // hash-object can hash stdin outside a repository; safety requires no parent filter.
        if arguments.first == "fetch" {
          XCTAssertNotEqual(result.terminationStatus, 0, context)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path), context)
        let discovery: GitCommandResult
        let discoveryArguments = ["rev-parse", "--show-toplevel"]
        if lane == "asynchronous" {
          discovery = await runner.runAsync(discoveryArguments, rootURL: root)
        } else {
          discovery = Self.runRealGit(
            runner, arguments: discoveryArguments, root: root, input: nil, lane: lane)
        }
        XCTAssertNotEqual(discovery.terminationStatus, 0, "\(lane): \(discovery.output)")
        if FileManager.default.fileExists(atPath: marker.path) {
          try FileManager.default.removeItem(at: marker)
        }
      }
    }
  }

  private static func runRealGit(
    _ runner: GitCommandRunner, arguments: [String], root: URL, input: [String]?, lane: String
  ) -> GitCommandResult {
    if lane == "synchronous" {
      return runner.run(arguments, rootURL: root, inputLines: input)
    }
    return runner.runControlled(
      arguments, rootURL: root, inputLines: input, configurationOverrides: [])
  }

  private func rawGit(_ arguments: [String], root: URL, inputLines: [String]? = nil) throws -> (
    status: Int32, output: String
  ) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = ["-C", root.path] + arguments
    var environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
    environment["GIT_CONFIG_NOSYSTEM"] = "1"
    environment["GIT_CONFIG_SYSTEM"] = "/dev/null"
    environment["GIT_CONFIG_GLOBAL"] = "/dev/null"
    environment["GIT_ATTR_NOSYSTEM"] = "1"
    process.environment = environment
    let output = Pipe()
    process.standardOutput = output
    process.standardError = output
    let input = Pipe()
    process.standardInput = input
    try process.run()
    if let inputLines {
      input.fileHandleForWriting.write(Data((inputLines.joined(separator: "\n") + "\n").utf8))
    }
    input.fileHandleForWriting.closeFile()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, String(decoding: data, as: UTF8.self))
  }

  private func shellQuoted(_ value: String) -> String {
    "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
  }

  private static func runCommand(_ runner: GitCommandRunner, command: String, root: URL)
    -> GitCommandResult
  {
    runner.run([command], rootURL: root)
  }

  private static func runSync(_ runner: GitCommandRunner, root: URL) -> GitCommandResult {
    runner.run(["status"], rootURL: root)
  }

  private static func runControlled(_ runner: GitCommandRunner, root: URL) -> GitCommandResult {
    runner.runControlled(["status"], rootURL: root, configurationOverrides: [])
  }

  private func directory() throws -> URL {
    let result = FileManager.default.temporaryDirectory.appendingPathComponent(
      "GitRepositoryBoundary-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: result, withIntermediateDirectories: true)
    return result
  }

  private func fakeGit(at directory: URL) throws -> URL {
    let executable = directory.appendingPathComponent("git-fixture")
    let marker = directory.appendingPathComponent("launched").path.replacingOccurrences(
      of: "'", with: "'\\''")
    try "#!/bin/sh\nprintf launched > '\(marker)'\n".write(
      to: executable,
      atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
    return executable
  }

  func testOriginAuthorizationPolicyNormalizesEnterpriseBasesAndRejectsMismatches() throws {
    let root = try directory()
    defer { try? FileManager.default.removeItem(at: root) }

    XCTAssertEqual(
      try GitOriginAuthorizationPolicy.validateOrigin(
        rawOrigins: ["https://ghe.example.com/owner/site.git"],
        provider: .github,
        repositoryBaseURL: "https://ghe.example.com/api/v3/",
        repoOwner: "owner",
        repoName: "site",
        root: root
      ),
      "https://ghe.example.com/owner/site.git"
    )

    XCTAssertThrowsError(
      try GitOriginAuthorizationPolicy.validateOrigin(
        rawOrigins: ["git@github.attacker.com:owner/site.git"],
        provider: .github,
        repositoryBaseURL: "https://api.github.com",
        repoOwner: "owner",
        repoName: "site",
        root: root
      )
    )

    XCTAssertThrowsError(
      try GitOriginAuthorizationPolicy.validateOrigin(
        rawOrigins: [
          "https://github.com/owner/site.git",
          "https://evil.example/owner/site.git",
        ],
        provider: .github,
        repositoryBaseURL: "https://api.github.com",
        repoOwner: "owner",
        repoName: "site",
        root: root
      )
    )

    XCTAssertThrowsError(
      try GitOriginAuthorizationPolicy.validateOrigin(
        rawOrigins: [".git/fake/owner/site.git"],
        provider: .github,
        repositoryBaseURL: "https://api.github.com",
        repoOwner: "owner",
        repoName: "site",
        root: root
      )
    )
  }

  func testRepositoryConfigScannerBlocksNetworkTrailerLFSAndPartialCloneSettings() async throws {
    let blockedConfigs = [
      "[http]\nsslVerify = false\n",
      "[https]\nproxy = http://proxy.invalid:8080\n",
      "[trailer \"signoff\"]\ncommand = id\n",
      "[lfs]\nurl = https://lfs.invalid/objects\n",
      "[remote \"origin\"]\nproxy = http://proxy.invalid:8080\n",
      "[remote \"origin\"]\npromisor = true\n",
      "[extensions]\npartialclone = origin\n",
    ]
    for config in blockedConfigs {
      let base = try directory()
      defer { do { try FileManager.default.removeItem(at: base) } catch {} }
      let gitDir = base.appendingPathComponent(".git", isDirectory: true)
      try FileManager.default.createDirectory(at: gitDir, withIntermediateDirectories: true)
      try config.write(
        to: gitDir.appendingPathComponent("config"),
        atomically: true,
        encoding: .utf8
      )
      let runner = GitCommandRunner(executableURL: try fakeGit(at: base))
      XCTAssertEqual(Self.runSync(runner, root: base).terminationStatus, 126, config)
      XCTAssertEqual(Self.runControlled(runner, root: base).terminationStatus, 126, config)
      let asyncResult = await runner.runAsync(["status"], rootURL: base)
      XCTAssertEqual(asyncResult.terminationStatus, 126, config)
      XCTAssertFalse(
        FileManager.default.fileExists(atPath: base.appendingPathComponent("launched").path),
        config
      )
    }
  }

  func testSymlinkedGitEntryAndInteriorGitdirSymlinksAreRejected() async throws {
    let symlinkedBase = try directory()
    defer { do { try FileManager.default.removeItem(at: symlinkedBase) } catch {} }
    let realGitDir = symlinkedBase.appendingPathComponent("real-git", isDirectory: true)
    try FileManager.default.createDirectory(at: realGitDir, withIntermediateDirectories: true)
    try "[core]\nbare = false\n".write(
      to: realGitDir.appendingPathComponent("config"), atomically: true, encoding: .utf8)
    try FileManager.default.createSymbolicLink(
      at: symlinkedBase.appendingPathComponent(".git"),
      withDestinationURL: realGitDir
    )
    let symlinkRunner = GitCommandRunner(executableURL: try fakeGit(at: symlinkedBase))
    XCTAssertEqual(Self.runSync(symlinkRunner, root: symlinkedBase).terminationStatus, 126)
    XCTAssertEqual(Self.runControlled(symlinkRunner, root: symlinkedBase).terminationStatus, 126)
    let symlinkAsync = await symlinkRunner.runAsync(["status"], rootURL: symlinkedBase)
    XCTAssertEqual(symlinkAsync.terminationStatus, 126)
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: symlinkedBase.appendingPathComponent("launched").path)
    )

    let interiorBase = try directory()
    defer { do { try FileManager.default.removeItem(at: interiorBase) } catch {} }
    let repoRoot = interiorBase.appendingPathComponent("repo", isDirectory: true)
    let realMeta = repoRoot.appendingPathComponent("real-meta/worktree", isDirectory: true)
    try FileManager.default.createDirectory(at: realMeta, withIntermediateDirectories: true)
    try "[core]\nbare = false\n".write(
      to: realMeta.appendingPathComponent("config"), atomically: true, encoding: .utf8)
    try FileManager.default.createSymbolicLink(
      at: repoRoot.appendingPathComponent("alias"),
      withDestinationURL: repoRoot.appendingPathComponent("real-meta", isDirectory: true)
    )
    try "gitdir: alias/worktree\n".write(
      to: repoRoot.appendingPathComponent(".git"), atomically: true, encoding: .utf8)
    let interiorRunner = GitCommandRunner(executableURL: try fakeGit(at: interiorBase))
    XCTAssertEqual(Self.runSync(interiorRunner, root: repoRoot).terminationStatus, 126)
    XCTAssertEqual(Self.runControlled(interiorRunner, root: repoRoot).terminationStatus, 126)
    let interiorAsync = await interiorRunner.runAsync(["status"], rootURL: repoRoot)
    XCTAssertEqual(interiorAsync.terminationStatus, 126)
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: interiorBase.appendingPathComponent("launched").path)
    )
  }
}
