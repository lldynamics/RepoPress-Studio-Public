import Darwin
import Foundation
import PublishingGitCore
import XCTest
import os

@testable import PublishingWorkbenchCore

final class RepositoryPublishPreflightServiceTests: XCTestCase {
  func testFrozenInputCopyAcceptsOrdinarySyntheticRepository() throws {
    let fixture = try makeZolaFixture()
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    let destination = fixture.base.appendingPathComponent("frozen-copy", isDirectory: true)
    _ = try RepositoryPublishBuildSnapshot.copy(from: fixture.root, to: destination)
  }

  func testRepositoryBuildNeedsExplicitOneUseConsentEvenWithInjectedRunner() throws {
    let fixture = try makeZolaFixture()
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    let recorder = CommandRecorder(results: [success(), success()])
    let service = RepositoryPublishPreflightService(
      commandRunner: recorder.runner,
      temporaryDirectory: { fixture.base }, trustedZolaExecutable: { "/usr/bin/true" })
    let untrusted = service.run(profile: fixture.profile)
    XCTAssertEqual(untrusted.outcome, .failed(.buildAuthorizationRequired))
    XCTAssertTrue(recorder.commands.isEmpty)
    let request = try XCTUnwrap(untrusted.authorizationRequest)
    XCTAssertEqual(request.repositoryPath, fixture.root.resolvingSymlinksInPath().path)
    XCTAssertEqual(request.commands.count, 2)
    let grant = request.authorize()
    XCTAssertEqual(service.run(profile: fixture.profile, authorization: grant).outcome, .passed)
    XCTAssertEqual(recorder.commands.count, 2)
    XCTAssertEqual(
      service.run(profile: fixture.profile, authorization: grant).outcome,
      .failed(.buildAuthorizationRequired))
    XCTAssertEqual(recorder.commands.count, 2)
  }

  func testDependencyContentChangeInvalidatesGrantWithoutManifestChange() throws {
    let fixture = try makeAdditionalFixture(kind: .quartz, config: "quartz.config.ts")
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    let dependency = fixture.root.appendingPathComponent("node_modules/dependency.js")
    try FileManager.default.createDirectory(
      at: dependency.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("first".utf8).write(to: dependency)
    let recorder = CommandRecorder(results: [success()])
    let service = RepositoryPublishPreflightService(
      commandRunner: recorder.runner,
      temporaryDirectory: { fixture.base }, trustedExecutable: { _ in "/usr/bin/true" })
    let request = try XCTUnwrap(service.run(profile: fixture.profile).authorizationRequest)
    let grant = request.authorize()
    try Data("other".utf8).write(to: dependency)
    let changed = service.run(profile: fixture.profile, authorization: grant)
    XCTAssertEqual(changed.outcome, .failed(.buildAuthorizationRequired))
    XCTAssertNotEqual(changed.authorizationRequest?.fingerprint, request.fingerprint)
    XCTAssertTrue(recorder.commands.isEmpty)
    // A mismatched attempt burns the old capability too.
    try Data("first".utf8).write(to: dependency)
    XCTAssertEqual(
      service.run(profile: fixture.profile, authorization: grant).outcome,
      .failed(.buildAuthorizationRequired))
    XCTAssertTrue(recorder.commands.isEmpty)
  }

  func testBuildFailureConsumesConsentAndKeepsFailureSemantics() throws {
    let fixture = try makeZolaFixture()
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    let recorder = CommandRecorder(results: [failure("invalid config")])
    let service = RepositoryPublishPreflightService(
      commandRunner: recorder.runner,
      temporaryDirectory: { fixture.base }, trustedZolaExecutable: { "/usr/bin/true" })
    let request = try XCTUnwrap(service.run(profile: fixture.profile).authorizationRequest)
    let grant = request.authorize()
    XCTAssertEqual(
      service.run(profile: fixture.profile, authorization: grant).outcome, .failed(.checkFailed))
    XCTAssertEqual(
      service.run(profile: fixture.profile, authorization: grant).outcome,
      .failed(.buildAuthorizationRequired))
    XCTAssertEqual(recorder.commands.count, 1)
  }

  func testSpecialFileAndUnresolvedLinkNeverReachConsentOrRunner() throws {
    let fixture = try makeZolaFixture()
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    let recorder = CommandRecorder(results: [])
    let service = RepositoryPublishPreflightService(
      commandRunner: recorder.runner,
      temporaryDirectory: { fixture.base }, trustedZolaExecutable: { "/usr/bin/true" })
    let link = fixture.root.appendingPathComponent("broken")
    try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "missing")
    let broken = service.run(profile: fixture.profile)
    XCTAssertTrue(broken.blocksPublication)
    XCTAssertNil(broken.authorizationRequest)
    try FileManager.default.removeItem(at: link)
    let pipe = fixture.root.appendingPathComponent("pipe")
    XCTAssertEqual(pipe.path.withCString { Darwin.mkfifo($0, 0o600) }, 0)
    let special = service.run(profile: fixture.profile)
    XCTAssertTrue(special.blocksPublication)
    XCTAssertNil(special.authorizationRequest)
    XCTAssertTrue(recorder.commands.isEmpty)
  }

  func testProductionRunnerReapsLeaderAndStopsTermIgnoringChildrenAfterTimeout() throws {
    let fixture = try makeZolaFixture()
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    let script = """
      trap '' TERM
      printf '%s' "$$" > leader.pid
      # Fork a real child without charging a second shell exec to the timeout.
      (
        trap '' TERM
        i=0
        while [ "$i" -lt 100 ]; do
          printf x >> heartbeat
          /bin/sleep 0.05
          i=$((i+1))
        done
      ) &
      wait
      """
    let result = RepositoryPublishPreflightCommandRunner.production.run(
      .init(
        stage: .build, executablePath: "/bin/sh", arguments: ["-c", script],
        workingDirectoryPath: fixture.root.path, timeout: 1, maximumOutputBytes: 1_024))

    XCTAssertEqual(result.termination, .timedOut)
    let pidText = try String(
      contentsOf: fixture.root.appendingPathComponent("leader.pid"), encoding: .utf8)
    let leader = try XCTUnwrap(Int32(pidText))
    XCTAssertEqual(Darwin.kill(leader, 0), -1, "The runner must reap its leader before returning")
    XCTAssertEqual(errno, ESRCH)
    let heartbeatURL = fixture.root.appendingPathComponent("heartbeat")
    let heartbeat = try Data(contentsOf: heartbeatURL)
    XCTAssertFalse(heartbeat.isEmpty)
    Thread.sleep(forTimeInterval: 0.2)
    XCTAssertEqual(
      try Data(contentsOf: heartbeatURL), heartbeat, "Children must stop writing after timeout")
  }

  func testProductionRunnerStopsChildrenHoldingOutputAfterLeaderExits() throws {
    let fixture = try makeZolaFixture()
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    let script = """
      /bin/sh -c 'trap "" TERM; i=0; while [ "$i" -lt 100 ]; do printf x >> heartbeat; printf x; /bin/sleep 0.05; i=$((i+1)); done' &
      while [ ! -s heartbeat ]; do /bin/sleep 0.01; done
      exit 7
      """
    let result = RepositoryPublishPreflightCommandRunner.production.run(
      .init(
        stage: .build, executablePath: "/bin/sh", arguments: ["-c", script],
        workingDirectoryPath: fixture.root.path, timeout: 2, maximumOutputBytes: 1_024))
    XCTAssertEqual(result.termination, .exited)
    XCTAssertEqual(result.exitStatus, 7)
    let heartbeatURL = fixture.root.appendingPathComponent("heartbeat")
    let heartbeat = try Data(contentsOf: heartbeatURL)
    XCTAssertFalse(heartbeat.isEmpty)
    Thread.sleep(forTimeInterval: 0.2)
    XCTAssertEqual(try Data(contentsOf: heartbeatURL), heartbeat)
  }

  func testProductionRunnerPreservesWorkingDirectoryOutputAndExitStatus() throws {
    let fixture = try makeZolaFixture()
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    let result = RepositoryPublishPreflightCommandRunner.production.run(
      .init(
        stage: .check, executablePath: "/bin/sh",
        arguments: ["-c", "pwd; printf 'standard output'; printf 'standard error' >&2; exit 7"],
        workingDirectoryPath: fixture.root.path, timeout: 5, maximumOutputBytes: 4_096))

    XCTAssertEqual(result.termination, .exited)
    XCTAssertEqual(result.exitStatus, 7)
    XCTAssertTrue(result.standardOutput.contains(fixture.root.resolvingSymlinksInPath().path))
    XCTAssertTrue(result.standardOutput.contains("standard output"))
    XCTAssertTrue(result.standardOutput.contains("standard error"))
  }

  func testProductionRunnerBoundsContinuousOutputAndFailsMissingExecutable() throws {
    let fixture = try makeZolaFixture()
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    let result = RepositoryPublishPreflightCommandRunner.production.run(
      .init(
        stage: .build, executablePath: "/usr/bin/yes", arguments: [],
        workingDirectoryPath: fixture.root.path, timeout: 5, maximumOutputBytes: 1_024))
    XCTAssertEqual(result.termination, .outputTruncated)
    XCTAssertEqual(result.standardOutput.lengthOfBytes(using: .utf8), 1_024)

    let missing = RepositoryPublishPreflightCommandRunner.production.run(
      .init(
        stage: .build, executablePath: fixture.root.appendingPathComponent("missing-tool").path,
        arguments: [], workingDirectoryPath: fixture.root.path, timeout: 1,
        maximumOutputBytes: 1_024))
    XCTAssertEqual(missing.termination, .launchFailed)
  }

  func testPassesCheckAndBuildInRepositoryExternalTemporaryDirectory() throws {
    let fixture = try makeZolaFixture()
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    let recorder = CommandRecorder(results: [success(), success()])

    let result = makeService(recorder: recorder, temporaryDirectory: fixture.base).run(
      profile: fixture.profile)

    XCTAssertEqual(result.outcome, .passed)
    XCTAssertFalse(result.blocksPublication)
    XCTAssertEqual(recorder.commands.map(\.stage), [.check, .build])
    let check = try XCTUnwrap(recorder.commands.first)
    let build = try XCTUnwrap(recorder.commands.dropFirst().first)
    XCTAssertEqual(check.arguments, ["check", "--skip-external-links"])
    XCTAssertEqual(
      Array(build.arguments.prefix(4)),
      ["build", "--force", "--minify", "--output-dir"]
    )
    let outputPath = try XCTUnwrap(build.arguments.dropFirst(4).first)
    let repositoryPath = fixture.root.standardizedFileURL.resolvingSymlinksInPath().path
    let temporaryPath = fixture.base.standardizedFileURL.resolvingSymlinksInPath().path
    XCTAssertFalse(outputPath.hasPrefix(repositoryPath + "/"))
    XCTAssertTrue(outputPath.hasPrefix(temporaryPath + "/RepoPress-Zola-Preflight-"))
    XCTAssertFalse(FileManager.default.fileExists(atPath: outputPath))
  }

  func testMissingTrustedZolaFailsClosed() throws {
    let fixture = try makeZolaFixture()
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    let recorder = CommandRecorder(results: [])

    let result = RepositoryPublishPreflightService(
      commandRunner: recorder.runner,
      authorizationProvider: { $0.authorize() },
      trustedZolaExecutable: { nil }
    ).run(profile: fixture.profile)

    XCTAssertEqual(result.outcome, .failed(.zolaUnavailable))
    XCTAssertTrue(result.blocksPublication)
    XCTAssertTrue(recorder.commands.isEmpty)
  }

  func testTemporaryDirectoryCreationFailureStopsBeforeBuildAndPreservesRepository() throws {
    let fixture = try makeZolaFixture()
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    let recorder = CommandRecorder(results: [success(), success()])
    let configURL = fixture.root.appendingPathComponent("config.toml")
    let beforeConfig = try Data(contentsOf: configURL)
    let beforeDirectory = try FileManager.default.contentsOfDirectory(atPath: fixture.base.path)
      .sorted()
    let service = RepositoryPublishPreflightService(
      commandRunner: recorder.runner,
      authorizationProvider: { $0.authorize() },
      temporaryDirectory: { fixture.base },
      createDirectory: { _ in throw CocoaError(.fileWriteNoPermission) },
      trustedZolaExecutable: { "/usr/bin/true" })

    let result = service.run(profile: fixture.profile)

    XCTAssertEqual(result.outcome, .failed(.temporaryOutputUnavailable))
    XCTAssertTrue(result.blocksPublication)
    XCTAssertTrue(recorder.commands.isEmpty)
    XCTAssertEqual(try Data(contentsOf: configURL), beforeConfig)
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: fixture.base.path).sorted(),
      beforeDirectory)
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: fixture.root.path), ["config.toml"])
  }

  func testCheckFailureStopsBeforeBuild() throws {
    let fixture = try makeZolaFixture()
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    let recorder = CommandRecorder(results: [failure("invalid front matter")])

    let result = makeService(recorder: recorder).run(profile: fixture.profile)

    XCTAssertEqual(result.outcome, .failed(.checkFailed))
    XCTAssertEqual(recorder.commands.map(\.stage), [.check])
    XCTAssertEqual(result.diagnostics, ["invalid front matter"])
  }

  func testBuildFailureFailsClosedAfterCheck() throws {
    let fixture = try makeZolaFixture()
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    let recorder = CommandRecorder(results: [success(), failure("template error")])

    let result = makeService(recorder: recorder).run(profile: fixture.profile)

    XCTAssertEqual(result.outcome, .failed(.buildFailed))
    XCTAssertEqual(recorder.commands.map(\.stage), [.check, .build])
  }

  func testTimeoutFailsClosed() throws {
    let fixture = try makeZolaFixture()
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    let recorder = CommandRecorder(results: [success(), .init(termination: .timedOut)])

    let result = makeService(recorder: recorder).run(profile: fixture.profile)

    XCTAssertEqual(result.outcome, .failed(.timedOut))
    XCTAssertTrue(result.blocksPublication)
  }

  func testTruncatedOutputFailsClosedAndSanitizesSecrets() throws {
    let fixture = try makeZolaFixture()
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    let recorder = CommandRecorder(results: [
      success(),
      .init(termination: .outputTruncated, standardError: "token=should-not-appear"),
    ])

    let result = makeService(recorder: recorder).run(profile: fixture.profile)

    XCTAssertEqual(result.outcome, .failed(.outputTruncated))
    XCTAssertEqual(result.diagnostics, ["token=[已隐藏]"])
  }

  func testUnsupportedProfileSkipsWithoutRunningCommands() {
    var profile = SiteProfile(name: "Other", siteKind: .nextJS)
    profile.localRepositoryRootPath = "/does-not-need-to-exist"
    let recorder = CommandRecorder(results: [])

    let result = makeService(recorder: recorder).run(profile: profile)

    XCTAssertEqual(result.outcome, .skipped(.unsupportedSiteKind))
    XCTAssertFalse(result.blocksPublication)
    XCTAssertTrue(recorder.commands.isEmpty)
  }

  func testAdditionalEnginesRunOnlyInStagedRepository() throws {
    let expectations: [(SiteKind, String, [RepositoryPublishPreflightCommand.Stage])] = [
      (.hugo, "hugo.toml", [.check, .build]),
      (.astro, "package.json", [.check, .build]),
      (.vitePress, "package.json", [.build]),
      (.hexo, "_config.yml", [.build]),
      (.jekyll, "Gemfile", [.build]),
      (.quartz, "quartz.config.ts", [.build]),
      (.docusaurus, "docusaurus.config.js", [.build]),
      (.mkDocs, "mkdocs.yml", [.build]),
    ]
    for (kind, config, stages) in expectations {
      let fixture = try makeAdditionalFixture(kind: kind, config: config)
      defer { try? FileManager.default.removeItem(at: fixture.base) }
      let recorder = CommandRecorder(results: stages.map { _ in success() })
      let service = RepositoryPublishPreflightService(
        commandRunner: recorder.runner,
        authorizationProvider: { $0.authorize() },
        temporaryDirectory: { fixture.base },
        trustedExecutable: { _ in "/usr/bin/true" }
      )

      let result = service.run(profile: fixture.profile)

      XCTAssertEqual(result.outcome, .passed, "\(kind)")
      XCTAssertEqual(recorder.commands.map(\.stage), stages, "\(kind)")
      for command in recorder.commands {
        let temporaryPath = fixture.base.standardizedFileURL.resolvingSymlinksInPath().path
        let repositoryPath = fixture.root.standardizedFileURL.resolvingSymlinksInPath().path
        XCTAssertTrue(command.workingDirectoryPath.hasPrefix(temporaryPath + "/RepoPress-"))
        XCTAssertFalse(command.workingDirectoryPath.hasPrefix(repositoryPath + "/"))
        XCTAssertEqual(command.environmentOverrides["CI"], "1")
        XCTAssertFalse(FileManager.default.fileExists(atPath: command.workingDirectoryPath))
      }
    }
  }

  func testAdditionalEngineCommandsUseNonDeployBuilds() throws {
    let cases: [(SiteKind, String, [String])] = [
      (.hugo, "hugo.toml", ["-e", "production"]),
      (.astro, "package.json", ["build", "--outDir"]),
      (.vitePress, "package.json", ["build", "docs", "--outDir"]),
      (.hexo, "_config.yml", ["generate", "--bail"]),
      (.jekyll, "Gemfile", ["exec", "jekyll", "build", "--destination"]),
      (.quartz, "quartz.config.ts", ["build", "--output"]),
      (.docusaurus, "docusaurus.config.js", ["build", "--out-dir"]),
      (.mkDocs, "mkdocs.yml", ["build", "--strict", "--site-dir"]),
    ]
    for (kind, config, requiredSequence) in cases {
      let fixture = try makeAdditionalFixture(kind: kind, config: config)
      defer { try? FileManager.default.removeItem(at: fixture.base) }
      let recorder = CommandRecorder(results: [success(), success()])
      let service = RepositoryPublishPreflightService(
        commandRunner: recorder.runner,
        authorizationProvider: { $0.authorize() },
        temporaryDirectory: { fixture.base },
        trustedExecutable: { _ in "/usr/bin/true" }
      )

      XCTAssertEqual(service.run(profile: fixture.profile).outcome, .passed)
      let build = try XCTUnwrap(recorder.commands.last)
      XCTAssertTrue(
        build.arguments.joined(separator: " ").contains(requiredSequence.joined(separator: " ")))
      XCTAssertFalse(build.arguments.contains("deploy"))
      if kind == .astro {
        XCTAssertEqual(Array(recorder.commands.first?.arguments.suffix(1) ?? []), ["check"])
      }
    }
  }

  func testMissingEngineDependencyBlocksPublication() throws {
    let fixture = try makeAdditionalFixture(kind: .astro, config: "package.json")
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    try FileManager.default.removeItem(
      at: fixture.root.appendingPathComponent("node_modules/.bin/astro"))
    let recorder = CommandRecorder(results: [])
    let service = RepositoryPublishPreflightService(
      commandRunner: recorder.runner,
      authorizationProvider: { $0.authorize() },
      trustedExecutable: { _ in "/usr/bin/true" }
    )

    let result = service.run(profile: fixture.profile)

    XCTAssertEqual(result.outcome, .failed(.dependencyUnavailable))
    XCTAssertTrue(result.blocksPublication)
    XCTAssertTrue(recorder.commands.isEmpty)
  }

  func testMissingEngineConfigurationBlocksPublication() throws {
    let fixture = try makeAdditionalFixture(kind: .hugo, config: "hugo.toml")
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    try FileManager.default.removeItem(at: fixture.root.appendingPathComponent("hugo.toml"))
    let recorder = CommandRecorder(results: [])
    let service = RepositoryPublishPreflightService(
      commandRunner: recorder.runner,
      authorizationProvider: { $0.authorize() },
      trustedExecutable: { _ in "/usr/bin/true" }
    )

    let result = service.run(profile: fixture.profile)

    XCTAssertEqual(result.outcome, .failed(.configurationUnavailable))
    XCTAssertTrue(recorder.commands.isEmpty)
  }

  func testAdditionalEngineRejectsTemporaryDirectoryInsideRepository() throws {
    let fixture = try makeAdditionalFixture(kind: .hugo, config: "hugo.toml")
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    let recorder = CommandRecorder(results: [])
    let service = RepositoryPublishPreflightService(
      commandRunner: recorder.runner,
      authorizationProvider: { $0.authorize() },
      temporaryDirectory: { fixture.root },
      trustedExecutable: { _ in "/usr/bin/true" }
    )

    let result = service.run(profile: fixture.profile)

    XCTAssertEqual(result.outcome, .failed(.temporaryOutputUnavailable))
    XCTAssertTrue(recorder.commands.isEmpty)
  }

  func testAdditionalEngineRejectsTemporaryDirectoryAliasInsideRepository() throws {
    let fixture = try makeAdditionalFixture(kind: .hugo, config: "hugo.toml")
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    let alias = fixture.base.appendingPathComponent("site-alias", isDirectory: true)
    try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: fixture.root)
    let recorder = CommandRecorder(results: [])
    let service = RepositoryPublishPreflightService(
      commandRunner: recorder.runner,
      authorizationProvider: { $0.authorize() },
      temporaryDirectory: { alias },
      trustedExecutable: { _ in "/usr/bin/true" }
    )

    let result = service.run(profile: fixture.profile)

    XCTAssertEqual(result.outcome, .failed(.temporaryOutputUnavailable))
    XCTAssertTrue(recorder.commands.isEmpty)
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: fixture.root.path), ["hugo.toml"])
  }

  func testAdditionalEngineCheckFailureStopsBeforeBuild() throws {
    let fixture = try makeAdditionalFixture(kind: .astro, config: "package.json")
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    let recorder = CommandRecorder(results: [failure("front matter syntax error")])
    let service = RepositoryPublishPreflightService(
      commandRunner: recorder.runner,
      authorizationProvider: { $0.authorize() },
      temporaryDirectory: { fixture.base },
      trustedExecutable: { _ in "/usr/bin/true" }
    )

    let result = service.run(profile: fixture.profile)

    XCTAssertEqual(result.outcome, .failed(.checkFailed))
    XCTAssertEqual(recorder.commands.map(\.stage), [.check])
    XCTAssertEqual(result.diagnostics, ["front matter syntax error"])
  }

  func testEscapingSymlinkCannotRunAgainstOriginalOrExternalTree() throws {
    let fixture = try makeAdditionalFixture(kind: .astro, config: "package.json")
    defer {
      do {
        try FileManager.default.removeItem(at: fixture.base)
      } catch {}
    }
    let externalTarget = try TestWorkbenchFactory.temporaryDirectoryURL(
      prefix: "PreflightExternalTarget")
    defer {
      do {
        try FileManager.default.removeItem(at: externalTarget)
      } catch {}
    }
    try FileManager.default.createSymbolicLink(
      at: fixture.root.appendingPathComponent("external"),
      withDestinationURL: externalTarget
    )
    let recorder = CommandRecorder(results: [])
    let service = RepositoryPublishPreflightService(
      commandRunner: recorder.runner,
      authorizationProvider: { $0.authorize() },
      temporaryDirectory: { fixture.base },
      trustedExecutable: { _ in "/usr/bin/true" }
    )

    let result = service.run(profile: fixture.profile)

    XCTAssertEqual(result.outcome, .failed(.unsafeRepositoryLink))
    XCTAssertTrue(recorder.commands.isEmpty)
  }

  func testZolaProfileWithoutConfigurationSkipsExplicitly() throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: base) }
    var profile = SiteProfile(name: "No Config")
    profile.localRepositoryRootPath = base.path
    let recorder = CommandRecorder(results: [])

    let result = makeService(recorder: recorder).run(profile: profile)

    XCTAssertEqual(result.outcome, .skipped(.zolaConfigurationNotFound))
    XCTAssertTrue(recorder.commands.isEmpty)
  }

  func testRejectsTemporaryBuildDirectoryInsideRepository() throws {
    let fixture = try makeZolaFixture()
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    let recorder = CommandRecorder(results: [success()])

    let result = makeService(
      recorder: recorder,
      temporaryDirectory: fixture.root
    ).run(profile: fixture.profile)

    XCTAssertEqual(result.outcome, .failed(.temporaryOutputUnavailable))
    XCTAssertTrue(recorder.commands.isEmpty)
  }

  func testRejectsTemporaryBuildDirectoryAliasInsideRepository() throws {
    let fixture = try makeZolaFixture()
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    let alias = fixture.base.appendingPathComponent("site-alias", isDirectory: true)
    try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: fixture.root)
    let recorder = CommandRecorder(results: [success(), success()])

    let result = makeService(recorder: recorder, temporaryDirectory: alias).run(
      profile: fixture.profile)

    XCTAssertEqual(result.outcome, .failed(.temporaryOutputUnavailable))
    XCTAssertTrue(recorder.commands.isEmpty)
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: fixture.root.path), ["config.toml"])
  }

  func testAllowsExternalTemporaryDirectoryAlias() throws {
    let fixture = try makeZolaFixture()
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    let alias = fixture.base.appendingPathComponent("external-alias", isDirectory: true)
    try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: fixture.base)
    let recorder = CommandRecorder(results: [success(), success()])

    let result = makeService(recorder: recorder, temporaryDirectory: alias).run(
      profile: fixture.profile)

    XCTAssertEqual(result.outcome, .passed)
    XCTAssertEqual(recorder.commands.map(\.stage), [.check, .build])
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: fixture.root.path), ["config.toml"])
  }

  func testRejectsMissingTemporaryBuildParentWithoutCreatingIt() throws {
    let fixture = try makeZolaFixture()
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    let missing = fixture.base.appendingPathComponent("missing", isDirectory: true)
    let recorder = CommandRecorder(results: [success(), success()])

    let result = makeService(recorder: recorder, temporaryDirectory: missing).run(
      profile: fixture.profile)

    XCTAssertEqual(result.outcome, .failed(.temporaryOutputUnavailable))
    XCTAssertTrue(recorder.commands.isEmpty)
    XCTAssertFalse(FileManager.default.fileExists(atPath: missing.path))
  }

  private func makeService(
    recorder: CommandRecorder,
    temporaryDirectory: URL = FileManager.default.temporaryDirectory
  ) -> RepositoryPublishPreflightService {
    RepositoryPublishPreflightService(
      commandRunner: recorder.runner,
      authorizationProvider: { $0.authorize() },
      temporaryDirectory: { temporaryDirectory },
      trustedZolaExecutable: { "/usr/bin/true" }
    )
  }

  private func makeZolaFixture() throws -> (base: URL, root: URL, profile: SiteProfile) {
    let base = FileManager.default.temporaryDirectory
      .appendingPathComponent("repopress-zola-preflight-\(UUID().uuidString)", isDirectory: true)
    let root = base.appendingPathComponent("site", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try Data("base_url = \"https://example.com\"\n".utf8).write(
      to: root.appendingPathComponent("config.toml")
    )
    var profile = SiteProfile(name: "Test Zola", siteKind: .zola)
    profile.localRepositoryRootPath = root.path
    return (base, root, profile)
  }

  private func makeAdditionalFixture(
    kind: SiteKind,
    config: String
  ) throws -> (base: URL, root: URL, profile: SiteProfile) {
    let base = FileManager.default.temporaryDirectory
      .appendingPathComponent("repopress-engine-preflight-\(UUID().uuidString)", isDirectory: true)
    let root = base.appendingPathComponent("site", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try Data("{}\n".utf8).write(to: root.appendingPathComponent(config))
    if kind == .vitePress {
      try FileManager.default.createDirectory(
        at: root.appendingPathComponent("docs", isDirectory: true),
        withIntermediateDirectories: true
      )
    }
    if kind == .quartz {
      let cliDirectory = root.appendingPathComponent("quartz", isDirectory: true)
      try FileManager.default.createDirectory(at: cliDirectory, withIntermediateDirectories: true)
      try Data("// Quartz 4 CLI\n".utf8).write(
        to: cliDirectory.appendingPathComponent("bootstrap-cli.mjs")
      )
    }
    let cli: String?
    switch kind {
    case .astro: cli = "astro"
    case .vitePress: cli = "vitepress"
    case .hexo: cli = "hexo"
    case .docusaurus: cli = "docusaurus"
    default: cli = nil
    }
    if let cli {
      let bin = root.appendingPathComponent("node_modules/.bin", isDirectory: true)
      try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
      try Data("#!/usr/bin/env node\n".utf8).write(to: bin.appendingPathComponent(cli))
    }
    var profile = SiteProfile(name: "Test \(kind)", siteKind: kind)
    profile.localRepositoryRootPath = root.path
    return (base, root, profile)
  }

  private func success() -> RepositoryPublishPreflightCommandResult {
    .init(termination: .exited, exitStatus: 0)
  }

  private func failure(_ text: String) -> RepositoryPublishPreflightCommandResult {
    .init(termination: .exited, exitStatus: 1, standardError: text)
  }
}

private struct CommandRecorderState {
  var queuedResults: [RepositoryPublishPreflightCommandResult]
  var commands: [RepositoryPublishPreflightCommand] = []
}

private final class CommandRecorder: Sendable {
  private let state: OSAllocatedUnfairLock<CommandRecorderState>

  init(results: [RepositoryPublishPreflightCommandResult]) {
    state = OSAllocatedUnfairLock(initialState: CommandRecorderState(queuedResults: results))
  }

  var commands: [RepositoryPublishPreflightCommand] {
    state.withLock { $0.commands }
  }

  var runner: RepositoryPublishPreflightCommandRunner {
    RepositoryPublishPreflightCommandRunner { [self] command in
      state.withLock { state in
        state.commands.append(command)
        guard !state.queuedResults.isEmpty else {
          return .init(termination: .launchFailed, standardError: "Unexpected command")
        }
        return state.queuedResults.removeFirst()
      }
    }
  }
}

final class RepositoryPublishBuildSnapshotTests: XCTestCase {
  func testDirectoryURLRepresentationsProduceTheSameFrozenInputDigest() throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: base) }
    let root = base.appendingPathComponent("site", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try Data("ordinary content".utf8).write(to: root.appendingPathComponent("content.md"))
    let directoryURL = URL(fileURLWithPath: root.path + "/", isDirectory: true)
    let canonicalURL = root.standardizedFileURL.resolvingSymlinksInPath()
    let first = base.appendingPathComponent("first", isDirectory: true)
    let second = base.appendingPathComponent("second", isDirectory: true)
    let firstDigest = try RepositoryPublishBuildSnapshot.copy(from: directoryURL, to: first)
    let secondDigest = try RepositoryPublishBuildSnapshot.copy(from: canonicalURL, to: second)
    XCTAssertEqual(firstDigest, secondDigest)
    XCTAssertEqual(
      try Data(contentsOf: first.appendingPathComponent("content.md")),
      Data("ordinary content".utf8))
  }

  func testInternalLinkSurvivesDirectoryURLNormalizationAndEscapingLinkIsTypedUnsafe() throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: base) }
    let root = base.appendingPathComponent("site", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try Data("input".utf8).write(to: root.appendingPathComponent("target"))
    let link = root.appendingPathComponent("link")
    try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "target")
    let copied = base.appendingPathComponent("copy", isDirectory: true)
    _ = try RepositoryPublishBuildSnapshot.copy(from: root, to: copied)
    XCTAssertEqual(try Data(contentsOf: copied.appendingPathComponent("link")), Data("input".utf8))
    try FileManager.default.removeItem(at: link)
    try FileManager.default.createSymbolicLink(
      atPath: link.path, withDestinationPath: "../../outside")
    XCTAssertThrowsError(
      try RepositoryPublishBuildSnapshot.copy(from: root, to: base.appendingPathComponent("bad"))
    ) {
      XCTAssertEqual($0 as? RepositoryPublishBuildSnapshotError, .unsafeInput)
    }
  }
}

final class JinfangPublishPreflightTests: XCTestCase {
  func testExactStrictEntryUsesIsolatedCurrentInputsAndNeverCopiesPrivatePayload() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    try write("private/secret.txt", "personal payload", root: fixture.root)
    try write(".cache/generated.bin", "unrelated generated payload", root: fixture.root)
    try write("content/.DS_Store", "Finder metadata", root: fixture.root)
    try write("content/current.md", "current uncommitted synthetic input", root: fixture.root)
    let beforeIndex = try Data(contentsOf: fixture.root.appendingPathComponent(".git/index"))
    let seen = OSAllocatedUnfairLock(initialState: [RepositoryPublishPreflightCommand]())
    let service = RepositoryPublishPreflightService(
      commandRunner: .init { command in
        seen.withLock { $0.append(command) }
        let source = URL(fileURLWithPath: command.workingDirectoryPath)
        XCTAssertEqual(command.arguments, ["./scripts/check.sh"])
        XCTAssertEqual(command.stage, .check)
        XCTAssertEqual(command.environmentOverrides["STRICT_CHECKS"], "1")
        XCTAssertEqual(command.environmentOverrides["STRICT_EDITORIAL_AUDIT"], "0")
        XCTAssertEqual(command.environmentOverrides["SSG_PREVIEW_DRAFTS"], "0")
        let output = command.environmentOverrides["SSG_OUTPUT_DIR"] ?? ""
        XCTAssertTrue(output.hasPrefix(source.deletingLastPathComponent().path + "/"))
        XCTAssertFalse(output.hasPrefix(source.path + "/"))
        XCTAssertEqual(
          try? String(
            contentsOf: source.appendingPathComponent("content/current.md"), encoding: .utf8),
          "current uncommitted synthetic input")
        XCTAssertFalse(
          FileManager.default.fileExists(
            atPath: source.appendingPathComponent("private/secret.txt").path))
        XCTAssertFalse(
          FileManager.default.fileExists(
            atPath: source.appendingPathComponent(".cache/generated.bin").path))
        XCTAssertEqual(
          try? FileManager.default.contentsOfDirectory(
            atPath: source.appendingPathComponent(".git/objects").path), [])
        XCTAssertEqual(
          GitCommandRunner().run(
            ["check-ignore", "-q", "--", "content/.DS_Store"], rootURL: source
          ).terminationStatus, 0)
        return RepositoryPublishPreflightCommandRunner.production.run(command)
      }, authorizationProvider: { $0.authorize() }, temporaryDirectory: { fixture.base },
      trustedExecutable: Self.fixtureTool)
    // Existing installations can still carry the legacy Zola classification.
    var profile = fixture.profile
    profile.siteKind = .zola
    let result = service.run(profile: profile)
    XCTAssertEqual(result.outcome, .passed)
    XCTAssertEqual(seen.withLock { $0.count }, 1)
    XCTAssertEqual(
      try Data(contentsOf: fixture.root.appendingPathComponent(".git/index")), beforeIndex)
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("public").path))
    XCTAssertEqual(
      try String(
        contentsOf: fixture.root.appendingPathComponent("private/secret.txt"), encoding: .utf8),
      "personal payload")
    for command in seen.withLock({ $0 }) {
      XCTAssertFalse(FileManager.default.fileExists(atPath: command.workingDirectoryPath))
    }
  }

  func testConsentIsStableAcrossFreshCopiesAndBindsCurrentInputs() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    let calls = OSAllocatedUnfairLock(initialState: 0)
    let service = RepositoryPublishPreflightService(
      commandRunner: .init { command in
        calls.withLock { $0 += 1 }
        return RepositoryPublishPreflightCommandRunner.production.run(command)
      },
      temporaryDirectory: { fixture.base }, trustedExecutable: Self.fixtureTool)
    let first = try XCTUnwrap(service.run(profile: fixture.profile).authorizationRequest)
    let second = try XCTUnwrap(service.run(profile: fixture.profile).authorizationRequest)
    XCTAssertEqual(first.fingerprint, second.fingerprint)
    XCTAssertEqual(first.siteKind, .jinfang)
    XCTAssertEqual(first.commands.count, 1)
    XCTAssertTrue(first.commands[0].hasSuffix(" ./scripts/check.sh"))
    XCTAssertEqual(calls.withLock { $0 }, 0)
    XCTAssertEqual(
      service.run(profile: fixture.profile, authorization: first.authorize()).outcome, .passed)
    try write("engine/build.mjs", "// changed build input", root: fixture.root)
    XCTAssertEqual(
      service.run(profile: fixture.profile, authorization: second.authorize()).outcome,
      .failed(.buildAuthorizationRequired))
    XCTAssertEqual(calls.withLock { $0 }, 1)
  }

  func testTrackedPrivateAndIgnoredSourcePrivatePathsStillBlockWithoutCopyingTheirBytes() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    try write("private/tracked-secret.txt", "must never be copied", root: fixture.root)
    try git(["add", "--force", "--", "private/tracked-secret.txt"], at: fixture.root)
    let captured = OSAllocatedUnfairLock(initialState: false)
    let service = RepositoryPublishPreflightService(
      commandRunner: .init { command in
        let source = URL(fileURLWithPath: command.workingDirectoryPath)
        captured.withLock { $0 = true }
        XCTAssertFalse(
          FileManager.default.fileExists(
            atPath: source.appendingPathComponent("private/tracked-secret.txt").path))
        let tracked = GitCommandRunner().run(["ls-files", "--", "private"], rootURL: source)
          .standardOutput
        XCTAssertTrue(
          tracked.contains("private/tracked-secret.txt")
            || FileManager.default.fileExists(
              atPath: source.appendingPathComponent("content/private").path)
        )
        return RepositoryPublishPreflightCommandRunner.production.run(command)
      }, authorizationProvider: { $0.authorize() }, temporaryDirectory: { fixture.base },
      trustedExecutable: Self.fixtureTool)
    XCTAssertEqual(service.run(profile: fixture.profile).outcome, .failed(.checkFailed))
    XCTAssertTrue(captured.withLock { $0 })
    try git(["rm", "--cached", "--", "private/tracked-secret.txt"], at: fixture.root)
    try write("content/private/secret.md", "must never be copied either", root: fixture.root)
    XCTAssertEqual(service.run(profile: fixture.profile).outcome, .failed(.checkFailed))
  }

  func testTrackedFinderMetadataCannotBeHiddenByIgnoredFilenameOrCaches() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    try write(".DS_Store", "ignored metadata", root: fixture.root)
    try write(".cache/nested/._sidecar", "AppleDouble evidence", root: fixture.root)
    let destination = fixture.base.appendingPathComponent("frozen-ignored")
    _ = try JinfangPublishBuildSnapshot.copy(from: fixture.root, to: destination)
    XCTAssertEqual(
      GitCommandRunner().run(["check-ignore", "-q", "--", ".DS_Store"], rootURL: destination)
        .terminationStatus, 0)
    XCTAssertTrue(
      FileManager.default.fileExists(
        atPath: destination.appendingPathComponent(".cache/nested/._sidecar").path))
    XCTAssertEqual(
      try Data(contentsOf: destination.appendingPathComponent(".cache/nested/._sidecar")), Data())
    try git(["add", "--force", "--", ".DS_Store"], at: fixture.root)
    let tracked = fixture.base.appendingPathComponent("frozen-tracked")
    _ = try JinfangPublishBuildSnapshot.copy(from: fixture.root, to: tracked)
    XCTAssertEqual(
      GitCommandRunner().run(["check-ignore", "-q", "--", ".DS_Store"], rootURL: tracked)
        .terminationStatus, 1)
    XCTAssertTrue(
      GitCommandRunner().run(["ls-files", "--", ".DS_Store"], rootURL: tracked).standardOutput
        .contains(".DS_Store"))
  }

  func testScopedLegacyProfileUsesCommittedInputsAndPreservesGitSafetyEvidence() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    try git(
      [
        "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "--quiet",
        "-m", "fixture",
      ], at: fixture.root)
    let head = try git(["rev-parse", "HEAD"], at: fixture.root).trimmingCharacters(
      in: .whitespacesAndNewlines)
    let target = "content/public.md"
    let reviewed = "reviewed synthetic change"
    try write(target, reviewed, root: fixture.root)
    try write("engine/build.mjs", "// unrelated invalid local change", root: fixture.root)
    let oid = try git(["hash-object", "--", target], at: fixture.root).trimmingCharacters(
      in: .whitespacesAndNewlines)
    let snapshot = RepositoryWorktreePublishSnapshot(
      repositoryRoot: fixture.root.path,
      gitCommonDirectory: fixture.root.appendingPathComponent(".git").path,
      branch: "fixture", headSHA: head, originURL: "https://example.invalid/site.git",
      remoteBranchSHA: head,
      statusFingerprint: "fixture",
      entries: [
        .init(
          kind: .modified, status: " M", path: target,
          byteSize: Int64(reviewed.utf8.count), mode: "100644", blobOID: oid)
      ])
    let beforeIndex = try Data(contentsOf: fixture.root.appendingPathComponent(".git/index"))
    let service = RepositoryPublishPreflightService(
      commandRunner: .init { command in
        let source = URL(fileURLWithPath: command.workingDirectoryPath)
        XCTAssertEqual(
          try? String(contentsOf: source.appendingPathComponent(target), encoding: .utf8), reviewed)
        XCTAssertEqual(
          try? String(
            contentsOf: source.appendingPathComponent("engine/build.mjs"), encoding: .utf8),
          "// synthetic build")
        XCTAssertEqual(
          GitCommandRunner().run(["rev-parse", "--is-inside-work-tree"], rootURL: source)
            .terminationStatus, 0)
        return RepositoryPublishPreflightCommandRunner.production.run(command)
      }, authorizationProvider: { $0.authorize() }, temporaryDirectory: { fixture.base },
      trustedExecutable: Self.fixtureTool)
    var legacy = fixture.profile
    legacy.siteKind = .zola
    let result = try RepositoryScopedPreflight.run(
      profile: legacy, snapshot: snapshot, git: GitCommandRunner(), service: service)
    XCTAssertEqual(result.outcome, .passed)
    XCTAssertEqual(
      try Data(contentsOf: fixture.root.appendingPathComponent(".git/index")), beforeIndex)
    XCTAssertEqual(
      try String(
        contentsOf: fixture.root.appendingPathComponent("engine/build.mjs"), encoding: .utf8),
      "// unrelated invalid local change")
  }

  func testWorktreePointerIsReplacedWithIndependentMetadataAndOriginalIndexIsUntouched() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    let worktree = fixture.base.appendingPathComponent("linked")
    try git(
      [
        "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "--quiet",
        "-m", "fixture",
      ], at: fixture.root)
    try git(
      ["worktree", "add", "--quiet", "-b", "linked-fixture", worktree.path], at: fixture.root)
    let pointer = try Data(contentsOf: worktree.appendingPathComponent(".git"))
    let destination = fixture.base.appendingPathComponent("frozen")
    _ = try JinfangPublishBuildSnapshot.copy(from: worktree, to: destination)
    var isDirectory: ObjCBool = false
    XCTAssertTrue(
      FileManager.default.fileExists(
        atPath: destination.appendingPathComponent(".git").path, isDirectory: &isDirectory))
    XCTAssertTrue(isDirectory.boolValue)
    XCTAssertEqual(try Data(contentsOf: worktree.appendingPathComponent(".git")), pointer)
    XCTAssertEqual(
      GitCommandRunner().run(
        ["ls-files", "--error-unmatch", "engine/build.mjs"], rootURL: destination
      ).terminationStatus, 0)
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(
        atPath: destination.appendingPathComponent(".git/objects").path), [])
  }

  func testSuccessfulCommandMustProduceTheIsolatedHomePage() throws {
    let fixture = try fixture()
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    try write("scripts/check.sh", "exit 0", root: fixture.root)
    let service = RepositoryPublishPreflightService(
      authorizationProvider: { $0.authorize() }, temporaryDirectory: { fixture.base },
      trustedExecutable: Self.fixtureTool)
    XCTAssertEqual(service.run(profile: fixture.profile).outcome, .failed(.buildFailed))
  }

  // These synthetic scripts exercise Git and Bash only. Node discovery is tested
  // independently, so the shell fixture can also run under an isolated test HOME.
  private static func fixtureTool(_ name: String) -> String? {
    switch name {
    case "bash": "/bin/bash"
    case "node": "/usr/bin/true"
    default: nil
    }
  }

  private func fixture() throws -> (base: URL, root: URL, profile: SiteProfile) {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(
      "JinfangPreflightTests-\(UUID().uuidString)", isDirectory: true)
    let root = base.appendingPathComponent("site", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try write(
      "package.json",
      #"{"name":"jinfang-site","scripts":{"build":"bash ./build.sh","check":"bash ./scripts/check.sh","dev":"node ./engine/dev.mjs","verify":"node ./scripts/verify-site.mjs public"}}"#,
      root: root)
    try write("build.sh", "# synthetic build", root: root)
    try write("engine/build.mjs", "// synthetic build", root: root)
    try write("engine/dev.mjs", "// synthetic dev", root: root)
    try write(
      ".gitignore",
      "private/\ncontent/private/\nstatic/private/\n.cache/\n.DS_Store\n**/.DS_Store\npublic/\n",
      root: root)
    try write("content/public.md", "synthetic committed input", root: root)
    try FileManager.default.createDirectory(
      at: root.appendingPathComponent("static"), withIntermediateDirectories: true)
    try write(
      "scripts/check.sh",
      """
      set -euo pipefail
      test "$STRICT_CHECKS" = 1
      test "$SSG_PREVIEW_DRAFTS" = 0
      test -z "$(git ls-files -- private content/private static/private)"
      test ! -d content/private
      test ! -d static/private
      mkdir -p "$SSG_OUTPUT_DIR"
      printf synthetic > "$SSG_OUTPUT_DIR/index.html"
      """, root: root)
    try git(["init", "--quiet", "--template="], at: root)
    try git(["add", "--all"], at: root)
    var profile = SiteProfile(name: "Jinfang fixture", siteKind: .jinfang)
    profile.localRepositoryRootPath = root.path
    return (base, root, profile)
  }

  private func write(_ path: String, _ text: String, root: URL) throws {
    let target = root.appendingPathComponent(path)
    try FileManager.default.createDirectory(
      at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: target)
  }

  @discardableResult
  private func git(_ arguments: [String], at root: URL) throws -> String {
    let result = GitCommandRunner().run(arguments, rootURL: root)
    guard result.terminationStatus == 0, !result.wasOutputTruncated, !result.didTimeOut else {
      throw NSError(
        domain: "JinfangPreflightTests", code: Int(result.terminationStatus),
        userInfo: [NSLocalizedDescriptionKey: result.output])
    }
    return result.standardOutput
  }
}
