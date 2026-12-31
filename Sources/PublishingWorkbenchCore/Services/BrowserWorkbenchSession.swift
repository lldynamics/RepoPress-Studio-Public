import CoreFoundation
import CryptoKit
import Foundation
import PublishingBrowserWorkbenchCore
import PublishingDomainContracts
import PublishingKnowledgeCore
import PublishingMarkdownCore

extension WorkbenchStore {
  public var browserWorkspacePath: String {
    persistenceStore.persistence.fileURL.standardizedFileURL.path
  }

  /// An authenticated browser session keeps its original site and isolated publication plans.
  public func makeBrowserWorkbenchSession(
    rssStore: RSSReaderStore? = nil,
    collectionDefaults: UserDefaults = .standard,
    translateReading: (@MainActor (String, String) async throws -> String)? = nil,
    visibleAreas: @escaping @MainActor () -> Set<String> = {
      ["writing", "library", "reading", "images", "site"]
    },
    requestBuildPermission: @escaping @MainActor (String, String, [String]) async -> Bool = {
      _, _, _ in false
    },
    authorizeSiteAction: @escaping @MainActor (String, String) async -> Bool = { _, _ in false },
    reviewSitePublish:
      @escaping @MainActor (RepositoryWorktreePublishConfirmation, String) async -> Bool = { _, _ in
        false
      },
    transcribePodcast: (@MainActor (String) async throws -> String)? = nil,
    allowLocalPreviewLink: @escaping @MainActor () -> Bool = { false },
    renderSite: (@MainActor (URL) async throws -> Data)? = nil,
    emitEvent: (@MainActor @Sendable (String, [String: Any]) -> Void)? = nil
  ) -> BrowserWorkbenchSession {
    BrowserWorkbenchSession(
      store: self, rssStore: rssStore, collectionDefaults: collectionDefaults,
      translateReading: translateReading, visibleAreas: visibleAreas,
      requestBuildPermission: requestBuildPermission, authorizeSiteAction: authorizeSiteAction,
      reviewSitePublish: reviewSitePublish, transcribePodcast: transcribePodcast,
      allowLocalPreviewLink: allowLocalPreviewLink, renderSite: renderSite, emitEvent: emitEvent)
  }
}

@MainActor
public final class BrowserWorkbenchSession {
  static let maximumReplaceTargets = 32
  weak var store: WorkbenchStore?
  let profileID: UUID
  let recoveryScope: String
  let collectionDefaults: UserDefaults
  let translateReading: (@MainActor (String, String) async throws -> String)?
  var migrationReview:
    (ticket: UUID, expires: Date, profile: SiteProfile, plan: ContentMigrationPlan)?
  weak var rssStore: RSSReaderStore?
  let visibleAreas: @MainActor () -> Set<String>
  var mediaInventory: (profile: SiteProfile, value: RepositoryImageInventory)?
  var repairReport: (scope: BrowserMediaScope, value: AssetResourceScanReport)?
  var pendingRepair: AssetReferenceRepairPreview?
  let mediaPrivacy = BrowserMediaPrivacy()
  let requestBuildPermission: @MainActor (String, String, [String]) async -> Bool
  let authorizeSiteAction: @MainActor (String, String) async -> Bool
  let reviewSitePublish: @MainActor (RepositoryWorktreePublishConfirmation, String) async -> Bool
  var handlingSiteAction = false
  let transcribePodcast: (@MainActor (String) async throws -> String)?
  let allowLocalPreviewLink: @MainActor () -> Bool
  let renderSite: (@MainActor (URL) async throws -> Data)?
  let emitEvent: (@MainActor @Sendable (String, [String: Any]) -> Void)?
  var libraryImports: [UUID: (expires: Date, preview: KnowledgeImportPreview, fromReader: Bool)] =
    [:]
  var sourceRefresh: (ticket: UUID, preview: KnowledgeSourceRefreshPreview)?
  var capturing = false

  fileprivate init(
    store: WorkbenchStore,
    rssStore: RSSReaderStore?, collectionDefaults: UserDefaults,
    translateReading: (@MainActor (String, String) async throws -> String)?,
    visibleAreas: @escaping @MainActor () -> Set<String>,
    requestBuildPermission: @escaping @MainActor (String, String, [String]) async -> Bool,
    authorizeSiteAction: @escaping @MainActor (String, String) async -> Bool,
    reviewSitePublish:
      @escaping @MainActor (RepositoryWorktreePublishConfirmation, String) async -> Bool,
    transcribePodcast: (@MainActor (String) async throws -> String)?,
    allowLocalPreviewLink: @escaping @MainActor () -> Bool,
    renderSite: (@MainActor (URL) async throws -> Data)?,
    emitEvent: (@MainActor @Sendable (String, [String: Any]) -> Void)?
  ) {
    self.store = store
    self.collectionDefaults = collectionDefaults
    self.translateReading = translateReading
    self.rssStore = rssStore
    self.visibleAreas = visibleAreas
    self.profileID = store.activeProfileID
    let scope = "\(store.browserWorkspacePath)\u{0}\(store.activeProfileID.uuidString)"
    self.recoveryScope = SHA256.hash(data: Data(scope.utf8))
      .map { String(format: "%02x", $0) }.joined()
    self.requestBuildPermission = requestBuildPermission
    self.authorizeSiteAction = authorizeSiteAction
    self.reviewSitePublish = reviewSitePublish
    self.transcribePodcast = transcribePodcast
    self.allowLocalPreviewLink = allowLocalPreviewLink
    self.renderSite = renderSite
    self.emitEvent = emitEvent
  }

  nonisolated static let bodyLimit = 1_024 * 1_024
  var showingBuildRequest = false
  var plans: [UUID: PublishPlan] = [:]
  var pendingPublishReceipts: [UUID: (draftID: UUID, owner: String?)] = [:]

  func requireActiveSite(_ candidate: WorkbenchStore) throws {
    guard store === candidate, candidate.activeProfileID == profileID else {
      throw BrowserWorkbenchFailure(status: 401, message: "工作区或站点已切换，请重新配对。")
    }
  }

  var enabledAreas: Set<String> {
    var areas = visibleAreas()
    if rssStore == nil { areas.remove("reading") }
    return areas
  }

  public func handle(path: String, payload: [String: Any]) async throws -> [String: Any] {
    try await handle(path: path, payload: payload, publicationOwner: nil)
  }

  public func handle(
    path: String, payload: [String: Any], publicationOwner: String?,
    savingDevice: BrowserWorkbenchDeviceProfile? = nil
  ) async throws -> [String: Any] {
    guard let store, store.activeProfileID == profileID else {
      throw BrowserWorkbenchFailure(status: 401, message: "工作区或站点已切换，请重新配对。")
    }
    let routes = [
      "/api/library/": "library", "/api/reading/": "reading", "/api/media/": "images",
      "/api/site/": "site", "/api/ai/": "writing", "/api/editor/": "writing",
    ]
    if let area = routes.first(where: { path.hasPrefix($0.key) })?.value {
      try requireEnabled(area)
      let result: [String: Any]
      switch area {
      case "library": result = try await handleLibrary(path: path, payload: payload, store: store)
      case "reading": result = try await handleReading(path: path, payload: payload, store: store)
      case "images": result = try await handleMedia(path: path, payload: payload, store: store)
      case "writing":
        result =
          path.hasPrefix("/api/ai/")
          ? try await handleAI(path: path, payload: payload, store: store)
          : try await handleEditorSupport(path: path, payload: payload, store: store)
      default: result = try await handleSite(path: path, payload: payload, store: store)
      }
      if path == "/api/site/switch", result["switched"] as? Bool == true { return result }
      try requireActiveSite(store)
      try requireEnabled(area)
      return result
    }
    switch path {
    case "/api/areas":
      return areasResponse(payload, store: store, enabledAreas: enabledAreas)
    case "/api/list":
      let includeLocal = wantsIncludeLocal(payload)
      let drafts = visibleWritingDrafts(store, includeLocal: includeLocal)
      let profile = store.activeProfile
      let review = (payload["reviewFilter"] as? String).flatMap(DraftReviewFilter.init(rawValue:))
      guard payload["reviewFilter"] == nil || review != nil else { throw Self.invalid }
      let siteDrafts =
        review?.requiresTaskQueueState == true ? drafts.filter { !$0.isGeneralDraft } : []
      let tasks = siteDrafts.isEmpty ? [:] : store.draftTaskQueueStates(for: siteDrafts)
      let rows: [[String: Any]] = drafts.map { draft in
        let location = Self.writingLocation(draft, profile: profile)
        var row: [String: Any] = [
          "id": draft.id.uuidString, "title": draft.title, "siteDraft": draft.draft,
          "articleState": draft.articleState.rawValue,
          "isPrivate": isPrivate(draft, profile: profile),
          "summary": String(draft.summary.prefix(140)),
          "version": version(draft, store: store),
          "route": Self.previewRoute(draft, profile: profile),
          "folder": location.folder, "relativeDirectory": location.directory,
          "date": draft.date.ISO8601Format(), "updatedAt": draft.updatedAt.ISO8601Format(),
          "tags": Array(draft.tags.prefix(5)),
        ]
        if let review, !draft.isGeneralDraft {
          let state = review.requiresRepositoryState ? draft.repositorySyncState(for: profile) : nil
          if review.matches(
            draft, taskState: tasks[draft.id], repositoryState: state,
            hasAdditionalRisk: review == .attention && store.hasAdditionalDraftRisk(draft.id))
          {
            row["reviewMatch"] = review.rawValue
          }
        }
        if includeLocal {
          row["draft"] = draft.draft || draft.isGeneralDraft
          row["localDraft"] = draft.isGeneralDraft
        }
        return row
      }
      let templates = writingTemplates(store)
      var result: [String: Any] = [
        "templates": templates.map { ["id": $0.id, "title": $0.title] },
        "siteID": store.activeProfileID.uuidString, "siteName": store.activeProfile.name,
        "reviewFilters": DraftReviewFilter.allCases.map(\.rawValue),
        "recoveryScope": recoveryScope,
        "drafts": rows, "areas": enabledAreas.sorted(),
        "editorCapabilities": [
          "maximumReplaceTargets": Self.maximumReplaceTargets, "typography": false,
        ] as [String: Any],
        "tags": Set(drafts.flatMap(\.tags)).sorted(),
        "categories": Set(drafts.flatMap(\.categories)).sorted(),
      ]
      if optionalBoolean(payload["writingSync"]) == true, enabledAreas.contains("writing") {
        result["writingPreferences"] = try sharedWritingPreferences(store: store, drafts: drafts)
      }
      if let position = writingHandoff(includeLocal: includeLocal) {
        result["handoff"] = position.browserFields
      }
      return result
    case "/api/search-sites":
      try requireEnabled("site")
      try requireEnabled("writing")
      guard let query = payload["query"] as? String, !query.isEmpty, query.utf8.count <= 1024,
        optionalBoolean(payload["confirmed"]) == true
      else { throw Self.invalid }
      guard store.profiles.contains(where: { $0.id != store.activeProfileID }) else {
        return ["items": []]
      }
      guard await authorizeSiteAction("允许本次跨站点搜索？", "其他站点的公开文章将按以下查询返回标题和摘要：" + query)
      else { throw BrowserWorkbenchFailure(status: 403, message: "Mac 未允许本次跨站点搜索。") }
      try requireActiveSite(store)
      try requireEnabled("site")
      try requireEnabled("writing")
      var items: [[String: String]] = []
      let hiddenIDs = Set(
        store.draftVersions.filter { snapshot in
          let prior = snapshot.draft
          let priorProfile = store.profile(for: prior)
          return isPrivate(prior, profile: priorProfile)
            || priorProfile.isPrivateContentPath(priorProfile.markdownPath(for: prior).lowercased())
        }.map(\.draftID))
      for profile in store.profiles where profile.id != store.activeProfileID {
        func visible(_ draft: ArticleDraft) -> Bool {
          draft.belongs(toSiteProfileID: profile.id) && !isPrivate(draft, profile: profile)
            && !profile.isPrivateContentPath(profile.markdownPath(for: draft).lowercased())
        }
        let candidates = store.drafts.filter { visible($0) && !hiddenIDs.contains($0.id) }.map {
          draft in
          var copy = draft
          copy.bodyMarkdown = store.draftBodyEditorBuffer(for: draft.id).bodyMarkdown
          return copy
        }
        let hits = DraftFullTextSearchService().search(
          query: query, drafts: candidates, limit: 50, matchesPerDraft: 1)
        for hit in hits {
          guard let article = candidates.first(where: { $0.id == hit.draftID }) else { continue }
          items.append([
            "id": article.id.uuidString, "site": profile.name, "siteID": profile.id.uuidString,
            "title": article.title,
            "snippet": hit.snippet,
          ])
        }
      }
      return ["items": items]
    case "/api/search":
      guard let query = payload["query"] as? String, !query.isEmpty, query.utf8.count <= 1024
      else { throw Self.invalid }
      let includeLocal = wantsIncludeLocal(payload)
      let drafts = visibleWritingDrafts(store, includeLocal: includeLocal).map { draft in
        var live = draft
        live.bodyMarkdown = store.draftBodyEditorBuffer(for: draft.id).bodyMarkdown
        return live
      }
      let hits = await Task.detached(priority: .userInitiated) {
        DraftFullTextSearchService().search(
          query: query, drafts: drafts, limit: drafts.count, matchesPerDraft: 1)
      }.value
      try requireActiveSite(store)
      try requireEnabled("writing")
      let allowed = Set(visibleWritingDrafts(store, includeLocal: includeLocal).map(\.id))
      return [
        "hits": hits.filter { allowed.contains($0.draftID) }.map { hit -> [String: Any] in
          [
            "id": hit.draftID.uuidString, "field": hit.field.rawValue, "snippet": hit.snippet,
            "match": hit.matchedText, "start": hit.sourceRange.location,
          ]
        }
      ]
    case "/api/calendar":
      let calendar = Calendar(identifier: .gregorian)
      guard let month = payload["month"] as? String, month.utf8.count == 7,
        let year = Int(month.prefix(4)), (1...9999).contains(year),
        month.dropFirst(4).first == "-", let number = Int(month.suffix(2)),
        (1...12).contains(number),
        let date = calendar.date(from: DateComponents(year: year, month: number, day: 1))
      else { throw Self.invalid }
      let drafts = visibleWritingDrafts(store)
      let profile = store.activeProfile
      let scope = ArticleDraftScope.site(profile.id)
      let report = WritingCalendarService().report(
        month: date, drafts: drafts, profile: profile, scope: scope)
      var edits: [String: [[String: Any]]] = [:]
      for draft in drafts where draft.scope == scope && draft.softwareGuideID == nil {
        for activity in draft.writingActivity ?? []
        where activity.dayKey.hasPrefix(month + "-") && activity.bodySaveCount > 0 {
          edits[activity.dayKey, default: []].append([
            "id": draft.id.uuidString, "title": draft.title, "saves": activity.bodySaveCount,
            "added": activity.quantifiedTotals?.added as Any,
            "removed": activity.quantifiedTotals?.removed as Any,
          ])
        }
      }
      return [
        "days": report.days.map { day -> [String: Any] in
          [
            "day": day.dayKey,
            "articles": day.archivedArticles.map { ["id": $0.id.uuidString, "title": $0.title] },
            "changes": edits[day.dayKey] ?? [],
          ]
        }
      ]
    case "/api/trash", "/api/recycle-list", "/api/recycle-restore":
      try requireEnabled("writing")
      let recycled = store.recycledDrafts.filter { item in
        isVisible(item.draft, store: store)
          && !store.draftVersions.contains {
            $0.draftID == item.id && isPrivate($0.draft, profile: store.activeProfile)
          }
      }
      if path == "/api/recycle-list" {
        return [
          "items": recycled.map {
            [
              "id": $0.id.uuidString, "title": $0.draft.title,
              "version": $0.deletedAt.timeIntervalSinceReferenceDate.description,
            ]
          }
        ]
      }
      try requireWritable(store)
      guard optionalBoolean(payload["confirmed"]) == true else { throw Self.invalid }
      if path == "/api/trash" {
        let draft = try matchingDraft(payload, store: store)
        store.publishingStore.deleteDraft(id: draft.id, store: store)
      } else {
        let draftID = try id(payload)
        guard let record = recycled.first(where: { $0.id == draftID }),
          payload["version"] as? String
            == record.deletedAt.timeIntervalSinceReferenceDate.description,
          store.restoreRecycledDraft(draftID)
        else { throw Self.conflict }
      }
      return ["ok": true]
    case "/api/create":
      let title = try optionalTitle(payload)
      try requireWritable(store)
      let template = writingTemplates(store).first { $0.id == payload["template"] as? String }
      guard payload["template"] == nil || template != nil else { throw Self.invalid }
      let localOnly = optionalBoolean(payload["localDraft"])
      guard payload["localDraft"] == nil || localOnly != nil else { throw Self.invalid }
      let id = store.createDraftWithoutChangingSelection(localOnly: localOnly == true)
      var draft = try currentDraft(id, store: store, includeLocal: localOnly == true)
      if title != nil || template != nil {
        if let title { draft.title = title }
        if let template {
          draft.bodyMarkdown = MarkdownSnippetLibraryService.expandedMarkdown(
            for: template, context: .init(title: draft.title, slug: draft.slug))
        }
        guard store.updateDraftFromEditor(draft) else { throw Self.conflict }
      }
      return try await persist(id, store: store, includeLocal: localOnly == true)
    case "/api/create-translation":
      return try await createTranslationDraft(payload, store: store)
    case "/api/open":
      let allowLocal = allowsLocalDraft(payload)
      let draft = try currentDraft(id(payload), store: store, includeLocal: allowLocal)
      return try openedDraftResponse(draft, includeLocal: allowLocal, store: store)
    case "/api/replace-preview", "/api/replace-confirm":
      return try await replaceInDrafts(
        payload, store: store, confirm: path.hasSuffix("-confirm"),
        includeLocal: allowsLocalDraft(payload))
    case "/api/snapshot":
      try requireWritable(store)
      let draft = try matchingDraft(
        payload, store: store, includeLocal: allowsLocalDraft(payload))
      guard store.createManualVersion(for: draft.id) else {
        throw BrowserWorkbenchFailure(
          status: 409, message: "未新建版本。请在 Mac 核对内容是否重复，以及版本历史和保存状态。")
      }
      return ["saved": true]
    case "/api/versions", "/api/version-diff":
      let allowLocal = allowsLocalDraft(payload)
      let draft = try matchingDraft(payload, store: store, includeLocal: allowLocal)
      let versions = store.versions(for: draft.id).filter {
        isVisible($0.draft, store: store, includeLocal: allowLocal)
      }
      if path == "/api/versions" {
        return [
          "versions": versions.map {
            [
              "id": $0.id.uuidString, "at": $0.capturedAt.ISO8601Format(),
              "reason": $0.reason.displayName,
            ]
          }
        ]
      }
      guard
        let previous = versions.first(where: { $0.id.uuidString == payload["snapshot"] as? String })
      else { throw Self.invalid }
      var current = draft
      current.bodyMarkdown = store.draftBodyEditorBuffer(for: draft.id).bodyMarkdown
      try checkBodySize(current.bodyMarkdown)
      try checkBodySize(previous.draft.bodyMarkdown)
      let comparison = await Task.detached(priority: .userInitiated) {
        DraftVersionComparisonService().compare(previous: previous.draft, current: current)
      }.value
      try requireActiveSite(store)
      _ = try matchingDraft(payload, store: store, includeLocal: allowLocal)
      return [
        "added": comparison.addedLineCount, "removed": comparison.removedLineCount,
        "fields": comparison.fieldChanges.map { $0.field.rawValue },
        "lines": comparison.bodyLineDiffs.map {
          [
            "kind": $0.kind.rawValue,
            "text": $0.kind == .skipped ? String($0.skippedLineCount) : $0.text,
          ]
        },
      ]
    case "/api/version-restore":
      try requireWritable(store)
      let allowLocal = allowsLocalDraft(payload)
      let current = try matchingDraft(payload, store: store, includeLocal: allowLocal)
      guard
        let snapshot = store.versions(for: current.id).first(where: {
          $0.id.uuidString == payload["snapshot"] as? String
            && isVisible($0.draft, store: store, includeLocal: allowLocal)
        })
      else { throw Self.conflict }
      try checkBodySize(snapshot.draft.bodyMarkdown)
      _ = try await persist(current.id, store: store, includeLocal: allowLocal)
      _ = try matchingDraft(payload, store: store, includeLocal: allowLocal)
      guard
        store.publishingStore.restoreDraftVersion(snapshot.id, store: store, selectRestored: false)
      else { throw Self.conflict }
      return try await persist(current.id, store: store, includeLocal: allowLocal)
    case "/api/slug-preview":
      let draft = try matchingDraft(
        payload, store: store, includeLocal: allowsLocalDraft(payload))
      let updated = try checkedSlugSupportingLocal(payload, draft: draft, store: store)
      return [
        "from": store.activeProfile.markdownPath(for: draft),
        "to": store.activeProfile.markdownPath(for: updated),
      ]
    case "/api/save", "/api/export-markdown":
      try requireEnabled("writing")
      if path == "/api/save" { try requireWritable(store) }
      let title = try optionalTitle(payload)
      let allowLocal = allowsLocalDraft(payload)
      let draft = try matchingDraft(payload, store: store, includeLocal: allowLocal)
      guard let body = payload["body"] as? String else { throw Self.invalid }
      let siteDraft = optionalBoolean(payload["siteDraft"])
      if payload["siteDraft"] != nil && siteDraft == nil { throw Self.invalid }
      let summary = payload["summary"] as? String
      let tags = payload["tags"] as? [String]
      guard payload["summary"] == nil || summary.map({ $0.utf8.count <= 16384 }) == true,
        payload["tags"] == nil
          || tags.map({ $0.count <= 100 && $0.allSatisfy { $0.utf8.count <= 512 } }) == true
      else { throw Self.invalid }
      let checked = try checkedSlugSupportingLocal(payload, draft: draft, store: store)
      let categories = payload["categories"] as? [String]
      guard
        payload["categories"] == nil
          || categories.map({
            $0.count <= 100 && $0.allSatisfy { $0.utf8.count <= 512 }
          }) == true
      else { throw Self.invalid }
      var edited = checked
      try Self.applyWritingMetadata(payload, to: &edited, profile: store.activeProfile)
      if let categories { edited.categories = categories }
      if let title { edited.title = title }
      if let summary { edited.summary = summary }
      if let tags { edited.tags = tags }
      if let siteDraft { edited.draft = siteDraft }
      if path == "/api/export-markdown" {
        try checkBodySize(body)
        edited.bodyMarkdown = body
        let profile = store.profile(for: edited)
        return [
          "markdown": FrontMatterRenderer().renderDocument(draft: edited, profile: profile),
          "filename":
            (SlugService.slug(from: edited.slug.nilIfEmpty ?? edited.title).nilIfEmpty
            ?? SlugService.fallbackSlug(date: edited.date)) + ".md",
        ]
      }
      try applyEdit(draft, body: body, store: store) { $0 = edited }
      let saved = try await persist(draft.id, store: store, includeLocal: allowLocal)
      recordBrowserHandoff(saved, caret: payload["caret"], device: savingDevice, store: store)
      return saved
    case "/api/attachment-preview":
      return try await previewAttachment(payload, store: store)
    case "/api/image":
      return try await importImage(payload, store: store)
    case "/api/site-preview":
      return try await captureSitePreview(payload, store: store)
    case "/api/preview", "/api/outline":
      let allowLocal = allowsLocalDraft(payload)
      let draft = try matchingDraft(payload, store: store, includeLocal: allowLocal)
      guard payload["body"] == nil || payload["body"] is String else { throw Self.invalid }
      let body =
        payload["body"] as? String ?? store.draftBodyEditorBuffer(for: draft.id).bodyMarkdown
      try checkBodySize(body)
      if path == "/api/outline" {
        let headings = await Task.detached(priority: .userInitiated) {
          MarkdownOutlineService().outline(in: body, scansPublicRisk: false)
        }.value
        try requireActiveSite(store)
        _ = try matchingDraft(payload, store: store, includeLocal: allowLocal)
        return [
          "headings": headings.map { item -> [String: Any] in
            [
              "level": item.level, "title": item.title, "start": item.headingLocation,
              "length": item.headingLength,
            ]
          }
        ]
      }
      let includesSourceLines = optionalBoolean(payload["sourceLines"]) == true
      let html = await Task.detached(priority: .userInitiated) {
        MarkdownHTMLRenderingService.renderBody(
          body, rendersTaskLists: true, includesSourceLines: includesSourceLines)
      }.value
      try requireActiveSite(store)
      _ = try matchingDraft(payload, store: store, includeLocal: allowLocal)
      return [
        "html": html,
        "figures": JinfangGalleryDocument(source: body).images.map {
          ["source": $0.source, "caption": $0.caption, "alt": $0.alt]
        },
      ]
    case "/api/publish/preflight":
      return try await publishPreflight(payload, store: store)
    case "/api/publish/receipt":
      return try await publishReceipt(payload, store: store, owner: publicationOwner)
    case "/api/publish/status":
      return publishStatus(payload, store: store)
    case "/api/transfer-to-site":
      return try transferLocalDraftToSite(payload, store: store)
    case "/api/publish/prepare":
      return try await preparePublish(payload, store: store, owner: publicationOwner)
    case "/api/publish/confirm":
      return try await confirmPublish(payload, store: store, owner: publicationOwner)
    default:
      throw BrowserWorkbenchFailure(status: 404, message: "没有这个网页工作区操作。")
    }
  }
}
