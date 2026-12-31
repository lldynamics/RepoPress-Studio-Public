import XCTest

@testable import PublishingWorkbenchCore

final class MarkdownFrontMatterEditingServiceTests: XCTestCase {
  func testInstallingGeneratedEditorEnvelopeKeepsSyncedArticleUnchanged() throws {
    for style in [FrontMatterStyle.yaml, .toml] {
      var profile = SiteProfile.defaultProfile
      profile.frontMatterStyle = style
      var draft = ArticleDraft(
        siteProfileID: profile.id, title: "Synced article", slug: "synced",
        draft: false, bodyMarkdown: "## Body\n\nOriginal text.\n", status: .published)
      let repositoryDocument = FrontMatterRenderer().renderDocument(draft: draft, profile: profile)
      let digest = draft.renderedRepositoryContentDigest(profile: profile)
      draft.confirmRepositoryBinding(
        profile: profile, repositoryPath: profile.markdownPath(for: draft),
        remoteRevision: "remote-baseline", renderedContentDigest: digest,
        projectFileContentDigest: digest)
      let service = MarkdownFrontMatterEditingService()
      let parts = try XCTUnwrap(
        service.splitDocument(
          service.renderDocument(draft: draft, profile: profile), profile: profile))

      let result = service.applying(parts.frontMatter, to: draft, profile: profile)

      XCTAssertTrue(result.isValid)
      XCTAssertEqual(result.draft, draft)
      XCTAssertNil(result.draft.importedFrontMatter)
      XCTAssertEqual(result.draft.repositorySyncState(for: profile), .synced)
      XCTAssertEqual(
        FrontMatterRenderer().renderDocument(draft: result.draft, profile: profile),
        repositoryDocument)
    }
  }

  func testExplicitSourceEditStillCapturesEnvelopeAndChangesSyncState() throws {
    for style in [FrontMatterStyle.yaml, .toml] {
      var profile = SiteProfile.defaultProfile
      profile.frontMatterStyle = style
      var draft = ArticleDraft(
        siteProfileID: profile.id, title: "Original", slug: "original", draft: false,
        bodyMarkdown: "Body", status: .published)
      draft.confirmRepositoryBinding(
        profile: profile, repositoryPath: profile.markdownPath(for: draft),
        remoteRevision: "remote-baseline",
        renderedContentDigest: draft.renderedRepositoryContentDigest(profile: profile))
      let service = MarkdownFrontMatterEditingService()
      let source = service.render(draft: draft, profile: profile)
        .replacingOccurrences(of: "\"Original\"", with: "\"Edited\"")

      let result = service.applying(source, to: draft, profile: profile)

      XCTAssertTrue(result.isValid)
      XCTAssertEqual(result.draft.title, "Edited")
      XCTAssertNotNil(result.draft.importedFrontMatter)
      XCTAssertEqual(result.draft.bodyMarkdown, draft.bodyMarkdown)
      XCTAssertEqual(result.draft.repositorySyncState(for: profile), .localChanged)
    }
  }

  func testRenderAndApplyPreserveAliasesAndPermalink() throws {
    var yamlProfile = SiteProfile.defaultProfile
    yamlProfile.frontMatterStyle = .yaml
    let draft = ArticleDraft(
      siteProfileID: yamlProfile.id,
      title: "Garden",
      slug: "garden",
      aliases: ["/old-garden/", "/notes/garden/"],
      permalink: "/garden-entry/"
    )
    let service = MarkdownFrontMatterEditingService()

    let yaml = service.render(draft: draft, profile: yamlProfile)
    XCTAssertTrue(yaml.contains("aliases: [\"/old-garden/\", \"/notes/garden/\"]"))
    XCTAssertTrue(yaml.contains("permalink: \"/garden-entry/\""))
    let yamlResult = service.applying(yaml, to: draft, profile: yamlProfile)
    XCTAssertTrue(yamlResult.isValid)
    XCTAssertEqual(yamlResult.draft.aliases, draft.aliases)
    XCTAssertEqual(yamlResult.draft.permalink, draft.permalink)

    var tomlProfile = yamlProfile
    tomlProfile.frontMatterStyle = .toml
    let toml = service.render(draft: draft, profile: tomlProfile)
    XCTAssertTrue(toml.contains("aliases = [\"/old-garden/\", \"/notes/garden/\"]"))
    XCTAssertTrue(toml.contains("permalink = \"/garden-entry/\""))
    let tomlResult = service.applying(toml, to: draft, profile: tomlProfile)
    XCTAssertTrue(tomlResult.isValid)
    XCTAssertEqual(tomlResult.draft.aliases, draft.aliases)
    XCTAssertEqual(tomlResult.draft.permalink, draft.permalink)
  }

  func testYAMLEditUpdatesStructuredMetadataAndPreservesBody() throws {
    var profile = SiteProfile.defaultProfile
    profile.frontMatterStyle = .yaml
    profile.dateFormat = "yyyy-MM-dd"
    let original = ArticleDraft(
      siteProfileID: profile.id,
      title: "Old title",
      date: try XCTUnwrap(date("2026-07-18")),
      slug: "old-title",
      tags: ["Old"],
      categories: ["Notes"],
      authors: ["Jinfang"],
      bodyMarkdown: "# Body"
    )

    let source = """
      ---
      title: "新标题"
      date: "2026-07-19"
      slug: "new-title"
      description: "新摘要"
      authors: ["Jinfang", "Codex"]
      tags: ["Swift", "编辑器"]
      categories: ["Product"]
      draft: false
      visibility: "private"
      ---
      """

    let result = MarkdownFrontMatterEditingService().applying(
      source, to: original, profile: profile)

    XCTAssertTrue(result.isValid)
    XCTAssertEqual(result.draft.title, "新标题")
    XCTAssertEqual(result.draft.slug, "new-title")
    XCTAssertEqual(result.draft.summary, "新摘要")
    XCTAssertEqual(result.draft.authors, ["Jinfang", "Codex"])
    XCTAssertEqual(result.draft.tags, ["Swift", "编辑器"])
    XCTAssertEqual(result.draft.categories, ["Product"])
    XCTAssertFalse(result.draft.draft)
    XCTAssertEqual(result.draft.visibility, .private)
    XCTAssertEqual(result.draft.bodyMarkdown, original.bodyMarkdown)
    XCTAssertEqual(formattedDate(result.draft.date), "2026-07-19")
  }

  func testTOMLRoundTripKeepsMetadataValues() throws {
    var profile = SiteProfile.defaultProfile
    profile.frontMatterStyle = .toml
    profile.dateFormat = "yyyy-MM-dd"
    let draft = ArticleDraft(
      siteProfileID: profile.id,
      title: "A quoted \"title\"",
      date: try XCTUnwrap(date("2026-07-18")),
      slug: "quoted-title",
      tags: ["one, two", "three"],
      categories: [],
      authors: [],
      draft: true,
      visibility: .public,
      summary: "Summary",
      bodyMarkdown: "Body"
    )
    let service = MarkdownFrontMatterEditingService()

    let source = service.render(draft: draft, profile: profile)
    let result = service.applying(source, to: draft, profile: profile)

    XCTAssertTrue(result.isValid)
    XCTAssertEqual(result.draft.title, draft.title)
    XCTAssertEqual(result.draft.tags, draft.tags)
    XCTAssertEqual(result.draft.summary, draft.summary)
    XCTAssertEqual(result.draft.bodyMarkdown, draft.bodyMarkdown)
  }

  func testRenderedDateUsesProfileFormatWithoutChangingDraftInstant() throws {
    var profile = SiteProfile.defaultProfile
    profile.frontMatterStyle = .toml
    profile.dateFormat = "yyyy-MM-dd"
    let draftDate = try XCTUnwrap(
      ISO8601DateFormatter().date(from: "2026-07-18T08:34:56Z")
    )
    let draft = ArticleDraft(
      siteProfileID: profile.id,
      title: "Timed",
      date: draftDate,
      slug: "timed"
    )

    let source = MarkdownFrontMatterEditingService().render(draft: draft, profile: profile)

    XCTAssertTrue(source.contains("date = \"" + formattedDate(draftDate) + "\""))
  }

  func testInvalidSourceDoesNotMutateDraft() throws {
    var profile = SiteProfile.defaultProfile
    profile.frontMatterStyle = .yaml
    let draft = ArticleDraft(
      siteProfileID: profile.id,
      title: "Original",
      date: try XCTUnwrap(date("2026-07-18")),
      slug: "original"
    )

    let result = MarkdownFrontMatterEditingService().applying(
      "---\ntitle without separator\n---",
      to: draft,
      profile: profile
    )

    XCTAssertEqual(result.issue, .malformedLine(2))
    XCTAssertEqual(result.draft, draft)
  }

  func testRenderedDocumentSplitsBackIntoFrontMatterAndBody() throws {
    var profile = SiteProfile.defaultProfile
    profile.frontMatterStyle = .toml
    let body = "# 正文\n\n包含中文和 emoji 🎉。"
    let draft = ArticleDraft(
      siteProfileID: profile.id,
      title: "完整 Markdown",
      date: try XCTUnwrap(date("2026-07-18")),
      slug: "complete-markdown",
      bodyMarkdown: body
    )
    let service = MarkdownFrontMatterEditingService()

    let document = service.renderDocument(draft: draft, profile: profile)
    let parts = try XCTUnwrap(service.splitDocument(document, profile: profile))

    XCTAssertEqual(parts.bodyMarkdown, body)
    XCTAssertTrue(parts.frontMatter.hasPrefix("+++\n"))
    XCTAssertEqual(
      (document as NSString).substring(from: parts.bodyUTF16Offset),
      body
    )
  }

  func testImportedAliasEnvelopeKeepsBodyBytesAndPatchesOriginalMetadataKeys() throws {
    let fixtures: [(FrontMatterStyle, String, String)] = [
      (.yaml, "socialDescription: \"Original summary\"\n", "publishDate: \"2026-07-18\"\n"),
      (.yaml, "socialdescription: \"Original summary\"\n", "publishdate: \"2026-07-18\"\n"),
      (.toml, "socialDescription = \"Original summary\"\n", "publishDate = \"2026-07-18\"\n"),
      (.toml, "socialdescription = \"Original summary\"\n", "publishdate = \"2026-07-18\"\n"),
    ]

    for (style, summaryLine, dateLine) in fixtures {
      var profile = SiteProfile.defaultProfile
      profile.applyPublishingDefaults(for: style == .toml ? .zola : .quartz)
      profile.frontMatterStyle = style
      profile.markdownPathPattern = "content/posts/{slug}.md"
      let delimiter = style == .toml ? "+++" : "---"
      let source = """
        \(delimiter)
        title\(style == .toml ? " = " : ": ")"Alias source"
        \(dateLine)\(summaryLine)customField\(style == .toml ? " = " : ": ")"keep me"
        \(delimiter)

        Original body
        """
      let imported = try LocalContentImportService(isContentIndexEnabled: false)
        .parseProjectDocument(
          source,
          repositoryPath: "content/posts/alias-source.md",
          rootURL: FileManager.default.temporaryDirectory,
          profile: profile
        )
      let editor = MarkdownFrontMatterEditingService()

      var bodyOnly = imported
      bodyOnly.bodyMarkdown = "Edited body"
      XCTAssertEqual(
        editor.render(draft: bodyOnly, profile: profile), imported.importedFrontMatter?.rawBlock)

      var edited = imported
      edited.summary = "Updated summary"
      // Date-only values are written in the local calendar day.
      let editedDate = try XCTUnwrap(date("2026-07-19", timeZone: .current))
      edited.date = editedDate
      let roundTrip = editor.applying(
        editor.render(draft: edited, profile: profile), to: imported, profile: profile)
      XCTAssertTrue(roundTrip.isValid)
      XCTAssertEqual(roundTrip.draft.summary, "Updated summary")
      XCTAssertEqual(roundTrip.draft.date, editedDate)
      let rendered = editor.render(draft: roundTrip.draft, profile: profile)
      XCTAssertTrue(
        rendered.contains(
          summaryLine.replacingOccurrences(of: "Original summary", with: "Updated summary")))
      XCTAssertTrue(
        rendered.contains(dateLine.replacingOccurrences(of: "2026-07-18", with: "2026-07-19")))
      XCTAssertFalse(rendered.contains(style == .toml ? "\nsummary =" : "\nsummary:"))
      XCTAssertFalse(rendered.contains(style == .toml ? "\ndate =" : "\ndate:"))
      XCTAssertTrue(rendered.contains("customField"))
    }
  }

  func testHugoLowercaseTranslationKeyIsImportedAndEditedInPlace() throws {
    for style in FrontMatterStyle.allCases {
      var profile = SiteProfile.defaultProfile
      profile.applyPublishingDefaults(for: .hugo)
      profile.frontMatterStyle = style
      profile.markdownPathPattern = "content/posts/{slug}.md"
      let delimiter = style == .toml ? "+++" : "---"
      let assignment = style == .toml ? " = " : ": "
      let source = """
        \(delimiter)
        title\(assignment)"Translated"
        date\(assignment)"2026-07-18"
        translationkey\(assignment)"shared-key"
        \(delimiter)
        """
      let imported = try LocalContentImportService(isContentIndexEnabled: false)
        .parseProjectDocument(
          source,
          repositoryPath: "content/posts/translated.md",
          rootURL: FileManager.default.temporaryDirectory,
          profile: profile
        )
      XCTAssertEqual(imported.translationKey, "shared-key")

      var edited = imported
      edited.translationKey = "updated-key"
      let rendered = MarkdownFrontMatterEditingService().render(draft: edited, profile: profile)
      XCTAssertTrue(rendered.contains("translationkey"))
      XCTAssertTrue(rendered.contains("updated-key"))
      XCTAssertFalse(rendered.contains("translationKey"))
    }
  }

  func testCanonicalCamelAliasWinsWhenLowercaseAliasAlsoExists() throws {
    for style in FrontMatterStyle.allCases {
      var profile = SiteProfile.defaultProfile
      profile.applyPublishingDefaults(for: style == .toml ? .zola : .quartz)
      profile.frontMatterStyle = style
      profile.markdownPathPattern = "content/posts/{slug}.md"
      let delimiter = style == .toml ? "+++" : "---"
      let assignment = style == .toml ? " = " : ": "
      let source = """
        \(delimiter)
        title\(assignment)"Canonical"
        publishDate\(assignment)"2026-07-18"
        publishdate\(assignment)"2026-07-17"
        socialDescription\(assignment)"Camel summary"
        socialdescription\(assignment)"Lower summary"
        \(delimiter)
        """
      let imported = try LocalContentImportService(isContentIndexEnabled: false)
        .parseProjectDocument(
          source,
          repositoryPath: "content/posts/canonical.md",
          rootURL: FileManager.default.temporaryDirectory,
          profile: profile
        )
      XCTAssertEqual(imported.summary, "Camel summary")
      XCTAssertEqual(formattedDate(imported.date, timeZone: .gmt), "2026-07-18")

      var edited = imported
      edited.summary = "Edited camel summary"
      edited.date = try XCTUnwrap(date("2026-07-19", timeZone: .current))
      let rendered = MarkdownFrontMatterEditingService().render(draft: edited, profile: profile)
      XCTAssertTrue(rendered.contains("Edited camel summary"))
      XCTAssertTrue(
        rendered.contains(
          style == .toml ? "publishDate = \"2026-07-19\"" : "publishDate: \"2026-07-19\""))
      XCTAssertTrue(rendered.contains("2026-07-17"))
      XCTAssertTrue(
        rendered.contains(
          style == .toml ? "publishdate = \"2026-07-17\"" : "publishdate: \"2026-07-17\""))
      XCTAssertTrue(
        rendered.contains(
          style == .toml
            ? "socialdescription = \"Lower summary\""
            : "socialdescription: \"Lower summary\""))
      XCTAssertFalse(
        rendered.contains(
          style == .toml ? "publishDate = \"2026-07-17\"" : "publishDate: \"2026-07-17\""))
      XCTAssertFalse(
        rendered.contains(
          style == .toml
            ? "socialDescription = \"Lower summary\""
            : "socialDescription: \"Lower summary\""))
    }
  }

  private func date(_ value: String, timeZone: TimeZone = .current) -> Date? {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = timeZone
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter.date(from: value)
  }

  private func formattedDate(_ date: Date, timeZone: TimeZone = .current) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = timeZone
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter.string(from: date)
  }
}

final class NewArticleFrontMatterPresetTests: XCTestCase {
  func testSharedPresetValidationRetainsLineNumbersAndNormalizedKeyDiagnostics() {
    XCTAssertEqual(
      NewArticleFrontMatterPreset.validationIssue("# note\r\n\r\nok: true\r\nfoo: [1, [2]]"),
      .unsupportedLine(4))
    XCTAssertEqual(
      NewArticleFrontMatterPreset.validationIssue("my_field: true\nMy-Field: false"),
      .duplicateKey("My-Field"))
    XCTAssertEqual(
      NewArticleFrontMatterPreset.validationIssue("publish_Date: true"),
      .managedField("publish_Date"))
    XCTAssertNil(NewArticleFrontMatterPreset.validationIssue("foo: [1, true, \"plain\"]"))
  }

  func testPresetConvertsToEverySiteSyntaxAndPreservesStructuredDefaults() throws {
    for kind in SiteKind.allCases {
      for style in [FrontMatterStyle.yaml, .toml] {
        var profile = SiteProfile.defaultProfile
        profile.siteKind = kind
        profile.frontMatterStyle = style
        profile.defaultTags = ["site-tag"]
        profile.defaultCategories = ["site-category"]
        profile.defaultAuthor = "site-author"
        var draft = ArticleDraft.empty(profile: profile)
        draft.bodyMarkdown = "# 原文\n\n正文\n"
        let result = NewArticleFrontMatterPreset.applying(
          "toc: true\nlayout: 'article'\nweight: 9007199254740993\noptions: [\"a,b\", false, -2]",
          to: draft, profile: profile)
        XCTAssertNil(result.issue, "\(kind) \(style)")
        var expected = draft
        expected.customFrontMatterPresetFields = result.draft.customFrontMatterPresetFields
        XCTAssertEqual(result.draft, expected)
        XCTAssertNil(result.draft.importedFrontMatter)
        let source = FrontMatterRenderer().render(draft: result.draft, profile: profile)
        let delimiter = style == .yaml ? "---" : "+++"
        let separator = style == .yaml ? ": " : " = "
        XCTAssertTrue(source.hasPrefix(delimiter + "\n"))
        XCTAssertTrue(source.contains("toc\(separator)true"))
        XCTAssertTrue(source.contains("layout\(separator)\"article\""))
        XCTAssertTrue(source.contains("weight\(separator)9007199254740993"))
        XCTAssertTrue(source.contains("options\(separator)[\"a,b\", false, -2]"))
        var edited = result.draft
        edited.title = "更新标题"
        let rendered = FrontMatterRenderer().render(draft: edited, profile: profile)
        XCTAssertTrue(rendered.contains("title\(separator)\"更新标题\""))
        XCTAssertTrue(rendered.contains("toc\(separator)true"))
        XCTAssertNil(FrontMatterRenderer().preservationIssue(draft: edited, profile: profile))
        let restored = try JSONDecoder().decode(
          ArticleDraft.self, from: JSONEncoder().encode(result.draft))
        XCTAssertEqual(restored, result.draft)
      }
    }
  }

  func testManagedFieldsAndUnsafeSyntaxFailAtomically() {
    let profile = SiteProfile.defaultProfile
    let draft = ArticleDraft.empty(profile: profile)
    for key in [
      "title", "date", "draft", "slug", "publish", "status", "private", "taxonomies", "extra",
      "authors", "translationKey", "is_draft", "draft_flag", "publish_date", "publish-status",
      "published_at", "is_private",
    ] {
      let result = NewArticleFrontMatterPreset.applying(
        "toc: true\n\(key): false", to: draft, profile: profile)
      XCTAssertEqual(result.issue, .managedField(key))
      XCTAssertEqual(result.draft, draft)
    }
    for source in [
      "custom:\n  nested: true", "list:\n  - one", "text: |\n  hello", "---\ntoc: true\n---",
      "toc = true", "custom: [unquoted]", "custom: null", "custom: [[1]]", "custom: {a: 1}",
      "custom: &anchor hi", "custom: \"unterminated", "custom: true # comment",
      "toc: true\nTOC: false",
      "custom: 9223372036854775808", "custom: 1e9999",
    ] {
      let result = NewArticleFrontMatterPreset.applying(source, to: draft, profile: profile)
      XCTAssertNotNil(result.issue, source)
      XCTAssertEqual(result.draft, draft, source)
    }
  }

  func testEmptyPresetAddsNoEnvelopeAndRecommendedNeverChangesPublicationState() {
    let profile = SiteProfile.defaultProfile
    let draft = ArticleDraft.empty(profile: profile)
    XCTAssertEqual(
      NewArticleFrontMatterPreset.applying("# disabled\n", to: draft, profile: profile).draft, draft
    )
    XCTAssertNil(
      NewArticleFrontMatterPreset.validationIssue(NewArticleFrontMatterPreset.recommended))
    XCTAssertFalse(NewArticleFrontMatterPreset.recommended.contains("draft:"))
    XCTAssertTrue(
      NewArticleFrontMatterPreset.applying(
        NewArticleFrontMatterPreset.recommended, to: draft, profile: profile
      ).draft.draft)
  }

  func testExistingCustomFieldsAndOriginalCommentsRemainAuthoritative() throws {
    var profile = SiteProfile.defaultProfile
    profile.frontMatterStyle = .yaml
    let original = ArticleDraft.empty(profile: profile)
    let raw =
      "---\n# original\ntitle: 'Template title'\ndate: '2026-01-01'\ndraft: true\ntoc: false\nlayout: 'custom'\n---"
    let parsed = MarkdownFrontMatterEditingService().applying(raw, to: original, profile: profile)
    XCTAssertNil(parsed.issue)
    let draft = parsed.draft
    let result = NewArticleFrontMatterPreset.applying(
      "toc: true\nlayout: article\nmath: true", to: draft, profile: profile)
    XCTAssertNil(result.issue)
    let source = try XCTUnwrap(result.draft.importedFrontMatter)
    XCTAssertEqual(source.value(for: "toc"), "false")
    XCTAssertEqual(source.string(for: "layout"), "custom")
    XCTAssertTrue(source.rawBlock.contains("# original"))
    XCTAssertTrue(source.rawBlock.contains("title: 'Template title'"))
    XCTAssertEqual(source.value(for: "math"), "true")
  }

  func testTemplateContainingAnEnvelopeRemainsByteForByteIntact() {
    let profile = SiteProfile.defaultProfile
    var draft = ArticleDraft.empty(profile: profile)
    draft.bodyMarkdown = "---\ntitle: Template\ncustom: retained\n---\n\nOriginal body\n"
    let result = NewArticleFrontMatterPreset.applying("toc: true", to: draft, profile: profile)
    XCTAssertEqual(result.issue, .existingDocument)
    XCTAssertEqual(result.draft, draft)
  }

  func testPortableFieldsFollowCurrentSiteFormatAndTaxonomyRules() {
    var profile = SiteProfile.defaultProfile
    profile.siteKind = .zola
    profile.frontMatterStyle = .yaml
    var draft = ArticleDraft.emptyGeneralDraft(editingProfile: profile)
    draft.tags = ["kept-tag"]
    draft.categories = ["kept-category"]
    draft = NewArticleFrontMatterPreset.applying("toc: true", to: draft, profile: profile).draft
    XCTAssertNil(draft.importedFrontMatter)
    let zola = FrontMatterRenderer().render(draft: draft, profile: profile)
    XCTAssertTrue(zola.contains("taxonomies:"))
    XCTAssertTrue(zola.contains("toc: true"))
    profile.siteKind = .hugo
    profile.frontMatterStyle = .toml
    let hugo = FrontMatterRenderer().render(draft: draft, profile: profile)
    XCTAssertTrue(hugo.hasPrefix("+++\n"))
    XCTAssertTrue(hugo.contains("tags = [\"kept-tag\"]"))
    XCTAssertTrue(hugo.contains("toc = true"))
    XCTAssertFalse(hugo.contains("taxonomies"))
    XCTAssertTrue(
      MarkdownFrontMatterEditingService().render(draft: draft, profile: profile).hasPrefix("+++\n"))
    profile.siteKind = .foam
    profile.frontMatterStyle = .yaml
    let foam = FrontMatterRenderer().render(draft: draft, profile: profile)
    XCTAssertTrue(foam.contains("created:"))
    XCTAssertTrue(foam.contains("status: \"draft\""))
    XCTAssertTrue(foam.contains("toc: true"))
  }

  func testSourceDeletionBecomesAuthoritativeAndDoesNotReappear() throws {
    var profile = SiteProfile.defaultProfile
    profile.frontMatterStyle = .yaml
    let initial = ArticleDraft.empty(profile: profile)
    let draft = NewArticleFrontMatterPreset.applying(
      "toc: true\nmath: true", to: initial, profile: profile
    ).draft
    let service = MarkdownFrontMatterEditingService()
    let rendered = service.render(draft: draft, profile: profile)
    XCTAssertEqual(service.applying(rendered, to: draft, profile: profile).draft, draft)
    let edited = rendered.replacingOccurrences(of: "toc: true\n", with: "")
    let result = service.applying(edited, to: draft, profile: profile)
    XCTAssertNil(result.issue)
    XCTAssertNil(result.draft.customFrontMatterPresetFields)
    XCTAssertNil(result.draft.importedFrontMatter?.value(for: "toc"))
    XCTAssertEqual(result.draft.importedFrontMatter?.value(for: "math"), "true")
    XCTAssertFalse(service.render(draft: result.draft, profile: profile).contains("toc:"))
    let restored = try JSONDecoder().decode(
      ArticleDraft.self, from: JSONEncoder().encode(result.draft))
    XCTAssertFalse(FrontMatterRenderer().render(draft: restored, profile: profile).contains("toc:"))
  }

  func testLegacySnapshotDecodesWithoutFieldsAndKeepsLegacyFingerprintBytes() throws {
    let draft = ArticleDraft(
      siteProfileID: SiteProfile.defaultProfile.id, title: "Legacy",
      date: Date(timeIntervalSince1970: 0),
      slug: "legacy", bodyMarkdown: "Legacy body")
    let data = try JSONEncoder().encode(draft)
    let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    XCTAssertNil(object["customFrontMatterPresetFields"])
    let decoded = try JSONDecoder().decode(ArticleDraft.self, from: data)
    XCTAssertNil(decoded.customFrontMatterPresetFields)
    // Frozen pre-preset fingerprint input: nil optional metadata must add no key.
    let legacyInput =
      #"{"aliases":[],"attachments":[],"authors":[],"bodyMarkdown":"Legacy body","categories":[],"date":0,"draft":true,"slug":"legacy","status":"draft","summary":"","tags":[],"title":"Legacy","visibility":"public"}"#
    XCTAssertEqual(
      decoded.repositoryContentFingerprint, ArticleDraft.repositoryDocumentDigest(legacyInput))
    var customized = decoded
    customized.customFrontMatterPresetFields = ["toc": "true"]
    XCTAssertNotEqual(customized.repositoryContentFingerprint, decoded.repositoryContentFingerprint)
    XCTAssertNotEqual(customized.metadataProjection, decoded.metadataProjection)
  }

  func testDecodedUnsafeFieldsAreBlockedAndNeverRendered() {
    let profile = SiteProfile.defaultProfile
    var draft = ArticleDraft.empty(profile: profile)
    draft.customFrontMatterPresetFields = ["draft": "false", "unsafe": "\n---\nBODY"]
    XCTAssertNotNil(FrontMatterRenderer().preservationIssue(draft: draft, profile: profile))
    let rendered = FrontMatterRenderer().render(draft: draft, profile: profile)
    XCTAssertFalse(rendered.contains("draft = false"))
    XCTAssertFalse(rendered.contains("BODY"))
  }

  func testPortableCustomFieldsParticipateInExistingPublicRiskChecks() {
    let profile = SiteProfile.defaultProfile
    let draft = NewArticleFrontMatterPreset.applying(
      "api_key: \"sk-123456789012345678901234567890\"\nendpoint: \"http://192.168.1.1\"",
      to: ArticleDraft.empty(profile: profile), profile: profile
    ).draft
    let issues = PublicRiskScanner().scan(draft: draft).filter { $0.field == "frontMatter" }
    XCTAssertTrue(issues.contains { $0.severity == .error })
    XCTAssertTrue(issues.contains { $0.severity == .warning })
  }
}

@MainActor
final class NewArticleFrontMatterPresetCreationTests: XCTestCase {
  func testAllCreationPathsUseTheLivePresetWithoutRewritingExistingDrafts() throws {
    let preset = PresetValue("toc: true")
    let store = try makeStore { preset.value }
    for kind in SiteKind.allCases {
      for style in [FrontMatterStyle.yaml, .toml] {
        store.updateActiveProfile {
          $0.siteKind = kind
          $0.frontMatterStyle = style
        }
        store.createDraft()
        let first = try XCTUnwrap(store.selectedDraft)
        assertPreset(first)
        preset.value = "math: true"
        XCTAssertEqual(store.ensureEditableDraftSelected(), first)
        XCTAssertEqual(store.draft(for: first.id), first)
        let backgroundID = store.createDraftWithoutChangingSelection()
        XCTAssertEqual(store.selectedDraftID, first.id)
        XCTAssertEqual(
          store.draft(for: backgroundID)?.customFrontMatterPresetFields?["math"], "true")
        store.createGeneralDraft()
        XCTAssertTrue(try XCTUnwrap(store.selectedDraft).isGeneralDraft)
        XCTAssertEqual(store.selectedDraft?.customFrontMatterPresetFields?["math"], "true")
        let snippet = MarkdownSnippet(
          id: "preset-template", title: "Template", detail: "", systemImage: "doc",
          kind: .articleTemplate,
          markdown: "# {{title}}\n\nKept body")
        for general in [false, true] {
          let id = try XCTUnwrap(
            store.createDraft(from: snippet, asGeneralDraft: general, title: "Template title"))
          let draft = try XCTUnwrap(store.draft(for: id))
          XCTAssertEqual(draft.bodyMarkdown, "# Template title\n\nKept body")
          XCTAssertEqual(draft.customFrontMatterPresetFields?["math"], "true")
          XCTAssertEqual(draft.title, "Template title")
        }
        preset.value = "toc: true"
      }
    }
  }

  func testEnsureCreationUsesPresetOnlyWhenNoExistingDraftCanBeSelected() throws {
    for scope in [DraftListContentScope.currentSite, .general] {
      let store = try makeStore { "toc: true" }
      store.publishingStore.drafts = []
      store.publishingStore.selectedDraftID = nil
      store.setDraftListContentScope(scope)
      let draft = try XCTUnwrap(store.ensureEditableDraftSelected())
      assertPreset(draft)
      XCTAssertEqual(draft.isGeneralDraft, scope == .general)
      XCTAssertEqual(store.ensureEditableDraftSelected()?.id, draft.id)
      XCTAssertEqual(store.drafts.count, 1)
    }
  }

  func testInvalidPresetCreatesSafeDraftAndReportsWhyWithoutChangingInput() throws {
    let input = "toc: true\ndraft: false"
    let store = try makeStore { input }
    store.setPublishActionMessage("Existing publishing feedback", status: .warning)
    store.createDraft()
    let draft = try XCTUnwrap(store.selectedDraft)
    XCTAssertTrue(draft.draft)
    XCTAssertNil(draft.importedFrontMatter)
    XCTAssertTrue(
      try XCTUnwrap(store.newArticleFrontMatterPresetWarnings[draft.id]).contains("draft"))
    XCTAssertEqual(store.publishActionMessage, "Existing publishing feedback")
    XCTAssertEqual(store.newArticleFrontMatterPreset(), input)
  }

  func testWarningsFollowDraftIdentityAndCanBeDismissedIndependently() throws {
    let preset = PresetValue("draft: false")
    let store = try makeStore { preset.value }
    store.createDraft()
    let firstID = try XCTUnwrap(store.selectedDraftID)
    let secondID = store.createDraftWithoutChangingSelection()
    XCTAssertNotNil(store.newArticleFrontMatterPresetWarnings[firstID])
    XCTAssertNotNil(store.newArticleFrontMatterPresetWarnings[secondID])
    XCTAssertEqual(store.selectedDraftID, firstID)
    preset.value = "toc: true"
    store.createDraft()
    let successID = try XCTUnwrap(store.selectedDraftID)
    XCTAssertNil(store.newArticleFrontMatterPresetWarnings[successID])
    store.dismissNewArticleFrontMatterPresetWarning(for: firstID)
    XCTAssertNil(store.newArticleFrontMatterPresetWarnings[firstID])
    XCTAssertNotNil(store.newArticleFrontMatterPresetWarnings[secondID])
  }

  func testMoveCopyVersionAndRecycleKeepPortableFieldsWithCurrentSiteRendering() throws {
    let store = try makeStore { "toc: true" }
    let originalProfileID = store.activeProfileID
    store.updateActiveProfile {
      $0.siteKind = .zola
      $0.frontMatterStyle = .yaml
    }
    store.createGeneralDraft()
    let sourceID = try XCTUnwrap(store.selectedDraftID)
    var source = try XCTUnwrap(store.selectedDraft)
    source.slug = "preset-portability-source"
    store.updateDraft(source)
    let target = store.createProfile(named: "Preset target")
    store.updateActiveProfile {
      $0.siteKind = .hugo
      $0.frontMatterStyle = .toml
    }
    let plan = store.draftOwnershipTransferPlan(
      draftIDs: [sourceID], operation: .moveToSite, targetProfileID: target.id)
    XCTAssertNotNil(store.applyDraftOwnershipTransfer(plan))
    let moved = try XCTUnwrap(store.draft(for: sourceID))
    XCTAssertEqual(moved.customFrontMatterPresetFields?["toc"], "true")
    XCTAssertTrue(
      FrontMatterRenderer().render(draft: moved, profile: store.profile(for: moved)).contains(
        "toc = true"))
    let copyPlan = store.draftOwnershipTransferPlan(
      draftIDs: [sourceID], operation: .copyToSite, targetProfileID: originalProfileID)
    XCTAssertTrue(copyPlan.canApply, copyPlan.conflicts.map(\.message).joined(separator: "; "))
    let copied = try XCTUnwrap(store.copyDraft(sourceID, toProfileID: originalProfileID))
    XCTAssertEqual(copied.customFrontMatterPresetFields?["toc"], "true")
    XCTAssertTrue(
      FrontMatterRenderer().render(draft: copied, profile: store.profile(for: copied)).contains(
        "toc: true"))
    XCTAssertTrue(store.createManualVersion(for: copied.id))
    let version = try XCTUnwrap(store.versions(for: copied.id).first)
    let profile = store.profile(for: copied)
    let editing = MarkdownFrontMatterEditingService()
    let changedSource = editing.render(draft: copied, profile: profile)
      .replacingOccurrences(of: "toc: true", with: "toc: false")
    let changed = editing.applying(changedSource, to: copied, profile: profile)
    XCTAssertNil(changed.issue)
    XCTAssertNil(changed.draft.customFrontMatterPresetFields)
    store.updateDraft(changed.draft)
    XCTAssertTrue(store.restoreDraftVersion(version.id))
    let restored = try XCTUnwrap(store.draft(for: copied.id))
    XCTAssertNil(restored.importedFrontMatter)
    XCTAssertEqual(restored.customFrontMatterPresetFields?["toc"], "true")
    store.deleteDraft(id: restored.id)
    XCTAssertTrue(store.restoreRecycledDraft(restored.id))
    XCTAssertEqual(store.draft(for: restored.id)?.customFrontMatterPresetFields?["toc"], "true")
  }

  private func assertPreset(
    _ draft: ArticleDraft, file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertEqual(draft.customFrontMatterPresetFields?["toc"], "true", file: file, line: line)
    XCTAssertNil(draft.importedFrontMatter, file: file, line: line)
    XCTAssertTrue(draft.draft, file: file, line: line)
  }

  private func makeStore(preset: @escaping @MainActor () -> String) throws -> WorkbenchStore {
    WorkbenchStore(
      persistence: try TestWorkbenchFactory.persistence(prefix: "FrontMatterPreset"),
      safeMode: true, knowledgeStartsAutomaticServices: false,
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(), newArticleFrontMatterPreset: preset)
  }

  private final class PresetValue {
    var value: String
    init(_ value: String) { self.value = value }
  }
}
