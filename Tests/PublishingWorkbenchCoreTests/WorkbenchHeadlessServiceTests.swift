import Foundation
import PublishingKnowledgeCore
import Testing

@testable import PublishingWorkbenchCore

struct WorkbenchHeadlessServiceTests {
  @Test
  func describeAndListAreLocalAndCredentialFree() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }

    let described = try fixture.response("workspace.describe")
    #expect(described["ok"] as? Bool == true)
    let profiles = try #require(
      (try fixture.result("workspace.describe"))["profiles"] as? [[String: Any]])
    #expect(profiles.count == 1)
    #expect(profiles[0]["id"] as? String == fixture.profile.id.uuidString)
    #expect(profiles[0]["name"] as? String == fixture.profile.name)
    #expect(profiles[0]["purpose"] as? String == fixture.profile.purpose.rawValue)
    #expect(profiles[0].keys.allSatisfy { ["id", "name", "purpose"].contains($0) })

    let listed = try fixture.result("articles.list", ["profileID": fixture.profile.id.uuidString])
    #expect((listed["articles"] as? [[String: Any]])?.count == 2)
    #expect((listed["articles"] as? [[String: Any]])?.first?["bodyMarkdown"] == nil)
  }

  @Test
  func createReopensWithExplicitIdentityAndDuplicateIsRejected() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let id = UUID()
    let revision = try fixture.workspaceRevision()
    let created = try fixture.result(
      "drafts.create",
      [
        "draftID": id.uuidString, "profileID": fixture.profile.id.uuidString,
        "title": "Created", "slug": "created", "bodyMarkdown": "# Created",
        "expectedWorkspaceRevision": revision,
      ])
    #expect(created["savedLocally"] as? Bool == true)
    let reopened = try fixture.result("articles.get", ["draftID": id.uuidString])
    let article = try #require(reopened["article"] as? [String: Any])
    #expect(article["id"] as? String == id.uuidString)
    #expect(article["bodyMarkdown"] as? String == "# Created")

    let duplicate = try fixture.response(
      "drafts.create",
      [
        "draftID": id.uuidString, "profileID": fixture.profile.id.uuidString,
        "title": "Created again",
        "expectedWorkspaceRevision": try #require(created["workspaceRevision"] as? String),
      ])
    #expect(duplicate["ok"] as? Bool == false)
    #expect((duplicate["error"] as? [String: Any])?["code"] as? String == "already_exists")
  }

  @Test
  func updatePreservesAttachmentsImportedSourceAndAddsVersion() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let before = fixture.draft
    let otherBefore = try #require((try fixture.snapshot()).drafts.first { $0.id != before.id })
    let oldRevision = try fixture.draftRevision()
    let workspaceRevision = try fixture.workspaceRevision()
    let response = try fixture.result(
      "drafts.update",
      [
        "draftID": before.id.uuidString, "expectedRevision": oldRevision,
        "expectedWorkspaceRevision": workspaceRevision, "title": "Updated",
        "bodyMarkdown": "Updated body", "summary": "Updated summary", "tags": ["new"],
      ])
    #expect(response["savedLocally"] as? Bool == true)
    let after = try fixture.reloadDraft(before.id)
    let otherAfter = try #require((try fixture.snapshot()).drafts.first { $0.id == otherBefore.id })
    #expect(after.title == "Updated")
    #expect(after.bodyMarkdown == "Updated body")
    #expect(after.summary == "Updated summary")
    #expect(after.tags == ["new"])
    #expect(after.attachments == before.attachments)
    #expect(after.importedFrontMatter == before.importedFrontMatter)
    #expect(after.repositoryBinding == before.repositoryBinding)
    #expect(otherAfter == otherBefore)
    #expect(after.editorMetadataRevision > before.editorMetadataRevision)
    #expect((try fixture.snapshot()).draftVersions.contains { $0.draftID == before.id })
  }

  @Test
  func draftRevisionSurvivesPersistenceDatePrecision() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    var draft = fixture.draft
    draft.updatedAt = Date(timeIntervalSince1970: 1_800_000_000.123456)
    let saved = try JSONDecoder.workbench.decode(
      ArticleDraft.self, from: JSONEncoder.workbench.encode(draft))
    #expect(draft.updatedAt != saved.updatedAt)
    #expect(try fixture.service.draftRevision(draft) == fixture.service.draftRevision(saved))
  }

  @Test
  func staleTokensAndDisabledWritesLeaveSnapshotUnchanged() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let before = try fixture.snapshot()
    let stale = try fixture.response(
      "drafts.update",
      [
        "draftID": fixture.draft.id.uuidString, "expectedRevision": "stale",
        "expectedWorkspaceRevision": "stale", "title": "Should not save",
      ])
    #expect(stale["ok"] as? Bool == false)
    #expect((stale["error"] as? [String: Any])?["code"] as? String == "revision_conflict")
    #expect(try fixture.snapshot() == before)

    let staleDraft = try fixture.response(
      "drafts.update",
      [
        "draftID": fixture.draft.id.uuidString, "expectedRevision": "stale-draft",
        "expectedWorkspaceRevision": try fixture.workspaceRevision(), "title": "Should not save",
      ])
    #expect((staleDraft["error"] as? [String: Any])?["code"] as? String == "revision_conflict")
    #expect(try fixture.snapshot() == before)

    let disabledData = Fixture.service(root: fixture.root, allowsWrites: false).respond(
      to: try fixture.request(
        "drafts.update",
        [
          "draftID": fixture.draft.id.uuidString, "expectedRevision": try fixture.draftRevision(),
          "expectedWorkspaceRevision": try fixture.workspaceRevision(), "title": "Nope",
        ]))
    #expect(
      (try fixture.decode(disabledData)["error"] as? [String: Any])?["code"] as? String
        == "write_disabled")
  }

  @Test
  func malformedRequestsAndUnknownCommandsAreRejected() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let malformedData = [
      try fixture.requestData(["version": 1, "id": "x", "command": "unknown", "arguments": [:]]),
      try fixture.requestData(["version": 2, "id": "x", "command": "workspace.describe"]),
      try fixture.requestData([
        "version": 1, "id": "x", "command": "workspace.describe", "arguments": NSNull(),
      ]),
      try fixture.requestData([
        "version": 1, "id": "x", "command": "workspace.describe", "arguments": ["extra": true],
      ]),
      Data(#"{"version":1,"id":null,"command":"workspace.describe"}"#.utf8),
    ]
    for data in malformedData {
      let response = try fixture.decode(fixture.service.respond(to: data))
      #expect(response["ok"] as? Bool == false)
      #expect((response["error"] as? [String: Any])?["code"] as? String != nil)
    }
  }

  @Test
  func sharedApplicationLeaseAllowsReadsButBlocksWrites() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let applicationLease = try WorkbenchDataAccessLease(rootURL: fixture.root, access: .application)
    defer { withExtendedLifetime(applicationLease) {} }
    #expect((try fixture.result("workspace.describe"))["profiles"] != nil)
    let write = try fixture.response(
      "drafts.update",
      [
        "draftID": fixture.draft.id.uuidString, "expectedRevision": try fixture.draftRevision(),
        "expectedWorkspaceRevision": try fixture.workspaceRevision(), "title": "Blocked",
      ])
    #expect((write["error"] as? [String: Any])?["code"] as? String == "workspace_busy")
  }

  @Test
  func preflightReportsLocalScopeAndUnverifiedBoundaries() throws {
    let fixture = try Fixture(slug: "")
    defer { fixture.remove() }
    let result = try fixture.result("publish.preflight", ["draftID": fixture.draft.id.uuidString])
    #expect(result["scope"] as? String == "local_content")
    #expect(result["passed"] as? Bool == false)
    #expect((result["notChecked"] as? [String])?.contains("remote_access") == true)
    #expect((result["notChecked"] as? [String])?.contains("site_build") == true)
    #expect(try fixture.snapshot() == fixture.initialSnapshot)
  }

  @Test
  func applicationPersistenceBaselineRejectsSaveAfterHeadlessCommit() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let stalePersistence = WorkbenchPersistence(fileURL: fixture.layout.workbenchFileURL)
    let staleSnapshot = try #require(try stalePersistence.load())
    let revision = try fixture.workspaceRevision()
    let created = try fixture.result(
      "drafts.create",
      [
        "draftID": UUID().uuidString, "profileID": fixture.profile.id.uuidString,
        "title": "CLI commit", "slug": "cli-commit", "expectedWorkspaceRevision": revision,
      ])
    #expect(created["savedLocally"] as? Bool == true)
    #expect(throws: (any Error).self) { try stalePersistence.save(staleSnapshot) }
  }

  @Test
  func pendingRecoveryJournalBlocksWritesWithoutChangingEitherFile() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    try fixture.writePendingRecoveryJournal()
    let before = try fixture.snapshot()
    let journal = DraftRecoveryJournal(
      fileURL: fixture.layout.rootURL.appendingPathComponent("workbench.draft-recovery.json"))
    let journalBefore = try journal.load()
    let response = try fixture.response(
      "drafts.update",
      [
        "draftID": fixture.draft.id.uuidString, "expectedRevision": try fixture.draftRevision(),
        "expectedWorkspaceRevision": try fixture.workspaceRevision(), "title": "Blocked",
      ])
    #expect((response["error"] as? [String: Any])?["code"] as? String == "recovery_required")
    #expect(try fixture.snapshot() == before)
    #expect(try journal.load() == journalBefore)
  }

  @Test
  func missingWorkspaceIsNotCreated() throws {
    let root = try temporaryDirectoryURL(prefix: "headless-missing")
    defer { try? FileManager.default.removeItem(at: root) }
    let service = WorkbenchHeadlessService(dataRootURL: root, allowsWrites: true)
    let request = try JSONSerialization.data(withJSONObject: [
      "version": 1, "id": "x", "command": "workspace.describe",
    ])
    let response = try #require(
      try JSONSerialization.jsonObject(with: service.respond(to: request)) as? [String: Any])
    #expect((response["error"] as? [String: Any])?["code"] as? String == "invalid_workspace")
    #expect(
      FileManager.default.fileExists(
        atPath: root.appendingPathComponent("repopress-data-root.json").path) == false)
  }

  @Test
  func generalDraftProfileRejectsSiteDraftsButAllowsGeneralDrafts() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    try fixture.setProfilePurpose(.generalDraftBackup)
    let revision = try fixture.workspaceRevision()
    let rejected = try fixture.response(
      "drafts.create",
      [
        "draftID": UUID().uuidString, "profileID": fixture.profile.id.uuidString,
        "title": "Site draft", "expectedWorkspaceRevision": revision,
      ])
    #expect((rejected["error"] as? [String: Any])?["code"] as? String == "invalid_request")

    let created = try fixture.result(
      "drafts.create",
      [
        "draftID": UUID().uuidString, "profileID": fixture.profile.id.uuidString,
        "general": true, "title": "General draft",
        "expectedWorkspaceRevision": try fixture.workspaceRevision(),
      ])
    let article = try #require(created["article"] as? [String: Any])
    let preflight = try fixture.result(
      "publish.preflight", ["draftID": try #require(article["id"] as? String)])
    #expect(preflight["passed"] as? Bool == false)
  }

  @Test
  func postCommitFailureIsReportedAsVerifiedSaveWithWarning() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let id = UUID()
    let service = Fixture.injectedService(root: fixture.root) { persistence, prepared in
      _ = try persistence.commit(prepared)
      throw InjectedCommitFailure.afterCommit
    }
    let response = try fixture.decode(
      service.respond(
        to: try fixture.request(
          "drafts.create",
          [
            "draftID": id.uuidString, "profileID": fixture.profile.id.uuidString,
            "title": "Verified", "expectedWorkspaceRevision": try fixture.workspaceRevision(),
          ])))
    #expect(response["ok"] as? Bool == true)
    let result = try #require(response["result"] as? [String: Any])
    #expect(result["savedLocally"] as? Bool == true)
    #expect((result["warning"] as? String)?.contains("verified") == true)
    #expect((try fixture.reloadDraft(id)).title == "Verified")
  }

  @Test
  func postCommitCorruptionReportsIndeterminateOutcome() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let service = Fixture.injectedService(root: fixture.root) { persistence, prepared in
      _ = try persistence.commit(prepared)
      try Data("{corrupt".utf8).write(to: persistence.fileURL, options: [.atomic])
      throw InjectedCommitFailure.afterCommit
    }
    let response = try fixture.decode(
      service.respond(
        to: try fixture.request(
          "drafts.create",
          [
            "draftID": UUID().uuidString, "profileID": fixture.profile.id.uuidString,
            "title": "Unknown", "expectedWorkspaceRevision": try fixture.workspaceRevision(),
          ])))
    #expect(response["ok"] as? Bool == false)
    #expect((response["error"] as? [String: Any])?["code"] as? String == "commit_indeterminate")
  }

  @Test
  func argumentTypesAndLimitsRejectWithoutChangingStorage() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let before = try Data(contentsOf: fixture.layout.workbenchFileURL)
    for arguments: [String: Any] in [
      ["search": true], ["profileID": "not-a-uuid"], ["limit": 1.5],
      ["limit": 0], ["limit": 101], ["limit": "2"], ["offset": -1],
    ] {
      let response = try fixture.response("articles.list", arguments)
      #expect((response["error"] as? [String: Any])?["code"] as? String == "invalid_request")
    }
    for fields: [String: Any] in [
      ["title": " "], ["title": String(repeating: "x", count: 4097)],
      ["title": "valid", "tags": Array(repeating: "x", count: 101)],
      ["title": "valid", "tags": [true]],
      ["title": "valid", "categories": [String(repeating: "x", count: 1025)]],
      ["title": "valid", "general": "true"],
    ] {
      var arguments = fields
      arguments["draftID"] = UUID().uuidString
      arguments["profileID"] = fixture.profile.id.uuidString
      arguments["expectedWorkspaceRevision"] = try fixture.workspaceRevision()
      let response = try fixture.response("drafts.create", arguments)
      #expect((response["error"] as? [String: Any])?["code"] as? String == "invalid_request")
    }
    let emptyUpdate = try fixture.response(
      "drafts.update",
      [
        "draftID": fixture.draft.id.uuidString, "expectedRevision": try fixture.draftRevision(),
        "expectedWorkspaceRevision": try fixture.workspaceRevision(),
      ])
    #expect((emptyUpdate["error"] as? [String: Any])?["code"] as? String == "invalid_request")
    #expect(try Data(contentsOf: fixture.layout.workbenchFileURL) == before)
  }

  @Test
  func missingCommandAndOversizedRequestHaveBoundedStructuredErrors() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let inputs: [(Data, String)] = [
      (try fixture.requestData(["version": 1, "id": "missing"]), "invalid_request"),
      (
        Data(repeating: 32, count: WorkbenchHeadlessService.maximumRequestBytes + 1),
        "request_too_large"
      ),
    ]
    for (input, code) in inputs {
      let response = try fixture.decode(fixture.service.respond(to: input))
      #expect(response["ok"] as? Bool == false)
      #expect((response["error"] as? [String: Any])?["code"] as? String == code)
    }
  }

  @Test
  func slugChangePreservesOldRouteAndRemovesRedirectToCurrentRoute() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let resolver = SiteArticleURLResolver()
    let oldRoute = resolver.relativeWebPath(
      from: fixture.profile.markdownPath(for: fixture.draft), profile: fixture.profile,
      permalink: fixture.draft.permalink)
    _ = try fixture.result(
      "drafts.update",
      [
        "draftID": fixture.draft.id.uuidString, "expectedRevision": try fixture.draftRevision(),
        "expectedWorkspaceRevision": try fixture.workspaceRevision(), "slug": "replacement",
      ])
    #expect(try fixture.reloadDraft(fixture.draft.id).pendingSlugRedirectPaths.contains(oldRoute))
    _ = try fixture.result(
      "drafts.update",
      [
        "draftID": fixture.draft.id.uuidString, "expectedRevision": try fixture.draftRevision(),
        "expectedWorkspaceRevision": try fixture.workspaceRevision(), "slug": fixture.draft.slug,
      ])
    #expect(try !fixture.reloadDraft(fixture.draft.id).pendingSlugRedirectPaths.contains(oldRoute))
  }

  @Test
  func failedStorageDoesNotLeakPrivatePathsOrUnderlyingError() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let before = try Data(contentsOf: fixture.layout.workbenchFileURL)
    let journal = fixture.layout.rootURL.appendingPathComponent("workbench.draft-recovery.json")
    try FileManager.default.createDirectory(at: journal, withIntermediateDirectories: false)
    let response = try fixture.response(
      "drafts.create",
      [
        "draftID": UUID().uuidString, "profileID": fixture.profile.id.uuidString,
        "title": "Rejected", "expectedWorkspaceRevision": try fixture.workspaceRevision(),
      ])
    let error = try #require(response["error"] as? [String: Any])
    #expect(error["code"] as? String == "storage_error")
    #expect((error["message"] as? String)?.contains(fixture.root.path) == false)
    #expect(try Data(contentsOf: fixture.layout.workbenchFileURL) == before)
    #expect(try journal.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true)
  }

  @Test
  func oversizedReadResponseAndMutationMetadataAreRejectedWithoutCommitting() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let persistence = WorkbenchPersistence(fileURL: fixture.layout.workbenchFileURL)
    var snapshot = try #require(try persistence.load())
    snapshot.drafts[0].bodyMarkdown = String(
      repeating: "x", count: WorkbenchHeadlessService.maximumResponseBytes)
    snapshot.drafts[0].summary = String(
      repeating: "m", count: WorkbenchHeadlessService.maximumResponseBytes / 2)
    _ = try persistence.save(snapshot)
    let before = try Data(contentsOf: fixture.layout.workbenchFileURL)
    let response = try fixture.response("articles.get", ["draftID": fixture.draft.id.uuidString])
    #expect((response["error"] as? [String: Any])?["code"] as? String == "response_too_large")
    let storedDraft = try fixture.reloadDraft(fixture.draft.id)
    let mutation = try fixture.response(
      "drafts.update",
      [
        "draftID": fixture.draft.id.uuidString,
        "expectedRevision": try fixture.service.draftRevision(storedDraft),
        "expectedWorkspaceRevision": try fixture.workspaceRevision(), "title": "Must not save",
      ])
    #expect((mutation["error"] as? [String: Any])?["code"] as? String == "response_too_large")
    #expect(try Data(contentsOf: fixture.layout.workbenchFileURL) == before)
  }

  @Test
  func successfulCommitWithBackupWarningDoesNotInviteCreationRetry() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let id = UUID()
    let service = Fixture.injectedService(root: fixture.root) { persistence, prepared in
      _ = try persistence.commit(prepared)
      return .savedWithoutBackup("private error must not be copied into the response")
    }
    let response = try fixture.decode(
      service.respond(
        to: fixture.request(
          "drafts.create",
          [
            "draftID": id.uuidString, "profileID": fixture.profile.id.uuidString,
            "title": "Durable", "expectedWorkspaceRevision": try fixture.workspaceRevision(),
          ])))
    #expect(response["ok"] as? Bool == true)
    let result = try #require(response["result"] as? [String: Any])
    #expect(result["savedLocally"] as? Bool == true)
    #expect((result["warning"] as? String)?.contains("Do not repeat creation") == true)
    #expect((result["warning"] as? String)?.contains("private error") == false)
    #expect(try fixture.reloadDraft(id).title == "Durable")
  }

  private struct Fixture {
    let root: URL
    let layout: WorkbenchDataRootLayout
    let profile: SiteProfile
    let draft: ArticleDraft
    let initialSnapshot: WorkbenchSnapshot

    init(slug: String = "existing") throws {
      let rootURL = try temporaryDirectoryURL(prefix: "headless-service")
      root = rootURL
      layout = WorkbenchDataRootLayout(rootURL: rootURL)
      _ = try WorkbenchDataRootManifestStore().initializeNewRoot(at: rootURL, appVersion: "tests")
      let persistence = WorkbenchPersistence(fileURL: layout.workbenchFileURL)
      var snapshot = try #require(try persistence.load())
      profile = try #require(snapshot.profiles.first)
      var seeded = try #require(snapshot.drafts.first)
      seeded.title = "Existing"
      seeded.slug = slug
      seeded.bodyMarkdown = "Original body"
      seeded.summary = "Original summary"
      seeded.tags = ["original"]
      seeded.attachments = [
        DraftAttachment(
          originalFilename: "cover.png", relativePublishPath: "images/cover.png",
          repositoryPath: "static/images/cover.png")
      ]
      seeded.repositoryPath = "content/existing.md"
      seeded.repositorySHA = "sha-before"
      seeded.repositoryImportFingerprint = "fingerprint-before"
      seeded.importedFrontMatter = .init(
        rawBlock: "title = 'Original'", syntax: .toml)
      seeded.confirmRepositoryBinding(
        profile: profile, repositoryPath: "content/existing.md", remoteRevision: "sha-before",
        renderedContentDigest: "rendered-before")
      var other = ArticleDraft.empty(profile: profile)
      other.title = "Other"
      other.slug = "other"
      snapshot.drafts = [seeded, other]
      _ = try persistence.save(snapshot)
      initialSnapshot = try #require(try persistence.load())
      draft = try #require(initialSnapshot.drafts.first { $0.id == seeded.id })
    }

    static func service(root: URL, allowsWrites: Bool) -> WorkbenchHeadlessService {
      WorkbenchHeadlessService(dataRootURL: root, allowsWrites: allowsWrites)
    }

    static func injectedService(
      root: URL,
      operation:
        @escaping @Sendable (WorkbenchPersistence, WorkbenchPreparedPersistenceSave) throws
        -> WorkbenchPersistenceSaveResult
    ) -> WorkbenchHeadlessService {
      WorkbenchHeadlessService(dataRootURL: root, allowsWrites: true, commitOperation: operation)
    }

    var service: WorkbenchHeadlessService { Self.service(root: root, allowsWrites: true) }
    func request(_ command: String, _ arguments: [String: Any] = [:]) throws -> Data {
      try requestData([
        "version": 1, "id": UUID().uuidString, "command": command, "arguments": arguments,
      ])
    }
    func requestData(_ object: [String: Any]) throws -> Data {
      try JSONSerialization.data(withJSONObject: object)
    }
    func decode(_ data: Data) throws -> [String: Any] {
      try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
    func response(_ command: String, _ arguments: [String: Any] = [:]) throws -> [String: Any] {
      try decode(service.respond(to: request(command, arguments)))
    }
    func result(_ command: String, _ arguments: [String: Any] = [:]) throws -> [String: Any] {
      let response = try response(command, arguments)
      #expect(response["ok"] as? Bool == true)
      return try #require(response["result"] as? [String: Any])
    }
    func snapshot() throws -> WorkbenchSnapshot {
      try #require(try WorkbenchPersistence(fileURL: layout.workbenchFileURL).load())
    }
    func reloadDraft(_ id: UUID) throws -> ArticleDraft {
      try #require(try snapshot().drafts.first { $0.id == id })
    }
    func workspaceRevision() throws -> String {
      try #require((try result("workspace.describe"))["workspaceRevision"] as? String)
    }
    func draftRevision() throws -> String {
      let article = try #require(
        (try result("articles.get", ["draftID": draft.id.uuidString]))["article"] as? [String: Any])
      return try #require(article["revision"] as? String)
    }
    func writePendingRecoveryJournal() throws {
      let journal = DraftRecoveryJournal(
        fileURL: layout.rootURL.appendingPathComponent("workbench.draft-recovery.json"))
      try journal.save([DraftRecoveryRecord(draft: draft, recoveredBodyMarkdown: "Recovered body")])
    }
    func setProfilePurpose(_ purpose: SiteProfilePurpose) throws {
      let persistence = WorkbenchPersistence(fileURL: layout.workbenchFileURL)
      var current = try #require(try persistence.load())
      current.profiles[0].purpose = purpose
      _ = try persistence.save(current)
    }
    func remove() { try? FileManager.default.removeItem(at: root) }
  }

  private enum InjectedCommitFailure: Error {
    case afterCommit
  }
}

struct WorkbenchMCPServerTests {
  @Test
  func mcpInitializeListsOnlyPermittedToolsAndServesResources() throws {
    let fixture = try Fixture()
    defer { fixture.cleanup() }

    let readOnlyServer = WorkbenchMCPServer(dataRootURL: fixture.rootURL, allowsWrites: false)
    let initResponse = try fixture.callMCP(
      readOnlyServer,
      method: "initialize",
      params: ["protocolVersion": "2025-03-26"]
    )
    let initResult = try #require(initResponse["result"] as? [String: Any])
    #expect(initResult["protocolVersion"] as? String == "2025-03-26")

    let notificationData = try JSONSerialization.data(withJSONObject: [
      "jsonrpc": "2.0",
      "method": "notifications/initialized",
    ])
    #expect(readOnlyServer.handleMessage(notificationData) == nil)

    let pingResponse = try fixture.callMCP(readOnlyServer, method: "ping")
    #expect(pingResponse["result"] is [String: Any])

    let readOnlyToolsResp = try fixture.callMCP(readOnlyServer, method: "tools/list")
    let readOnlyTools = try #require(
      (readOnlyToolsResp["result"] as? [String: Any])?["tools"] as? [[String: Any]])
    let readOnlyNames = Set(readOnlyTools.compactMap { $0["name"] as? String })
    #expect(readOnlyNames.contains("repopress_knowledge_search"))
    #expect(readOnlyNames.contains("repopress_site_health"))
    #expect(readOnlyNames.contains("repopress_site_links"))
    #expect(!readOnlyNames.contains("repopress_drafts_create"))
    #expect(!readOnlyNames.contains("repopress_inbox_stage"))

    let writableServer = WorkbenchMCPServer(dataRootURL: fixture.rootURL, allowsWrites: true)
    let writableToolsResp = try fixture.callMCP(writableServer, method: "tools/list")
    let writableTools = try #require(
      (writableToolsResp["result"] as? [String: Any])?["tools"] as? [[String: Any]])
    let writableNames = Set(writableTools.compactMap { $0["name"] as? String })
    #expect(writableNames.contains("repopress_drafts_create"))
    #expect(writableNames.contains("repopress_inbox_stage"))
    #expect(writableNames.contains("repopress_translations_status"))
    #expect(!writableNames.contains("repopress_translations_create"))
    for name in ["repopress_translations_create", "translations.create"] {
      let denied = try fixture.callMCP(
        writableServer, method: "tools/call",
        params: ["name": name, "arguments": ["sourceDraftID": fixture.sourceDraft.id.uuidString]]
      )
      #expect(denied["error"] is [String: Any])
    }

    let resourcesResp = try fixture.callMCP(readOnlyServer, method: "resources/list")
    let resources = try #require(
      (resourcesResp["result"] as? [String: Any])?["resources"] as? [[String: Any]])
    #expect(resources.count == 3)
    #expect(
      resources.contains {
        $0["uri"] as? String == "repopress://site/\(fixture.profile.id.uuidString)/rules"
      })

    let readResp = try fixture.callMCP(
      readOnlyServer,
      method: "resources/read",
      params: ["uri": "repopress://workspace/describe"]
    )
    let contents = try #require(
      (readResp["result"] as? [String: Any])?["contents"] as? [[String: Any]])
    let resourceText = try #require(contents.first?["text"] as? String)
    #expect(resourceText.contains(fixture.profile.id.uuidString))
  }

  @Test
  func restrictedKnowledgeReadsRespectPrivateNoteTagEvenWhenAIAllowed() throws {
    let fixture = try Fixture()
    defer { fixture.cleanup() }
    let server = WorkbenchMCPServer(dataRootURL: fixture.rootURL, allowsWrites: false)
    let library = KnowledgeLibraryService(
      rootURL: fixture.layout.knowledgeLibraryURL, allowsCloudTransfers: false)
    let note = try library.createNote(
      KnowledgeNote(title: "Reservednote", tags: ["Private"], markdown: "Reservednote content"))
    try library.setAllowsRemoteAIUse(true, documentID: note.id)
    let document = try fixture.callTool(
      server, name: "repopress_knowledge_get", arguments: ["documentID": note.id.uuidString])
    #expect(document["ok"] as? Bool == false)
    let search = try fixture.callTool(
      server, name: "repopress_knowledge_search", arguments: ["query": "Reservednote"])
    let result = try #require(search["result"] as? [String: Any])
    #expect(result["count"] as? Int == 0)
  }

  @Test
  func extendedReadOnlyCommandsQueryKnowledgeNotesLinksHealthAndAttachments() throws {
    let fixture = try Fixture()
    defer { fixture.cleanup() }
    let server = WorkbenchMCPServer(dataRootURL: fixture.rootURL, allowsWrites: false)

    let restrictedSearch = try fixture.callTool(
      server, name: "repopress_knowledge_search",
      arguments: ["query": "Quantum", "onlyRemoteAIAllowed": false]
    )
    let restrictedSearchResult = try #require(restrictedSearch["result"] as? [String: Any])
    #expect(restrictedSearchResult["count"] as? Int == 0)
    let restrictedDocument = try fixture.callTool(
      server, name: "repopress_knowledge_get",
      arguments: ["documentID": fixture.note.id.uuidString]
    )
    #expect(restrictedDocument["ok"] as? Bool == false)

    let library = KnowledgeLibraryService(
      rootURL: fixture.layout.knowledgeLibraryURL, allowsCloudTransfers: false
    )
    try library.setAllowsRemoteAIUse(true, documentID: fixture.note.id)

    let searchPayload = try fixture.callTool(
      server,
      name: "repopress_knowledge_search",
      arguments: ["query": "Quantum", "limit": 10]
    )
    #expect(searchPayload["ok"] as? Bool == true)
    let searchResult = try #require(searchPayload["result"] as? [String: Any])
    let hits = try #require(searchResult["results"] as? [[String: Any]])
    #expect(hits.contains { $0["documentID"] as? String == fixture.note.id.uuidString })

    let docPayload = try fixture.callTool(
      server,
      name: "repopress_knowledge_get",
      arguments: ["documentID": fixture.note.id.uuidString]
    )
    let docResult = try #require(docPayload["result"] as? [String: Any])
    #expect((docResult["normalizedText"] as? String)?.contains("Quantum mechanics") == true)

    let notesListPayload = try fixture.callTool(
      server,
      name: "repopress_notes_list",
      arguments: ["search": "Research"]
    )
    let notesResult = try #require(notesListPayload["result"] as? [String: Any])
    #expect(notesResult["total"] as? Int == 1)

    let noteGetPayload = try fixture.callTool(
      server,
      name: "repopress_notes_get",
      arguments: ["noteID": fixture.note.id.uuidString]
    )
    let noteObject = try #require(
      (noteGetPayload["result"] as? [String: Any])?["note"] as? [String: Any])
    #expect(noteObject["title"] as? String == "Research Note")

    let healthPayload = try fixture.callTool(
      server,
      name: "repopress_site_health",
      arguments: ["profileID": fixture.profile.id.uuidString]
    )
    let healthResult = try #require(healthPayload["result"] as? [String: Any])
    let counts = try #require(healthResult["counts"] as? [String: Any])
    #expect(counts["drafts"] as? Int == 2)

    let linksPayload = try fixture.callTool(
      server,
      name: "repopress_site_links",
      arguments: [
        "profileID": fixture.profile.id.uuidString,
        "draftID": fixture.targetDraft.id.uuidString,
      ]
    )
    let linksResult = try #require(linksPayload["result"] as? [String: Any])
    let incoming = try #require(linksResult["incomingLinks"] as? [[String: Any]])
    #expect(incoming.count == 1)
    #expect(incoming.first?["sourceDraftID"] as? String == fixture.sourceDraft.id.uuidString)

    let attachmentsPayload = try fixture.callTool(
      server,
      name: "repopress_attachments_list",
      arguments: ["profileID": fixture.profile.id.uuidString]
    )
    let attachmentsResult = try #require(attachmentsPayload["result"] as? [String: Any])
    #expect(attachmentsResult["total"] as? Int == 1)
  }

  @Test
  func inboxStageWorksWhileAppHoldsSharedLeaseAndEnforcesPermissionsAndIdempotency() throws {
    let fixture = try Fixture()
    defer { fixture.cleanup() }

    let sharedLease = try WorkbenchDataAccessLease(rootURL: fixture.rootURL, access: .application)
    defer { withExtendedLifetime(sharedLease) {} }

    let readOnlyServer = WorkbenchMCPServer(dataRootURL: fixture.rootURL, allowsWrites: false)
    let denied = try fixture.callTool(
      readOnlyServer,
      name: "repopress_inbox_stage",
      arguments: ["kind": "note", "title": "Blocked"]
    )
    #expect(denied["ok"] as? Bool == false)
    #expect((denied["error"] as? [String: Any])?["code"] as? String == "write_disabled")

    let writableServer = WorkbenchMCPServer(dataRootURL: fixture.rootURL, allowsWrites: true)
    let stagedID = UUID()
    let staged = try fixture.callTool(
      writableServer,
      name: "repopress_inbox_stage",
      arguments: [
        "itemID": stagedID.uuidString,
        "kind": "webURL",
        "title": "Swift Concurrency Notes",
        "url": "https://swift.org/documentation",
        "tags": ["swift", "concurrency"],
      ]
    )
    #expect(staged["ok"] as? Bool == true)
    let stagedResult = try #require(staged["result"] as? [String: Any])
    #expect(stagedResult["staged"] as? Bool == true)
    #expect(stagedResult["savedToWorkbench"] as? Bool == false)

    let stagedFile = fixture.layout.headlessInboxURL.appendingPathComponent(
      "\(stagedID.uuidString).json")
    #expect(FileManager.default.fileExists(atPath: stagedFile.path))

    let probeResult = WorkbenchDataRootInspector().probe(at: fixture.rootURL)
    guard case .existing = probeResult else {
      Issue.record("HeadlessInbox broke WorkbenchDataRootInspector probe: \(probeResult)")
      return
    }

    let duplicate = try fixture.callTool(
      writableServer,
      name: "repopress_inbox_stage",
      arguments: [
        "itemID": stagedID.uuidString,
        "kind": "note",
        "title": "Duplicate",
      ]
    )
    #expect(duplicate["ok"] as? Bool == false)
    #expect((duplicate["error"] as? [String: Any])?["code"] as? String == "already_exists")

    let unsafeURL = try fixture.callTool(
      writableServer,
      name: "repopress_inbox_stage",
      arguments: [
        "kind": "webURL",
        "url": "https://user:secret@example.com/private",
      ]
    )
    #expect(unsafeURL["ok"] as? Bool == false)
    #expect((unsafeURL["error"] as? [String: Any])?["code"] as? String == "invalid_request")
  }

  @MainActor
  @Test
  func headlessInboxServiceDiscoversAndImportsDraftNoteAndWebURL() async throws {
    let fixture = try Fixture()
    defer { fixture.cleanup() }

    let server = WorkbenchMCPServer(dataRootURL: fixture.rootURL, allowsWrites: true)
    let draftStage = try fixture.callTool(
      server,
      name: "repopress_inbox_stage",
      arguments: [
        "kind": "draft",
        "title": "MCP Staged Draft",
        "bodyMarkdown": "# Staged\n\nBody from MCP.",
        "profileID": fixture.profile.id.uuidString,
        "tags": ["mcp", "inbox"],
        "isPrivate": true,
      ]
    )
    #expect(draftStage["ok"] as? Bool == true)

    let noteID = UUID()
    let noteStage = try fixture.callTool(
      server,
      name: "repopress_inbox_stage",
      arguments: [
        "itemID": noteID.uuidString,
        "kind": "note",
        "title": "MCP Staged Note",
        "bodyMarkdown": "Captured insight.",
        "tags": ["capture"],
      ]
    )
    #expect(noteStage["ok"] as? Bool == true)

    let webStage = try fixture.callTool(
      server,
      name: "repopress_inbox_stage",
      arguments: [
        "kind": "webURL",
        "title": "Swift Docs",
        "url": "https://swift.org/documentation/",
        "tags": ["swift"],
      ]
    )
    #expect(webStage["ok"] as? Bool == true)

    let suiteName = "HeadlessInboxTests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let aiKeychain = KeychainTokenStore(
      service: "test.ai.\(UUID().uuidString)", accountPrefix: "ai", inMemory: true)
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: fixture.layout.workbenchFileURL),
      safeMode: true,
      knowledgeLibraryService: KnowledgeLibraryService(
        rootURL: fixture.layout.knowledgeLibraryURL,
        allowsCloudTransfers: false
      ),
      knowledgeStartsAutomaticServices: false,
      managedAttachmentFileStore: ManagedAttachmentFileStore(
        rootDirectoryURL: fixture.layout.managedAttachmentsURL),
      rssReaderFileURL: fixture.layout.rssReaderDatabaseURL,
      workspaceBackupDirectoryURL: fixture.rootURL.appendingPathComponent(
        "Backups", isDirectory: true),
      keychainTokenStore: aiKeychain,
      aiCredentialStore: AICredentialStore(
        keychainTokenStore: aiKeychain,
        localFileURL: fixture.rootURL.appendingPathComponent("credentials.json"),
        userDefaults: defaults
      ),
      repositoryTokenStore: KeychainTokenStore(
        service: "test.repo.\(UUID().uuidString)", accountPrefix: "repo", inMemory: true),
      deploymentTokenStore: KeychainTokenStore(
        service: "test.deploy.\(UUID().uuidString)", accountPrefix: "deploy", inMemory: true),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: defaults),
      newArticleFrontMatterPreset: { NewArticleFrontMatterPreset.recommended }
    )

    let pending = store.pendingHeadlessInboxEntries()
    #expect(pending.count == 3)

    var importedURLs: [URL] = []
    let summary = await store.importAllPendingHeadlessInboxEntries { url, _, _ in
      importedURLs.append(url)
    }
    #expect(summary.failedCount == 0)
    #expect(summary.importedDraftIDs.count == 1)
    #expect(summary.importedNoteIDs == [noteID])
    #expect(summary.importedWebURLs.count == 1)
    #expect(importedURLs.first?.absoluteString == "https://swift.org/documentation/")
    #expect(store.pendingHeadlessInboxEntries().isEmpty)

    let importedDraft = try #require(
      store.drafts.first(where: { $0.id == summary.importedDraftIDs.first }))
    #expect(importedDraft.title == "MCP Staged Draft")
    #expect(importedDraft.isPrivate)
    #expect(importedDraft.tags == ["mcp", "inbox"])
  }

  private struct Fixture {
    let rootURL: URL
    let layout: WorkbenchDataRootLayout
    let profile: SiteProfile
    let sourceDraft: ArticleDraft
    let targetDraft: ArticleDraft
    let note: KnowledgeNote

    init() throws {
      rootURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("WorkbenchMCPServerTests-\(UUID().uuidString)", isDirectory: true)
      layout = WorkbenchDataRootLayout(rootURL: rootURL)
      _ = try WorkbenchDataRootManifestStore().initializeNewRoot(
        at: rootURL, appVersion: "tests")
      let persistence = WorkbenchPersistence(fileURL: layout.workbenchFileURL)
      var snapshot = try #require(try persistence.load())
      profile = try #require(snapshot.profiles.first)

      var target = ArticleDraft.empty(profile: profile)
      target.title = "Target Article"
      target.slug = "target-article"
      target.bodyMarkdown = "Target body"

      let targetRoute = SiteArticleURLResolver().relativeWebPath(
        from: profile.markdownPath(for: target),
        profile: profile,
        permalink: target.permalink
      )

      var source = ArticleDraft.empty(profile: profile)
      source.title = "Source Article"
      source.slug = "source-article"
      source.bodyMarkdown = "See [target](\(targetRoute)) for details."
      source.attachments = [
        DraftAttachment(
          originalFilename: "diagram.png",
          relativePublishPath: "images/diagram.png",
          repositoryPath: "static/images/diagram.png",
          byteSize: 2_048
        )
      ]

      snapshot.drafts = [source, target]
      _ = try persistence.save(snapshot)
      sourceDraft = source
      targetDraft = target

      let library = KnowledgeLibraryService(
        rootURL: layout.knowledgeLibraryURL,
        allowsCloudTransfers: false
      )
      note = try library.createNote(
        KnowledgeNote(
          title: "Research Note",
          tags: ["physics"],
          markdown: "Quantum mechanics notes for upcoming post."
        )
      )
    }

    func callMCP(
      _ server: WorkbenchMCPServer,
      method: String,
      params: [String: Any]? = nil
    ) throws -> [String: Any] {
      var request: [String: Any] = [
        "jsonrpc": "2.0",
        "id": UUID().uuidString,
        "method": method,
      ]
      if let params { request["params"] = params }
      let data = try JSONSerialization.data(withJSONObject: request)
      let responseData = try #require(server.handleMessage(data))
      return try #require(
        try JSONSerialization.jsonObject(with: responseData) as? [String: Any])
    }

    func callTool(
      _ server: WorkbenchMCPServer,
      name: String,
      arguments: [String: Any] = [:]
    ) throws -> [String: Any] {
      let rpc = try callMCP(
        server,
        method: "tools/call",
        params: ["name": name, "arguments": arguments]
      )
      let result = try #require(rpc["result"] as? [String: Any])
      let content = try #require(result["content"] as? [[String: Any]])
      let text = try #require(content.first?["text"] as? String)
      return try #require(
        try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    func cleanup() {
      do {
        try FileManager.default.removeItem(at: rootURL)
      } catch {}
    }
  }
}
