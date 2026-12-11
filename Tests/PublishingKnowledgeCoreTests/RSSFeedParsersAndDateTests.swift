import Foundation
import XCTest

@testable import PublishingKnowledgeCore

final class RSSFeedParsersAndDateTests: XCTestCase {
  func testJSONFeedParserParsesV11EnclosuresAuthorsPaginationAndFailures() throws {
    let feedURL = try XCTUnwrap(URL(string: "https://example.com/feed.json"))
    XCTAssertTrue(RSSJSONFeedParser.looksLikeJSON(Data("  {\"items\":[]}".utf8)))
    XCTAssertFalse(RSSJSONFeedParser.looksLikeJSON(Data("  <rss/>".utf8)))
    XCTAssertFalse(RSSJSONFeedParser.looksLikeJSON(Data("   ".utf8)))

    let json = """
      {
        "version": "https://jsonfeed.org/version/1.1",
        "title": "JSON Feed Weekly",
        "home_page_url": "https://example.com",
        "favicon": "/favicon.png",
        "next_url": "/feed/page2.json",
        "authors": [{"name": "Alice"}, {"name": "Bob"}],
        "items": [
          {
            "id": 42,
            "url": "/posts/42",
            "title": "Podcast Episode",
            "summary": "Plain & simple <summary>",
            "content_text": "Paragraph one line 1\\nline 2\\n\\nParagraph two",
            "date_published": "2026-06-01T12:00:00Z",
            "tags": ["Audio", "Swift"],
            "attachments": [
              {
                "url": "/media/ep42.mp3",
                "mime_type": "audio/mpeg",
                "size_in_bytes": 123456,
                "duration_in_seconds": 605,
                "title": "Episode 42"
              },
              {
                "url": "/media/cover.png",
                "mime_type": "image/png"
              }
            ]
          },
          {
            "external_url": "https://other.example.com/note",
            "content_html": "<p>Rich <strong>HTML</strong></p>",
            "date_modified": "2026-06-02 10:30:00",
            "author": {"name": "Solo"}
          }
        ]
      }
      """
    let parsed = try RSSJSONFeedParser.parse(data: Data(json.utf8), feedURL: feedURL)
    XCTAssertEqual(parsed.title, "JSON Feed Weekly")
    XCTAssertEqual(parsed.siteURL?.absoluteString, "https://example.com")
    XCTAssertEqual(parsed.iconURL?.absoluteString, "https://example.com/favicon.png")
    XCTAssertEqual(parsed.nextPageURL?.absoluteString, "https://example.com/feed/page2.json")
    XCTAssertEqual(parsed.articles.count, 2)

    let first = parsed.articles[0]
    XCTAssertEqual(first.id, "42")
    XCTAssertEqual(first.author, "Alice, Bob")
    XCTAssertEqual(first.coverURL?.absoluteString, "https://example.com/media/cover.png")
    XCTAssertEqual(first.enclosures.count, 2)
    XCTAssertEqual(first.enclosures.first?.kind, .audio)
    XCTAssertEqual(first.enclosures.first?.durationSeconds, 605)
    XCTAssertTrue(first.contentHTML.contains("<p>Paragraph one line 1<br>line 2</p>"))

    let second = parsed.articles[1]
    XCTAssertEqual(second.title, "无标题文章")
    XCTAssertEqual(second.author, "Solo")
    XCTAssertNotNil(second.publishedAt)

    XCTAssertThrowsError(try RSSJSONFeedParser.parse(data: Data(), feedURL: feedURL))
    XCTAssertThrowsError(try RSSJSONFeedParser.parse(data: Data("[]".utf8), feedURL: feedURL))
    XCTAssertThrowsError(
      try RSSJSONFeedParser.parse(data: Data("{\"foo\":1}".utf8), feedURL: feedURL)
    )
    XCTAssertThrowsError(try RSSJSONFeedParser.parse(data: Data("{".utf8), feedURL: feedURL))
  }

  func testRSSAndAtomParsersExtractTagsEnclosuresITunesDurationAndNextLink() throws {
    let rssURL = try XCTUnwrap(URL(string: "https://example.com/rss.xml"))
    let rssXML = """
      <?xml version="1.0" encoding="UTF-8"?>
      <rss version="2.0" xmlns:dc="http://purl.org/dc/elements/1.1/"
           xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd"
           xmlns:media="http://search.yahoo.com/mrss/">
        <channel>
          <title>Tech Pod</title>
          <link>https://example.com</link>
          <item>
            <guid>pod-1</guid>
            <title>Episode One</title>
            <link>https://example.com/ep1</link>
            <category>Podcast</category>
            <dc:subject>Engineering</dc:subject>
            <itunes:duration>12:34</itunes:duration>
            <enclosure url="https://example.com/ep1.mp3" length="4096" type="audio/mpeg" />
            <media:content url="https://example.com/video.mp4" type="video/mp4" />
            <description><![CDATA[<p>Podcast notes</p>]]></description>
          </item>
        </channel>
      </rss>
      """
    let rssParsed = try RSSFeedParser.parse(data: Data(rssXML.utf8), feedURL: rssURL)
    XCTAssertEqual(rssParsed.articles.count, 1)
    let rssItem = rssParsed.articles[0]
    XCTAssertEqual(rssItem.tags, ["Podcast", "Engineering"])
    XCTAssertEqual(rssItem.enclosures.count, 2)
    XCTAssertEqual(rssItem.enclosures.first?.durationSeconds, 754)

    let atomURL = try XCTUnwrap(URL(string: "https://example.com/atom.xml"))
    let atomXML = """
      <?xml version="1.0" encoding="UTF-8"?>
      <feed xmlns="http://www.w3.org/2005/Atom">
        <title>Atom Feed</title>
        <link rel="next" href="/atom.xml?page=2" />
        <entry>
          <id>atom-1</id>
          <title>Atom Post</title>
          <link rel="alternate" href="/posts/1" />
          <link rel="enclosure" href="/files/spec.pdf" type="application/pdf" length="1024" />
          <category label="Swift Concurrency" term="swift" />
          <content type="xhtml">
            <div xmlns="http://www.w3.org/1999/xhtml">
              <p class="lead">Hello &amp; welcome</p>
            </div>
          </content>
        </entry>
      </feed>
      """
    let atomParsed = try RSSFeedParser.parse(data: Data(atomXML.utf8), feedURL: atomURL)
    XCTAssertEqual(atomParsed.nextPageURL?.absoluteString, "https://example.com/atom.xml?page=2")
    XCTAssertEqual(atomParsed.articles.first?.tags, ["Swift Concurrency"])
    XCTAssertEqual(atomParsed.articles.first?.enclosures.first?.kind, .other)
    XCTAssertTrue(
      atomParsed.articles.first?.contentHTML.contains("<p class=\"lead\">Hello &amp; welcome</p>")
        == true
    )

    let jsonData = Data(
      """
      {"version":"https://jsonfeed.org/version/1.1","title":"Auto Dispatch","items":[]}
      """.utf8
    )
    let dispatched = try RSSFeedParser.parse(
      data: jsonData,
      feedURL: try XCTUnwrap(URL(string: "https://example.com/feed.json"))
    )
    XCTAssertEqual(dispatched.title, "Auto Dispatch")
  }

  func testDateParserAndDurationParserCoverSupportedFormats() {
    XCTAssertNotNil(RSSDateParser.parse("2026-06-01T12:30:45.123Z"))
    XCTAssertNotNil(RSSDateParser.parse("2026-06-01T12:30:45Z"))
    XCTAssertNotNil(RSSDateParser.parse("Mon, 01 Jun 2026 12:30:45 GMT"))
    XCTAssertNotNil(RSSDateParser.parse("2026年6月1日 12:30"))
    XCTAssertNotNil(RSSDateParser.parse("2026/06/01"))
    XCTAssertNil(RSSDateParser.parse("  "))
    XCTAssertNil(RSSDateParser.parse("not a date"))

    XCTAssertEqual(RSSDateParser.parseDurationSeconds("180"), 180)
    XCTAssertEqual(RSSDateParser.parseDurationSeconds("03:20"), 200)
    XCTAssertEqual(RSSDateParser.parseDurationSeconds("1:02:03"), 3_723)
    XCTAssertNil(RSSDateParser.parseDurationSeconds("0"))
    XCTAssertNil(RSSDateParser.parseDurationSeconds("bad:duration"))
    XCTAssertNil(RSSDateParser.parseDurationSeconds("1:2:3:4"))
  }

  func testJSONFeedUntitledArticleUsesRequestedLocale() throws {
    let data = Data(
      #"{"version":"https://jsonfeed.org/version/1.1","items":[{"id":"synthetic"}]}"#.utf8)
    let feed = try RSSJSONFeedParser.parse(
      data: data, feedURL: XCTUnwrap(URL(string: "https://example.invalid/feed")),
      locale: Locale(identifier: "en"))
    XCTAssertEqual(feed.articles.first?.title, "Untitled article")
  }

  func testTextSanitizerDecodesEntitiesOnceAndPreservesInlineWords() async {
    let source =
      "<p>wo<b>rd</b> &amp;lt; &amp;#65; &#38;amp; &lt; &#65; &#x4E2D; &copy; &eacute; &unknown;</p>"
    let expected = "word &lt; &#65; &amp; < A 中 © é &unknown;"
    XCTAssertEqual(RSSHTMLTextSanitizer.plainText(from: source), expected)
    XCTAssertEqual(RSSHTMLTextSanitizer.previewText(from: source), expected)
    let repeated = Array(repeating: source, count: 120).joined()
    let expectedLong = Array(repeating: expected, count: 120).joined(separator: "\n")
    XCTAssertEqual(RSSHTMLTextSanitizer.plainText(from: repeated), expectedLong)
    let values = await withTaskGroup(of: String.self, returning: [String].self) { group in
      for _ in 0..<8 {
        group.addTask { RSSHTMLTextSanitizer.plainText(from: source) }
      }
      var results: [String] = []
      for await value in group { results.append(value) }
      return results
    }
    XCTAssertEqual(values, Array(repeating: expected, count: 8))
    XCTAssertEqual(
      RSSHTMLTextSanitizer.plainText(from: "<p title='a > b'>Text</p><!-- hidden -->"), "Text")
    XCTAssertEqual(
      RSSHTMLTextSanitizer.plainText(
        from:
          "<img src='https://example.invalid/a'><style>hidden</style><script>hidden</script>Safe"),
      "Safe")
  }

  func testSanitizerFTSQueryBuilderAndFullTextDatabaseSupport() throws {
    let smallHTML = "<script>evil()</script><style>x{}</style><p>Hello<br>World &amp; &#x4E2D;</p>"
    let smallPlain = RSSHTMLTextSanitizer.plainText(from: smallHTML)
    XCTAssertTrue(smallPlain.contains("Hello"))
    XCTAssertTrue(smallPlain.contains("World & 中"))
    XCTAssertFalse(smallPlain.contains("evil"))

    let largePadding = String(
      repeating: "<p>Long &nbsp; paragraph &#65; &#x3B1; &bad;</p>",
      count: 140
    )
    let largePlain = RSSHTMLTextSanitizer.plainText(from: largePadding)
    XCTAssertTrue(largePlain.contains("Long paragraph A α"))
    XCTAssertTrue(RSSHTMLTextSanitizer.previewText(from: smallHTML).contains("Hello"))
    XCTAssertEqual(RSSHTMLTextSanitizer.plainText(from: "   "), "")
    XCTAssertEqual(RSSHTMLTextSanitizer.previewText(from: "   "), "")

    let parsedQuery = RSSReaderFTSQueryBuilder.parse(
      "swift \"async await\" OR actors -legacy -\"old api\""
    )
    XCTAssertNotNil(parsedQuery.positiveFTSQuery)
    XCTAssertNotNil(parsedQuery.excludedFTSQuery)
    XCTAssertEqual(
      RSSReaderFTSQueryBuilder.ftsQuery(for: "swift actors"),
      "\"swift\"* AND \"actors\"*"
    )
    XCTAssertEqual(RSSReaderFTSQueryBuilder.ftsQuery(for: "-only"), "")
    XCTAssertTrue(
      RSSReaderFTSQueryBuilder.matches(
        searchableText: "Modern Swift async await guide",
        query: "\"async await\" -legacy"
      )
    )
    XCTAssertFalse(
      RSSReaderFTSQueryBuilder.matches(
        searchableText: "Legacy async await guide",
        query: "\"async await\" -legacy"
      )
    )
    XCTAssertTrue(RSSReaderFTSQueryBuilder.matches(searchableText: "Anything", query: "  "))

    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("RSSFullTextDB-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { removeItemIfExists(root) }

    let db = try RSSReaderDatabase(fileURL: root.appendingPathComponent("reader.sqlite"))
    let feed = RSSFeed(
      title: "Swift",
      url: try XCTUnwrap(URL(string: "https://example.com/feed.xml"))
    )
    try db.upsertFeed(feed)
    let link = try XCTUnwrap(URL(string: "https://example.com/a1"))
    let article = RSSArticle(
      id: "a1",
      feedID: feed.id,
      title: "Concurrency",
      link: link,
      summaryHTML: "<p>Short</p>",
      contentHTML: "<p>Original body</p>"
    )
    try db.upsertArticles([article])

    let staleRecord = RSSArticleFullTextRecord(
      articleID: "a1",
      status: .ready,
      contentHTML: "<p>Stale</p>",
      plainText: "Stale text",
      sourceURL: try XCTUnwrap(URL(string: "https://example.com/old-url"))
    )
    XCTAssertFalse(try db.upsertFullTextRecordIfCurrentSource(staleRecord))

    let currentRecord = RSSArticleFullTextRecord(
      articleID: "a1",
      status: .ready,
      contentHTML: "<p>Full</p>",
      plainText: "Ready fulltext keyword",
      sourceURL: link
    )
    XCTAssertTrue(try db.upsertFullTextRecordIfCurrentSource(currentRecord))
    XCTAssertEqual(try db.fullTextRecords(feedID: feed.id).count, 1)

    XCTAssertTrue(try db.matchingArticleIDs(query: "keyword -missing").contains("a1"))
    XCTAssertFalse(try db.matchingArticleIDs(query: "-keyword").contains("a1"))
    try db.deleteFullTextRecord(articleID: "a1")
    XCTAssertNil(try db.fullTextRecord(articleID: "a1"))

    let cjkArticle = RSSArticle(
      id: "a-cjk",
      feedID: feed.id,
      title: "现代博客工作流",
      link: try XCTUnwrap(URL(string: "https://example.com/a-cjk")),
      summaryHTML: "<div class=\"hero\"><span data-attr=\"secretattr\">摘要开篇</span></div>",
      contentHTML: "<article class=\"post\"><p>这是一个使用 Swift 构建静态网站的完整指南。</p></article>"
    )
    try db.upsertArticles([cjkArticle])
    XCTAssertEqual(
      try db.articleHeaders(for: .all, searchText: "静态网站", unreadOnly: false).map(\.id),
      ["a-cjk"]
    )
    XCTAssertEqual(
      try db.articleHeaders(
        for: .all,
        searchText: "Swift \"静态网站\" -div",
        unreadOnly: false
      ).map(\.id),
      ["a-cjk"]
    )
    XCTAssertEqual(
      try db.articleHeaders(for: .all, searchText: "不存在词 OR 静态网站", unreadOnly: false).map(\.id),
      ["a-cjk"]
    )
    XCTAssertEqual(
      try db.articleHeaders(for: .all, searchText: "Swift OR 机器学习", unreadOnly: false).map(\.id),
      ["a-cjk"]
    )
    XCTAssertEqual(
      try db.articleHeaders(for: .all, searchText: "不存在词 OR Swift", unreadOnly: false).map(\.id),
      ["a-cjk"]
    )
    XCTAssertTrue(
      try db.articleHeaders(for: .all, searchText: "div", unreadOnly: false).isEmpty
    )
    XCTAssertTrue(
      try db.articleHeaders(for: .all, searchText: "secretattr", unreadOnly: false).isEmpty
    )
    XCTAssertTrue(
      try db.articleHeaders(for: .all, searchText: "指南 -构建", unreadOnly: false).isEmpty
    )
    XCTAssertTrue(
      try db.articleHeaders(for: .all, searchText: "指南 -\"静态网站\"", unreadOnly: false).isEmpty
    )
    XCTAssertTrue(try db.matchingArticleIDs(query: "静态网站 -div").contains("a-cjk"))
  }

  @MainActor
  func testRefreshWorkerCustomIntervalsCollisionMergeAndClientRedirects() async throws {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("RSSStaleRefresh-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { removeItemIfExists(root) }

    let suiteName = "RSSStaleRefresh-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    var pausedFeed = RSSFeed(
      title: "Paused",
      url: try XCTUnwrap(URL(string: "https://example.com/paused.xml")),
      isPaused: true
    )
    pausedFeed.customRefreshIntervalMinutes = 30

    let recentCustomFeed = RSSFeed(
      title: "Custom Recent",
      url: try XCTUnwrap(URL(string: "https://example.com/custom-recent.xml")),
      lastUpdatedAt: now.addingTimeInterval(-600),
      customRefreshIntervalMinutes: 30
    )
    let staleCustomFeed = RSSFeed(
      title: "Custom Stale",
      url: try XCTUnwrap(URL(string: "https://example.com/custom-stale.xml")),
      lastUpdatedAt: now.addingTimeInterval(-2_000),
      customRefreshIntervalMinutes: 30
    )
    let fileURL = root.appendingPathComponent("reader.json")
    let bootstrap = RSSReaderBootstrap(
      databaseURL: root.appendingPathComponent("reader.sqlite"),
      legacyURL: fileURL,
      feeds: [pausedFeed, recentCustomFeed, staleCustomFeed],
      articleHeaders: [],
      highlights: [],
      mediaAssets: [],
      legacyArticles: [],
      articleCount: 0,
      loadedAllArticleHeaders: true,
      statusMessage: nil,
      errorMessage: nil,
      database: nil
    )
    let urlRecorder = URLRecorder()
    let store = RSSReaderStore(
      fileURL: fileURL,
      fetchOperation: { feedURL, _, _ in
        await urlRecorder.record(feedURL)
        return RSSFeedFetchResult(
          parsedFeed: nil, responseURL: feedURL, etag: nil, lastModified: nil, notModified: true
        )
      },
      userDefaults: defaults,
      bootstrap: bootstrap
    )
    await store.refreshStaleFeeds(maxAge: 60 * 60, now: now)
    let refreshedURLs = await urlRecorder.urls
    XCTAssertEqual(refreshedURLs, [staleCustomFeed.url])

    let firstFeed = RSSFeed(
      id: UUID(),
      title: "Feed A",
      url: try XCTUnwrap(URL(string: "https://a.example.com/feed.xml"))
    )
    let secondFeed = RSSFeed(
      id: UUID(),
      title: "Feed B",
      url: try XCTUnwrap(URL(string: "https://b.example.com/feed.xml")),
      isVIP: true
    )
    let colliding = RSSParsedArticle(
      id: "shared-guid",
      title: "Important Release",
      link: URL(string: "https://b.example.com/post"),
      publishedAt: now,
      summaryHTML: "<p>Summary</p>",
      contentHTML: "<p>Body</p>",
      enclosures: [
        RSSArticleEnclosure(
          url: try XCTUnwrap(URL(string: "https://b.example.com/audio.mp3")),
          mimeType: "audio/mpeg"
        )
      ]
    )
    let collidingSecond = RSSParsedArticle(
      id: "shared-guid",
      title: "Important Release Part 2",
      link: URL(string: "https://b.example.com/post-2"),
      publishedAt: now,
      summaryHTML: "<p>Summary 2</p>",
      contentHTML: "<p>Body 2</p>"
    )
    let existingHeader = RSSArticleHeader(
      id: "shared-guid",
      feedID: firstFeed.id,
      title: "Existing From Feed A",
      publishedAt: now
    )
    let merged = RSSRefreshMergeSupport.mergedContent(
      [colliding, collidingSecond],
      into: secondFeed,
      baseHeaders: [existingHeader],
      existingPayloads: [:],
      baseHighlights: [],
      feedBodyOfflineCacheEnabled: true,
      now: now
    )
    XCTAssertTrue(
      merged.newlyInsertedArticleIDs.contains("\(secondFeed.id.uuidString):shared-guid")
    )
    XCTAssertEqual(merged.newlyInsertedArticleIDs.count, 2)

    let withAutomation = RSSRefreshWorker.applyAutomationToNewlyInserted(
      merged,
      rules: [
        RSSAutomationRule(
          name: "Notify All",
          matchField: .title,
          matchMode: .contains,
          pattern: "Important",
          actionKind: .notify
        )
      ],
      feed: secondFeed,
      now: now
    )
    XCTAssertEqual(withAutomation.notificationEvents.count, 2)

    let resolvedEndpointURL = try XCTUnwrap(URL(string: "https://example.com/feed.json"))
    let redirectTargetURL = try XCTUnwrap(URL(string: "https://example.com/feed-v2.json"))
    let resolvedIP = KnowledgeResolvedAddress.ipv4([93, 184, 216, 34])
    let request = URLRequest(url: resolvedEndpointURL)
    let stepHolder = RedirectStepHolder()
    let redirectMetadata = try await RSSNetworkHTTPClient.dataWithMetadata(
      for: request,
      maximumByteCount: 65_536,
      allowsPrivateNetworkAccess: false,
      resolver: { _ in [resolvedIP] },
      transport: { _, _, _ in
        let step = await stepHolder.nextStep()
        if step == 1 {
          return KnowledgePinnedHTTPResponse(
            data: Data(),
            statusCode: 301,
            headerFields: ["location": redirectTargetURL.absoluteString]
          )
        }
        return KnowledgePinnedHTTPResponse(
          data: Data(
            """
            {"version":"https://jsonfeed.org/version/1.1","title":"Redirected","items":[]}
            """.utf8
          ),
          statusCode: 200,
          headerFields: ["content-type": "application/feed+json"]
        )
      }
    )
    XCTAssertEqual(redirectMetadata.permanentRedirectURL, redirectTargetURL)
    XCTAssertEqual(redirectMetadata.response.url, redirectTargetURL)

    let enclosureHelperTarget = URL(string: "https://example.com/a.mp3")
    if let enclosureHelperTarget {
      let applied = RSSFeedXMLEnclosureSupport.applyingITunesDuration(
        120,
        to: [RSSArticleEnclosure(url: enclosureHelperTarget, mimeType: "audio/mpeg")]
      )
      XCTAssertEqual(applied.first?.durationSeconds, 120)
    }
    let attrs = RSSFeedXMLEnclosureSupport.serializedXHTMLAttributes(
      ["class": "card", "onclick": "bad()"],
      allowedAttributes: ["class"]
    )
    XCTAssertEqual(attrs, " class=\"card\"")
    _ = RSSFeedXMLEnclosureSupport.escapeHTMLAttribute("a\"b")
  }

  func testFeedParsersSanitizerHeaderCodecMergeAndClientEdgeBranches() async throws {
    let atomURL = try XCTUnwrap(URL(string: "https://example.com/atom.xml"))
    let atomXML = """
      <?xml version="1.0" encoding="UTF-8"?>
      <feed xmlns="http://www.w3.org/2005/Atom">
        <title>Atom Edge</title>
        <entry>
          <id>atom-cdata</id>
          <title>XHTML CDATA</title>
          <link rel="alternate" href="/posts/cdata" />
          <link rel="enclosure" href="/cover.png" type="image/png" />
          <content type="xhtml">
            <div xmlns="http://www.w3.org/1999/xhtml"><![CDATA[raw & value]]></div>
          </content>
        </entry>
      </feed>
      """
    let atomParsed = try RSSFeedParser.parse(data: Data(atomXML.utf8), feedURL: atomURL)
    XCTAssertEqual(
      atomParsed.articles.first?.coverURL?.absoluteString,
      "https://example.com/cover.png"
    )
    XCTAssertTrue(atomParsed.articles.first?.contentHTML.contains("raw &amp; value") == true)

    let jsonURL = try XCTUnwrap(URL(string: "https://example.com/feed.json"))
    let oversizedData = Data(count: 20 * 1_024 * 1_024 + 1)
    XCTAssertThrowsError(try RSSJSONFeedParser.parse(data: oversizedData, feedURL: jsonURL))

    let tooManyItems = Array(repeating: "{}", count: 10_000 + 1)
      .joined(separator: ",")
    let tooManyJSON =
      "{\"version\":\"https://jsonfeed.org/version/1.1\",\"items\":[\(tooManyItems)]}"
    XCTAssertThrowsError(
      try RSSJSONFeedParser.parse(data: Data(tooManyJSON.utf8), feedURL: jsonURL)
    )

    let stringIDJSON = """
      {
        "version": "https://jsonfeed.org/version/1.1",
        "items": [{"id": "  custom-string-id  ", "title": "String ID"}]
      }
      """
    let stringIDParsed = try RSSJSONFeedParser.parse(
      data: Data(stringIDJSON.utf8),
      feedURL: jsonURL
    )
    XCTAssertEqual(stringIDParsed.articles.first?.id, "custom-string-id")

    let fallbackPlain = RSSHTMLTextSanitizer.plainText(
      from: "<p>Hello <b>Fallback</b></p>"
    )
    XCTAssertEqual(fallbackPlain, "Hello Fallback")

    let invalidEntityHTML = String(repeating: "<p>Text</p>", count: 650) + "<p>&#9999999999;</p>"
    XCTAssertTrue(RSSHTMLTextSanitizer.plainText(from: invalidEntityHTML).contains("&#9999999999;"))

    let encoder = JSONEncoder()
    let decoder = JSONDecoder()
    let header = RSSArticleHeader(
      id: "h-1",
      feedID: UUID(),
      title: "Encoded Header",
      link: URL(string: "https://example.com/h1"),
      readableSummary: "Summary",
      fetchedAt: Date(timeIntervalSince1970: 1_800_000_000),
      isStarred: true,
      tags: ["Swift"],
      enclosures: [
        RSSArticleEnclosure(
          url: try XCTUnwrap(URL(string: "https://example.com/ep.mp3")),
          mimeType: "audio/mpeg"
        )
      ]
    )
    let decodedFull = try decoder.decode(RSSArticleHeader.self, from: encoder.encode(header))
    XCTAssertEqual(decodedFull, header)
    let minimalJSON = """
      {
        "id": "h-min",
        "feedID": "\(header.feedID.uuidString)",
        "title": "Minimal",
        "fetchedAt": 0
      }
      """
    let decodedMinimal = try decoder.decode(RSSArticleHeader.self, from: Data(minimalJSON.utf8))
    XCTAssertEqual(decodedMinimal.readableSummary, "")
    XCTAssertFalse(decodedMinimal.isStarred)
    XCTAssertTrue(decodedMinimal.tags.isEmpty)
    XCTAssertTrue(decodedMinimal.enclosures.isEmpty)

    let feed = RSSFeed(
      id: UUID(),
      title: "Merge Feed",
      url: try XCTUnwrap(URL(string: "https://merge.example.com/feed.xml"))
    )
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let parsedCol1 = RSSParsedArticle(
      id: "dup-guid",
      title: "Item 1",
      link: URL(string: "https://merge.example.com/1"),
      publishedAt: now,
      summaryHTML: "",
      contentHTML: "<p>Fallback content paragraph</p>"
    )
    let parsedCol2 = RSSParsedArticle(
      id: "dup-guid",
      title: "Item 2",
      link: URL(string: "https://merge.example.com/2"),
      publishedAt: now,
      summaryHTML: "",
      contentHTML: "<p>Second item body</p>"
    )
    let firstMerge = RSSRefreshMergeSupport.mergedContent(
      [parsedCol1, parsedCol2],
      into: feed,
      baseHeaders: [],
      existingPayloads: [:],
      baseHighlights: [],
      feedBodyOfflineCacheEnabled: false,
      now: now
    )
    XCTAssertTrue(
      firstMerge.articlesToUpsert.first?.summaryHTML.contains("Fallback content paragraph") == true
    )
    let existingCollisionHeader = try XCTUnwrap(
      firstMerge.headers.first { $0.id.contains(":link-") }
    )
    var updatedCol2 = parsedCol2
    updatedCol2.title = "Item 2 Updated"
    let secondMerge = RSSRefreshMergeSupport.mergedContent(
      [parsedCol1, updatedCol2],
      into: feed,
      baseHeaders: firstMerge.headers,
      existingPayloads: [:],
      baseHighlights: [],
      feedBodyOfflineCacheEnabled: false,
      now: now.addingTimeInterval(10)
    )
    XCTAssertTrue(secondMerge.headers.contains { $0.id == existingCollisionHeader.id })

    let resolvedIP = KnowledgeResolvedAddress.ipv4([93, 184, 216, 34])
    let sourceURL = try XCTUnwrap(URL(string: "https://client.example.com/feed.xml"))
    let redirectURL = try XCTUnwrap(URL(string: "https://client.example.com/new-feed.xml"))
    let modeHolder = ClientTransportModeHolder()
    let client = RSSFeedClient(
      resolver: { _ in [resolvedIP] },
      transport: { request, _, _ in
        switch await modeHolder.mode {
        case .notModifiedWithRedirect:
          if request.url == sourceURL {
            return KnowledgePinnedHTTPResponse(
              data: Data(),
              statusCode: 301,
              headerFields: ["location": redirectURL.absoluteString]
            )
          }
          return KnowledgePinnedHTTPResponse(
            data: Data(),
            statusCode: 304,
            headerFields: ["etag": "\"v2\"", "last-modified": "Mon, 01 Jun 2026 00:00:00 GMT"]
          )
        case .successDirect:
          return KnowledgePinnedHTTPResponse(
            data: Data(
              """
              {"version":"https://jsonfeed.org/version/1.1","title":"Client Feed","items":[{"id":"1","title":"Hello","url":"https://client.example.com/1"}]}
              """.utf8
            ),
            statusCode: 200,
            headerFields: [
              "content-type": "application/feed+json",
              "etag": "\"v3\"",
            ]
          )
        case .rateLimited:
          return KnowledgePinnedHTTPResponse(
            data: Data(),
            statusCode: 429,
            headerFields: ["retry-after": "30"]
          )
        }
      }
    )

    let res304 = try await client.fetch(
      feedURL: sourceURL,
      etag: "\"v1\"",
      lastModified: "Sun, 31 May 2026 00:00:00 GMT",
      allowsPrivateNetworkAccess: false
    )
    XCTAssertTrue(res304.notModified)
    XCTAssertEqual(res304.permanentRedirectURL, redirectURL)

    await modeHolder.setMode(.successDirect)
    let res200 = try await client.fetch(
      feedURL: sourceURL,
      allowsPrivateNetworkAccess: false
    )
    XCTAssertFalse(res200.notModified)
    XCTAssertNil(res200.permanentRedirectURL)
    XCTAssertEqual(res200.parsedFeed?.title, "Client Feed")

    await modeHolder.setMode(.rateLimited)
    do {
      _ = try await client.fetch(feedURL: sourceURL, allowsPrivateNetworkAccess: false)
      XCTFail("Expected HTTP 429 error")
    } catch let error as RSSReaderError {
      XCTAssertEqual(error.asFeedIssue().category, .rateLimited)
    }
  }

  func testPrivateRedirectNormalizesDefaultHTTPPortAsSameOrigin() async throws {
    let initialURL = try XCTUnwrap(URL(string: "http://127.0.0.1/feed.json"))
    let redirectedURL = try XCTUnwrap(URL(string: "http://127.0.0.1:80/feed-v2.json"))
    let loopbackIP = KnowledgeResolvedAddress.ipv4([127, 0, 0, 1])
    let stepHolder = RedirectStepHolder()
    let metadata = try await RSSNetworkHTTPClient.dataWithMetadata(
      for: URLRequest(url: initialURL),
      maximumByteCount: 65_536,
      allowsPrivateNetworkAccess: true,
      resolver: { _ in [loopbackIP] },
      transport: { _, _, _ in
        let step = await stepHolder.nextStep()
        if step == 1 {
          return KnowledgePinnedHTTPResponse(
            data: Data(),
            statusCode: 302,
            headerFields: ["location": redirectedURL.absoluteString]
          )
        }
        return KnowledgePinnedHTTPResponse(
          data: Data(
            #"{"version":"https://jsonfeed.org/version/1.1","title":"Local","items":[]}"#.utf8
          ),
          statusCode: 200,
          headerFields: ["content-type": "application/feed+json"]
        )
      }
    )
    XCTAssertEqual(metadata.response.statusCode, 200)
    XCTAssertEqual(metadata.response.url, redirectedURL)
  }

  func testKnowledgeAndRSSDatabasesCreatePerformanceIndexes() throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("perf-indexes-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { removeItemIfExists(tempDir) }

    let knowledgeDBURL = tempDir.appendingPathComponent("knowledge.sqlite")
    let knowledgeDB = try KnowledgeDatabase(fileURL: knowledgeDBURL)
    let knowledgeIndexCount = try knowledgeDB.withLock {
      try knowledgeDB.scalarIntUnlocked(
        """
        SELECT COUNT(*) FROM sqlite_master
        WHERE type = 'index'
          AND name IN ('knowledge_backlinks_target_idx', 'knowledge_documents_kind_active_idx');
        """
      )
    }
    XCTAssertEqual(knowledgeIndexCount, 2)
    // Reopening an already-current database still validates and preserves indexes.
    _ = try KnowledgeDatabase(fileURL: knowledgeDBURL)

    let rssDBURL = tempDir.appendingPathComponent("rss.sqlite")
    let rssDB = try RSSReaderDatabase(fileURL: rssDBURL)
    let rssIndexCount = try rssDB.scalarInt(
      """
      SELECT COUNT(*) FROM sqlite_master
      WHERE type = 'index'
        AND name IN ('rss_articles_unread_order_idx', 'rss_articles_starred_order_idx');
      """
    )
    XCTAssertEqual(rssIndexCount, 2)
    _ = try RSSReaderDatabase(fileURL: rssDBURL)
  }
}

private actor ClientTransportModeHolder {
  enum Mode {
    case notModifiedWithRedirect
    case successDirect
    case rateLimited
  }

  private(set) var mode: Mode = .notModifiedWithRedirect

  func setMode(_ newMode: Mode) {
    mode = newMode
  }
}

private actor RedirectStepHolder {
  private var count = 0

  func nextStep() -> Int {
    count += 1
    return count
  }
}

private actor URLRecorder {
  private(set) var urls: [URL] = []

  func record(_ url: URL) {
    urls.append(url)
  }
}

private func removeItemIfExists(_ url: URL) {
  do {
    try FileManager.default.removeItem(at: url)
  } catch {}
}
