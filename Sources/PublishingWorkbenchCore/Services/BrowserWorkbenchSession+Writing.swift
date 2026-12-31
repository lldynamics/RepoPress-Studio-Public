import Foundation
import PublishingCoreSupport
import PublishingDomainContracts
import PublishingMarkdownCore

extension BrowserWorkbenchSession {
  func writingTemplates(_ store: WorkbenchStore) -> [MarkdownSnippet] {
    MarkdownSnippetLibraryService.availableSnippets(
      for: store.activeProfileID, customSnippets: store.customMarkdownSnippets
    ).filter { $0.kind == .articleTemplate }
  }

  func isVisibleLocalDraft(_ draft: ArticleDraft) -> Bool {
    draft.isGeneralDraft && !draft.isPrivate && draft.softwareGuideID == nil
      && draft.workspaceExchangeMetadata?.editingActivity?.privateHistory != true
  }

  func isVisibleLocalDraft(_ draft: ArticleDraft, store: WorkbenchStore) -> Bool {
    isVisibleLocalDraft(draft) && !isPrivate(draft, profile: store.activeProfile)
      && !store.draftVersions.contains(where: {
        $0.draftID == draft.id && isPrivate($0.draft, profile: store.activeProfile)
      })
  }

  func visibleLocalDrafts(in drafts: [ArticleDraft]) -> [ArticleDraft] {
    drafts.filter(isVisibleLocalDraft)
  }

  func visibleLocalDrafts(_ store: WorkbenchStore) -> [ArticleDraft] {
    let privateIDs = Set(
      store.draftVersions.compactMap { snapshot -> UUID? in
        isPrivate(snapshot.draft, profile: store.activeProfile) ? snapshot.draftID : nil
      })
    return store.drafts.filter {
      isVisibleLocalDraft($0, store: store) && !privateIDs.contains($0.id)
    }
  }

  func accessibleWritingOrLocalDraft(
    id: UUID, store: WorkbenchStore, allowLocalDraft: Bool = false
  ) -> ArticleDraft? {
    if let draft = accessibleDraft(id, store: store) {
      return draft
    }
    guard allowLocalDraft, let draft = store.draft(for: id),
      isVisibleLocalDraft(draft, store: store)
    else { return nil }
    return draft
  }

  func checkedSlug(_ payload: [String: Any], draft: ArticleDraft, store: WorkbenchStore)
    throws -> ArticleDraft
  {
    guard payload["slug"] != nil else { return draft }
    guard let slug = payload["slug"] as? String else { throw Self.invalid }
    if slug == draft.slug { return draft }
    let profile = store.activeProfile
    guard slug.utf8.count <= 240, SlugService.isValid(slug, rule: profile.slugValidationRule),
      slug.range(of: #"^[\p{L}\p{N}_-]+$"#, options: .regularExpression) != nil
    else { throw BrowserWorkbenchFailure(status: 400, message: "网址别名不符合当前站点规则。") }
    var updated = draft
    updated.slug = slug
    let path = profile.markdownPath(for: updated).precomposedStringWithCanonicalMapping.lowercased()
    let existing =
      store.drafts + store.draftVersions.map(\.draft) + store.recycledDrafts.map(\.draft)
    func collides(_ candidate: ArticleDraft) -> Bool {
      guard candidate.id != draft.id, candidate.belongs(toSiteProfileID: profile.id) else {
        return false
      }
      return [
        profile.markdownPath(for: candidate),
        candidate.repositoryPath,
        candidate.repositoryBinding?.repositoryPath,
      ].compactMap { $0?.precomposedStringWithCanonicalMapping.lowercased() }.contains(path)
    }
    let visibleTarget =
      draft.isGeneralDraft
      ? isVisibleLocalDraft(updated, store: store) : isVisible(updated, store: store)
    guard visibleTarget, !existing.contains(where: collides) else {
      throw Self.conflict
    }
    return updated
  }

  static func previewRoute(_ draft: ArticleDraft, profile: SiteProfile) -> String {
    SiteArticleURLResolver().relativeWebPath(
      from: profile.markdownPath(for: draft), profile: profile, permalink: draft.permalink)
  }

  static func writingLocation(_ draft: ArticleDraft, profile: SiteProfile) -> (
    folder: String, directory: String
  ) {
    if draft.isGeneralDraft { return (draft.generalDraftFolderName ?? "", "") }
    let directory = (profile.markdownPath(for: draft) as NSString).deletingLastPathComponent
    return (directory, directory)
  }

  func open(_ draft: ArticleDraft, store: WorkbenchStore) throws -> [String: Any] {
    let body = store.draftBodyEditorBuffer(for: draft.id).bodyMarkdown
    try checkBodySize(body)
    let profile = store.activeProfile
    var liveDraft = draft
    liveDraft.bodyMarkdown = body
    let publication = ArticlePublicationStatusPresentation.make(
      draft: liveDraft, profile: profile,
      currentSourceDigest: liveDraft.renderedRepositoryContentDigest(profile: profile),
      records: store.releaseRecords, snapshots: store.deploymentStatusSnapshots)
    let location = Self.writingLocation(draft, profile: profile)
    let seo = SEOSocialPreviewService().snapshot(draft: liveDraft, profile: profile)
    let seoPayload: [String: Any] = [
      "titleCount": seo.titleCharacterCount,
      "descriptionCount": seo.descriptionCharacterCount,
      "canonicalURL": seo.canonicalURLText,
      "imagePath": seo.imagePath ?? "",
      "cards": seo.cards.map { card -> [String: Any] in
        [
          "kind": card.kind.rawValue,
          "displayName": card.kind.displayName,
          "title": card.title,
          "description": card.description,
          "url": card.urlText,
          "imagePath": card.imagePath ?? "",
          "titleBudget": card.titleBudgetText,
          "descriptionBudget": card.descriptionBudgetText,
          "titleWithinBudget": card.isTitleWithinBudget,
          "descriptionWithinBudget": card.isDescriptionWithinBudget,
        ]
      },
    ]
    let attachmentsPayload: [[String: Any]] = draft.attachments.map { item in
      [
        "id": item.id.uuidString,
        "fileName": item.originalFilename,
        "relativePath": item.relativePublishPath,
        "repositoryPath": item.repositoryPath,
        "altText": item.altText,
        "caption": item.caption,
        "byteSize": item.byteSize,
        "kind": item.mediaKind.rawValue,
      ]
    }
    return [
      "id": draft.id.uuidString, "title": draft.title, "body": body,
      "version": version(draft, store: store), "siteDraft": draft.draft, "draft": draft.draft,
      "isLocalDraft": draft.isGeneralDraft, "publicationStage": publication.stage.rawValue,
      "isPrivate": isPrivate(liveDraft, profile: profile),
      "articleState": draft.articleState.rawValue,
      "summary": draft.summary, "tags": draft.tags, "categories": draft.categories,
      "authors": draft.authors,
      "date": draft.date.ISO8601Format(),
      "coverAttachmentID": draft.attachments.first { $0.id == draft.coverAttachmentID }?.id
        .uuidString ?? "",
      "relativeDirectory": location.directory,
      "folder": location.folder,
      "slug": draft.slug,
      "route": Self.previewRoute(draft, profile: profile),
      "updatedAt": draft.updatedAt.ISO8601Format(),
      "filePending": store.siteDraftFileSaveFailures[draft.id] != nil,
      "saveProgress": WorkbenchMarkdownEditorSaveStatusProjection.progress(
        in: store, draftID: draft.id)?.rawValue ?? "",
      "seo": seoPayload,
      "attachments": attachmentsPayload,
    ]
  }

  func applyEdit(
    _ draft: ArticleDraft, body: String, store: WorkbenchStore,
    metadata: (inout ArticleDraft) -> Void
  ) throws {
    try checkBodySize(body)
    let buffer = store.draftBodyEditorBuffer(for: draft.id)
    var edited = draft
    metadata(&edited)
    // Both operations share the main actor and the same checked snapshot. Stage the
    // body first so a metadata update incorporates pending input instead of replacing it.
    guard
      store.stageDraftBody(
        body, for: draft.id, baseRevision: buffer.revision,
        replacingBaseBody: buffer.bodyMarkdown, preserveRejectedBody: true)?.wasAccepted == true,
      store.updateDraftFromEditor(edited)
    else { throw Self.conflict }
  }

  func applyEdit(
    _ draft: ArticleDraft, body: String, store: WorkbenchStore,
    metadata payload: [String: Any],
    additionalMetadata: (inout ArticleDraft) -> Void = { _ in }
  ) throws {
    var probe = draft
    try Self.applyWritingMetadata(payload, to: &probe, profile: store.activeProfile)
    try applyEdit(draft, body: body, store: store) { edited in
      edited.date = probe.date
      edited.authors = probe.authors
      edited.coverAttachmentID = probe.coverAttachmentID
      additionalMetadata(&edited)
    }
  }

  static func applyWritingMetadata(
    _ payload: [String: Any], to edited: inout ArticleDraft, profile: SiteProfile
  ) throws {
    if let rawDate = payload["publishedAt"] ?? payload["date"] {
      guard let dateString = rawDate as? String,
        let parsed = parseWritingDate(dateString, profile: profile)
      else { throw Self.invalid }
      edited.date = parsed
    }
    if let rawAuthors = payload["authors"] {
      guard let authors = rawAuthors as? [String], authors.count <= 100,
        authors.allSatisfy({ $0.utf8.count <= 512 })
      else { throw Self.invalid }
      edited.authors = authors
    }
    if let rawCover = payload["coverAttachmentID"] {
      if rawCover is NSNull || (rawCover as? String)?.isEmpty == true {
        edited.coverAttachmentID = nil
      } else if let uuidString = rawCover as? String, let uuid = UUID(uuidString: uuidString) {
        if edited.attachments.contains(where: { $0.id == uuid }) {
          edited.coverAttachmentID = uuid
        } else if edited.coverAttachmentID == uuid {
          // Browser translations created by older builds could retain a detached cover ID.
          edited.coverAttachmentID = nil
        } else {
          throw Self.invalid
        }
      } else {
        throw Self.invalid
      }
    }
  }

  private static func parseWritingDate(_ value: String, profile: SiteProfile) -> Date? {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.utf8.count <= 128 else { return nil }
    let isoWithFractional = ISO8601DateFormatter()
    isoWithFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let parsed = isoWithFractional.date(from: trimmed) { return parsed }
    if let parsed = ISO8601DateFormatter().date(from: trimmed) { return parsed }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    for format in [
      profile.dateFormat.trimmedForPublishing.nilIfEmpty ?? "yyyy-MM-dd",
      "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd",
    ] {
      formatter.dateFormat = format
      if let parsed = formatter.date(from: trimmed) { return parsed }
    }
    return nil
  }

  func createTranslationDraft(_ payload: [String: Any], store: WorkbenchStore) async throws
    -> [String: Any]
  {
    try requireWritable(store)
    let sourceID = try id(payload)
    let includeLocal = allowsLocalDraft(payload)
    var source = try currentDraft(sourceID, store: store, includeLocal: includeLocal)
    guard !source.isPrivate, !isPrivate(source, profile: store.activeProfile) else {
      throw BrowserWorkbenchFailure(status: 404, message: "当前站点没有可访问的这篇文章。")
    }
    guard let rawLanguage = payload["targetLanguage"] as? String else { throw Self.invalid }
    let targetLanguage = rawLanguage.trimmedForPublishing
    guard !targetLanguage.isEmpty, targetLanguage.utf8.count <= 32 else { throw Self.invalid }

    let resolvedTitle: String
    if let rawTitle = payload["title"], !(rawTitle is NSNull) {
      guard let titleValue = rawTitle as? String, titleValue.utf8.count <= 2048 else {
        throw Self.invalid
      }
      resolvedTitle = titleValue.trimmedForPublishing.nilIfEmpty ?? source.title
    } else if !source.title.trimmedForPublishing.isEmpty {
      resolvedTitle = "[\(targetLanguage)] \(source.title)"
    } else {
      resolvedTitle = CoreL10n.text("译文")
    }

    source.bodyMarkdown = store.draftBodyEditorBuffer(for: sourceID).bodyMarkdown
    try checkBodySize(source.bodyMarkdown)
    let profile = store.profile(for: source)
    let base = source.slug.trimmedForPublishing.nilIfEmpty ?? SlugService.slug(from: source.title)
    let slug = SlugService.slug(from: "\(base)-\(targetLanguage)")
    guard slug.utf8.count <= 240, SlugService.isValid(slug, rule: profile.slugValidationRule) else {
      throw Self.invalid
    }
    let plan: AITranslationDraftPlan
    do {
      plan = try AITranslationDraftPlanningService.plan(
        source: source, profile: profile, targetLanguageCode: targetLanguage,
        translatedTitle: resolvedTitle.trimmedForPublishing.nilIfEmpty ?? CoreL10n.text("译文"),
        translatedSummary: source.summary, translatedBodyMarkdown: source.bodyMarkdown,
        translatedSlug: slug, copiesSourceText: true)
    } catch let error as AITranslationDraftPlanningError {
      throw BrowserWorkbenchFailure(status: 400, message: error.localizedDescription)
    }
    guard isVisible(plan.translatedDraft, store: store, includeLocal: includeLocal) else {
      throw Self.conflict
    }
    let existing =
      store.drafts + store.draftVersions.map(\.draft) + store.recycledDrafts.map(\.draft)
    let creation: AITranslationDraftCreation
    do {
      creation = try AITranslationDraftPlanningService.materializeCreation(
        plan, currentSource: source, profile: profile, existingDrafts: existing)
    } catch let error as AITranslationDraftPlanningError {
      throw BrowserWorkbenchFailure(status: 409, message: error.localizedDescription)
    }
    guard store.commitLinkedTranslationDraft(creation, replacing: source) else {
      throw BrowserWorkbenchFailure(
        status: 503, message: "Mac 尚未确认写入，请保留修改，并在主窗口检查文件冲突或保存状态。")
    }
    return try openedDraftResponse(
      creation.translatedDraft, includeLocal: includeLocal, store: store)
  }
}
