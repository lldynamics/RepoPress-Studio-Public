import XCTest

@testable import PersonalSitePublisherMac
@testable import PublishingWorkbenchCore

final class FirstRunRulePreviewPresentationTests: XCTestCase {
  func testExampleUsesTheActualSiteTemplateAndDate() throws {
    var profile = SiteProfile.defaultProfile
    profile.contentRoot = "articles"
    profile.markdownPathPattern = "articles/{year}/{month}/{day}/{slug}/index.md"
    let date = try XCTUnwrap(
      Calendar(identifier: .gregorian).date(
        from: DateComponents(year: 2026, month: 9, day: 5, hour: 12)))
    XCTAssertEqual(
      FirstRunRulePreviewPresentation.markdownPath(profile: profile, date: date),
      "articles/2026/09/05/my-first-post/index.md")
    profile.contentRoot = "src/content/blog"
    profile.markdownPathPattern = "src/content/blog/{slug}.mdx"
    XCTAssertEqual(
      FirstRunRulePreviewPresentation.markdownPath(profile: profile, date: date),
      "src/content/blog/my-first-post.mdx")
  }

  func testInvalidRulesDoNotPresentAValidLookingExample() {
    var profile = SiteProfile.defaultProfile
    profile.markdownPathPattern = "../outside/{slug}.md"
    XCTAssertNil(FirstRunRulePreviewPresentation.markdownPath(profile: profile))
    profile.markdownPathPattern = "content/posts/fixed.md"
    XCTAssertNil(FirstRunRulePreviewPresentation.markdownPath(profile: profile))
  }
}

final class SiteRulePresetReviewTests: XCTestCase {
  func testCancelLeavesAllProfileValuesUntouched() {
    let original = customProfile()
    for preset in SiteRulePreset.allCases {
      var review = SiteRulePresetReviewState()
      review.begin(preset, profile: original)
      XCTAssertEqual(review.pending?.target.profile, original)
      review.cancel()
      XCTAssertNil(review.pending)
      XCTAssertNil(review.confirm(current: original))
      XCTAssertNil(review.recovery)
    }
  }

  func testHexoPreviewAndConfirmationCoverExactlyTheShortcutChanges() throws {
    let original = customProfile()
    var review = SiteRulePresetReviewState()
    review.begin(.hexo, profile: original)
    let changes = try XCTUnwrap(review.pending?.changes)
    XCTAssertEqual(Set(changes.map(\.field)), [.frontMatter, .dateFormat, .draft, .slug])
    XCTAssertEqual(changes.first { $0.field == .dateFormat }?.before, original.dateFormat)
    XCTAssertEqual(changes.first { $0.field == .dateFormat }?.after, "yyyy-MM-dd HH:mm:ss")
    let applied = try XCTUnwrap(review.confirm(current: original))
    var expected = original
    expected.frontMatterStyle = .yaml
    expected.dateFormat = "yyyy-MM-dd HH:mm:ss"
    expected.slugValidationRule = .lowercaseKebab
    expected.includeDraftFlagInFrontMatter = false
    XCTAssertEqual(applied, expected)
    XCTAssertNil(review.pending)
    XCTAssertEqual(review.undo(current: applied), original)
  }

  func testHugoDoesNotChangeSlugPathsCoverOrOtherSiteValues() throws {
    var original = customProfile()
    original.includeDraftFlagInFrontMatter = false
    var review = SiteRulePresetReviewState()
    review.begin(.hugo, profile: original)
    XCTAssertEqual(
      Set(try XCTUnwrap(review.pending?.changes).map(\.field)),
      [.frontMatter, .dateFormat, .draft])
    let applied = try XCTUnwrap(review.confirm(current: original))
    var expected = original
    expected.frontMatterStyle = .yaml
    expected.dateFormat = "yyyy-MM-dd'T'HH:mm:ssXXX"
    expected.includeDraftFlagInFrontMatter = true
    XCTAssertEqual(applied, expected)
    XCTAssertEqual(review.undo(current: applied), original)
  }

  func testStarlightPreviewIncludesEveryChangedPublishingDefault() throws {
    var original = customProfile()
    original.siteKind = .astro
    original.includeDraftFlagInFrontMatter = false
    var review = SiteRulePresetReviewState()
    review.begin(.starlight, profile: original)
    let confirmation = try XCTUnwrap(review.pending)
    XCTAssertEqual(
      Set(confirmation.changes.map(\.field)),
      [
        .frontMatter, .contentRoot, .assetRoot, .markdownPath, .imagePath,
        .publicImagePath, .dateFormat, .draft, .cover, .slug,
      ])
    var expected = original
    expected.applyPublishingDefaults(SiteProfile.starlightPublishingDefaults)
    XCTAssertEqual(confirmation.proposedProfile, expected)
    let applied = try XCTUnwrap(review.confirm(current: original))
    XCTAssertEqual(applied, expected)
    XCTAssertEqual(applied.siteKind, .astro)
    XCTAssertEqual(applied.defaultAuthor, original.defaultAuthor)
    XCTAssertEqual(applied.defaultTags, original.defaultTags)
    XCTAssertEqual(applied.branch, original.branch)
    XCTAssertEqual(review.undo(current: applied), original)
  }

  func testAnyConfigurationEditRejectsConfirmationAndPreservesTheEdit() {
    let original = customProfile()
    var changed = original
    changed.defaultAuthor = "Edited while reviewing"
    var review = SiteRulePresetReviewState()
    review.begin(.hexo, profile: original)
    XCTAssertFalse(review.canApply(to: changed))
    XCTAssertNil(review.confirm(current: changed))
    XCTAssertEqual(review.pending?.target.profile, original)
    XCTAssertEqual(changed.defaultAuthor, "Edited while reviewing")
  }

  func testSwitchingSitesInvalidatesReviewEvenAfterSwitchingBack() {
    let original = customProfile()
    var other = original
    other.id = UUID()
    var review = SiteRulePresetReviewState()
    review.begin(.hexo, profile: original)
    XCTAssertNil(review.confirm(current: other))
    review.observe(other)
    review.observe(original)
    XCTAssertTrue(review.isInvalidated)
    XCTAssertNil(review.confirm(current: original))
    review.cancel()
    review.begin(.hexo, profile: original)
    XCTAssertTrue(review.canApply(to: original))
  }

  func testConfigurationEditThenRevertStillRequiresFreshPreview() {
    let original = customProfile()
    var changed = original
    changed.localRepositoryRootPath = "/tmp/other-repository"
    var review = SiteRulePresetReviewState()
    review.begin(.hexo, profile: original)
    review.observe(changed)
    review.observe(original)
    XCTAssertNil(review.confirm(current: original))
  }

  func testUndoDoesNotOverwriteLaterEditsOrAnotherSite() throws {
    let original = customProfile()
    var review = SiteRulePresetReviewState()
    review.begin(.hexo, profile: original)
    let applied = try XCTUnwrap(review.confirm(current: original))
    var edited = applied
    edited.contentRoot = "new-content"
    XCTAssertNil(review.undo(current: edited))
    XCTAssertEqual(edited.contentRoot, "new-content")
    XCTAssertNil(review.recovery)

    review.begin(.hugo, profile: applied)
    var other = try XCTUnwrap(review.confirm(current: applied))
    other.id = UUID()
    XCTAssertNil(review.undo(current: other))
  }

  func testRepositorySymlinkRetargetRejectsUnchangedProfileSnapshot() throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("SiteRulePresetReview-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let first = root.appendingPathComponent("first", isDirectory: true)
    let second = root.appendingPathComponent("second", isDirectory: true)
    let link = root.appendingPathComponent("repository", isDirectory: true)
    try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: first)
    var profile = customProfile()
    profile.localRepositoryRootPath = link.path
    var review = SiteRulePresetReviewState()
    review.begin(.hexo, profile: profile)
    XCTAssertTrue(review.canApply(to: profile))
    try FileManager.default.removeItem(at: link)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: second)
    XCTAssertFalse(review.canApply(to: profile))
    XCTAssertNil(review.confirm(current: profile))
  }

  func testNoChangesAndNonAstroStarlightCannotBeApplied() {
    var review = SiteRulePresetReviewState()
    let profile = SiteRulePreset.hexo.proposedProfile(from: customProfile())
    review.begin(.hexo, profile: profile)
    XCTAssertTrue(review.pending?.changes.isEmpty == true)
    XCTAssertNil(review.confirm(current: profile))
    review.begin(.starlight, profile: customProfile())
    XCTAssertFalse(review.canApply(to: customProfile()))
    XCTAssertNil(review.confirm(current: customProfile()))
  }

  private func customProfile() -> SiteProfile {
    var profile = SiteProfile.defaultProfile
    profile.name = "Custom site"
    profile.siteKind = .zola
    profile.frontMatterStyle = .toml
    profile.contentRoot = "custom/articles"
    profile.assetRoot = "custom/assets"
    profile.markdownPathPattern = "custom/articles/{year}/{slug}.md"
    profile.imagePathPattern = "custom/assets/{slug}/{filename}"
    profile.publicImagePathPattern = "/custom/{slug}/{filename}"
    profile.dateFormat = "yyyy/MM/dd"
    profile.includeDraftFlagInFrontMatter = true
    profile.includeCoverInFrontMatter = true
    profile.slugValidationRule = .relaxed
    profile.defaultAuthor = "Original author"
    profile.defaultTags = ["custom"]
    profile.defaultCategories = ["category"]
    profile.branch = "publishing"
    return profile
  }
}
