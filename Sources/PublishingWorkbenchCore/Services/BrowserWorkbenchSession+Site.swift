import CryptoKit
import Foundation
import PublishingDomainContracts
import PublishingGitCore
import PublishingMarkdownCore

extension BrowserWorkbenchSession {
  func handleSite(path: String, payload: [String: Any], store: WorkbenchStore) async throws
    -> [String: Any]
  {
    let profile = store.activeProfile
    if path.hasPrefix("/api/site/migration-") || path.hasPrefix("/api/site/conflict") {
      return try await reviewRepository(path, payload, store)
    }
    if ["/api/site/settings", "/api/site/switch", "/api/site/publish-all", "/api/site/preflight"]
      .contains(path)
    {
      return try await manageSite(path: path, payload: payload, store: store)
    }
    if path == "/api/site/deployment-check" {
      let recordID = try id(payload)
      guard let record = store.activeProfileReleaseRecords.first(where: { $0.id == recordID }),
        siteHistoryRow(record, store: store, profile: profile) != nil,
        store.canCheckDeploymentStatus(for: record)
      else { throw Self.invalid }
      _ = await store.refreshDeploymentStatus(for: record, updatesMessage: false)
      try requireActiveSite(store)
      return siteHistory(store: store, profile: profile)
    }
    if path == "/api/site/history" {
      let recordID = try payload["id"].map { _ in try id(payload) }
      return siteHistory(store: store, profile: profile, recordID: recordID)
    }
    if path == "/api/site/health" {
      return try await siteHealth(store: store, profile: profile)
    }
    let scanning = path == "/api/site/scan"
    if scanning {
      guard profile.localRepositoryRootURL != nil,
        let completed = await store.repositoryStore.scanRepositoryForCompletion(store: store),
        store.repositoryStore.isCurrentRepositoryScanCompletion(completed, store: store),
        store.repositoryStore.repositoryReport(for: profile, store: store) != nil
      else { throw BrowserWorkbenchFailure(status: 409, message: "项目检查未完成，请检查仓库或等待当前操作结束。") }
      try requireActiveSite(store)
    }
    let overview = path == "/api/site/overview" || path == "/api/site/summary" || scanning
    var result: [String: Any] = [
      "name": profile.name, "kind": profile.siteKind.rawValue, "branch": profile.branch,
      "pages": [], "canCreate": false, "canScan": profile.localRepositoryRootURL != nil,
      "sites": sitePickerRows(store: store, activeProfileID: profile.id),
    ]
    let polling = store.deploymentPollingSettings(for: profile.id)
    result["polling"] = polling.isEnabled
    result["interval"] = polling.normalizedIntervalMinutes
    result["provider"] = profile.deploymentProvider?.displayName ?? "未设置"
    result["strategy"] = profile.repositoryPublishStrategy.rawValue
    result["settingsVersion"] = settingsVersion(profile, polling)
    if overview, let report = store.repositoryStore.repositoryReport(for: profile, store: store) {
      var accessiblePaths: [String: UUID] = [:]
      for draft in visibleWritingDrafts(store) {
        for case let path? in [
          draft.repositoryPath, draft.repositoryBinding?.repositoryPath,
          profile.markdownPath(for: draft),
        ] { accessiblePaths[path] = draft.id }
      }
      func files(_ changes: [RepositoryChangedFile], remote: Bool) -> [[String: String]] {
        changes.compactMap { change in
          guard let id = accessiblePaths[change.destinationPath] else { return nil }
          return [
            "path": change.destinationPath, "status": change.status, "id": id.uuidString,
            "side": remote ? "remote" : "local",
          ]
        }
      }
      result["scan"] =
        [
          "at": report.scannedAt.ISO8601Format(), "git": report.hasGitDirectory,
          "content": report.contentRootExists, "assets": report.assetRootExists,
          "issues": report.preflightIssues.count, "status": report.statusTitle,
          "sync": report.syncStatusTitle, "changes": report.changedFiles.count,
          "files": files(report.changedFiles, remote: false)
            + files(report.remoteChangedFiles, remote: true),
          "errors": report.preflightIssues.filter { $0.severity == .error }.count,
          "warnings": report.preflightIssues.filter { $0.severity == .warning }.count,
        ] as [String: Any]
    }
    guard let root = profile.localRepositoryRootURL, profile.purpose != .generalDraftBackup else {
      if overview { return result }
      throw Self.sitePageUnavailable
    }
    do {
      // Directory discovery parses Markdown and can be substantial on a large site.
      let catalog = try await Task.detached(priority: .userInitiated) {
        try BrowserSiteCatalog(profile: profile, root: root)
      }.value
      try Task.checkCancellation()
      try requireActiveSite(store)
      try requireEnabled("site")
      guard profile == store.activeProfile else { throw Self.sitePageUnavailable }
      guard let catalog else {
        if overview { return result }
        throw Self.sitePageUnavailable
      }
      let reserved = writingDocumentPaths(in: store, profile: profile)
      func isAvailable(_ relativePath: String) -> Bool {
        let key = relativePath.precomposedStringWithCanonicalMapping.lowercased()
        return !reserved.contains(key) && !profile.isPrivateContentPath(key)
          && !key.split(separator: "/").contains("private")
      }
      let pages = catalog.pages.filter { isAvailable($0.relativePath) }
      if overview {
        result["scope"] = catalog.scope
        result["canCreate"] = true
        result["pages"] = pages.map(catalog.row)
        return result
      }
      if path == "/api/site/create" {
        try requireWritable(store)
        guard let scope = payload["scope"] as? String, scope == catalog.scope else {
          throw Self.sitePageUnavailable
        }
        guard let filename = payload["filename"] as? String, filename.utf8.count <= 255,
          let title = payload["title"] as? String, title.utf8.count <= 2048,
          isAvailable(catalog.service.configuration.contentRoot + "/" + filename)
        else { throw Self.invalid }
        guard try catalog.matchesDirectories(at: root) else { throw Self.sitePageUnavailable }
        let page = try catalog.service.create(title: title, filename: filename, in: root)
        return catalog.row(page)
      }
      guard path == "/api/site/open" || path == "/api/site/save" else {
        throw Self.sitePageUnavailable
      }
      guard let id = payload["id"] as? String, id.utf8.count == 64,
        let page = pages.first(where: { catalog.id($0) == id })
      else { throw Self.sitePageUnavailable }
      let original = try catalog.service.read(page, in: root)
      try checkBodySize(original)
      let version = BrowserSiteCatalog.digest(id + "\u{0}" + original)
      if path == "/api/site/open" {
        var document = catalog.row(page)
        document["source"] = original
        if optionalBoolean(payload["preview"]) == true {
          let body = LocalContentImportService().parseImportDocument(original).body
          document["html"] = MarkdownHTMLRenderingService.renderBody(body)
          document["figures"] = JinfangGalleryDocument(source: body).images.map {
            ["source": $0.source, "caption": $0.caption, "alt": $0.alt]
          }
        }
        document["version"] = version
        return document
      }
      try requireWritable(store)
      guard let source = payload["source"] as? String, let expected = payload["version"] as? String
      else { throw Self.invalid }
      guard expected == version else { throw Self.sitePageChanged }
      try checkBodySize(source)
      try catalog.service.save(source, for: page, in: root, original: original)
      return ["saved": true]
    } catch let failure as BrowserWorkbenchFailure {
      throw failure
    } catch SiteDraftFileStoreError.projectFileChangedExternally {
      throw Self.sitePageChanged
    } catch JinfangSitePageCreationError.routeCollision {
      throw BrowserWorkbenchFailure(status: 409, message: "该文件或页面地址已被占用。")
    } catch is JinfangSitePageCreationError {
      throw BrowserWorkbenchFailure(status: 400, message: "请输入标题和单个以 .md 结尾的文件名。")
    } catch {
      throw BrowserWorkbenchFailure(status: 409, message: "无法访问站点页面，请在 Mac 检查项目目录，再刷新列表。")
    }
  }

  private func settingsVersion(_ profile: SiteProfile, _ polling: DeploymentPollingSettings)
    -> String
  {
    ArticleDraft.repositoryDocumentDigest(
      [
        profile.id.uuidString, profile.branch, profile.repositoryPublishStrategy.rawValue,
        String(polling.isEnabled), String(polling.normalizedIntervalMinutes),
      ].joined(separator: "|"))
  }

  private func manageSite(path: String, payload: [String: Any], store: WorkbenchStore) async throws
    -> [String: Any]
  {
    try requireWritable(store)
    guard !handlingSiteAction else { throw Self.conflict }
    handlingSiteAction = true
    defer { handlingSiteAction = false }
    let profile = store.activeProfile
    func verify() throws {
      try requireActiveSite(store)
      try requireEnabled("site")
      try requireWritable(store)
      guard store.activeProfile == profile else { throw Self.conflict }
    }
    func approve(_ title: String, _ detail: String) async throws {
      guard await authorizeSiteAction(title, detail) else {
        throw BrowserWorkbenchFailure(status: 409, message: "Mac 未确认本次操作。")
      }
      try verify()
    }
    let consent: RepositoryPublishBuildConsentHandler = { [weak self, weak store] request in
      guard let self, let store, !Task.isCancelled, store.activeProfile == profile,
        request.profileID == profile.id,
        await self.requestBuildPermission(profile.name, request.repositoryPath, request.commands),
        !Task.isCancelled, store.activeProfile == profile
      else { return nil }
      return request.authorize()
    }
    switch path {
    case "/api/site/preflight":
      guard profile.localRepositoryRootURL != nil else { throw Self.sitePageUnavailable }
      let result = try await RepositoryPublishBuildConsent.perform(
        profile: profile, store: store, handler: consent
      ) { authorization in
        let result = RepositoryPublishPreflightService().run(
          profile: profile, authorization: authorization)
        if let request = result.authorizationRequest {
          throw RepositoryPublishBuildAuthorizationError.required(request)
        }
        return result
      }
      try verify()
      switch result.outcome {
      case .passed: return ["status": "通过", "message": result.message]
      case .skipped: return ["status": "跳过", "message": result.message]
      case .failed: return ["status": "失败", "message": result.message]
      }
    case "/api/site/settings":
      let polling = store.deploymentPollingSettings(for: profile.id)
      guard payload["version"] as? String == settingsVersion(profile, polling) else {
        throw Self.conflict
      }
      guard let branch = payload["branch"] as? String, branch.utf8.count <= 255,
        RemoteRepositoryPublishBranchPolicy.isShortBranchName(branch),
        let strategyName = payload["strategy"] as? String,
        let strategy = RepositoryPublishStrategy(rawValue: strategyName),
        let enabled = optionalBoolean(payload["polling"]),
        let interval = payload["interval"] as? Int,
        (DeploymentPollingSettings
          .minimumIntervalMinutes...DeploymentPollingSettings.maximumIntervalMinutes).contains(
            interval)
      else { throw Self.invalid }
      try await approve(
        "保存站点发布设置？",
        [
          profile.name, branch, strategy.displayName,
          enabled ? "每 " + String(interval) + " 分钟检查部署" : "关闭部署轮询",
        ].joined(separator: "\n"))
      guard polling == store.deploymentPollingSettings(for: profile.id) else { throw Self.conflict }
      store.updateActiveProfile {
        $0.branch = branch
        $0.repositoryPublishStrategy = strategy
      }
      store.updateDeploymentPollingSettings(
        .init(isEnabled: enabled, intervalMinutes: interval), for: profile.id)
      return ["saved": true]
    case "/api/site/switch":
      guard let name = payload["name"] as? String, !name.isEmpty, name.utf8.count <= 512 else {
        throw Self.invalid
      }
      try await approve("切换 Mac 工作区的站点？", profile.name + " → " + name + "\n切换后，新站点需要单独配对。")
      let targetID = payload["siteID"] as? String
      let targets = store.profiles.filter {
        $0.name == name && $0.id != profile.id && (targetID == nil || $0.id.uuidString == targetID)
      }
      guard targets.count == 1, let target = targets.first else {
        throw BrowserWorkbenchFailure(status: 409, message: "请输入唯一匹配的其他站点名称。")
      }
      store.selectProfile(target.id)
      guard store.activeProfileID == target.id else { throw Self.conflict }
      return ["switched": true]
    default:
      guard profile.localRepositoryRootURL != nil else { throw Self.sitePageUnavailable }
      try await approve("准备发布全部站点变更？", profile.name + "\n将就绪文章写入本地仓库，然后在 Mac 核对完整发布清单。")
      let prepared = await store.prepareAllChangesRepositoryPublish(buildConsent: consent)
      try verify()
      guard case .review(let review) = prepared, !review.isScoped, review.safetyReport.canPublish,
        review.sitePreflightResult?.blocksPublication == false
      else {
        throw BrowserWorkbenchFailure(status: 409, message: "未能准备整站发布，请在 Mac 查看仓库检查结果。")
      }
      guard await reviewSitePublish(review, profile.name) else {
        throw BrowserWorkbenchFailure(status: 409, message: "Mac 未确认发布。")
      }
      try verify()
      guard let result = await store.publishRepositoryWorktree(review, buildConsent: consent),
        result.pushed
      else {
        throw BrowserWorkbenchFailure(status: 409, message: "未确认推送成功，请在 Mac 核对发布记录后再操作。")
      }
      return ["published": true]
    }
  }

  private func siteHistory(store: WorkbenchStore, profile: SiteProfile, recordID: UUID? = nil)
    -> [String: Any]
  {
    var rows: [[String: Any]] = []
    for record in store.activeProfileReleaseRecords where recordID == nil || record.id == recordID {
      guard let row = siteHistoryRow(record, store: store, profile: profile) else { continue }
      rows.append(row)
      if rows.count == 30 { break }
    }
    let summaries = rows.map { row in
      row.filter { ["title", "kind", "status", "at"].contains($0.key) }.compactMapValues {
        $0 as? String
      }
    }
    let drafts = recordID == nil ? visibleWritingDrafts(store) : []
    let tasks = drafts.filter { $0.status == .failed }.map {
      ["id": $0.id.uuidString, "title": $0.title]
    }
    return ["records": summaries, "activities": rows, "tasks": tasks]
  }

  func isVisibleReleasePath(_ path: String, profile: SiteProfile) -> Bool {
    let key = path.precomposedStringWithCanonicalMapping.lowercased()
    return !key.hasPrefix("/") && !key.contains("\\") && !profile.isPrivateContentPath(key)
      && key.split(separator: "/").allSatisfy { !$0.hasPrefix(".") && $0 != "private" }
  }

  /// Stored titles, URLs and diagnostics may contain older private text or credentials.
  func siteHistoryRow(_ record: ReleaseRecord, store: WorkbenchStore, profile: SiteProfile)
    -> [String: Any]?
  {
    let paths =
      [record.markdownPath].compactMap { $0 } + record.changedPaths
      + record.batchItems.flatMap { [$0.markdownPath] + $0.changedPaths }
    guard record.siteProfileID == profile.id,
      paths.allSatisfy({ isVisibleReleasePath($0, profile: profile) })
    else { return nil }
    var owners = Set(record.batchItems.map(\.draftID))
    if let primary = record.draftID { owners.insert(primary) }
    guard !owners.isEmpty else { return nil }
    let visible = owners.compactMap { accessibleDraft($0, store: store) }
    guard visible.count == owners.count else { return nil }
    let title = visible.count == 1 ? visible[0].title : "\(visible.count) 篇文章"
    let entry = store.releaseLedgerEntry(for: record)
    let diagnostics = (entry.deploymentStatus?.signals ?? []).flatMap(\.logExcerpt).compactMap {
      log -> [String: Any]? in
      guard let path = log.filePath,
        let owner = visible.first(where: { $0.repositoryPath == path })
      else { return nil }
      let document = FrontMatterRenderer().renderDocument(draft: owner, profile: profile)
      let start =
        owner.bodyMarkdown.isEmpty
        ? nil : document.range(of: owner.bodyMarkdown, options: .backwards)
      let headerLines = start.map { document[..<$0.lowerBound].filter { $0 == "\n" }.count } ?? 0
      return [
        "draftID": owner.id.uuidString, "path": path, "line": log.line ?? 1,
        "bodyLine": max(1, (log.line ?? 1) - headerLines),
        "level": log.level.rawValue,
      ]
    }
    let commit = record.commitSHA.flatMap { sha in
      [40, 64].contains(sha.count) && sha.allSatisfy(\.isHexDigit) ? String(sha.prefix(8)) : nil
    }
    return [
      "id": record.id.uuidString, "draftID": visible.count == 1 ? visible[0].id.uuidString : "",
      "diagnostics": diagnostics, "canCheck": store.canCheckDeploymentStatus(for: record),
      "needsAttention": [.failed, .pendingRetry, .pendingRemoteRecovery].contains(entry.status),
      "title": title, "kind": record.kind.displayName, "at": record.createdAt.ISO8601Format(),
      "status": entry.status.displayName, "statusCode": entry.status.rawValue,
      "commit": commit ?? "",
    ]
  }

  private func sitePickerRows(store: WorkbenchStore, activeProfileID: UUID) -> [[String: Any]] {
    store.profiles.map { candidate in
      var row: [String: Any] = [
        "id": candidate.id.uuidString,
        "name": candidate.name,
        "isActive": candidate.id == activeProfileID,
        "kind": candidate.siteKind.rawValue,
      ]
      if let raw = candidate.deploymentSiteURL?.trimmedForPublishing.nilIfEmpty,
        let url = URL(string: raw),
        let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
        let host = url.host, !host.isEmpty
      {
        row["url"] = "\(scheme)://\(host)"
      } else {
        row["url"] = ""
      }
      return row
    }
  }

  private func siteHealth(store: WorkbenchStore, profile: SiteProfile) async throws -> [String: Any]
  {
    let drafts = visibleWritingDrafts(store)
    let repoReport = store.repositoryStore.repositoryReport(for: profile, store: store)
    let sitePreflightIssues = repoReport?.preflightIssues ?? []
    let healthReport = try await ContentHealthReportService().reportAsync(
      drafts: drafts,
      profile: profile,
      sitePreflightIssues: sitePreflightIssues,
      presentations: [:],
      validatesExternalLinks: false
    )
    let maintenance = try await SiteMaintenanceService().reportAsync(
      drafts: drafts,
      profile: profile,
      releaseRecords: store.activeProfileReleaseRecords,
      maintenanceOperationRecords: store.maintenanceOperationRecords,
      validatesExternalLinks: false
    )
    try requireActiveSite(store)
    try requireEnabled("site")
    var issueRows: [[String: Any]] = healthReport.sitePreflightIssues.map { issue in
      [
        "severity": issue.severity.rawValue,
        "category": issue.category?.rawValue ?? issue.field ?? "site",
        "title": issue.title,
        "detail": issue.message,
        "draftID": "",
      ]
    }
    for summary in healthReport.draftSummaries {
      for issue in summary.issues where issue.title != CoreL10n.text("检查通过") {
        issueRows.append([
          "severity": issue.severity.rawValue,
          "category": issue.category?.rawValue ?? issue.field ?? "content",
          "title": issue.title,
          "detail": issue.message,
          "draftID": summary.draftID.uuidString,
          "draftTitle": summary.draftTitle,
        ])
      }
    }
    let errorCount = issueRows.filter {
      ($0["severity"] as? String) == PreflightSeverity.error.rawValue
    }.count
    let warningCount = issueRows.filter {
      ($0["severity"] as? String) == PreflightSeverity.warning.rawValue
    }.count
    return [
      "score": maintenance.healthSummary.score,
      "status": maintenance.healthSummary.level.rawValue,
      "title": maintenance.healthSummary.title,
      "message": maintenance.healthSummary.message,
      "errorCount": errorCount,
      "warningCount": warningCount,
      "issues": issueRows,
      "counts": [
        "drafts": drafts.count,
        "errors": errorCount,
        "warnings": warningCount,
        "publicRisks": healthReport.publicRiskSummary.issueCount,
        "staleArticles": maintenance.staleArticles.count,
      ],
      "repository": [
        "scanned": repoReport != nil,
        "status": repoReport?.statusTitle ?? "未扫描",
        "sync": repoReport?.syncStatusTitle ?? "",
        "changes": repoReport?.changedFiles.count ?? 0,
      ],
    ]
  }

  fileprivate static var sitePageUnavailable: BrowserWorkbenchFailure {
    BrowserWorkbenchFailure(status: 404, message: "当前站点没有可浏览的这个页面。")
  }

  private static var sitePageChanged: BrowserWorkbenchFailure {
    BrowserWorkbenchFailure(status: 409, message: "页面已在其他设备上修改。请保留自己的修改，重新读取后核对。")
  }

  /// Source files owned by the article editor use its buffer, history privacy and conflict checks.
  private func writingDocumentPaths(in store: WorkbenchStore, profile: SiteProfile) -> Set<String> {
    var paths: Set<String> = []
    func reserve(_ draft: ArticleDraft) {
      guard draft.belongs(toSiteProfileID: profile.id) else { return }
      for case let path? in [
        profile.markdownPath(for: draft), draft.repositoryPath,
        draft.repositoryBinding?.repositoryPath, draft.reusedFromSourceSnapshot?.repositoryPath,
      ] {
        paths.insert(path.precomposedStringWithCanonicalMapping.lowercased())
      }
    }
    for draft in store.drafts { reserve(draft) }
    for snapshot in store.draftVersions { reserve(snapshot.draft) }
    for entry in store.recycledDrafts { reserve(entry.draft) }
    return paths
  }
}

private struct BrowserSiteCatalog: Sendable {
  let service: JinfangSitePageService
  let pages: [JinfangSitePage]
  let scope: String
  let rootIdentity: LocalPublishRepositoryIdentity
  let contentIdentity: LocalPublishRepositoryIdentity

  init?(profile: SiteProfile, root: URL) throws {
    let configuration =
      JinfangSiteRepository.matches(rootURL: root)
      ? SitePageServiceConfiguration.jinfangDefault : SitePageServiceConfiguration(profile: profile)
    let components = configuration.contentRoot.components(separatedBy: "/")
    guard !components.isEmpty,
      components.allSatisfy({
        !$0.isEmpty && !$0.hasPrefix(".") && !$0.contains("\\") && $0.lowercased() != "private"
      })
    else { return nil }
    var directory = root
    for component in components {
      directory.appendPathComponent(component, isDirectory: true)
      guard
        let info = try? directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
        info.isDirectory == true, info.isSymbolicLink != true
      else { return nil }
    }
    rootIdentity = try LocalPublishRepositoryIdentity(rootURL: root, fileManager: .default)
    contentIdentity = try LocalPublishRepositoryIdentity(rootURL: directory, fileManager: .default)
    scope = Self.digest(
      [
        profile.id.uuidString, root.standardizedFileURL.path, String(rootIdentity.device),
        String(rootIdentity.inode), configuration.contentRoot, String(contentIdentity.device),
        String(contentIdentity.inode),
      ].joined(separator: "\u{0}"))
    service = JinfangSitePageService(configuration: configuration)
    pages = try service.discover(in: root)
  }

  func matchesDirectories(at root: URL) throws -> Bool {
    let directory = root.appendingPathComponent(service.configuration.contentRoot)
    return try LocalPublishRepositoryIdentity(rootURL: root, fileManager: .default) == rootIdentity
      && LocalPublishRepositoryIdentity(rootURL: directory, fileManager: .default)
        == contentIdentity
  }

  static func digest(_ value: String) -> String {
    SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
  }

  func id(_ page: JinfangSitePage) -> String { Self.digest(scope + "\u{0}" + page.relativePath) }

  func row(_ page: JinfangSitePage) -> [String: Any] {
    [
      "id": id(page), "title": page.title, "route": page.route,
      "kind": page.kind.rawValue, "draft": page.isDraft,
    ]
  }
}
