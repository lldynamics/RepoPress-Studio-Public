import PublishingDomainContracts
import XCTest

@testable import PublishingWorkbenchCore

final class DraftFullTextSearchServiceTests: XCTestCase {
  private let service = DraftFullTextSearchService()
  private let profileID = UUID()

  func testSearchesTitleSummaryBodyAndMetadataWithUsefulRanking() {
    let draft = makeDraft(
      title: "Swift 发布指南",
      slug: "swift-release",
      tags: ["macOS"],
      summary: "从检查到部署的完整流程",
      body: "先执行构建检查，再发布到远端仓库。",
      repositoryPath: "content/posts/swift-release.md"
    )

    XCTAssertEqual(service.search(query: "Swift", drafts: [draft]).first?.field, .title)
    XCTAssertEqual(service.search(query: "完整流程", drafts: [draft]).first?.field, .summary)
    XCTAssertEqual(service.search(query: "构建检查", drafts: [draft]).first?.field, .body)
    XCTAssertEqual(service.search(query: "macOS", drafts: [draft]).first?.field, .tags)
    XCTAssertEqual(
      service.search(query: "content/posts", drafts: [draft]).first?.field, .repositoryPath)
  }

  func testMultiTermSearchRequiresEveryTermButCanMatchAcrossFields() {
    let matching = makeDraft(
      title: "Swift 工作流",
      body: "发布之前先运行所有测试。"
    )
    let partial = makeDraft(
      title: "Swift 入门",
      body: "介绍语言基础。"
    )

    let results = service.search(query: "Swift 发布", drafts: [partial, matching])

    XCTAssertEqual(Set(results.map(\.draftID)), [matching.id])
    XCTAssertTrue(results.contains { $0.field == .title && $0.matchedText == "Swift" })
    XCTAssertTrue(results.contains { $0.field == .body && $0.matchedText == "发布" })
  }

  func testBodySearchReturnsDistinctExactRangesAndContext() throws {
    let body = "第一段介绍预览。\n\n第二段包含预览定位。\n\n第三段再次包含预览结果。"
    let draft = makeDraft(title: "多次命中", body: body)

    let hits = service.search(query: "预览", drafts: [draft]).filter { $0.field == .body }

    XCTAssertEqual(hits.count, 3)
    XCTAssertEqual(hits.map(\.sourceRange.location), [5, 15, 29])
    for hit in hits {
      XCTAssertEqual((body as NSString).substring(with: hit.sourceRange), "预览")
      XCTAssertTrue(hit.snippet.contains("预览"))
    }
  }

  func testMultiTermBodySearchKeepsGlobalEarliestRangesAfterOverlaps() {
    let body = "aaaa x a y aaaa z a"
    let draft = makeDraft(title: "多词搜索", body: body)

    let hits = service.search(query: "a aaaa", drafts: [draft]).filter { $0.field == .body }

    XCTAssertEqual(hits.count, 3)
    XCTAssertEqual(hits.map(\.sourceRange.location), [0, 7, 11])
    XCTAssertEqual(hits.map(\.matchedText), ["aaaa", "a", "aaaa"])
  }

  func testLongNeedleSkipsContainedHighFrequencyShortNeedleMatches() {
    let longNeedle = String(repeating: "a", count: 24)
    let body = "\(longNeedle) x a y \(longNeedle) z a"
    let draft = makeDraft(title: "长短词重叠", body: body)

    let hits = service.search(
      query: "\(longNeedle) a",
      drafts: [draft]
    ).filter { $0.field == .body }

    XCTAssertEqual(hits.count, 3)
    XCTAssertEqual(hits.map(\.sourceRange.location), [0, 27, 31])
    XCTAssertEqual(hits.map(\.matchedText), [longNeedle, "a", longNeedle])
  }

  func testSearchIsCaseDiacriticAndWidthInsensitive() throws {
    let draft = makeDraft(
      title: "Café 写作",
      body: "使用Ｓｗｉｆｔ构建。"
    )

    let cafe = try XCTUnwrap(service.search(query: "CAFE", drafts: [draft]).first)
    let swift = try XCTUnwrap(service.search(query: "Swift", drafts: [draft]).first)

    XCTAssertEqual(cafe.matchedText, "Café")
    XCTAssertEqual(swift.matchedText, "Ｓｗｉｆｔ")
  }

  func testLimitsMatchesPerDraftAndTotalResults() {
    let first = makeDraft(title: "命中一", body: "目标 目标 目标 目标")
    let second = makeDraft(title: "命中二", body: "目标 目标 目标 目标")

    let results = service.search(
      query: "目标",
      drafts: [first, second],
      limit: 3,
      matchesPerDraft: 2
    )

    XCTAssertEqual(results.count, 3)
    XCTAssertLessThanOrEqual(results.filter { $0.draftID == first.id }.count, 2)
    XCTAssertLessThanOrEqual(results.filter { $0.draftID == second.id }.count, 2)
  }

  func testLimitedPagesMatchUnboundedRankingForTextAndStructuredQueries() {
    var drafts = (0..<42).map { index in
      var draft = makeDraft(
        title: "资料 \(index % 7)", tags: ["写作", "搜索"], summary: "Café 搜索",
        body: index.isMultiple(of: 3) ? "🍎 搜索 Ｓｗｉｆｔ 搜索 搜索" : "🍎 搜索结果 Swift 搜索")
      draft.updatedAt = Date(timeIntervalSince1970: Double(index % 4))
      return draft
    }
    // A late exact title should displace earlier hits even on a one-item page.
    let exact = makeDraft(title: "搜索", body: "搜索")
    drafts.append(exact)
    XCTAssertEqual(service.search(query: "搜索", drafts: drafts, limit: 1).first?.draftID, exact.id)
    for query in ["搜索", "搜索 Swift", "cafe tag:写作", "body:swift -title:3", "-tag:归档"] {
      for perDraft in [1, 4] {
        let full = service.search(
          query: query, drafts: drafts, limit: .max, matchesPerDraft: perDraft)
        XCTAssertFalse(full.isEmpty, query)
        for limit in [1, 2, 7, 12, 120] {
          let page = service.search(
            query: query, drafts: drafts, limit: limit, matchesPerDraft: perDraft)
          XCTAssertEqual(page, Array(full.prefix(limit)), query)
        }
      }
    }
  }

  func testFullPageStillChecksTiesAndLowerScoringFieldsForEligibility() throws {
    let first = makeDraft(title: "Café", body: "内容")
    var later = makeDraft(title: "Ｃａｆｅ", body: "🍎 内容 归档")
    later.updatedAt = first.updatedAt.addingTimeInterval(1)
    let drafts = [first, later]
    let tie = try XCTUnwrap(service.search(query: "cafe", drafts: drafts, limit: 1).first)
    XCTAssertEqual(tie.draftID, later.id)
    XCTAssertEqual(tie.matchedText, "Ｃａｆｅ")
    XCTAssertEqual(
      service.search(query: "cafe -归档", drafts: drafts, limit: 1).first?.draftID, first.id)
    XCTAssertEqual(
      service.search(query: "cafe 内容", drafts: drafts, limit: 1).first?.draftID, later.id)
    XCTAssertEqual(
      service.search(query: "cafe body:内容 -body:归档", drafts: drafts, limit: 1).first?.draftID,
      first.id)
  }

  func testSingleResultBodyKeepsFirstUTF16OccurrenceAndPhrasePreference() throws {
    let body = "🍎 Swift 旧文 📔 Ｓｗｉｆｔ UI Swift UI"
    let draft = makeDraft(title: "说明", body: body)
    for query in ["swift", "swift UI", "body:swift", "body:swift body:UI"] {
      let full = service.search(query: query, drafts: [draft], limit: .max)
      let one = service.search(query: query, drafts: [draft], limit: 1)
      XCTAssertEqual(one, Array(full.prefix(1)), query)
      let expected = query == "swift UI" ? "Ｓｗｉｆｔ UI" : "Swift"
      let hit = try XCTUnwrap(one.first)
      XCTAssertEqual(hit.sourceRange, (body as NSString).range(of: expected))
      XCTAssertEqual(hit.matchedText, expected)
    }
  }

  func testRankingRetainsAndRendersOnlyTheRequestedPage() {
    let draft = makeDraft(title: "写作")
    var ranking = DraftFullTextSearchService.Ranking(drafts: [draft], limit: 120)
    let source = DraftFullTextSearchService.SearchSource(
      field: .body, value: String(repeating: "写", count: 5_000))
    var peak = 0
    for offset in (0..<5_000).reversed() {
      ranking.insert(
        .init(
          draftIndex: 0, source: source, range: NSRange(location: offset, length: 1),
          score: offset % 3))
      peak = max(peak, ranking.matches.count)
    }
    var rendered = 0
    let offsets = ranking.results { match in
      rendered += 1
      return match.range.location
    }
    XCTAssertEqual(peak, 120)
    XCTAssertEqual(rendered, 120)
    XCTAssertEqual(offsets, (0..<120).map { $0 * 3 + 2 })
  }

  func testCancellingWhileBuildingSnippetsDiscardsTheWholePage() async {
    let draft = makeDraft(title: "搜索")
    let task = Task.detached {
      var ranking = DraftFullTextSearchService.Ranking(drafts: [draft], limit: 3)
      let source = DraftFullTextSearchService.SearchSource(field: .body, value: "甲乙丙")
      for offset in 0..<3 {
        ranking.insert(
          .init(
            draftIndex: 0, source: source, range: NSRange(location: offset, length: 1), score: 1))
      }
      var rendered = 0
      let offsets = ranking.results { match in
        rendered += 1
        withUnsafeCurrentTask { $0?.cancel() }
        return match.range.location
      }
      return (rendered, offsets)
    }
    let (rendered, offsets) = await task.value
    XCTAssertEqual(rendered, 1)
    XCTAssertTrue(offsets.isEmpty)
  }

  func testEmptyQueryReturnsNoResults() {
    XCTAssertTrue(service.search(query: "  \n", drafts: [makeDraft(title: "文章")]).isEmpty)
  }

  func testCancelledSearchReturnsNoPartialResults() async {
    let draft = makeDraft(
      title: "取消搜索",
      body: String(repeating: "target ", count: 100_000)
    )
    let service = self.service
    let task = Task.detached(priority: .userInitiated) {
      withUnsafeCurrentTask { $0?.cancel() }
      return service.search(query: "target", drafts: [draft])
    }
    let results = await task.value

    XCTAssertTrue(results.isEmpty)
  }

  func testParsesQuotedStructuredFilters() {
    let query = service.parse(
      query:
        "发布 title:\"Swift 指南\" tag:mac status:ready before:2026-03-01 after:2026-01-01 is:private"
    )

    XCTAssertEqual(query.textTerms, ["发布"])
    XCTAssertEqual(query.titleTerms, ["Swift 指南"])
    XCTAssertEqual(query.tagTerms, ["mac"])
    XCTAssertEqual(query.statuses, [.ready])
    XCTAssertEqual(query.visibilities, [.private])
    XCTAssertEqual(query.beforeDate, date("2026-03-01T00:00:00Z"))
    XCTAssertEqual(query.afterDate, date("2026-01-01T00:00:00Z"))
    XCTAssertTrue(query.invalidFilters.isEmpty)
  }

  func testStructuredFiltersCombineWithFreeText() {
    let matching = makeDraft(
      title: "Swift 发布指南",
      tags: ["macOS"],
      body: "发布前运行检查。",
      date: date("2026-02-15T12:00:00Z"),
      status: .ready,
      visibility: .private
    )
    let wrongStatus = makeDraft(
      title: "Swift 发布指南",
      tags: ["macOS"],
      body: "发布前运行检查。",
      date: date("2026-02-15T12:00:00Z"),
      status: .draft,
      visibility: .private
    )
    let wrongDate = makeDraft(
      title: "Swift 发布指南",
      tags: ["macOS"],
      body: "发布前运行检查。",
      date: date("2026-04-01T12:00:00Z"),
      status: .ready,
      visibility: .private
    )

    let results = service.search(
      query: "发布 title:Swift tag:mac status:ready after:2026-02-01 before:2026-03-01 is:private",
      drafts: [wrongStatus, wrongDate, matching]
    )

    XCTAssertEqual(Set(results.map(\.draftID)), [matching.id])
  }

  func testFilterOnlyQueryReturnsRepresentativeArticleHits() {
    let ready = makeDraft(title: "待发布文章", status: .ready)
    let draft = makeDraft(title: "普通草稿", status: .draft)

    let results = service.search(query: "status:ready", drafts: [draft, ready])

    XCTAssertEqual(Set(results.map(\.draftID)), [ready.id])
    XCTAssertEqual(results.first?.field, .title)
    XCTAssertEqual(results.first?.matchedText, ready.title)
  }

  func testRepeatedStatusFiltersUseOrSemantics() {
    let draft = makeDraft(title: "草稿", status: .draft)
    let ready = makeDraft(title: "待发布", status: .ready)
    let published = makeDraft(title: "已发布", status: .published)

    let results = service.search(
      query: "status:草稿 status:ready",
      drafts: [published, ready, draft]
    )

    XCTAssertEqual(Set(results.map(\.draftID)), [draft.id, ready.id])
  }

  func testInvalidStructuredFiltersAreReported() {
    let query = service.parse(
      query: "title: status:unknown before:2026-99-99 is:secret"
    )

    XCTAssertFalse(query.hasCriteria)
    XCTAssertEqual(
      query.invalidFilters,
      ["title:", "status:unknown", "before:2026-99-99", "is:secret"]
    )
  }

  func testSearchesEachArticleFieldAndHighlightsOnlyTheRequestedValue() throws {
    var draft = makeDraft(
      title: "Release Notes", slug: "release-notes", tags: ["Release Notes"],
      summary: "Release Notes", body: "🍎 Release Notes", repositoryPath: "content/release.md")
    draft.authors = ["Release Notes"]
    draft.categories = ["Release Notes"]
    for field in DraftFullTextSearchField.allCases {
      let query = field.queryPrefix + "release"
      let hits = service.search(query: query, drafts: [draft])
      XCTAssertEqual(hits.map(\.field), [field], query)
      let hit = try XCTUnwrap(hits.first)
      XCTAssertEqual(hit.matchedText.lowercased(), "release", query)
      if field == .body { XCTAssertEqual(hit.sourceRange.location, "🍎 ".utf16.count) }
    }
    XCTAssertTrue(service.search(query: "body:release.md", drafts: [draft]).isEmpty)
    XCTAssertTrue(service.search(query: "path:notes", drafts: [draft]).isEmpty)
  }

  func testFieldPhrasesAndExclusionsCombineWithFreeTextAndRespectListEntries() {
    var matching = makeDraft(
      title: "Swift", tags: ["开发", "编辑器"], summary: "旧版",
      body: "🍎 Ｓｗｉｆｔ UI 入门", repositoryPath: "docs/guide.md")
    matching.categories = ["工具", "开发"]
    matching.authors = ["André Costa", "陈明"]
    var other = makeDraft(title: "Swift", tags: ["开发", "编辑器"], body: "Swift UI 入门")
    other.categories = matching.categories
    other.authors = matching.authors
    other.repositoryPath = "docs/archive/old.md"
    let query =
      "入门 category:工具 category:开发 AUTHOR:\"Andre Costa\" body:“swift UI”"
      + " -body:旧版 -tag:归档 -path:archive"
    let hits = service.search(query: query, drafts: [other, matching])
    XCTAssertEqual(Set(hits.map(\.draftID)), [matching.id])
    XCTAssertTrue(hits.contains { $0.field == .body && $0.matchedText == "Ｓｗｉｆｔ UI" })
    XCTAssertTrue(hits.contains { $0.field == .authors && $0.matchedText == "André Costa" })
    XCTAssertFalse(hits.contains { $0.field == .summary })
    XCTAssertTrue(service.search(query: "Swift -旧版", drafts: [matching]).isEmpty)
    XCTAssertTrue(service.search(query: "category:\"工具 · 开发\"", drafts: [matching]).isEmpty)
  }

  func testUnrankedListSearchMatchesThePaletteForFieldsExclusionsAndPhrases() {
    var entry = makeDraft(title: "Today", tags: ["Swift", "入门"], body: "📖 Ａ+B phrase")
    entry.categories = ["读书", "笔记"]
    var archived = makeDraft(title: "Yesterday", tags: ["Swift", "归档"], body: "A+B phrase")
    archived.categories = entry.categories
    let drafts = [entry, archived, makeDraft(title: "A+B phrase")]
    for query in [
      "category:读书 tag:swift -tag:归档 body:\"a+b phrase\"",
      "category:笔记 Yesterday -today", "-tag:归档", "body:", "category:“读书 · 笔记”",
    ] {
      let parsed = service.parse(query: query)
      XCTAssertTrue(parsed.usesFieldSyntax, query)
      let included = drafts.filter { service.matches(parsed, draft: $0) }
      let ranked = service.search(query: query, drafts: drafts)
      XCTAssertEqual(Set(included.map(\.id)), Set(ranked.map(\.draftID)), query)
    }
    for query in ["A+B phrase", "https://site.example/tag:swift", "\"body:phrase\""] {
      XCTAssertFalse(service.parse(query: query).usesFieldSyntax, query)
    }
  }

  func testNegativeOnlySearchUsesOneRepresentativeHitAndAnyExclusionCanReject() {
    let kept = makeDraft(title: "Guide", body: "Swift includes UI", status: .published)
    let byPhrase = makeDraft(title: "Swift UI", status: .published)
    let byTag = makeDraft(title: "Guide", tags: ["旧文"], status: .published)
    let byStatus = makeDraft(title: "Guide", status: .draft)
    let hidden = makeDraft(title: "Guide", status: .published, visibility: .private)
    let query = "-\"Swift UI\" -tag:旧文 -status:草稿 -is:private"
    let hits = service.search(query: query, drafts: [kept, byPhrase, byTag, byStatus, hidden])
    XCTAssertEqual(hits.map(\.draftID), [kept.id])
    XCTAssertEqual(hits.first?.field, .title)
    XCTAssertTrue(service.search(query: "Guide -title:Guide", drafts: [kept]).isEmpty)
  }

  func testNegativeDateRangesPreserveInclusiveEdgesAndSelectStrongestBounds() {
    let day = date("2026-02-15T00:00:00Z")
    let before = makeDraft(title: "Before", date: day.addingTimeInterval(-1))
    let after = makeDraft(title: "After", date: day.addingTimeInterval(1))
    let same = makeDraft(title: "Same", date: day)
    let hits = service.search(
      query: "-before:2026-01-01 -before:2026-02-15 -after:2026-02-15 -after:2026-03-01",
      drafts: [before, same, after])
    XCTAssertEqual(hits.map(\.draftID), [same.id])
  }

  func testQuotesProtectLiteralOperatorsAndInvalidExclusionsKeepTheirSign() {
    let literals = service.parse(query: "\"-draft\" “body:literal” --help https://host/a-b")
    XCTAssertEqual(literals.textTerms, ["-draft", "body:literal", "--help", "https://host/a-b"])
    let invalid = service.parse(query: "body: -path: -status:other -author:\"\"")
    XCTAssertFalse(invalid.hasCriteria)
    XCTAssertEqual(invalid.invalidFilters, ["body:", "-path:", "-status:other", "-author:"])
    let query = "body:\"Swift UI\" -category:旧版"
    let saved = DraftFullTextSavedQueryService.saving(query: query, scope: .allDrafts, in: [])
    let decoded = DraftFullTextSavedQueryService.decode(
      DraftFullTextSavedQueryService.encode(saved))
    XCTAssertEqual(decoded.first?.query, query)
  }

  func testSavedQueriesDeduplicateLimitAndRoundTrip() {
    var saved: [DraftFullTextSavedQuery] = []
    for index in 0..<25 {
      saved = DraftFullTextSavedQueryService.saving(
        query: "query \(index)",
        searchesAllSites: false,
        in: saved,
        savedAt: Date(timeIntervalSince1970: TimeInterval(index))
      )
    }

    XCTAssertEqual(saved.count, DraftFullTextSavedQueryService.maximumCount)
    XCTAssertEqual(saved.first?.query, "query 24")
    XCTAssertEqual(saved.last?.query, "query 5")

    let replacementID = UUID()
    saved = DraftFullTextSavedQueryService.saving(
      query: "QUERY 24",
      searchesAllSites: false,
      in: saved,
      id: replacementID,
      savedAt: Date(timeIntervalSince1970: 100)
    )
    XCTAssertEqual(saved.count, DraftFullTextSavedQueryService.maximumCount)
    XCTAssertEqual(saved.first?.id, replacementID)

    let decoded = DraftFullTextSavedQueryService.decode(
      DraftFullTextSavedQueryService.encode(saved)
    )
    XCTAssertEqual(decoded, saved)
    XCTAssertEqual(
      DraftFullTextSavedQueryService.removing(id: replacementID, from: decoded).count,
      saved.count - 1
    )
  }

  func testSavedQueryLegacyScopesMigrateFromSearchesAllSites() {
    let currentSite = DraftFullTextSavedQueryService.decode(
      "[{\"id\":\"00000000-0000-0000-0000-000000000001\",\"query\":\"current\",\"searchesAllSites\":false,\"savedAt\":0}]"
    )
    let allSites = DraftFullTextSavedQueryService.decode(
      "[{\"id\":\"00000000-0000-0000-0000-000000000002\",\"query\":\"all\",\"searchesAllSites\":true,\"savedAt\":0}]"
    )

    XCTAssertEqual(currentSite.first?.scope, .currentSite)
    XCTAssertEqual(allSites.first?.scope, .allSites)
  }

  func testSavedQueryScopesRoundTripAndUnknownScopeFallback() {
    let queries = DraftFullTextSearchScope.allCases.enumerated().map { index, scope in
      DraftFullTextSavedQuery(
        query: "query \(index)",
        scope: scope,
        savedAt: Date(timeIntervalSince1970: TimeInterval(index))
      )
    }

    XCTAssertEqual(
      DraftFullTextSavedQueryService.decode(DraftFullTextSavedQueryService.encode(queries)), queries
    )

    let unknown = DraftFullTextSavedQueryService.decode(
      "[{\"id\":\"00000000-0000-0000-0000-000000000003\",\"query\":\"unknown\",\"scope\":\"futureScope\",\"searchesAllSites\":true,\"savedAt\":0}]"
    )
    XCTAssertEqual(unknown.first?.scope, .allSites)
  }

  func testSavedQueriesDeduplicateByScope() {
    let allSites = DraftFullTextSavedQueryService.saving(
      query: "same",
      scope: .allSites,
      in: []
    )
    let withCurrentSite = DraftFullTextSavedQueryService.saving(
      query: "same",
      scope: .currentSite,
      in: allSites
    )
    XCTAssertEqual(withCurrentSite.count, 2)

    let replaced = DraftFullTextSavedQueryService.saving(
      query: " SAME ",
      scope: .allSites,
      in: withCurrentSite
    )
    XCTAssertEqual(replaced.count, 2)
    XCTAssertEqual(replaced.filter { $0.scope == .allSites }.count, 1)
    XCTAssertEqual(replaced.filter { $0.scope == .currentSite }.count, 1)
  }

  func testEditorFocusRequestCarriesExactBodyRange() {
    let range = NSRange(location: 18, length: 4)
    let request = EditorFocusRequest(
      draftID: UUID(),
      field: "body",
      query: "预览定位",
      selectedRange: range
    )

    XCTAssertEqual(request.selectedRange, range)
  }

  private func makeDraft(
    title: String,
    slug: String = "",
    tags: [String] = [],
    summary: String = "",
    body: String = "",
    date: Date = Date(timeIntervalSince1970: 1_000),
    status: DraftStatus = .draft,
    visibility: ArticleVisibility = .public,
    repositoryPath: String? = nil
  ) -> ArticleDraft {
    ArticleDraft(
      siteProfileID: profileID,
      title: title,
      date: date,
      slug: slug,
      tags: tags,
      visibility: visibility,
      summary: summary,
      bodyMarkdown: body,
      status: status,
      updatedAt: Date(timeIntervalSince1970: 1_000),
      repositoryPath: repositoryPath
    )
  }

  private func date(_ value: String) -> Date {
    ISO8601DateFormatter().date(from: value)!
  }
}

final class DraftFullTextSearchBenchmarkTests: XCTestCase {
  func testLargeLibrarySearch() throws {
    let measure = ProcessInfo.processInfo.environment["RUN_DRAFT_FULL_TEXT_SEARCH_BENCHMARK"] == "1"
    let service = DraftFullTextSearchService()
    let profileID = UUID()
    let prefix = String(repeating: "🍎 编辑工作台 Markdown 正文。\n", count: 32)
    let limit = 120
    for size in (measure ? [1_000, 10_000] : [150]) {
      let drafts = (0..<size).map { index in
        ArticleDraft(
          siteProfileID: profileID, title: "发布指南 \(index)", tags: ["编辑", "发布"],
          bodyMarkdown: prefix + (index.isMultiple(of: 10) ? "Ｃａｆｅ \(index)" : "\(index)"),
          updatedAt: Date(timeIntervalSince1970: Double(size - index)))
      }
      for (name, query) in [("title", "发布"), ("body", "cafe"), ("miss", "absentterm")] {
        let expected: [UUID]
        switch name {
        case "title": expected = drafts.prefix(limit).map(\.id)
        case "body":
          expected = stride(from: 0, to: size, by: 10).prefix(limit).map { drafts[$0].id }
        default: expected = []
        }
        var samples: [Double] = []
        for _ in 0..<(measure ? 3 : 1) {
          let start = ContinuousClock.now
          let hits = service.search(query: query, drafts: drafts, limit: limit)
          let elapsed = start.duration(to: .now).components
          samples.append(Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15)
          XCTAssertEqual(hits.map(\.draftID), expected)
          if name == "body" {
            let range = NSRange(location: prefix.utf16.count, length: 4)
            XCTAssertTrue(hits.allSatisfy { $0.field == .body && $0.sourceRange == range })
          }
        }
        guard measure else { continue }
        print(
          "DRAFT_FULL_TEXT_SEARCH size=\(size) query=\(name) hits=\(expected.count)"
            + " median_ms=\(samples.sorted()[1]) samples_ms=\(samples)")
      }
    }
  }
}
