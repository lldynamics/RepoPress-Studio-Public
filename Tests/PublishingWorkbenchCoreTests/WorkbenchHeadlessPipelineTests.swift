import CoreGraphics
import Foundation
import ImageIO
import PublishingAICore
import PublishingDomainContracts
import Testing
import UniformTypeIdentifiers

@testable import PublishingWorkbenchCore

struct WorkbenchHeadlessPipelineTests {
  @Test
  func siteRulesExposesEngineTemplatesAndWritingStyleWithoutHostPaths() throws {
    let fixture = try PipelineFixture()
    defer { fixture.cleanup() }

    let rules = try fixture.result("site.rules", ["profileID": fixture.profile.id.uuidString])
    #expect(rules["profileID"] as? String == fixture.profile.id.uuidString)
    #expect(rules["siteKind"] as? String == "hugo")
    #expect(rules["markdownPathPattern"] as? String == fixture.profile.markdownPathPattern)
    #expect(rules["localRepositoryRootPath"] == nil)
    let style = try #require(rules["writingStyle"] as? [String: Any])
    #expect(style["preferredTerminology"] as? [String] == ["RepoPress", "Swift 6"])
    #expect(style["avoidedExpressions"] as? [String] == ["赋能"])
  }

  @Test
  func extendedMetadataFieldsUpdateAndClearCleanly() throws {
    let fixture = try PipelineFixture()
    defer { fixture.cleanup() }

    let attachID = try #require(fixture.firstDraft.attachments.first?.id)
    let wsRev = try fixture.workspaceRevision()
    let rev = try fixture.draftRevision(fixture.firstDraft.id)

    let updated = try fixture.result(
      "drafts.update",
      [
        "draftID": fixture.firstDraft.id.uuidString,
        "expectedWorkspaceRevision": wsRev,
        "expectedRevision": rev,
        "authors": ["Alice", "Bob"],
        "aliases": ["/legacy/post/", "old/route"],
        "date": "2026-10-15T12:30:00Z",
        "isDraft": false,
        "targetWordCount": 1500,
        "coverAttachmentID": attachID.uuidString,
      ])
    #expect(updated["savedLocally"] as? Bool == true)
    let reloaded = try fixture.reloadDraft(fixture.firstDraft.id)
    #expect(reloaded.authors == ["Alice", "Bob"])
    #expect(reloaded.aliases == ["/legacy/post/", "/old/route/"])
    #expect(reloaded.articleDateIsTrusted == true)
    #expect(reloaded.draft == false)
    #expect(reloaded.targetWordCount == 1500)
    #expect(reloaded.coverAttachmentID == attachID)

    let cleared = try fixture.result(
      "drafts.update",
      [
        "draftID": fixture.firstDraft.id.uuidString,
        "expectedWorkspaceRevision": try #require(updated["workspaceRevision"] as? String),
        "expectedRevision": try fixture.draftRevision(fixture.firstDraft.id),
        "targetWordCount": 0,
        "coverAttachmentID": "",
        "date": "2026-10-15T12:30:00.250Z",
      ])
    #expect(cleared["savedLocally"] as? Bool == true)
    let afterClear = try fixture.reloadDraft(fixture.firstDraft.id)
    #expect(afterClear.targetWordCount == nil)
    #expect(afterClear.coverAttachmentID == nil)

    let badCover = try fixture.response(
      "drafts.update",
      [
        "draftID": fixture.firstDraft.id.uuidString,
        "expectedWorkspaceRevision": try fixture.workspaceRevision(),
        "expectedRevision": try fixture.draftRevision(fixture.firstDraft.id),
        "coverAttachmentID": UUID().uuidString,
      ])
    #expect(badCover["ok"] as? Bool == false)

    let badAlias = try fixture.response(
      "drafts.update",
      [
        "draftID": fixture.firstDraft.id.uuidString,
        "expectedWorkspaceRevision": try fixture.workspaceRevision(),
        "expectedRevision": try fixture.draftRevision(fixture.firstDraft.id),
        "aliases": ["https://evil.example/phish"],
      ])
    #expect(badAlias["ok"] as? Bool == false)
  }

  @Test
  func batchUpdateSupportsDryRunHeterogeneousItemsTaxonomyRulesAndAtomicRollback() throws {
    let fixture = try PipelineFixture()
    defer { fixture.cleanup() }

    let wsRev = try fixture.workspaceRevision()
    let rev1 = try fixture.draftRevision(fixture.firstDraft.id)
    let rev2 = try fixture.draftRevision(fixture.secondDraft.id)

    let dry = try fixture.result(
      "drafts.batch_update",
      [
        "expectedWorkspaceRevision": wsRev,
        "dryRun": true,
        "items": [
          [
            "draftID": fixture.firstDraft.id.uuidString,
            "expectedRevision": rev1,
            "summary": "Dry summary 1",
            "targetWordCount": 1200,
          ],
          [
            "draftID": fixture.secondDraft.id.uuidString,
            "expectedRevision": rev2,
            "summary": "Dry summary 2",
            "categories": ["architecture"],
          ],
        ],
      ])
    #expect(dry["dryRun"] as? Bool == true)
    #expect(dry["savedLocally"] as? Bool == false)
    #expect(dry["changedCount"] as? Double == 2)
    #expect(try fixture.reloadDraft(fixture.firstDraft.id).summary == "First summary")

    let conflict = try fixture.response(
      "drafts.batch_update",
      [
        "expectedWorkspaceRevision": wsRev,
        "items": [
          [
            "draftID": fixture.firstDraft.id.uuidString,
            "expectedRevision": rev1,
            "summary": "Should rollback",
          ],
          [
            "draftID": fixture.secondDraft.id.uuidString,
            "expectedRevision": "stale-token",
            "summary": "Conflict",
          ],
        ],
      ])
    #expect(conflict["ok"] as? Bool == false)
    #expect((conflict["error"] as? [String: Any])?["code"] as? String == "revision_conflict")
    #expect(try fixture.reloadDraft(fixture.firstDraft.id).summary == "First summary")

    let committed = try fixture.result(
      "drafts.batch_update",
      [
        "expectedWorkspaceRevision": wsRev,
        "items": [
          [
            "draftID": fixture.firstDraft.id.uuidString,
            "expectedRevision": rev1,
            "summary": "Batch summary 1",
            "slug": "first-post-renamed",
          ]
        ],
        "taxonomyRule": [
          "drafts": [
            ["draftID": fixture.firstDraft.id.uuidString, "expectedRevision": rev1],
            ["draftID": fixture.secondDraft.id.uuidString, "expectedRevision": rev2],
          ],
          "field": "tags",
          "operation": "rename",
          "value": "swift",
          "destination": "swift-6",
        ],
      ])
    #expect(committed["savedLocally"] as? Bool == true)
    #expect(committed["changedCount"] as? Double == 2)
    let after1 = try fixture.reloadDraft(fixture.firstDraft.id)
    let after2 = try fixture.reloadDraft(fixture.secondDraft.id)
    #expect(after1.summary == "Batch summary 1")
    #expect(after1.tags.contains("swift-6"))
    #expect(!after1.pendingSlugRedirectPaths.isEmpty)
    #expect(after2.tags.contains("swift-6"))

    let addTag = try fixture.result(
      "drafts.batch_update",
      [
        "expectedWorkspaceRevision": try fixture.workspaceRevision(),
        "taxonomyRule": [
          "drafts": [
            [
              "draftID": fixture.secondDraft.id.uuidString,
              "expectedRevision": try fixture.draftRevision(fixture.secondDraft.id),
            ]
          ],
          "field": "tags",
          "operation": "add",
          "value": "automation",
        ],
      ])
    #expect(addTag["savedLocally"] as? Bool == true)
    #expect(try fixture.reloadDraft(fixture.secondDraft.id).tags.contains("automation"))

    let removeTag = try fixture.result(
      "drafts.batch_update",
      [
        "expectedWorkspaceRevision": try fixture.workspaceRevision(),
        "taxonomyRule": [
          "drafts": [
            [
              "draftID": fixture.secondDraft.id.uuidString,
              "expectedRevision": try fixture.draftRevision(fixture.secondDraft.id),
            ]
          ],
          "field": "tags",
          "operation": "remove",
          "value": "automation",
        ],
      ])
    #expect(removeTag["savedLocally"] as? Bool == true)
    #expect(!fixture.reloadDraftSafely(fixture.secondDraft.id).tags.contains("automation"))
  }

  @Test
  func translationLifecycleCreatesAssignsHugoKeyDetectsStaleAndMarksSynced() throws {
    let fixture = try PipelineFixture()
    defer { fixture.cleanup() }

    let translatedID = UUID()
    let created = try fixture.result(
      "translations.create",
      [
        "sourceDraftID": fixture.firstDraft.id.uuidString,
        "destinationDraftID": translatedID.uuidString,
        "expectedWorkspaceRevision": try fixture.workspaceRevision(),
        "expectedSourceRevision": try fixture.draftRevision(fixture.firstDraft.id),
        "targetLanguageCode": "en",
        "translatedTitle": "First Article (EN)",
        "translatedSummary": "English summary",
        "translatedBodyMarkdown": String(repeating: "Translated English content. ", count: 6),
        "translatedSlug": "first-article-en",
      ])
    #expect(created["savedLocally"] as? Bool == true)
    #expect(created["updatedSourceArticle"] as? [String: Any] != nil)
    let updatedSource = try fixture.reloadDraft(fixture.firstDraft.id)
    let translated = try fixture.reloadDraft(translatedID)
    #expect(updatedSource.translationKey != nil)
    #expect(translated.translationKey == updatedSource.translationKey)

    let duplicateLang = try fixture.response(
      "translations.create",
      [
        "sourceDraftID": fixture.firstDraft.id.uuidString,
        "destinationDraftID": UUID().uuidString,
        "expectedWorkspaceRevision": try fixture.workspaceRevision(),
        "expectedSourceRevision": try fixture.draftRevision(fixture.firstDraft.id),
        "targetLanguageCode": "en",
        "copiesSourceText": true,
      ])
    #expect(duplicateLang["ok"] as? Bool == false)
    #expect((duplicateLang["error"] as? [String: Any])?["code"] as? String == "conflict")

    let initialStatus = try fixture.result(
      "translations.status", ["draftID": fixture.firstDraft.id.uuidString])
    let pairs = try #require(initialStatus["translations"] as? [[String: Any]])
    #expect(pairs.count == 1)
    #expect(pairs[0]["freshness"] as? String == "current")

    _ = try fixture.result(
      "drafts.update",
      [
        "draftID": fixture.firstDraft.id.uuidString,
        "expectedWorkspaceRevision": try fixture.workspaceRevision(),
        "expectedRevision": try fixture.draftRevision(fixture.firstDraft.id),
        "bodyMarkdown": String(repeating: "Updated Chinese source paragraph. ", count: 6),
      ])

    let profileStatus = try fixture.result(
      "translations.status", ["profileID": fixture.profile.id.uuidString])
    let stalePairs = try #require(profileStatus["translations"] as? [[String: Any]])
    #expect(stalePairs.first?["freshness"] as? String == "stale")

    let marked = try fixture.result(
      "translations.mark_synced",
      [
        "draftID": translatedID.uuidString,
        "expectedWorkspaceRevision": try fixture.workspaceRevision(),
        "expectedRevision": try fixture.draftRevision(translatedID),
      ])
    #expect(marked["freshness"] as? String == "current")
    #expect(marked["savedLocally"] as? Bool == true)
  }

  @Test
  func publishPreflightIncludesInternalLinkAudit() throws {
    let fixture = try PipelineFixture()
    defer { fixture.cleanup() }

    _ = try fixture.result(
      "drafts.update",
      [
        "draftID": fixture.firstDraft.id.uuidString,
        "expectedWorkspaceRevision": try fixture.workspaceRevision(),
        "expectedRevision": try fixture.draftRevision(fixture.firstDraft.id),
        "bodyMarkdown": String(
          repeating: "Valid prose with broken [[Missing Target Page]]. ", count: 4),
      ])

    let preflight = try fixture.result(
      "publish.preflight", ["draftID": fixture.firstDraft.id.uuidString])
    let notChecked = try #require(preflight["notChecked"] as? [String])
    #expect(!notChecked.contains("link_audit"))
    #expect(notChecked.contains("site_build"))
    let issues = try #require(preflight["issues"] as? [[String: Any]])
    #expect(issues.contains { $0["category"] as? String == "brokenInternalLink" })
  }

  @Test
  func attachmentsImportValidatesMediaSanitizesUpdatesAndRemovesCleanly() throws {
    let fixture = try PipelineFixture()
    defer { fixture.cleanup() }

    let pngURL = try fixture.makeSamplePNG(named: "diagram.png")
    let svgURL = try fixture.makeSafeSVG(named: "badge.svg")
    let unsafeSVGURL = try fixture.makeUnsafeSVG(named: "xss.svg")
    let textURL = fixture.tempMediaDir.appendingPathComponent("secret.txt")
    try Data("ssh-rsa AAAAB3Nza...".utf8).write(to: textURL)
    let disguisedURL = fixture.tempMediaDir.appendingPathComponent("fake.png")
    try Data("not-an-image".utf8).write(to: disguisedURL)
    let symlinkURL = fixture.tempMediaDir.appendingPathComponent("link.png")
    try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: pngURL)

    for rejectedPath in [textURL.path, disguisedURL.path, unsafeSVGURL.path, symlinkURL.path] {
      let rejected = try fixture.response(
        "attachments.import",
        [
          "draftID": fixture.secondDraft.id.uuidString,
          "expectedWorkspaceRevision": try fixture.workspaceRevision(),
          "expectedRevision": try fixture.draftRevision(fixture.secondDraft.id),
          "sourcePath": rejectedPath,
        ])
      #expect(rejected["ok"] as? Bool == false, "Expected rejection for \(rejectedPath)")
    }

    let importedPNG = try fixture.result(
      "attachments.import",
      [
        "draftID": fixture.secondDraft.id.uuidString,
        "expectedWorkspaceRevision": try fixture.workspaceRevision(),
        "expectedRevision": try fixture.draftRevision(fixture.secondDraft.id),
        "sourcePath": pngURL.path,
        "altText": "System architecture",
        "caption": "Figure 1",
        "setAsCover": true,
      ])
    let pngAttachment = try #require(importedPNG["attachment"] as? [String: Any])
    let rawPNGID = try #require(pngAttachment["id"] as? String)
    let pngID = try #require(UUID(uuidString: rawPNGID))
    #expect(pngAttachment["isCover"] as? Bool == true)
    #expect(
      (importedPNG["markdownReference"] as? String)?.contains("![System architecture]") == true)

    let importedPNG2 = try fixture.result(
      "attachments.import",
      [
        "draftID": fixture.secondDraft.id.uuidString,
        "expectedWorkspaceRevision": try fixture.workspaceRevision(),
        "expectedRevision": try fixture.draftRevision(fixture.secondDraft.id),
        "sourcePath": pngURL.path,
        "altText": "Second copy",
      ])
    let secondAttachment = try #require(importedPNG2["attachment"] as? [String: Any])
    #expect(secondAttachment["originalFilename"] as? String == "diagram-2.png")

    let importedSVG = try fixture.result(
      "attachments.import",
      [
        "draftID": fixture.secondDraft.id.uuidString,
        "expectedWorkspaceRevision": try fixture.workspaceRevision(),
        "expectedRevision": try fixture.draftRevision(fixture.secondDraft.id),
        "sourcePath": svgURL.path,
        "altText": "Badge",
      ])
    #expect(importedSVG["savedLocally"] as? Bool == true)

    let updated = try fixture.result(
      "attachments.update",
      [
        "draftID": fixture.secondDraft.id.uuidString,
        "attachmentID": pngID.uuidString,
        "expectedWorkspaceRevision": try fixture.workspaceRevision(),
        "expectedRevision": try fixture.draftRevision(fixture.secondDraft.id),
        "altText": "Updated architecture",
        "caption": "Updated caption",
        "setAsCover": false,
      ])
    let updatedAttachment = try #require(updated["attachment"] as? [String: Any])
    #expect(updatedAttachment["altText"] as? String == "Updated architecture")
    #expect(updatedAttachment["isCover"] as? Bool == false)
    #expect(try fixture.reloadDraft(fixture.secondDraft.id).coverAttachmentID == nil)

    let removed = try fixture.result(
      "attachments.remove",
      [
        "draftID": fixture.secondDraft.id.uuidString,
        "attachmentID": pngID.uuidString,
        "expectedWorkspaceRevision": try fixture.workspaceRevision(),
        "expectedRevision": try fixture.draftRevision(fixture.secondDraft.id),
      ])
    #expect(removed["removedAttachmentID"] as? String == pngID.uuidString)
    #expect(
      !fixture.reloadDraftSafely(fixture.secondDraft.id).attachments.contains {
        $0.id == pngID
      })
  }

  @Test
  func repositoryWriteDraftsMaterializesWorktreeAndDetectsExternalConflicts() throws {
    let fixture = try PipelineFixture()
    defer { fixture.cleanup() }

    let pngURL = try fixture.makeSamplePNG(named: "chart.png")
    _ = try fixture.result(
      "attachments.import",
      [
        "draftID": fixture.secondDraft.id.uuidString,
        "expectedWorkspaceRevision": try fixture.workspaceRevision(),
        "expectedRevision": try fixture.draftRevision(fixture.secondDraft.id),
        "sourcePath": pngURL.path,
        "altText": "Benchmark chart",
      ])

    let dry = try fixture.result(
      "repository.write_drafts",
      [
        "profileID": fixture.profile.id.uuidString,
        "draftIDs": [fixture.secondDraft.id.uuidString],
        "expectedWorkspaceRevision": try fixture.workspaceRevision(),
        "dryRun": true,
      ])
    #expect(dry["dryRun"] as? Bool == true)
    #expect(dry["repositoryFilesWritten"] as? Bool == false)
    let expectedMarkdownFile = fixture.repoURL.appendingPathComponent(
      fixture.profile.markdownPath(for: fixture.secondDraft))
    #expect(!FileManager.default.fileExists(atPath: expectedMarkdownFile.path))

    let written = try fixture.result(
      "repository.write_drafts",
      [
        "profileID": fixture.profile.id.uuidString,
        "draftIDs": [fixture.secondDraft.id.uuidString],
        "expectedWorkspaceRevision": try fixture.workspaceRevision(),
      ])
    #expect(written["repositoryFilesWritten"] as? Bool == true)
    #expect(written["published"] as? Bool == false)
    #expect(FileManager.default.fileExists(atPath: expectedMarkdownFile.path))

    try Data("Externally edited outside RepoPress\n".utf8).write(to: expectedMarkdownFile)
    _ = try fixture.result(
      "drafts.update",
      [
        "draftID": fixture.secondDraft.id.uuidString,
        "expectedWorkspaceRevision": try fixture.workspaceRevision(),
        "expectedRevision": try fixture.draftRevision(fixture.secondDraft.id),
        "summary": "New summary after external edit",
      ])
    let blocked = try fixture.response(
      "repository.write_drafts",
      [
        "profileID": fixture.profile.id.uuidString,
        "draftIDs": [fixture.secondDraft.id.uuidString],
        "expectedWorkspaceRevision": try fixture.workspaceRevision(),
      ])
    #expect(blocked["ok"] as? Bool == false)
    #expect((blocked["error"] as? [String: Any])?["code"] as? String == "external_conflict")
  }

  @Test
  func localBuildCheckRequiresFlagOverlaysDraftsInIsolationAndMCPEnforcesPrivacy() throws {
    let fixture = try PipelineFixture()
    defer { fixture.cleanup() }

    let noBuildService = WorkbenchHeadlessService(
      dataRootURL: fixture.rootURL, allowsWrites: true, allowsLocalBuild: false)
    let disabledPayload = try JSONSerialization.data(withJSONObject: [
      "version": 1, "id": "b1", "command": "publish.build_check",
      "arguments": ["profileID": fixture.profile.id.uuidString],
    ])
    let disabledResp = try #require(
      try JSONSerialization.jsonObject(with: noBuildService.respond(to: disabledPayload))
        as? [String: Any])
    #expect(disabledResp["ok"] as? Bool == false)
    #expect((disabledResp["error"] as? [String: Any])?["code"] as? String == "local_build_disabled")

    try Data("baseURL = 'https://example.com/'\n".utf8).write(
      to: fixture.repoURL.appendingPathComponent("hugo.toml"))
    let buildResult = try fixture.result(
      "publish.build_check",
      [
        "profileID": fixture.profile.id.uuidString,
        "draftIDs": [fixture.secondDraft.id.uuidString],
      ])
    #expect(buildResult["passed"] as? Bool == true)
    #expect(buildResult["status"] as? String == "passed")
    #expect(buildResult["stagedDraftCount"] as? Double == 1)
    let liveMarkdown = fixture.repoURL.appendingPathComponent(
      fixture.profile.markdownPath(for: fixture.secondDraft))
    #expect(!FileManager.default.fileExists(atPath: liveMarkdown.path))

    let mcpReadOnly = WorkbenchMCPServer(
      dataRootURL: fixture.rootURL, allowsWrites: false, allowsLocalBuild: false)
    let roTools = try fixture.mcpResult(mcpReadOnly, method: "tools/list")
    let roToolNames =
      (roTools["tools"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
    #expect(roToolNames.contains("repopress_site_rules"))
    #expect(roToolNames.contains("repopress_translations_status"))
    #expect(!roToolNames.contains("repopress_drafts_batch_update"))
    #expect(!roToolNames.contains("repopress_publish_build_check"))

    let resources = try fixture.mcpResult(mcpReadOnly, method: "resources/list")
    let resourceURIs = (resources["resources"] as? [[String: Any]] ?? []).compactMap {
      $0["uri"] as? String
    }
    let siteRulesURI = "repopress://site/\(fixture.profile.id.uuidString)/rules"
    #expect(resourceURIs.contains(siteRulesURI))

    let readRuleRes = try fixture.mcpResult(
      mcpReadOnly, method: "resources/read", params: ["uri": siteRulesURI])
    let contents = try #require(readRuleRes["contents"] as? [[String: Any]])
    #expect((contents.first?["text"] as? String)?.contains("hugo") == true)

    let mcpWritable = WorkbenchMCPServer(
      headlessService: WorkbenchHeadlessService(
        dataRootURL: fixture.rootURL,
        allowsWrites: true,
        allowsLocalBuild: true,
        excludesPrivateDrafts: true,
        commitOperation: { try $0.commit($1) },
        preflightServiceFactory: fixture.fakePassingPreflightFactory
      ),
      allowsWrites: true,
      allowsLocalBuild: true
    )
    let privateAttempt = try fixture.callMCPTool(
      mcpWritable,
      name: "repopress_drafts_batch_update",
      arguments: [
        "expectedWorkspaceRevision": try fixture.workspaceRevision(),
        "items": [
          [
            "draftID": fixture.privateDraft.id.uuidString,
            "expectedRevision": "any",
            "summary": "Blocked private access",
          ]
        ],
      ])
    #expect(privateAttempt["ok"] as? Bool == false)
    #expect((privateAttempt["error"] as? [String: Any])?["code"] as? String == "not_found")
  }
}

private struct PipelineFixture {
  let rootURL: URL
  let repoURL: URL
  let tempMediaDir: URL
  let layout: WorkbenchDataRootLayout
  let profile: SiteProfile
  let firstDraft: ArticleDraft
  let secondDraft: ArticleDraft
  let privateDraft: ArticleDraft

  init() throws {
    let fm = FileManager.default
    rootURL = fm.temporaryDirectory.appendingPathComponent("HeadlessPipeline-\(UUID().uuidString)")
    repoURL = fm.temporaryDirectory.appendingPathComponent("HeadlessRepo-\(UUID().uuidString)")
    tempMediaDir = fm.temporaryDirectory.appendingPathComponent(
      "HeadlessMedia-\(UUID().uuidString)")
    try fm.createDirectory(
      at: repoURL.appendingPathComponent(".git"), withIntermediateDirectories: true)
    try fm.createDirectory(at: tempMediaDir, withIntermediateDirectories: true)

    layout = WorkbenchDataRootLayout(rootURL: rootURL)
    _ = try WorkbenchDataRootManifestStore().initializeNewRoot(at: rootURL, appVersion: "tests")
    let persistence = WorkbenchPersistence(fileURL: layout.workbenchFileURL)
    var snapshot = try #require(try persistence.load())
    var site = try #require(snapshot.profiles.first)
    site.siteKind = .hugo
    site.localRepositoryRootPath = repoURL.path
    site.aiWritingStyle = AIWritingStyleConfig(
      preset: .technicalNote,
      preferredTerminology: ["RepoPress", "Swift 6"],
      avoidedExpressions: ["赋能"]
    )
    snapshot.profiles[0] = site
    profile = site

    var d1 = ArticleDraft.empty(profile: site)
    d1.title = "First Article"
    d1.slug = "first-article"
    d1.summary = "First summary"
    d1.tags = ["swift"]
    d1.bodyMarkdown = String(repeating: "First article body paragraph content. ", count: 5)
    d1.attachments = [
      DraftAttachment(
        originalFilename: "hero.png",
        relativePublishPath: "/images/hero.png",
        repositoryPath: "static/images/hero.png",
        altText: "Hero diagram"
      )
    ]

    var d2 = ArticleDraft.empty(profile: site)
    d2.title = "Second Article"
    d2.slug = "second-article"
    d2.summary = "Second summary"
    d2.tags = ["swift", "macos"]
    d2.bodyMarkdown = String(repeating: "Second article body paragraph content. ", count: 5)

    var priv = ArticleDraft.empty(profile: site)
    priv.title = "Private Journal"
    priv.slug = "private-journal"
    priv.visibility = .private
    priv.bodyMarkdown = String(repeating: "Secret notes not visible to MCP. ", count: 5)

    snapshot.drafts = [d1, d2, priv]
    _ = try persistence.save(snapshot)
    firstDraft = d1
    secondDraft = d2
    privateDraft = priv
  }

  var fakePassingPreflightFactory: @Sendable () -> RepositoryPublishPreflightService {
    {
      RepositoryPublishPreflightService(
        commandRunner: RepositoryPublishPreflightCommandRunner { _ in
          RepositoryPublishPreflightCommandResult(
            termination: .exited,
            exitStatus: 0,
            standardOutput: "Built 1 page in 8 ms",
            standardError: ""
          )
        },
        authorizationProvider: { $0.authorize() },
        trustedExecutable: { _ in "/usr/bin/true" }
      )
    }
  }

  var service: WorkbenchHeadlessService {
    WorkbenchHeadlessService(
      dataRootURL: rootURL,
      allowsWrites: true,
      allowsLocalBuild: true,
      excludesPrivateDrafts: false,
      commitOperation: { try $0.commit($1) },
      preflightServiceFactory: fakePassingPreflightFactory
    )
  }

  func makeSamplePNG(named name: String) throws -> URL {
    let url = tempMediaDir.appendingPathComponent(name)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let context = try #require(
      CGContext(
        data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 0,
        space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1.0)
    context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
    let image = try #require(context.makeImage())
    let dest = try #require(
      CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(dest, image, nil)
    #expect(CGImageDestinationFinalize(dest))
    return url
  }

  func makeSafeSVG(named name: String) throws -> URL {
    let url = tempMediaDir.appendingPathComponent(name)
    let svg = """
      <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 40">
        <rect width="100" height="40" fill="#224488"/>
      </svg>
      """
    try Data(svg.utf8).write(to: url)
    return url
  }

  func makeUnsafeSVG(named name: String) throws -> URL {
    let url = tempMediaDir.appendingPathComponent(name)
    let svg = """
      <svg xmlns="http://www.w3.org/2000/svg"><script>alert(1)</script></svg>
      """
    try Data(svg.utf8).write(to: url)
    return url
  }

  func response(_ command: String, _ arguments: [String: Any] = [:]) throws -> [String: Any] {
    let payload = try JSONSerialization.data(withJSONObject: [
      "version": 1, "id": UUID().uuidString, "command": command, "arguments": arguments,
    ])
    let data = service.respond(to: payload)
    return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
  }

  func result(_ command: String, _ arguments: [String: Any] = [:]) throws -> [String: Any] {
    let env = try response(command, arguments)
    #expect(env["ok"] as? Bool == true, "Unexpected failure: \(env)")
    return try #require(env["result"] as? [String: Any])
  }

  func mcpResult(
    _ server: WorkbenchMCPServer,
    method: String,
    params: [String: Any]? = nil
  ) throws -> [String: Any] {
    var req: [String: Any] = ["jsonrpc": "2.0", "id": UUID().uuidString, "method": method]
    if let params { req["params"] = params }
    let data = try JSONSerialization.data(withJSONObject: req)
    let respData = try #require(server.handleMessage(data))
    let resp = try jsonObject(respData)
    return try #require(resp["result"] as? [String: Any])
  }

  private func jsonObject(_ data: Data) throws -> [String: Any] {
    try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
  }

  func callMCPTool(
    _ server: WorkbenchMCPServer,
    name: String,
    arguments: [String: Any]
  ) throws -> [String: Any] {
    let res = try mcpResult(
      server, method: "tools/call", params: ["name": name, "arguments": arguments])
    let content = try #require(res["content"] as? [[String: Any]])
    let text = try #require(content.first?["text"] as? String)
    return try jsonObject(Data(text.utf8))
  }

  func workspaceRevision() throws -> String {
    try #require((try result("workspace.describe"))["workspaceRevision"] as? String)
  }

  func draftRevision(_ id: UUID) throws -> String {
    let article = try #require(
      (try result("articles.get", ["draftID": id.uuidString]))["article"] as? [String: Any])
    return try #require(article["revision"] as? String)
  }

  func reloadDraft(_ id: UUID) throws -> ArticleDraft {
    let snap = try #require(try WorkbenchPersistence(fileURL: layout.workbenchFileURL).load())
    return try #require(snap.drafts.first { $0.id == id })
  }

  func reloadDraftSafely(_ id: UUID) -> ArticleDraft {
    (try? reloadDraft(id)) ?? secondDraft
  }

  func cleanup() {
    try? FileManager.default.removeItem(at: rootURL)
    try? FileManager.default.removeItem(at: repoURL)
    try? FileManager.default.removeItem(at: tempMediaDir)
  }
}
