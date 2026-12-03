import Darwin
import Foundation
import ImageIO
import PublishingBrowserWorkbenchCore
import PublishingCoreSupport
import PublishingDomainContracts
import PublishingMarkdownCore
import UniformTypeIdentifiers

extension BrowserMediaFiles {
  static func isPreviewable(path: String, fileExtension: String, root: URL) -> Bool {
    let ext = fileExtension.lowercased()
    if rasterExtensions.contains(ext) {
      return true
    }
    guard ext == "svg" else { return false }
    do {
      let data = try SafeFileReader.data(
        relativePath: path, under: root, maximumByteCount: 6 * 1024 * 1024)
      return BrowserWorkbenchSVGValidator.isSafeStaticSVG(data)
    } catch {
      return false
    }
  }

  static func preview(path: String, root: URL, thumbnail: Bool) throws -> Data {
    guard rasterExtensions.contains((path as NSString).pathExtension.lowercased()) else {
      throw BrowserWorkbenchFailure(status: 415, message: "当前图片格式仅支持查看文件信息。")
    }
    let data: Data
    do {
      data = try SafeFileReader.data(
        relativePath: path, under: root, maximumByteCount: 32 * 1024 * 1024)
    } catch SafeFileReadError.exceedsByteLimit {
      throw BrowserWorkbenchFailure(status: 413, message: "超过 32 MiB 的图片请在 Mac 上预览。")
    } catch { throw unavailable }
    let service = SiteImageWorkbenchService()
    guard
      let source = CGImageSourceCreateWithData(
        data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
      let rawType = CGImageSourceGetType(source), let type = UTType(rawType as String),
      let ext = type.preferredFilenameExtension, rasterExtensions.contains(ext.lowercased()),
      CGImageSourceGetCount(source) > 0,
      let size = service.imageDimensions(from: source),
      size.width > 0, size.width <= SiteImageWorkbenchService.maximumSafeInputPixelDimension,
      size.height > 0, size.height <= SiteImageWorkbenchService.maximumSafeInputPixelDimension,
      size.width * size.height <= SiteImageWorkbenchService.maximumSafeInputPixelCount
    else { throw BrowserWorkbenchFailure(status: 415, message: "Mac 无法预览这张图片。") }
    let image = try service.thumbnail(
      from: source, maximumPixelSize: thumbnail ? 240 : 1400, filename: "图片")
    let output = NSMutableData()
    guard
      let destination = CGImageDestinationCreateWithData(
        output, UTType.jpeg.identifier as CFString, 1, nil)
    else { throw unavailable }
    CGImageDestinationAddImage(
      destination, image, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { throw unavailable }
    return output as Data
  }

  static func previewMedia(path: String, root: URL, thumbnail: Bool) throws -> (
    data: Data, mimeType: String
  ) {
    let ext = (path as NSString).pathExtension.lowercased()
    if ext == "svg" {
      let data: Data
      do {
        data = try SafeFileReader.data(
          relativePath: path, under: root, maximumByteCount: 6 * 1024 * 1024)
      } catch SafeFileReadError.exceedsByteLimit {
        throw BrowserWorkbenchFailure(status: 413, message: "超过 6 MiB 的 SVG 图片请在 Mac 上预览。")
      } catch {
        throw unavailable
      }
      let safe = try BrowserWorkbenchSVGValidator.validateStaticSVG(data)
      return (safe, "image/svg+xml")
    }
    return (try preview(path: path, root: root, thumbnail: thumbnail), "image/jpeg")
  }

  static func renameIntoTargetDirectory(
    parentFD: Int32,
    temporaryName: String,
    desiredFilename: String,
    folder: String,
    autoRename: Bool,
    blockedPaths: Set<String>
  ) throws -> String {
    let failure = BrowserWorkbenchFailure(status: 409, message: "Mac 无法写入所选图片目录，请刷新后重试。")
    if !autoRename {
      guard
        Darwin.renameatx_np(parentFD, temporaryName, parentFD, desiredFilename, UInt32(RENAME_EXCL))
          == 0
      else {
        if errno == EEXIST {
          throw BrowserWorkbenchFailure(status: 409, message: "目录中已有同名图片，请更改文件名后再导入。")
        }
        throw failure
      }
      return desiredFilename
    }

    let nsName = desiredFilename as NSString
    let stem = nsName.deletingPathExtension.isEmpty ? "image" : nsName.deletingPathExtension
    let ext = nsName.pathExtension
    for attempt in 1...999 {
      let candidate =
        attempt == 1
        ? desiredFilename
        : (ext.isEmpty ? "\(stem)-\(attempt)" : "\(stem)-\(attempt).\(ext)")
      let candidateTarget = (folder + "/" + candidate).lowercased()
      if blockedPaths.contains(candidateTarget) {
        continue
      }
      if Darwin.renameatx_np(parentFD, temporaryName, parentFD, candidate, UInt32(RENAME_EXCL))
        == 0
      {
        return candidate
      }
      if errno != EEXIST {
        throw failure
      }
    }
    throw BrowserWorkbenchFailure(status: 409, message: "目录中同名图片过多，请更改文件名后再导入。")
  }
}

extension BrowserWorkbenchSession {
  private func verifyActiveMediaScope(
    store: WorkbenchStore, profile: SiteProfile, root: URL, scope: BrowserMediaScope
  ) throws {
    try requireActiveSite(store)
    guard store.activeProfile == profile else { throw Self.conflict }
    guard try BrowserMediaScope(root: root, profile: profile) == scope else {
      throw BrowserMediaScope.changed
    }
  }

  func mediaList(
    store: WorkbenchStore, profile: SiteProfile, root: URL, scope: BrowserMediaScope
  ) async throws -> [String: Any] {
    let writing = visibleWritingDrafts(store)
    let bodies = writing.map { draft in
      (
        draft.id, Self.previewRoute(draft, profile: profile),
        store.draftBodyEditorBuffer(for: draft.id).bodyMarkdown
      )
    }
    async let bodyUses = Self.bodyImageUses(bodies, assetRoot: profile.assetRoot)
    let inventory: RepositoryImageInventory
    do {
      inventory = try await RepositoryImageInventoryService().inventoryAsync(
        drafts: writing, profile: profile)
    } catch RepositoryImageInventoryError.assetDirectoryUnavailable {
      // A new site's configured asset folder can be created by its first import.
      inventory = RepositoryImageInventory(
        profileID: profile.id, repositoryRootPath: root.path, assetRootPath: profile.assetRoot,
        assets: [], directoryPaths: [profile.assetRoot], wasTruncated: false)
    } catch {
      throw BrowserWorkbenchFailure(status: 409, message: "Mac 无法读取当前站点的图片目录。")
    }
    try verifyActiveMediaScope(store: store, profile: profile, root: root, scope: scope)
    let uses = await bodyUses
    try requireActiveSite(store)
    guard store.activeProfile == profile else { throw Self.conflict }
    mediaInventory = (profile, inventory)
    let blocked = blockedMediaPaths(store: store, profile: profile, scope: scope.token)
    let assets = inventory.assets.filter {
      BrowserMediaFiles.publicPath($0.repositoryPath)
        && !blocked.contains($0.repositoryPath.lowercased())
    }
    let svgPaths = assets.filter { $0.fileExtension.lowercased() == "svg" }.map(\.repositoryPath)
    let safeSVGs: Set<String> =
      svgPaths.isEmpty
      ? []
      : await Task.detached(priority: .utility) {
        Set(
          svgPaths.filter {
            BrowserMediaFiles.isPreviewable(path: $0, fileExtension: "svg", root: root)
          })
      }.value
    try requireActiveSite(store)
    guard store.activeProfile == profile else { throw Self.conflict }
    let allowed = Dictionary(
      uniqueKeysWithValues: visibleWritingDrafts(store).map { ($0.id, $0.title) })
    let rows: [[String: Any]] = assets.map { asset in
      let ext = asset.fileExtension.lowercased()
      let previewable =
        BrowserMediaFiles.rasterExtensions.contains(ext)
        || (ext == "svg" && safeSVGs.contains(asset.repositoryPath))
      let referenceIDs = Set(asset.references.map(\.draftID))
        .union(uses[asset.repositoryPath] ?? [])
      let references = referenceIDs.compactMap { id -> (id: String, title: String)? in
        guard let title = allowed[id] else { return nil }
        return (id.uuidString, title)
      }.sorted { ($0.title, $0.id) < ($1.title, $1.id) }
      return [
        "path": asset.repositoryPath, "name": asset.filename, "bytes": asset.byteSize,
        "uses": references.map(\.title),
        "articles": references.map { ["id": $0.id, "title": $0.title] },
        "previewable": previewable,
      ]
    }
    return [
      "images": rows, "root": inventory.assetRootPath, "scope": scope.token,
      "directories": inventory.directoryPaths.filter(BrowserMediaFiles.publicPath),
      "truncated": inventory.wasTruncated,
    ]
  }

  func mediaRepair(
    path: String, payload: [String: Any], store: WorkbenchStore, profile: SiteProfile, root: URL,
    scope: BrowserMediaScope
  ) async throws -> [String: Any] {
    let drafts = visibleWritingDrafts(store)
    let blocked = blockedMediaPaths(store: store, profile: profile, scope: scope.token)
    if path.hasSuffix("/repair-list") {
      let report = try await AssetResourceManagerService().scanAsync(profile: profile)
      try verifyActiveMediaScope(store: store, profile: profile, root: root, scope: scope)
      repairReport = (scope, report)
      pendingRepair = nil
      let visiblePaths = Set(visibleWritingDrafts(store).compactMap(\.repositoryPath))
      return [
        "items": report.brokenReferences.filter {
          visiblePaths.contains($0.sourceMarkdownPath)
            && BrowserMediaFiles.publicPath($0.sourceMarkdownPath)
        }.map {
          [
            "id": $0.id, "path": $0.sourceMarkdownPath, "original": $0.rawPath,
            "line": $0.lineNumber,
          ] as [String: Any]
        }
      ]
    }
    guard let scan = repairReport, scan.scope == scope, scan.value.profileID == profile.id else {
      throw BrowserMediaScope.changed
    }
    let report = scan.value
    if path.hasSuffix("/repair-preview") {
      guard
        let reference = report.brokenReferences.first(where: {
          $0.id == payload["reference"] as? String
        }),
        let replacement = report.assets.first(where: {
          $0.repositoryPath == payload["replacement"] as? String
        }),
        BrowserMediaFiles.publicPath(replacement.repositoryPath),
        !blocked.contains(replacement.repositoryPath.lowercased())
      else { throw Self.invalid }
      let preview = try AssetReferenceRepairService().makePreview(
        reference: reference, replacement: replacement, report: report, drafts: drafts)
      pendingRepair = preview
      return ["ticket": preview.id.uuidString, "from": preview.oldPath, "to": preview.newPath]
    }
    try requireWritable(store)
    guard let preview = pendingRepair, preview.id.uuidString == payload["ticket"] as? String,
      optionalBoolean(payload["confirmed"]) == true,
      accessibleDraft(preview.draftID, store: store) != nil,
      !blocked.contains(preview.replacementRepositoryPath.lowercased())
    else { throw Self.conflict }
    pendingRepair = nil
    let result = try store.applyAssetReferenceRepairs([preview], report: report)
    guard result.persistenceSucceeded else { throw Self.conflict }
    return ["ok": true]
  }

  func auditMedia(
    store: WorkbenchStore, profile: SiteProfile, root: URL, scope: BrowserMediaScope
  ) async throws -> [String: Any] {
    let report: AssetResourceScanReport
    do {
      report = try await AssetResourceManagerService().scanAsync(profile: profile)
    } catch AssetResourceManagerError.assetDirectoryUnavailable {
      report = AssetResourceScanReport(
        profileID: profile.id, repositoryRootPath: root.path, assetRootPath: profile.assetRoot,
        assets: [], brokenReferences: [], scannedMarkdownFileCount: 0)
    } catch let error as AssetResourceManagerError {
      throw BrowserWorkbenchFailure(
        status: 409, message: error.errorDescription ?? "Mac 无法读取当前站点的图片目录。")
    }
    try verifyActiveMediaScope(store: store, profile: profile, root: root, scope: scope)
    let blocked = blockedMediaPaths(store: store, profile: profile, scope: scope.token)
    let publicAssets = report.assets.filter {
      BrowserMediaFiles.publicPath($0.repositoryPath)
        && !blocked.contains($0.repositoryPath.lowercased())
    }
    let orphanedPaths = publicAssets.filter(\.isOrphaned).map(\.repositoryPath)
    let visibleDrafts = visibleWritingDrafts(store)
    var draftsByPath: [String: ArticleDraft] = [:]
    for draft in visibleDrafts {
      if let path = draft.repositoryPath?.normalizedRelativePath().nilIfEmpty {
        draftsByPath[path] = draft
      }
      if let binding = draft.repositoryBinding?.repositoryPath.normalizedRelativePath().nilIfEmpty,
        draftsByPath[binding] == nil
      {
        draftsByPath[binding] = draft
      }
    }
    var seenKeys = Set<String>()
    var brokenReferences: [[String: Any]] = []
    for ref in report.brokenReferences {
      let sourcePath = ref.sourceMarkdownPath.normalizedRelativePath()
      guard BrowserMediaFiles.publicPath(sourcePath), let draft = draftsByPath[sourcePath] else {
        continue
      }
      let severity =
        (ref.kind == .missing || ref.kind == .outsideRepository)
        ? PreflightSeverity.error.rawValue : PreflightSeverity.warning.rawValue
      seenKeys.insert("\(draft.id.uuidString)|\(ref.rawPath)")
      brokenReferences.append([
        "draftID": draft.id.uuidString, "draftTitle": draft.title,
        "path": ref.sourceMarkdownPath, "rawPath": ref.rawPath,
        "line": ref.lineNumber, "message": ref.message, "severity": severity,
      ])
    }
    let liveDrafts = visibleDrafts.map { draft -> ArticleDraft in
      var live = draft
      live.bodyMarkdown = store.draftBodyEditorBuffer(for: draft.id).bodyMarkdown
      return live
    }
    let linkReport = await Task.detached(priority: .utility) {
      SiteLinkAuditService().report(drafts: liveDrafts, profile: profile)
    }.value
    try verifyActiveMediaScope(store: store, profile: profile, root: root, scope: scope)
    for draft in visibleDrafts {
      let draftPath = draft.repositoryPath ?? profile.markdownPath(for: draft)
      for issue in linkReport.preflightIssues(for: draft)
      where issue.category == .brokenInternalLink || issue.category == .unreachableExternalLink {
        let rawPath = issue.relatedValue ?? ""
        guard seenKeys.insert("\(draft.id.uuidString)|\(rawPath)").inserted else { continue }
        brokenReferences.append([
          "draftID": draft.id.uuidString, "draftTitle": draft.title,
          "path": draftPath, "rawPath": rawPath,
          "line": 0, "message": issue.message, "severity": issue.severity.rawValue,
        ])
      }
    }
    return [
      "scope": scope.token,
      "totalAssetCount": publicAssets.count,
      "totalBytes": publicAssets.reduce(Int64(0)) { $0 + max(0, $1.byteSize) },
      "orphanedCount": orphanedPaths.count,
      "orphanedPaths": orphanedPaths,
      "brokenReferences": brokenReferences,
    ]
  }

  private nonisolated static func bodyImageUses(
    _ documents: [(UUID, String, String)], assetRoot: String
  ) async -> [String: Set<UUID>] {
    var uses: [String: Set<UUID>] = [:]
    for (id, route, body) in documents {
      guard let base = URL(string: "https://preview.invalid" + route), !Task.isCancelled else {
        continue
      }
      let references = LocalContentImportService().markdownImageReferences(in: body).map(\.path)
      let gallery = JinfangGalleryDocument(source: body).images.map(\.source)
      for reference in Set(references + gallery) {
        guard let url = URL(string: reference, relativeTo: base)?.absoluteURL,
          url.host == base.host,
          url.scheme == base.scheme, !reference.hasPrefix("//")
        else { continue }
        let path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if BrowserMediaFiles.publicPath(path) {
          uses[path.hasPrefix(assetRoot + "/") ? path : assetRoot + "/" + path, default: []].insert(
            id)
        }
      }
    }
    return uses
  }
}
