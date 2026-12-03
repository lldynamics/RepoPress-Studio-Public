import Foundation
import PublishingDomainContracts
import PublishingGitCore
import PublishingMarkdownCore

extension BrowserWorkbenchSession {
  func reviewRepository(_ path: String, _ payload: [String: Any], _ store: WorkbenchStore)
    async throws -> [String: Any]
  {
    let profile = store.activeProfile
    func verify() throws {
      try requireActiveSite(store)
      try requireEnabled("site")
      try requireWritable(store)
      guard profile == store.activeProfile else { throw Self.conflict }
    }
    try verify()
    guard !handlingSiteAction else { throw Self.conflict }
    handlingSiteAction = true
    defer { handlingSiteAction = false }
    if path.hasPrefix("/api/site/migration-") {
      return try await reviewMigration(
        path, payload, store: store, profile: profile, verify: verify)
    }
    return try await reviewConflicts(path, payload, store: store, profile: profile, verify: verify)
  }

  private func reviewMigration(
    _ path: String, _ payload: [String: Any], store: WorkbenchStore, profile: SiteProfile,
    verify: @escaping @MainActor () throws -> Void
  ) async throws -> [String: Any] {
    if path == "/api/site/migration-preview" {
      migrationReview = nil
      guard let name = payload["name"] as? String, !name.hasPrefix("."), name.utf8.count <= 240,
        !name.contains("/"), !name.contains("\\"),
        ["json", "xml", "rss", "atom", "wxr", "md", "mdx", "markdown"].contains(
          (name as NSString).pathExtension.lowercased()),
        let encoded = payload["data"] as? String, encoded.utf8.count <= 8 * 1024 * 1024,
        let data = Data(base64Encoded: encoded), !data.isEmpty
      else { throw Self.invalid }
      let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(
        UUID().uuidString)
      try FileManager.default.createDirectory(
        at: temporary, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
      defer { try? FileManager.default.removeItem(at: temporary) }
      let file = temporary.appendingPathComponent(name)
      try data.write(to: file, options: .withoutOverwriting)
      let plan: ContentMigrationPlan
      do {
        plan = try await store.publishingStore.makeContentMigrationPlan(
          sourceURL: file, store: store)
      } catch let error as ContentMigrationError {
        throw Self.mapContentMigrationError(error)
      }
      try verify()
      let ticket = UUID()
      let allowed = plan.reviewItems.filter { migrationVisible($0, store: store) }
      migrationReview = (ticket, Date().addingTimeInterval(600), profile, plan)
      return [
        "ticket": ticket.uuidString, "source": plan.sourceKind.displayName,
        "images": plan.imageMappings.count, "redirects": plan.redirects.count,
        "items": allowed.map { item -> [String: Any] in
          [
            "id": item.id.uuidString, "title": item.importedDraft.title,
            "path": item.repositoryPath,
            "state": item.disposition.rawValue, "selectable": item.disposition.isSelectable,
            "excerpt": String(item.importedDraft.bodyMarkdown.prefix(600)),
          ]
        },
      ]
    }
    if path == "/api/site/migration-confirm" {
      guard let pending = migrationReview, pending.profile == profile,
        pending.ticket.uuidString == payload["ticket"] as? String, pending.expires > Date(),
        let ids = payload["ids"] as? [String], !ids.isEmpty
      else { throw Self.conflict }
      let selected = Set(ids.compactMap(UUID.init(uuidString:)))
      func checkTargets() throws {
        try verify()
        let allowed = pending.plan.reviewItems.filter {
          $0.disposition.isSelectable && migrationVisible($0, store: store)
        }
        guard selected.count == ids.count, selected.isSubset(of: Set(allowed.map(\.id))) else {
          throw Self.conflict
        }
      }
      try checkTargets()
      migrationReview = nil
      let summary: LocalContentImportMergeSummary
      do {
        summary = try await store.publishingStore.applyContentMigrationAsync(
          pending.plan, selectedDraftIDs: selected, store: store,
          selectImported: false, beforeWrite: checkTargets)
      } catch let error as ContentMigrationError {
        throw Self.mapContentMigrationError(error)
      }
      return ["inserted": summary.insertedCount, "updated": summary.updatedCount]
    }
    throw Self.invalid
  }

  private func reviewConflicts(
    _ path: String, _ payload: [String: Any], store: WorkbenchStore, profile: SiteProfile,
    verify: @MainActor () throws -> Void
  ) async throws -> [String: Any] {
    guard
      [
        "/api/site/conflicts", "/api/site/conflict-open", "/api/site/conflict-compose",
        "/api/site/conflict-resolve",
      ].contains(
        path),
      let root = profile.localRepositoryRootURL
    else { throw Self.invalid }
    let rootIdentity = try LocalPublishRepositoryIdentity(rootURL: root, fileManager: .default)
    let report = await Task.detached(priority: .userInitiated) {
      LocalRepositoryService().mergeConflictSession(profile: profile)
    }.value
    try verify()
    guard report.diagnostic == nil || !report.conflicts.isEmpty else {
      throw BrowserWorkbenchFailure(status: 409, message: "Mac 无法读取此项目的 Git 冲突索引。")
    }
    func paths(of draft: ArticleDraft) -> [String] {
      [
        draft.repositoryPath, draft.repositoryBinding?.repositoryPath,
        profile.markdownPath(for: draft),
      ].compactMap { $0?.lowercased() }
    }
    func fileScope() -> (allowed: Set<String>, blocked: Set<String>) {
      let all = store.drafts + store.draftVersions.map(\.draft) + store.recycledDrafts.map(\.draft)
      let blockedIDs = Set(
        all.filter { $0.belongs(toSiteProfileID: profile.id) && isPrivate($0, profile: profile) }
          .map(\.id))
      return (
        Set(visibleWritingDrafts(store).flatMap(paths)),
        Set(all.filter { blockedIDs.contains($0.id) }.flatMap(paths))
      )
    }
    let scope = fileScope()
    func permits(_ path: String, scope: (allowed: Set<String>, blocked: Set<String>)) -> Bool {
      let lower = path.lowercased()
      return
        (scope.allowed.contains(lower) || lower.hasPrefix(profile.contentRoot.lowercased() + "/"))
        && !scope.blocked.contains(lower) && !profile.isPrivateContentPath(lower)
        && path.split(separator: "/").allSatisfy { !$0.hasPrefix(".") }
        && ["md", "markdown", "mdx"].contains((lower as NSString).pathExtension)
    }
    func visible(_ conflict: RepositoryMergeConflict) -> Bool {
      let path = conflict.repositoryPath
      guard conflict.canResolve || conflict.canResolveByDeleting, permits(path, scope: scope) else {
        return false
      }
      let importer = LocalContentImportService()
      return [conflict.base, conflict.ours, conflict.theirs, conflict.final].allSatisfy { side in
        guard let text = side.text else { return side.kind == .missing }
        let parsed = importer.parseImportDocument(text)
        let values =
          parsed.frontMatter.map {
            ArticleFrontMatterPreservation.values(from: $0, profile: profile)
          } ?? parsed.values
        return importer.importedVisibility(values: values, repositoryPath: path, profile: profile)
          != .private
      }
    }
    if path == "/api/site/conflicts" {
      return ["paths": report.conflicts.filter(visible).map(\.repositoryPath)]
    }
    guard
      let chosen = report.conflicts.first(where: { $0.repositoryPath == payload["path"] as? String }
      ), visible(chosen),
      let expectation = chosen.resolutionExpectation
    else { throw Self.conflict }
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let fingerprint = ArticleDraft.repositoryDocumentDigest(
      root.standardizedFileURL.path + "/" + String(rootIdentity.device) + "."
        + String(rootIdentity.inode) + "/"
        + String(decoding: try encoder.encode(chosen), as: UTF8.self))
    if path == "/api/site/conflict-open" || path == "/api/site/conflict-compose" {
      var response: [String: Any] = [
        "path": chosen.repositoryPath, "version": fingerprint, "base": chosen.base.text as Any,
        "ours": chosen.ours.text as Any, "theirs": chosen.theirs.text as Any,
        "final": chosen.final.text as Any,
        "canDelete": chosen.canResolveByDeleting,
      ]
      if let base = chosen.base.text, let ours = chosen.ours.text, let theirs = chosen.theirs.text,
        case .ready(let plan) = MarkdownThreeWayMergeService().analyze(
          base: base, local: ours, remote: theirs)
      {
        if path.hasSuffix("-compose") {
          guard payload["version"] as? String == fingerprint,
            let fields = payload["fields"] as? [String: String],
            let blocks = payload["blocks"] as? [String: String]
          else { throw Self.conflict }
          var header: [String: MarkdownThreeWayMergeFieldChoice] = [:]
          var body: [Int: MarkdownThreeWayMergeBodyChoice] = [:]
          for field in plan.frontMatterConflicts {
            switch fields[field.id] {
            case "local": header[field.id] = .local
            case "remote": header[field.id] = .remote
            default: throw Self.invalid
            }
          }
          for block in plan.bodyConflicts {
            switch blocks[String(block.id)] {
            case "local": body[block.id] = .local
            case "remote": body[block.id] = .remote
            case "both": body[block.id] = .both
            default: throw Self.invalid
            }
          }
          guard let text = plan.resolvedDocument(frontMatterChoices: header, bodyChoices: body)
          else { throw Self.invalid }
          return ["text": text]
        }
        response["fields"] = plan.frontMatterConflicts.map {
          [
            "id": $0.id, "label": $0.key, "local": $0.local ?? "", "remote": $0.remote ?? "",
            "base": $0.base ?? "",
          ]
        }
        response["blocks"] = plan.bodyConflicts.map {
          [
            "id": String($0.id), "label": "\($0.baseStartLine)–\($0.baseEndLine)",
            "local": $0.local, "remote": $0.remote, "base": $0.base,
          ]
        }
      } else if path.hasSuffix("-compose") {
        throw Self.conflict
      }
      return response
    }
    guard payload["version"] as? String == fingerprint else { throw Self.conflict }
    let resolution: RepositoryMergeConflictResolution
    if optionalBoolean(payload["delete"]) == true && chosen.canResolveByDeleting {
      resolution = .delete
    } else if let text = payload["text"] as? String {
      try checkBodySize(text)
      resolution = .finalText(text)
    } else {
      throw Self.invalid
    }
    guard await authorizeSiteAction("解决 Git 冲突", "将所选结果写入并暂存 " + chosen.repositoryPath) else {
      throw BrowserWorkbenchFailure(status: 409, message: "Mac 未确认暂存这项解决结果。")
    }
    try verify()
    guard permits(chosen.repositoryPath, scope: fileScope()),
      try LocalPublishRepositoryIdentity(rootURL: root, fileManager: .default) == rootIdentity
    else { throw Self.conflict }
    do {
      try await store.repositoryStore.resolveRepositoryMergeConflict(
        request: .init(expectation: expectation, resolution: resolution),
        store: store
      )
    } catch let error as RepositoryMergeConflictError {
      throw Self.mapMergeConflictError(error)
    }
    return ["resolved": true]
  }

  private func migrationVisible(_ item: ContentMigrationDraftReviewItem, store: WorkbenchStore)
    -> Bool
  {
    let profile = store.activeProfile
    guard !isPrivate(item.importedDraft, profile: profile),
      !profile.isPrivateContentPath(item.repositoryPath.lowercased()),
      !profile.isPrivateContentPath(profile.markdownPath(for: item.importedDraft).lowercased())
    else { return false }
    return item.baseline.map { accessibleDraft($0.draft.id, store: store) != nil } ?? true
  }

  private static func mapContentMigrationError(_ error: ContentMigrationError)
    -> BrowserWorkbenchFailure
  {
    switch error {
    case .unsupportedSource:
      return BrowserWorkbenchFailure(status: 400, message: "不支持这种迁移文件格式。")
    case .unreadableSource:
      return BrowserWorkbenchFailure(status: 400, message: "无法读取上传的迁移文件。")
    case .invalidExport:
      return BrowserWorkbenchFailure(status: 400, message: "无法识别导出文件内容。")
    case .sourceOutsideSelectedDirectory:
      return BrowserWorkbenchFailure(status: 400, message: "迁移来源包含不安全路径，已停止读取。")
    case .sourceLimitExceeded:
      return BrowserWorkbenchFailure(status: 400, message: "迁移文件大小或条目数量超出限制。")
    case .profileChanged:
      return BrowserWorkbenchFailure(status: 409, message: "迁移计划属于另一个站点配置，请重新生成预览后再导入。")
    case .draftsChanged:
      return BrowserWorkbenchFailure(status: 409, message: "生成预览后本地文章已变化，请重新生成预览。")
    }
  }

  private static func mapMergeConflictError(_ error: RepositoryMergeConflictError)
    -> BrowserWorkbenchFailure
  {
    switch error {
    case .invalidRepositoryPath, .unsafeRepositoryPath:
      return BrowserWorkbenchFailure(status: 400, message: "冲突文件路径无效。")
    case .finalContentTooLarge:
      return BrowserWorkbenchFailure(status: 400, message: "最终合并内容超过安全大小限制。")
    case .unsupportedBinaryContent:
      return BrowserWorkbenchFailure(status: 400, message: "二进制或无法解码的冲突不能通过文本合并覆盖。")
    case .unresolvedConflictMarkers:
      return BrowserWorkbenchFailure(status: 400, message: "最终版本仍包含 Git 冲突标记，请先明确选择或手工编辑。")
    case .deleteNotAllowed:
      return BrowserWorkbenchFailure(status: 400, message: "仅“修改/删除”冲突可明确选择删除此文件。")
    case .repositoryUnavailable:
      return BrowserWorkbenchFailure(status: 409, message: "未找到可用的本地 Git 仓库。")
    case .conflictNotFound:
      return BrowserWorkbenchFailure(status: 409, message: "该文件已经不在 Git 未解决冲突索引中，请重新扫描。")
    case .operationInProgress:
      return BrowserWorkbenchFailure(status: 409, message: "另一个仓库操作正在进行，请完成后再处理冲突。")
    case .repositoryChanged:
      return BrowserWorkbenchFailure(status: 409, message: "仓库在合并操作期间发生变化，请重新扫描后再处理。")
    case .writeFailed:
      return BrowserWorkbenchFailure(status: 409, message: "写入最终合并版本失败，请在 Mac 检查仓库状态。")
    case .stageFailed:
      return BrowserWorkbenchFailure(status: 409, message: "暂存最终合并版本失败，请在 Mac 检查 Git 状态。")
    case .deleteFailed:
      return BrowserWorkbenchFailure(status: 409, message: "删除并暂存冲突文件失败，请在 Mac 检查 Git 状态。")
    }
  }
}
