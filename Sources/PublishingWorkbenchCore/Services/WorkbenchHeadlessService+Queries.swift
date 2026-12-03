import Foundation
import PublishingKnowledgeCore

extension WorkbenchHeadlessService {
  func readWorkspace(
    _ command: String, arguments: WorkbenchHeadlessArguments,
    snapshot: WorkbenchSnapshot, revision: String
  ) throws -> WorkbenchHeadlessJSON {
    var result: [String: WorkbenchHeadlessJSON] = ["workspaceRevision": .string(revision)]
    switch command {
    case "workspace.describe":
      try arguments.allowing([])
      result["profiles"] = .array(
        snapshot.profiles.map {
          .object([
            "id": .string($0.id.uuidString), "name": .string($0.name),
            "purpose": .string($0.purpose.rawValue),
          ])
        })
      result["articleCount"] = .number(
        Double(visibleDrafts(in: snapshot).count))
    case "articles.list":
      try arguments.allowing(["profileID", "search", "limit", "offset"])
      let profileID = try arguments.uuid("profileID")
      let search = try arguments.string("search") ?? ""
      let limit = try arguments.integer("limit", default: 50, range: 1...100)
      let offset = try arguments.integer("offset", default: 0, range: 0...1_000_000)
      let matches = visibleDrafts(in: snapshot).filter { draft in
        (profileID == nil || (!draft.isGeneralDraft && draft.siteProfileID == profileID))
          && (search.isEmpty || draft.title.localizedCaseInsensitiveContains(search)
            || draft.bodyMarkdown.localizedCaseInsensitiveContains(search))
      }.sorted {
        $0.updatedAt == $1.updatedAt
          ? $0.id.uuidString < $1.id.uuidString : $0.updatedAt > $1.updatedAt
      }
      result["total"] = .number(Double(matches.count))
      result["articles"] = .array(
        try matches.dropFirst(offset).prefix(limit).map {
          try draftJSON($0, includeBody: false)
        })
    case "articles.get", "publish.preflight":
      try arguments.allowing(["draftID"])
      let draft = try findDraft(arguments, in: snapshot)
      if command == "articles.get" {
        result["article"] = try draftJSON(draft, includeBody: true)
      } else {
        guard let profile = snapshot.profiles.first(where: { $0.id == draft.siteProfileID }) else {
          throw WorkbenchHeadlessFailure(code: "not_found", message: "Site profile not found.")
        }
        let visibleSiteDrafts = visibleDrafts(in: snapshot).filter {
          !$0.isGeneralDraft && $0.siteProfileID == profile.id
        }
        let baseIssues = PreflightCheckService().run(
          draft: draft,
          allDrafts: visibleSiteDrafts,
          profile: profile, includeRepositoryReadiness: false)
        let linkAudit = SiteLinkAuditService().report(drafts: visibleSiteDrafts, profile: profile)
        var issues = linkAudit.mergingPreflightIssues(baseIssues, for: draft)
        if draft.isGeneralDraft || profile.purpose == .generalDraftBackup {
          issues.append(
            PreflightIssue(
              severity: .error, title: "General draft",
              message: "Assign this draft to a site before publishing.",
              field: "scope"))
        }
        result["scope"] = .string("local_content")
        result["draftRevision"] = .string(try draftRevision(draft))
        result["passed"] = .bool(!issues.contains { $0.severity == .error })
        result["issues"] = try .encoded(issues)
        result["notChecked"] = .array(
          [
            "remote_access", "repository_freshness", "site_build", "deployment",
          ].map(WorkbenchHeadlessJSON.string))
      }
    default:
      throw WorkbenchHeadlessFailure(code: "unknown_command", message: "Command is not supported.")
    }
    return .object(result)
  }

  func readRSS(
    _ command: String, arguments: WorkbenchHeadlessArguments, layout: WorkbenchDataRootLayout
  ) throws -> WorkbenchHeadlessJSON {
    let reader = try RSSReaderReadAccess(databaseURL: layout.rssReaderDatabaseURL)
    switch command {
    case "rss.feeds":
      try arguments.allowing([])
      return .object([
        "feeds": .array(
          try reader.feeds().map { feed in
            .object([
              "id": .string(feed.id.uuidString),
              "title": .string(feed.customTitle ?? feed.title),
              "folder": feed.folder.map(WorkbenchHeadlessJSON.string) ?? .null,
              "isPinned": .bool(feed.isPinned),
              "isPaused": .bool(feed.isPaused),
              "lastUpdatedAt": try .encoded(feed.lastUpdatedAt),
            ])
          }),
      ])
    case "rss.articles":
      try arguments.allowing(["feedID", "search", "unreadOnly", "limit", "offset"])
      let articles = try reader.articles(
        feedID: arguments.uuid("feedID"), search: arguments.string("search") ?? "",
        unreadOnly: arguments.bool("unreadOnly"),
        limit: arguments.integer("limit", default: 50, range: 1...100),
        offset: arguments.integer("offset", default: 0, range: 0...1_000_000))
      return .object(["articles": try .encoded(articles)])
    case "rss.get":
      try arguments.allowing(["articleID"])
      guard let id = try arguments.string("articleID", required: true),
        let article = try reader.article(id: id)
      else { throw WorkbenchHeadlessFailure(code: "not_found", message: "RSS article not found.") }
      return .object([
        "article": try .encoded(article), "fullText": try .encoded(reader.fullText(articleID: id)),
      ])
    default:
      throw WorkbenchHeadlessFailure(code: "unknown_command", message: "Command is not supported.")
    }
  }

  func visibleDrafts(in snapshot: WorkbenchSnapshot) -> [ArticleDraft] {
    excludesPrivateDrafts ? snapshot.drafts.filter { !$0.isPrivate } : snapshot.drafts
  }

  func findDraft(_ arguments: WorkbenchHeadlessArguments, in snapshot: WorkbenchSnapshot) throws
    -> ArticleDraft
  {
    guard let id = try arguments.uuid("draftID", required: true),
      let draft = visibleDrafts(in: snapshot).first(where: { $0.id == id })
    else { throw WorkbenchHeadlessFailure(code: "not_found", message: "Draft not found.") }
    return draft
  }

  func draftRevision(_ draft: ArticleDraft) throws -> String {
    // Tokens must survive the persistence codec's whole-second date precision.
    let encoder = JSONEncoder.workbench
    return ArticleDraft.repositoryDocumentDigest(
      String(decoding: try encoder.encode(draft), as: UTF8.self))
  }

  func draftJSON(_ draft: ArticleDraft, includeBody: Bool) throws -> WorkbenchHeadlessJSON {
    var result: [String: WorkbenchHeadlessJSON] = [
      "id": .string(draft.id.uuidString), "profileID": .string(draft.siteProfileID.uuidString),
      "general": .bool(draft.isGeneralDraft), "title": .string(draft.title),
      "slug": .string(draft.slug),
      "summary": .string(draft.summary), "tags": try .encoded(draft.tags),
      "categories": try .encoded(draft.categories),
      "authors": try .encoded(draft.authors),
      "aliases": try .encoded(draft.aliases),
      "date": try .encoded(draft.date),
      "isDraft": .bool(draft.draft),
      "targetWordCount": draft.targetWordCount.map { .number(Double($0)) } ?? .null,
      "coverAttachmentID": draft.coverAttachmentID.map { .string($0.uuidString) } ?? .null,
      "repositoryPath": draft.repositoryPath.map(WorkbenchHeadlessJSON.string) ?? .null,
      "translationLink": draft.translationLink.map {
        .object([
          "sourceDraftID": .string($0.sourceDraftID.uuidString),
          "targetLanguageCode": .string($0.targetLanguageCode),
        ])
      } ?? .null,
      "updatedAt": try .encoded(draft.updatedAt), "revision": .string(try draftRevision(draft)),
    ]
    if includeBody { result["bodyMarkdown"] = .string(draft.bodyMarkdown) }
    return .object(result)
  }
}
