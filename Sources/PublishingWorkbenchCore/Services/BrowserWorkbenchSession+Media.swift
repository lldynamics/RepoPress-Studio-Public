import Combine
import Darwin
import Foundation
import ImageIO
import PublishingBrowserWorkbenchCore
import PublishingCoreSupport
import PublishingDomainContracts
import PublishingMarkdownCore
import UniformTypeIdentifiers

extension BrowserWorkbenchSession {
  func handleMedia(path: String, payload: [String: Any], store: WorkbenchStore) async throws
    -> [String: Any]
  {
    try requireActiveSite(store)
    let profile = store.activeProfile
    guard BrowserMediaFiles.publicPath(profile.assetRoot), let root = profile.localRepositoryRootURL
    else { throw BrowserWorkbenchFailure(status: 409, message: "请先在 Mac 上为当前站点选择本地仓库和公开图片目录。") }

    let scope = try BrowserMediaScope(root: root, profile: profile)
    let allowsOmittedScope =
      path == "/api/media/list" || (path == "/api/media/audit" && payload["scope"] == nil)
    if !allowsOmittedScope, payload["scope"] as? String != scope.token {
      throw BrowserMediaScope.changed
    }
    switch path {
    case "/api/media/list":
      return try await mediaList(store: store, profile: profile, root: root, scope: scope)
    case "/api/media/audit":
      return try await auditMedia(store: store, profile: profile, root: root, scope: scope)
    case "/api/media/repair-list", "/api/media/repair-preview", "/api/media/repair-confirm":
      return try await mediaRepair(
        path: path, payload: payload, store: store, profile: profile, root: root, scope: scope)
    case "/api/media/attachments", "/api/media/process":
      let blocked = blockedMediaPaths(store: store, profile: profile, scope: scope.token)
      func eligible(_ draft: ArticleDraft) -> [DraftAttachment] {
        draft.attachments.filter { item in
          item.mediaKind == .image && BrowserMediaFiles.publicPath(item.repositoryPath)
            && !blocked.contains(item.repositoryPath.lowercased())
        }
      }
      if path == "/api/media/attachments" {
        let drafts: [[String: Any]] = store.drafts.compactMap { row in
          guard !row.attachments.isEmpty, let draft = accessibleDraft(row.id, store: store) else {
            return nil
          }
          let images = eligible(draft)
          guard !images.isEmpty else { return nil }
          return [
            "id": draft.id.uuidString, "title": draft.title,
            "version": version(draft, store: store),
            "images": images.map {
              [
                "id": $0.id.uuidString, "name": $0.originalFilename,
                "alt": $0.altText, "caption": $0.caption,
              ]
            },
          ]
        }
        return ["drafts": drafts]
      }
      try requireWritable(store)
      let draft = try matchingDraft(payload, store: store)
      let images = eligible(draft)
      guard let ids = payload["attachments"] as? [String], !ids.isEmpty,
        ids.count <= 500, let operation = payload["operation"] as? String
      else { throw Self.invalid }
      let selected = Set(ids.compactMap(UUID.init(uuidString:)))
      guard selected.count == ids.count, selected.isSubset(of: Set(images.map(\.id))) else {
        throw Self.invalid
      }
      guard !store.imageStore.isImageBatchProcessing else {
        throw BrowserWorkbenchFailure(status: 409, message: "Mac 正在处理其他图片，请稍后重试。")
      }
      if operation == "fill" {
        var live = draft
        live.bodyMarkdown = store.draftBodyEditorBuffer(for: draft.id).bodyMarkdown
        let result = SiteImageWorkbenchService().fillMissingMetadata(
          draft: live, includedAttachmentIDs: selected)
        if result.draft != live {
          guard store.applyImageBatchDraftUpdates([draft.id: result.draft]) else {
            throw Self.conflict
          }
          _ = try await persist(draft.id, store: store)
        }
        return [
          "message": "已补全替代文字 " + String(result.filledAltTextCount) + " 项、图注 "
            + String(result.filledCaptionCount) + " 项。"
        ]
      }
      if operation == "edit" {
        guard selected.count == 1, let attachmentID = selected.first,
          let alt = payload["alt"] as? String, alt.utf8.count <= 4096,
          let caption = payload["caption"] as? String, caption.utf8.count <= 16384
        else { throw Self.invalid }
        var live = draft
        live.bodyMarkdown = store.draftBodyEditorBuffer(for: draft.id).bodyMarkdown
        guard
          let updated = ImageMetadataEditingService().updating(
            draft: live, attachmentID: attachmentID,
            altText: alt, caption: caption, isCover: draft.coverAttachmentID == attachmentID)
        else { throw Self.invalid }
        try applyEdit(draft, body: updated.draft.bodyMarkdown, store: store) {
          $0.attachments = updated.draft.attachments
        }
        _ = try await persist(draft.id, store: store)
        return ["message": "已保存替代文字和图注。"]
      }
      guard operation == "jpeg" else { throw Self.invalid }
      let priorEventIDs = Set(store.operationHistory.records.map(\.id))
      store.imageStore.startImageBatch(
        .optimizeJPEG, drafts: [draft], includedAttachmentIDsByDraftID: [draft.id: selected])
      guard let batchTask = store.imageStore.imageBatchTask else { throw Self.conflict }
      await withTaskCancellationHandler {
        await batchTask.value
      } onCancel: {
        Task { @MainActor [weak store] in
          store?.imageStore.cancelImageBatchProcessing()
        }
      }
      try Task.checkCancellation()
      try requireActiveSite(store)
      try requireWritable(store)
      try requireEnabled("images")
      _ = try currentDraft(draft.id, store: store)
      let latestOutcome = store.operationHistory.records.last(where: {
        !priorEventIDs.contains($0.id) && $0.kind == .imageJPEGOptimization
          && $0.draftID == draft.id
      })?.outcome
      guard !batchTask.isCancelled, latestOutcome != .cancelled,
        store.imageStore.lastBatchFailure == nil
      else { throw Self.conflict }
      _ = try await persist(draft.id, store: store)
      return ["message": store.imageActionMessage ?? "请在 Mac 图片工作区查看处理结果。"]
    case "/api/media/targets":
      return [
        "drafts": visibleWritingDrafts(store).map {
          ["id": $0.id.uuidString, "title": $0.title, "version": version($0, store: store)]
        }
      ]
    case "/api/media/gallery", "/api/media/gallery-save":
      let draft = try matchingDraft(payload, store: store)
      let body = store.draftBodyEditorBuffer(for: draft.id).bodyMarkdown
      let document = JinfangGalleryDocument(source: body)
      if path.hasSuffix("/gallery") {
        return [
          "images": document.images.enumerated().map { index, item -> [String: Any] in
            ["index": index, "source": item.source, "caption": item.caption]
          }
        ]
      }
      try requireWritable(store)
      guard let rows = payload["images"] as? [[String: Any]], !rows.isEmpty,
        rows.count == document.images.count,
        Set(rows.compactMap { $0["index"] as? Int }) == Set(document.images.indices)
      else { throw Self.invalid }
      let images = try rows.map { row in
        guard let index = row["index"] as? Int, let caption = row["caption"] as? String,
          caption.utf8.count <= 16384
        else { throw Self.invalid }
        var image = document.images[index]
        image.caption = caption
        return image
      }
      let updated = try document.replacing(images: images, currentSource: body)
      try checkBodySize(updated)
      try applyEdit(draft, body: updated, store: store) { _ in }
      return try await persist(draft.id, store: store)
    case "/api/media/attach", "/api/media/cover":
      try requireWritable(store)
      let cover = path == "/api/media/cover"
      let draft = try matchingDraft(payload, store: store)
      let catalog = try currentMediaInventory(profile)
      let paths = (payload["paths"] as? [String]) ?? (payload["path"] as? String).map { [$0] } ?? []
      guard !paths.isEmpty, paths.count <= 100, Set(paths).count == paths.count,
        !cover || paths.count == 1
      else { throw Self.invalid }
      let available = Set(catalog.assets.map(\.repositoryPath))
      let blocked = blockedMediaPaths(store: store, profile: profile, scope: scope.token)
      let items = try paths.map { path in
        guard BrowserMediaFiles.publicPath(path), available.contains(path),
          !blocked.contains(path.lowercased())
        else { throw BrowserMediaFiles.unavailable }
        let location = try RepositoryImageInventoryService().validatedAssetLocation(
          profile: profile, repositoryPath: path)
        return draft.attachments.first { $0.repositoryPath == path }
          ?? RepositoryImageInventoryService.repositoryAttachment(
            location: location, profile: profile, draft: draft)
      }
      let additions = items.filter { item in !draft.attachments.contains { $0.id == item.id } }
      if !additions.isEmpty || (cover && draft.coverAttachmentID != items.first?.id) {
        try applyEdit(
          draft, body: store.draftBodyEditorBuffer(for: draft.id).bodyMarkdown, store: store
        ) {
          $0.attachments.append(contentsOf: additions)
          if cover { $0.coverAttachmentID = items.first?.id }
        }
        _ = try await persist(draft.id, store: store)
      }
      return ["message": cover ? "已设为目标文章封面。" : "图片已在目标文章的附件中。"]
    case "/api/media/preview":
      let catalog = try currentMediaInventory(profile)
      guard let path = payload["path"] as? String, BrowserMediaFiles.publicPath(path),
        catalog.assets.contains(where: { $0.repositoryPath == path }),
        !blockedMediaPaths(store: store, profile: profile, scope: scope.token).contains(
          path.lowercased())
      else { throw BrowserMediaFiles.unavailable }
      let small = optionalBoolean(payload["thumbnail"]) == true
      let preview = try await Task.detached(priority: .utility) {
        try BrowserMediaFiles.previewMedia(path: path, root: root, thumbnail: small)
      }.value
      try requireActiveSite(store)
      guard store.activeProfile == profile,
        !blockedMediaPaths(store: store, profile: profile, scope: scope.token).contains(
          path.lowercased())
      else { throw BrowserMediaFiles.unavailable }
      guard try BrowserMediaScope(root: root, profile: profile) == scope else {
        throw BrowserMediaScope.changed
      }
      return ["image": preview.data.base64EncodedString(), "mimeType": preview.mimeType]
    case "/api/media/import":
      try requireWritable(store)
      let catalog = try currentMediaInventory(profile)
      guard let folder = payload["directory"] as? String, let name = payload["name"] as? String,
        let data = payload["data"] as? String,
        BrowserMediaFiles.publicPath(folder), catalog.directoryPaths.contains(folder)
      else { throw Self.invalid }
      let autoRename = optionalBoolean(payload["autoRename"]) == true
      if payload["autoRename"] != nil && optionalBoolean(payload["autoRename"]) == nil {
        throw Self.invalid
      }
      let allowSVG = optionalBoolean(payload["allowSVG"]) == true
      if payload["allowSVG"] != nil && optionalBoolean(payload["allowSVG"]) == nil {
        throw Self.invalid
      }
      let staged = try await Task.detached(priority: .userInitiated) {
        try BrowserWorkbenchImageUpload.stage(name: name, encoded: data, allowSVG: allowSVG)
      }.value
      defer {
        BrowserWorkbenchImageUpload.removeStagingDirectory(staged.deletingLastPathComponent())
      }
      try requireActiveSite(store)
      try requireEnabled("images")
      try requireWritable(store)
      guard store.activeProfile == profile else { throw Self.conflict }
      guard try BrowserMediaScope(root: root, profile: profile) == scope else {
        throw BrowserMediaScope.changed
      }
      let blocked = blockedMediaPaths(store: store, profile: profile, scope: scope.token)
      let target = folder + "/" + staged.lastPathComponent
      if !autoRename {
        guard !blocked.contains(target.lowercased()) else { throw BrowserMediaFiles.unavailable }
      }
      // The final creation runs under the same site check and main actor turn.
      let finalName = try BrowserMediaFiles.importFile(
        staged, to: folder, root: root, assetRoot: catalog.assetRootPath, scope: scope,
        autoRename: autoRename, blockedPaths: blocked)
      return ["path": folder + "/" + finalName, "name": finalName]
    default:
      throw BrowserWorkbenchFailure(status: 404, message: "没有这个图片操作。")
    }
  }

  private func currentMediaInventory(_ profile: SiteProfile) throws -> RepositoryImageInventory {
    guard let mediaInventory, mediaInventory.profile == profile else {
      throw BrowserWorkbenchFailure(status: 409, message: "请刷新当前站点的图片列表。")
    }
    return mediaInventory.value
  }

  func previewAttachment(_ payload: [String: Any], store: WorkbenchStore) async throws -> [String:
    Any]
  {
    let profile = store.activeProfile
    func attachment() throws -> DraftAttachment {
      try requireActiveSite(store)
      try requireEnabled("writing")
      try requireEnabled("images")
      guard store.activeProfile == profile else { throw Self.conflict }
      let draft = try matchingDraft(payload, store: store, includeLocal: allowsLocalDraft(payload))
      guard let attachmentID = payload["attachmentID"] as? String,
        let item = draft.attachments.first(where: { $0.id.uuidString == attachmentID }),
        BrowserMediaFiles.publicPath(item.repositoryPath),
        !blockedMediaPaths(store: store, profile: profile, scope: profile.id.uuidString).contains(
          item.repositoryPath.lowercased())
      else { throw BrowserMediaFiles.unavailable }
      return item
    }
    let item = try attachment()
    guard let path = item.sourceFilePath, path.hasPrefix("/") else {
      throw BrowserMediaFiles.unavailable
    }
    // Only the attachment selected from the authorized draft determines which file Mac reads.
    let file = URL(fileURLWithPath: path)
    let preview = try await Task.detached(priority: .utility) {
      try BrowserMediaFiles.previewMedia(
        path: file.lastPathComponent, root: file.deletingLastPathComponent(), thumbnail: false)
    }.value
    guard try attachment() == item else { throw Self.conflict }
    return ["mimeType": preview.mimeType, "image": preview.data.base64EncodedString()]
  }

  func blockedMediaPaths(store: WorkbenchStore, profile: SiteProfile, scope: String) -> Set<
    String
  > {
    mediaPrivacy.blockedPaths(store: store, profile: profile, scope: scope) { draft in
      !draft.belongs(toSiteProfileID: profile.id) || self.isPrivate(draft, profile: profile)
        || profile.isPrivateContentPath(profile.markdownPath(for: draft).lowercased())
    }
  }
}

/// A gallery page requests many thumbnails. Invalidate the shared classification synchronously
/// when draft, history, or recycle collections change. Pending editor bodies are checked separately
/// because they can change ahead of the durable document store.
@MainActor
final class BrowserMediaPrivacy {
  private struct Snapshot {
    let profile: SiteProfile
    let sharedProfiles: [UUID: SiteProfile]
    let scope: String
    let privateIDs: Set<UUID>
    let buffers: [UUID: DraftBodyEditorBuffer]
    let paths: Set<String>
  }

  private weak var observedDocuments: DocumentStore?
  private var observation: AnyCancellable?
  private var last: Snapshot?
  private var expiry: Task<Void, Never>?

  func blockedPaths(
    store: WorkbenchStore, profile: SiteProfile, scope: String, isPrivate: (ArticleDraft) -> Bool
  ) -> Set<String> {
    let documents = store.publishingStore.documents
    if observedDocuments !== documents {
      last = nil
      observedDocuments = documents
      observation = documents.objectWillChange.sink { [weak self] _ in self?.last = nil }
    }
    let buffers = store.publishingStore.draftBodyEditorBuffers
    let activeRoot = profile.localRepositoryRootURL?.resolvingSymlinksInPath().standardizedFileURL
    var sharedProfiles = [profile.id: profile]
    if let activeRoot {
      for candidate in store.profiles where candidate.id != profile.id {
        if candidate.localRepositoryRootURL?.resolvingSymlinksInPath().standardizedFileURL
          == activeRoot
        {
          sharedProfiles[candidate.id] = candidate
        }
      }
    }
    if let last, last.profile == profile, last.scope == scope,
      last.sharedProfiles == sharedProfiles,
      last.buffers == buffers.filter({ last.privateIDs.contains($0.key) })
    {
      return last.paths
    }
    let current = store.drafts.filter { sharedProfiles[$0.siteProfileID] != nil }
    let history = store.draftVersions.map(\.draft).filter {
      sharedProfiles[$0.siteProfileID] != nil
    }
    let recycled = store.recycledDrafts.map(\.draft).filter {
      sharedProfiles[$0.siteProfileID] != nil
    }
    let drafts = current + history + recycled
    let privateIDs = Set(drafts.filter(isPrivate).map(\.id))
    let importer = LocalContentImportService(isContentIndexEnabled: false)
    var paths = Set<String>()
    func addReferences(body: String, repositoryPath: String?, assetRoot: String) {
      let parent = repositoryPath.map { ($0 as NSString).deletingLastPathComponent } ?? ""
      let rawReferences =
        importer.markdownImageReferences(in: body).map(\.path)
        + JinfangGalleryDocument(source: body).images.map(\.source)
        + MarkdownImageSource.occurrences(in: body).map(\.image.reference)
        + Self.htmlImageSources(in: body)
      for reference in rawReferences {
        let raw = importer.imageFilePathComponent(reference)
        for spelling in Set([raw, raw.removingPercentEncoding ?? raw]) {
          let relative = spelling.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
          paths.insert(relative.lowercased())
          if let rooted = importer.resolvedRepositoryRelativePath(
            baseDirectory: assetRoot, relativePath: relative)
          {
            paths.insert(rooted.lowercased())
          }
          if !spelling.hasPrefix("/"),
            let sibling = importer.resolvedRepositoryRelativePath(
              baseDirectory: parent, relativePath: relative)
          {
            paths.insert(sibling.lowercased())
          }
        }
      }
    }
    for draft in drafts where privateIDs.contains(draft.id) {
      for attachment in draft.attachments {
        paths.insert(attachment.repositoryPath.normalizedRelativePath().lowercased())
      }
      if !draft.bodyMarkdown.isEmpty {
        addReferences(
          body: draft.bodyMarkdown, repositoryPath: draft.repositoryPath,
          assetRoot: sharedProfiles[draft.siteProfileID]?.assetRoot ?? profile.assetRoot)
      }
    }
    let privateBuffers = buffers.filter { privateIDs.contains($0.key) }
    for draft in current where privateIDs.contains(draft.id) {
      if let live = privateBuffers[draft.id]?.bodyMarkdown, !live.isEmpty,
        live != draft.bodyMarkdown
      {
        addReferences(
          body: live, repositoryPath: draft.repositoryPath,
          assetRoot: sharedProfiles[draft.siteProfileID]?.assetRoot ?? profile.assetRoot)
      }
    }
    expiry?.cancel()
    last = nil
    if privateBuffers.count <= 512, paths.count <= 32_768,
      privateBuffers.values.reduce(0, { $0 + $1.bodyMarkdown.utf8.count }) <= 8 * 1024 * 1024
    {
      last = Snapshot(
        profile: profile, sharedProfiles: sharedProfiles, scope: scope, privateIDs: privateIDs,
        buffers: privateBuffers,
        paths: paths)
      expiry = Task { [weak self] in
        do { try await Task.sleep(for: .seconds(30)) } catch { return }
        self?.last = nil
      }
    }
    return paths
  }

  private static func htmlImageSources(in body: String) -> [String] {
    guard body.contains("<") else { return [] }
    return body.matches(of: #/(?i)<img\b[^>]*?\bsrc\s*=\s*(?:"([^"]+)"|'([^']+)')/#)
      .compactMap { match in
        let raw = (match.output.1 ?? match.output.2).map(String.init)
        return raw.map { $0.contains("&") ? MarkdownImageSource.unescapeHTML($0) : $0 }
      }
  }
}

struct BrowserMediaScope: Equatable {
  let rootIdentity: LocalPublishRepositoryIdentity
  let assetIdentity: LocalPublishRepositoryIdentity?
  let token: String

  static var changed: BrowserWorkbenchFailure {
    BrowserWorkbenchFailure(status: 409, message: "Mac 的图片目录已更改，请刷新图片列表。")
  }

  init(root: URL, profile: SiteProfile) throws {
    do {
      rootIdentity = try LocalPublishRepositoryIdentity(rootURL: root, fileManager: .default)
      let asset = root.appendingPathComponent(profile.assetRoot)
      if FileManager.default.fileExists(atPath: asset.path) {
        assetIdentity = try LocalPublishRepositoryIdentity(rootURL: asset, fileManager: .default)
      } else {
        assetIdentity = nil
      }
    } catch {
      throw Self.changed
    }
    let parts = [
      profile.id.uuidString, root.path, profile.assetRoot, String(rootIdentity.device),
      String(rootIdentity.inode), assetIdentity.map { String($0.device) } ?? "",
      assetIdentity.map { String($0.inode) } ?? "",
    ]
    token = ArticleDraft.repositoryDocumentDigest(parts.joined(separator: "\u{0}"))
  }

  static func matches(_ fd: Int32, _ identity: LocalPublishRepositoryIdentity) -> Bool {
    var info = stat()
    return Darwin.fstat(fd, &info) == 0 && UInt64(bitPattern: Int64(info.st_dev)) == identity.device
      && UInt64(info.st_ino) == identity.inode
  }
}

enum BrowserMediaFiles {
  static let rasterExtensions: Set<String> = ImageFileSupport.supportedExtensions.subtracting([
    "svg"
  ])
  static var unavailable: BrowserWorkbenchFailure {
    BrowserWorkbenchFailure(status: 404, message: "当前图片不可用，请刷新列表。")
  }

  static func publicPath(_ path: String) -> Bool {
    let components = path.split(separator: "/", omittingEmptySubsequences: false)
    return !components.isEmpty && !path.contains("\\") && !path.contains(":")
      && path.rangeOfCharacter(from: .controlCharacters) == nil
      && components.allSatisfy {
        !$0.isEmpty && !$0.hasPrefix(".") && $0.lowercased() != SiteProfile.privateContentRoot
      }
  }

  static func importFile(
    _ staged: URL, to folder: String, root: URL, assetRoot: String, scope: BrowserMediaScope,
    autoRename: Bool = false, blockedPaths: Set<String> = []
  ) throws -> String {
    let failure = BrowserWorkbenchFailure(status: 409, message: "Mac 无法写入所选图片目录，请刷新后重试。")
    var parent = Darwin.open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard parent >= 0 else { throw failure }
    defer { Darwin.close(parent) }
    guard BrowserMediaScope.matches(parent, scope.rootIdentity) else {
      throw BrowserMediaScope.changed
    }
    let assetDepth = assetRoot.split(separator: "/").count
    for (index, component) in folder.split(separator: "/").map(String.init).enumerated() {
      var created = false
      if folder == assetRoot, scope.assetIdentity == nil {
        created = Darwin.mkdirat(parent, component, 0o755) == 0
        if !created && errno != EEXIST { throw failure }
      }
      let next = Darwin.openat(parent, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
      guard next >= 0 else { throw failure }
      Darwin.close(parent)
      parent = next
      if index + 1 == assetDepth {
        if let expected = scope.assetIdentity {
          guard BrowserMediaScope.matches(parent, expected) else { throw BrowserMediaScope.changed }
        } else if !created {
          throw BrowserMediaScope.changed
        }
      }
    }
    let temporary = ".repopress-image-" + UUID().uuidString
    let file = Darwin.openat(
      parent, temporary, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o644)
    guard file >= 0 else { throw failure }
    defer { Darwin.unlinkat(parent, temporary, 0) }
    let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
    do {
      try handle.write(contentsOf: Data(contentsOf: staged))
      try handle.synchronize()
      try handle.close()
    } catch { throw failure }
    return try renameIntoTargetDirectory(
      parentFD: parent,
      temporaryName: temporary,
      desiredFilename: staged.lastPathComponent,
      folder: folder,
      autoRename: autoRename,
      blockedPaths: blockedPaths)
  }
}
