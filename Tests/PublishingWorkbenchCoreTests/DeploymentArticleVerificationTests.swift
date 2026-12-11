import Foundation
import XCTest

@testable import PublishingWorkbenchCore

@MainActor
final class DeploymentArticleVerificationTests: XCTestCase {
  func testCloudflareOfficialCheckRequiresExactProjectAndCommit() throws {
    var profile = SiteProfile.defaultProfile
    profile.deploymentAccountID = "account"
    profile.deploymentProjectID = "site"
    let sha = String(repeating: "a", count: 40)
    let valid: [String: Any] = [
      "id": 10, "name": "Cloudflare Pages", "status": "completed", "conclusion": "success",
      "head_sha": sha,
      "details_url": "https://dash.cloudflare.com/?to=/account/pages/view/site/deployment",
      "external_id": "deployment", "app": ["id": 85455, "slug": "cloudflare-workers-and-pages"],
    ]
    func check(_ payload: [String: Any]) throws -> Bool {
      try JSONDecoder().decode(
        CloudflareGitHubCheck.self, from: JSONSerialization.data(withJSONObject: payload)
      ).matches(profile: profile, commit: sha)
    }
    XCTAssertTrue(try check(valid))
    for (key, value) in [
      ("head_sha", String(sha.prefix(7))),
      ("details_url", "https://dash.cloudflare.com/?to=/other/pages/view/site/deployment"),
      ("details_url", "https://dash.cloudflare.com/?to=/account/pages/view/other/deployment"),
      ("details_url", "https://attacker.example/?to=/account/pages/view/site/deployment"),
      ("external_id", "different"),
    ] {
      var invalid = valid
      invalid[key] = value
      XCTAssertFalse(try check(invalid))
    }
    var impostor = valid
    impostor["app"] = ["id": 1, "slug": "cloudflare-workers-and-pages"]
    XCTAssertFalse(try check(impostor))
  }

  func testLegacyBodyRequiresFullProviderCommitIdentity() {
    var (_, record) = fixture()
    record.commitSHA = String(repeating: "a", count: 40)
    for observed in [String(repeating: "a", count: 7), String(repeating: "b", count: 40), ""] {
      let signal = DeploymentStatusSignal(
        level: .success, title: "", message: "", observedCommitSHA: observed,
        attributionVerified: true)
      XCTAssertFalse(
        DeploymentStatusService.hasExactLegacyDeploymentAttribution(signal, record: record))
    }
    let signal = DeploymentStatusSignal(
      level: .success, title: "", message: "", observedCommitSHA: String(repeating: "A", count: 40),
      attributionVerified: true)
    XCTAssertTrue(
      DeploymentStatusService.hasExactLegacyDeploymentAttribution(signal, record: record))
  }

  func testLegacyRenderedEvidenceStillRequiresExactSuccessfulDeploymentIdentity() throws {
    let (profile, record) = fixture()
    let target = record.batchItems[0]
    let signal = DeploymentStatusSignal(
      level: .success, title: "Rendered body", message: "Exact body",
      verifiedRenderedSourceDocumentDigest: target.sourceDocumentDigest)
    XCTAssertNil(signal.verifiedSourceDocumentDigest)
    let decoded = try JSONDecoder().decode(
      DeploymentStatusSignal.self, from: JSONEncoder().encode(signal))
    XCTAssertEqual(decoded.verifiedRenderedSourceDocumentDigest, target.sourceDocumentDigest)
    var snapshot = DeploymentStatusSnapshot(
      profileID: profile.id, releaseRecordID: record.id, provider: .custom,
      level: .success, title: "Verified", message: "", siteURLText: nil, signals: [],
      expectedBranch: record.deploymentBranchName, expectedCommitSHA: record.deploymentCommitSHA,
      attributionVerified: true, platformLevel: .success,
      articleResults: [DeploymentArticleVerificationResult(target: target, signals: [signal])])
    XCTAssertTrue(snapshot.verifiesArticle(target, in: record))
    snapshot.attributionVerified = false
    XCTAssertFalse(snapshot.verifiesArticle(target, in: record))
    snapshot.attributionVerified = true
    snapshot.expectedCommitSHA = "wrong-commit"
    XCTAssertFalse(snapshot.verifiesArticle(target, in: record))
  }

  func testBatchFailureRetainsPerArticleEvidenceAndRetriesOnlySelectedPage() async throws {
    let (profile, record) = fixture()
    let transport = ArticleVerificationTransport(failingPaths: ["/second/"])
    let service = DeploymentStatusService(transport: transport)
    let first = await service.check(profile: profile, releaseRecord: record)
    XCTAssertEqual(first.platformLevel, .success)
    XCTAssertEqual(first.level, .failed)
    XCTAssertEqual(first.articleResults?.map(\.level), [.success, .failed])
    XCTAssertTrue(first.verifiesArticle(record.batchItems[0], in: record))
    XCTAssertFalse(first.verifiesAllArticles(in: record))
    await transport.setFailingPaths([])
    let retried = await service.check(
      profile: profile, releaseRecord: record,
      articleDraftID: record.batchItems[1].draftID, previousSnapshot: first)
    let paths = await transport.paths()
    XCTAssertEqual(paths, ["/status", "/first/", "/second/", "/status", "/second/"])
    XCTAssertEqual(retried.level, .success)
    XCTAssertEqual(retried.articleResults?.first, first.articleResults?.first)
    XCTAssertTrue(retried.verifiesAllArticles(in: record))
  }

  func testChangedCommitCannotReuseOtherArticleResults() async {
    let (profile, record) = fixture()
    let transport = ArticleVerificationTransport()
    let service = DeploymentStatusService(transport: transport)
    let first = await service.check(profile: profile, releaseRecord: record)
    var changed = record
    changed.commitSHA = "different"
    await transport.setCommit("different")
    let next = await service.check(
      profile: profile, releaseRecord: changed,
      articleDraftID: record.batchItems[1].draftID, previousSnapshot: first)
    XCTAssertEqual(next.articleResults?.first?.level, .unknown)
    XCTAssertFalse(next.verifiesAllArticles(in: changed))
  }

  func testFreshPlatformMismatchCannotPublishReusedPages() async {
    let (profile, record) = fixture()
    let transport = ArticleVerificationTransport()
    let service = DeploymentStatusService(transport: transport)
    let first = await service.check(profile: profile, releaseRecord: record)
    await transport.setCommit("unrelated")
    let next = await service.check(
      profile: profile, releaseRecord: record,
      articleDraftID: record.batchItems[1].draftID, previousSnapshot: first)
    XCTAssertFalse(next.verifiesArticle(record.batchItems[0], in: record))
    XCTAssertFalse(next.verifiesAllArticles(in: record))
    XCTAssertFalse(next.attributionVerified == true)
  }

  func testMissingSiteURLDoesNotOmitBatchPages() async {
    var (profile, record) = fixture()
    profile.deploymentSiteURL = nil
    record.batchItems = record.batchItems.map {
      var item = $0
      item.publicURLText = nil
      return item
    }
    let result = await DeploymentStatusService(transport: ArticleVerificationTransport()).check(
      profile: profile, releaseRecord: record)
    XCTAssertEqual(result.articleResults?.count, 2)
    XCTAssertEqual(result.level, .unknown)
  }

  func testEndpointHTTPFailureCannotBeOverriddenBySuccessJSON() async {
    let (profile, record) = fixture()
    let transport = ArticleVerificationTransport(endpointStatusCode: 500)
    let snapshot = await DeploymentStatusService(transport: transport).check(
      profile: profile, releaseRecord: record)

    XCTAssertEqual(snapshot.platformLevel, .failed)
    XCTAssertEqual(snapshot.articleResults?.map(\.level), [.success, .success])
    XCTAssertFalse(snapshot.verifiesArticle(record.batchItems[0], in: record))
    XCTAssertFalse(snapshot.attributionVerified == true)
  }

  func testLegacyRecordWithoutDraftIDStillChecksPageAndOldSnapshotCannotCompleteIt() async throws {
    let (profile, batch) = fixture()
    let record = ReleaseRecord(
      kind: .remoteDirectCommit, title: "Legacy", summary: "",
      siteProfileID: profile.id, draftTitle: "first", markdownPath: "content/posts/first.md",
      branchName: "main", targetBranch: "main", commitSHA: "release-sha")
    let transport = ArticleVerificationTransport(failingPaths: ["/posts/first/"])
    let result = await DeploymentStatusService(transport: transport).check(
      profile: profile, releaseRecord: record)
    XCTAssertEqual(result.articleResults?.count, 1)
    XCTAssertEqual(result.level, .failed)
    var legacy = result
    legacy.level = .success
    legacy.attributionVerified = true
    legacy.articleResults = nil
    let ledger = ReleaseLedgerService().ledger(
      releaseRecords: [record, batch], deploymentStatusSnapshots: [record.id: legacy])
    XCTAssertNil(ledger.entries.first?.deploymentStatus)
  }

  func testFrozenRouteSurvivesDraftAndProfileChangesAndCodableRoundTrip() throws {
    var profile = SiteProfile.defaultProfile
    profile.contentRoot = "articles"
    profile.markdownPathPattern = "articles/{slug}.md"
    profile.deploymentProvider = .custom
    profile.deploymentSiteURL = "https://old.example/base/"
    var draft = ArticleDraft(
      siteProfileID: profile.id, title: "Example", slug: "example", bodyMarkdown: "Body")
    draft.permalink = "/custom/entry/"
    let package = PublishPackageBuilder().build(draft: draft, profile: profile)
    XCTAssertEqual(package.publicPath, "/custom/entry/")
    XCTAssertEqual(package.publicURLText, "https://old.example/base/custom/entry/")
    XCTAssertEqual(
      package.sourceDocumentDigest, draft.renderedRepositoryContentDigest(profile: profile))
    let record = ReleaseRecord.localWrite(
      package: package, profile: profile, writtenPaths: [package.markdownPath])
    let loaded = try JSONDecoder().decode(ReleaseRecord.self, from: JSONEncoder().encode(record))
    profile.deploymentSiteURL = "https://new.example/"
    draft.permalink = "/changed/"
    XCTAssertEqual(loaded.publicURLText, "https://old.example/base/custom/entry/")
    var object = try XCTUnwrap(
      JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as? [String: Any])
    for key in ["publicPath", "publicURLText", "sourceDocumentDigest"] {
      object.removeValue(forKey: key)
    }
    let legacy = try JSONDecoder().decode(
      ReleaseRecord.self, from: JSONSerialization.data(withJSONObject: object))
    XCTAssertNil(legacy.publicPath)
  }

  func testOnlyVerifiedUnchangedArticleMovesToPublished() throws {
    let store = try TestWorkbenchFactory.makeStore()
    let profile = store.activeProfile
    let first = ArticleDraft(
      siteProfileID: profile.id, title: "first", slug: "first", draft: false, bodyMarkdown: "first",
      status: .ready)
    let second = ArticleDraft(
      siteProfileID: profile.id, title: "second", slug: "second", draft: false,
      bodyMarkdown: "second", status: .ready)
    store.setDrafts([first, second])
    var record = ReleaseRecord(
      kind: .remoteDirectCommit, title: "Batch", summary: "", siteProfileID: profile.id,
      branchName: "main", targetBranch: "main", commitSHA: "release-sha")
    record.batchItems = [first, second].map { draft in
      let package = PublishPackageBuilder().build(draft: draft, profile: profile)
      return ReleaseRecordBatchItem(
        draftID: draft.id, draftTitle: draft.title, markdownPath: package.markdownPath,
        publicPath: package.publicPath, publicURLText: package.publicURLText,
        sourceDocumentDigest: package.sourceDocumentDigest, changedPaths: [package.markdownPath])
    }
    let results = record.batchItems.enumerated().map { index, target in
      DeploymentArticleVerificationResult(
        target: target,
        signals: [
          DeploymentStatusSignal(
            level: index == 0 ? .success : .failed, title: "Page", message: "",
            verifiedSourceDocumentDigest: index == 0 ? target.sourceDocumentDigest : nil)
        ])
    }
    let snapshot = DeploymentStatusSnapshot(
      profileID: profile.id, releaseRecordID: record.id, provider: .custom,
      level: .failed, title: "Partial", message: "", siteURLText: nil, signals: [],
      expectedBranch: "main", expectedCommitSHA: "release-sha", attributionVerified: true,
      platformLevel: .success, articleResults: results)
    store.markVerifiedArticlesAsPublished(record: record, snapshot: snapshot, profile: profile)
    XCTAssertEqual(store.draft(for: first.id)?.status, .published)
    XCTAssertEqual(store.draft(for: second.id)?.status, .ready)
    var edited = first
    edited.bodyMarkdown += " edited"
    store.setDrafts([edited, second])
    store.markVerifiedArticlesAsPublished(record: record, snapshot: snapshot, profile: profile)
    XCTAssertEqual(store.draft(for: first.id)?.status, .ready)
    store.setDrafts([first, second])
    let buffer = store.draftBodyEditorBuffer(for: first.id)
    _ = store.stageDraftBody("unsaved", for: first.id, baseRevision: buffer.revision)
    store.markVerifiedArticlesAsPublished(record: record, snapshot: snapshot, profile: profile)
    XCTAssertEqual(store.draft(for: first.id)?.status, .ready)
  }

  func testHTMLMetadataAcceptsQuotesUnquotedEntitiesAndExactNames() {
    let service = DeploymentStatusService()
    let html =
      #"<!-- <meta property=og:url content=bad> --><script>"<meta property=og:url content=bad>"</script><META data-property=og:url content=bad><MeTa PROPERTY=og:url CONTENT=https://example.com/a?x=1&amp;y=2><link rel='canonical' href="https://example.com/a?x=1&#38;y=2"><meta property=og:title content="A > B &#x4e2d;&#25991;">"#
    XCTAssertEqual(
      service.firstMetaContent(in: html, nameOrProperty: "og:url"), "https://example.com/a?x=1&y=2")
    XCTAssertEqual(service.firstMetaContent(in: html, nameOrProperty: "og:title"), "A > B 中文")
    XCTAssertEqual(
      service.articlePageSEOSignal(body: html, expectedURLText: "https://example.com/a?x=1&y=2")
        .level, .success)
    XCTAssertNil(
      service.firstMetaContent(
        in: "<meta data-property='og:title' content='bad'>", nameOrProperty: "og:title"))
  }

  func testFinalConflictDocumentRefreshesFrozenTitleRouteAndDigest() throws {
    var profile = SiteProfile.defaultProfile
    profile.localRepositoryRootPath = try temporaryDirectoryURL().path
    profile.deploymentProvider = .custom
    profile.deploymentSiteURL = "https://example.com/"
    let original = ArticleDraft(
      siteProfileID: profile.id, title: "Original", slug: "original", bodyMarkdown: "Original body")
    let package = PublishPackageBuilder().build(draft: original, profile: profile)
    var resolved = original
    resolved.title = "Merged title"
    resolved.bodyMarkdown = "Merged body"
    resolved.permalink = "/merged-route/"
    var files = package.files
    let index = try XCTUnwrap(
      files.firstIndex(where: { $0.kind == .markdown && $0.operation == .upsert }))
    files[index].content = FrontMatterRenderer().renderDocument(draft: resolved, profile: profile)
    let frozen = package.freezingArticleVerification(finalFiles: files, profile: profile)
    XCTAssertEqual(frozen.title, "Merged title")
    XCTAssertEqual(frozen.publicPath, "/merged-route/")
    XCTAssertEqual(frozen.publicURLText, "https://example.com/merged-route/")
    XCTAssertEqual(
      frozen.sourceDocumentDigest, resolved.renderedRepositoryContentDigest(profile: profile))
  }

  private func fixture() -> (SiteProfile, ReleaseRecord) {
    var profile = SiteProfile.defaultProfile
    profile.deploymentProvider = .custom
    profile.deploymentSiteURL = "https://example.com/"
    profile.deploymentStatusEndpointURL = "https://example.com/status"
    let items = ["first", "second"].map { title in
      ReleaseRecordBatchItem(
        draftID: UUID(), draftTitle: title, markdownPath: "content/posts/\(title).md",
        publicPath: "/\(title)/", publicURLText: "https://example.com/\(title)/",
        sourceDocumentDigest: ArticleDraft.repositoryDocumentDigest(title), changedPaths: [])
    }
    return (
      profile,
      ReleaseRecord(
        kind: .remoteDirectCommit, title: "Batch", summary: "", siteProfileID: profile.id,
        branchName: "main", targetBranch: "main", commitSHA: "release-sha", batchItems: items)
    )
  }
}

private actor ArticleVerificationTransport: RemoteRepositoryHTTPTransport {
  private var requestedPaths: [String] = []
  private var failingPaths: Set<String>
  private var commit = "release-sha"
  private let endpointStatusCode: Int
  init(failingPaths: Set<String> = [], endpointStatusCode: Int = 200) {
    self.failingPaths = failingPaths
    self.endpointStatusCode = endpointStatusCode
  }
  func setFailingPaths(_ paths: Set<String>) { failingPaths = paths }
  func setCommit(_ value: String) { commit = value }
  func paths() -> [String] { requestedPaths }
  func data(for request: URLRequest) async throws -> (Data, URLResponse) {
    let url = try XCTUnwrap(request.url)
    requestedPaths.append(
      url.path.hasSuffix("/") || url.path == "/status" ? url.path : url.path + "/")
    let path = requestedPaths.last ?? ""
    let body =
      path == "/status"
      ? "{\"status\":\"success\",\"branch\":\"main\",\"commit_sha\":\"\(commit)\"}"
      : "<html><head><meta name=repopress:source-digest content=\(ArticleDraft.repositoryDocumentDigest(path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))))><link rel=canonical href=\(url.absoluteString)></head><h1>\(path)</h1></html>"
    let response = try XCTUnwrap(
      HTTPURLResponse(
        url: url,
        statusCode: path == "/status"
          ? endpointStatusCode : (failingPaths.contains(path) ? 404 : 200),
        httpVersion: nil,
        headerFields: nil))
    return (Data(body.utf8), response)
  }
}

final class LegacyArticleBodyEvidenceTests: XCTestCase {
  func testExactAllParagraphsMatch() {
    XCTAssertTrue(
      LegacyArticleBodyEvidence.verifies(
        html: html(paragraphs: ["第一段。", "第二段完整正文。", "最后一段。"]),
        markdownBody: "第一段。\n\n第二段完整正文。\n\n最后一段。"
      ))
  }

  func testBlankPaddingDoesNotChangeWholeParagraphEvidence() {
    let padding = String(repeating: "\n", count: 2_000)
    let page = html(paragraphs: ["正文。"])
    XCTAssertTrue(
      LegacyArticleBodyEvidence.verifies(html: page, markdownBody: padding + "正文。" + padding))
    XCTAssertFalse(LegacyArticleBodyEvidence.verifies(html: page, markdownBody: padding))
  }

  func testWholeOrderedBodyMustMatch() {
    let page = html(paragraphs: ["第一段。", "第二段。", "第三段。"])
    for markdown in [
      "第一段。\n\n旧的第二段。\n\n第三段。",
      "第一段。\n\n第三段。",
      "第二段。\n\n第一段。\n\n第三段。",
      "第一段。\n\n第二段。\n\n第三段。\n\n额外段落。",
      "第二段。",
    ] {
      XCTAssertFalse(
        LegacyArticleBodyEvidence.verifies(html: page, markdownBody: markdown), markdown)
    }
  }

  func testRejectsHiddenMarkupAndAnyNonParagraphBodyTag() {
    let cases = [
      "<p>第一段。<span hidden>旧内容</span><p>第二段。",
      "<p>第一段。<span style='display:none'>旧内容</span><p>第二段。",
      "<p>第一段。<script>旧内容</script><p>第二段。",
      "<p>第一段。<template>旧内容</template><p>第二段。",
      "<p class=body>第一段。<p>第二段。",
      "正文外的文字<p>第一段。<p>第二段。",
      "<p>第一段。</p>正文外的文字<p>第二段。</p>",
    ]
    for body in cases {
      XCTAssertFalse(
        LegacyArticleBodyEvidence.verifies(
          html: html(body: body), markdownBody: "第一段。\n\n第二段。"), body)
    }
  }

  func testRejectsMalformedOrAmbiguousArticleBoundaries() {
    let valid = article(body: "<p>正文。")
    let cases = [
      valid + valid,
      valid.replacingOccurrences(of: "</header>", with: "</header></header>"),
      valid.replacingOccurrences(
        of: "<div class=\"post-share s\">",
        with: "<div class=\"post-share s\"></div><div class=\"post-share s\">"),
      valid.replacingOccurrences(of: "<article data-reading-progress-article>", with: "<article>"),
      valid.replacingOccurrences(of: "<header>", with: "<header hidden>"),
      valid.replacingOccurrences(of: "</article>", with: ""),
      valid.replacingOccurrences(of: "<p>正文。", with: "<p hidden>正文。"),
      valid.replacingOccurrences(
        of: "</article>", with: "<div class=\"post-share-copy\"></div><p>额外正文。</p></article>"),
    ]
    for page in cases {
      XCTAssertFalse(
        LegacyArticleBodyEvidence.verifies(html: page, markdownBody: "正文。"), page)
    }
  }

  func testRejectsHiddenArticleAncestors() {
    let valid = article(body: "<p>正文。")
    for wrapper in ["hidden", "inert", "aria-hidden=true", "style='display:none'"] {
      XCTAssertFalse(
        LegacyArticleBodyEvidence.verifies(
          html: "<div \(wrapper)>\(valid)</div>", markdownBody: "正文。"), wrapper)
    }
    XCTAssertTrue(
      LegacyArticleBodyEvidence.verifies(
        html: "<div aria-hidden=false>\(valid)</div>", markdownBody: "正文。"))
  }

  func testScriptTemplateAndCommentCannotSupplyFakeArticle() {
    let fake = article(body: "<p>正文。")
    for html in [
      "<script>const fake = '\(fake)'</script>",
      "<template>\(fake)</template>",
      "<!-- \(fake) -->",
    ] {
      XCTAssertFalse(LegacyArticleBodyEvidence.verifies(html: html, markdownBody: "正文。"))
    }

    XCTAssertTrue(
      LegacyArticleBodyEvidence.verifies(
        html: "<script>const fake = '<article data-reading-progress-article>'</script>\(fake)",
        markdownBody: "正文。"
      ))
  }

  func testRejectsUnsupportedMarkdownConstructs() {
    let page = html(paragraphs: ["普通正文。"])
    let unsupported = [
      "# 标题",
      "- 列表",
      "> 引用",
      "**强调**",
      "[链接](https://example.com)",
      "![图片](image.png)",
      "`代码`",
      "```\n代码\n```",
      "<em>原始 HTML</em>",
      "第一行\n第二行",
      "| 表格 |",
      "1. 列表",
      "1) 列表",
      "---",
    ]
    for markdown in unsupported {
      XCTAssertFalse(
        LegacyArticleBodyEvidence.verifies(html: page, markdownBody: markdown), markdown)
    }
  }

  func testDecodesEscapedEntitiesAndSupportsOptionalParagraphClosingTags() {
    let markdown = "A & B，\"双引号\"，'单引号'。\n\n第二段。"
    let minified = article(
      body: "<p>A &amp; B，&quot;双引号&quot;，&#39;单引号&#39;。<p>第二段。")
    let explicitlyClosed = article(
      body: "<p>A &amp; B，&quot;双引号&quot;，&#x27;单引号&#x27;。</p><p>第二段。</p>")

    XCTAssertTrue(LegacyArticleBodyEvidence.verifies(html: minified, markdownBody: markdown))
    XCTAssertTrue(
      LegacyArticleBodyEvidence.verifies(html: explicitlyClosed, markdownBody: markdown))
  }

  func testMatchesOctoberLegacySiteFixtureShape() {
    XCTAssertTrue(
      LegacyArticleBodyEvidence.verifies(
        html: Self.october13ArticleHTML, markdownBody: Self.october13MarkdownBody))
    XCTAssertTrue(
      LegacyArticleBodyEvidence.verifies(
        html: Self.october14ArticleHTML, markdownBody: Self.october14MarkdownBody))
  }

  private func html(paragraphs: [String]) -> String {
    html(body: paragraphs.map { "<p>\($0)" }.joined())
  }

  private func html(body: String) -> String {
    "<!doctype html><html><body><main>\(article(body: body))</main></body></html>"
  }

  private func article(body: String) -> String {
    """
    <article data-reading-progress-article><header><h1>标题</h1></header>\(body)<div class="post-share s"><button>分享</button></div></article>
    """
  }

  // Exact legacy body/header shape copied from the 2026-10-19 deployment captures.
  private static let october13ArticleHTML = """
    <article data-reading-progress-article><header><h1>2026-10-13｜花了很多时间，工具却没有让我更省事</h1><div class="post-meta s"><time datetime=2026-10-13T00:00:00Z> 2026-10-13 </time></div></header><p>2026年10月13日<p>做这个编辑器，原本是想让自己方便一点。写好文章，直接在界面里推送出去，不用再敲命令。这应该是它最基本的用处。<p>但实际用起来，频繁失败，各种状态弄得我没法顺利推送。折腾到最后，还是只能通过命令把事情做完。想省掉的麻烦没省掉，反而又多了一件要修的事。<p>今天最让我失落的，是花了很多时间做软件，做出来却感觉没有存在的必要。已经有那么多更好的现成软件，自己的效果又不好。我开始怀疑，自己是不是不适合做提高效率的工具。连自己用着都不省事，又怎么说它能提高效率？<p>可我还是想把它修好。对我来说，修好的标准很具体：写完一篇文章，能在界面里顺利发布，不用命令补救。<p>眼下的动摇是真的，想把它修好的念头也还在。<div class="post-share s"><button>分享此文</button></div></article>
    """

  private static let october13MarkdownBody = """
    2026年10月13日

    做这个编辑器，原本是想让自己方便一点。写好文章，直接在界面里推送出去，不用再敲命令。这应该是它最基本的用处。

    但实际用起来，频繁失败，各种状态弄得我没法顺利推送。折腾到最后，还是只能通过命令把事情做完。想省掉的麻烦没省掉，反而又多了一件要修的事。

    今天最让我失落的，是花了很多时间做软件，做出来却感觉没有存在的必要。已经有那么多更好的现成软件，自己的效果又不好。我开始怀疑，自己是不是不适合做提高效率的工具。连自己用着都不省事，又怎么说它能提高效率？

    可我还是想把它修好。对我来说，修好的标准很具体：写完一篇文章，能在界面里顺利发布，不用命令补救。

    眼下的动摇是真的，想把它修好的念头也还在。
    """

  private static let october14ArticleHTML = """
    <article data-reading-progress-article><header><h1>2026-10-14｜还是想把工具修好</h1><div class="post-meta s"><time datetime=2026-10-14> 2026-10-14 </time></div></header><p>2026年10月14日<p>还是想把自己做的工具修好。原本想让发布文章方便些，可前面用起来，操作繁琐，也会失败，最后仍然需要用命令补救。<p>测试和各种任务安排，我也希望能再偏向自动化一点。可以自动跑的检查、可以接着做下去的步骤，希望尽量由工具完成，少一些重复操作，也少一些来回安排。<p>比如上架应用商店，整理、填写商店资料这些重复的事，我希望能交给工具完成，不必自己逐项填一遍。<p>上架应用只是一个例子。还有很多重复、琐碎的事情，我都希望能交给 AI 接着完成，少一些需要自己盯着、一步步操作的环节，把时间留给更想做的事。<p>有些硬性测试，我还是觉得没有意义。自动化本来就应该把能自动做的事接起来。该验证的地方继续验证，重复、固定的步骤，我更希望交给工具处理。<p>我还是愿意继续修。希望以后写完文章，保存和发布都能顺利做下去，测试和后续安排也能更省心。这是我想继续改的方向。<div class="post-share s"><button>分享此文</button></div></article>
    """

  private static let october14MarkdownBody = """
    2026年10月14日

    还是想把自己做的工具修好。原本想让发布文章方便些，可前面用起来，操作繁琐，也会失败，最后仍然需要用命令补救。

    测试和各种任务安排，我也希望能再偏向自动化一点。可以自动跑的检查、可以接着做下去的步骤，希望尽量由工具完成，少一些重复操作，也少一些来回安排。

    比如上架应用商店，整理、填写商店资料这些重复的事，我希望能交给工具完成，不必自己逐项填一遍。

    上架应用只是一个例子。还有很多重复、琐碎的事情，我都希望能交给 AI 接着完成，少一些需要自己盯着、一步步操作的环节，把时间留给更想做的事。

    有些硬性测试，我还是觉得没有意义。自动化本来就应该把能自动做的事接起来。该验证的地方继续验证，重复、固定的步骤，我更希望交给工具处理。

    我还是愿意继续修。希望以后写完文章，保存和发布都能顺利做下去，测试和后续安排也能更省心。这是我想继续改的方向。
    """
}
