import CryptoKit
import Darwin
import Foundation
import PublishingCoreSupport
import PublishingDomainContracts

public enum RepositoryImageInventoryError: LocalizedError, Equatable {
  case repositoryUnavailable
  case unsafeAssetRoot
  case assetDirectoryUnavailable(String)
  case invalidRepositoryPath
  case pathOutsideAssetRoot
  case unsupportedImageFormat
  case imageFileUnavailable(String)

  public var errorDescription: String? {
    switch self {
    case .repositoryUnavailable:
      CoreL10n.text("请先在“仓库与发布”中选择本地仓库。")
    case .unsafeAssetRoot:
      CoreL10n.text("图片目录路径不安全，请在设置中重新配置。")
    case .assetDirectoryUnavailable(let path):
      CoreL10n.format("找不到仓库图片目录：%@", path)
    case .invalidRepositoryPath:
      CoreL10n.text("仓库图片路径无效。")
    case .pathOutsideAssetRoot:
      CoreL10n.text("只能管理仓库图片目录内的文件。")
    case .unsupportedImageFormat:
      CoreL10n.text("该文件不是受支持的图片格式。")
    case .imageFileUnavailable(let path):
      CoreL10n.format("图片文件不存在或无法读取：%@", path)
    }
  }
}

public struct RepositoryImageInventoryService: Sendable {
  public static let maximumAssetCount = 5_000
  public static let maximumDirectoryCount = 5_000

  public init() {}

  public func inventoryAsync(
    drafts: [ArticleDraft],
    profile: SiteProfile
  ) async throws -> RepositoryImageInventory {
    let task = Task.detached(priority: .utility) {
      try self.inventory(drafts: drafts, profile: profile)
    }
    let result = try await withTaskCancellationHandler {
      try await task.value
    } onCancel: {
      task.cancel()
    }
    try Task.checkCancellation()
    return result
  }

  public func inventory(
    drafts: [ArticleDraft],
    profile: SiteProfile
  ) throws -> RepositoryImageInventory {
    guard
      let inventory = try profile.withLocalRepositoryRootAccess({ rootURL in
        try inventory(drafts: drafts, profile: profile, rootURL: rootURL)
      })
    else {
      throw RepositoryImageInventoryError.repositoryUnavailable
    }
    return inventory
  }

  public func validatedAssetLocation(
    profile: SiteProfile,
    repositoryPath: String
  ) throws -> RepositoryImageAssetLocation {
    guard
      let location = try profile.withLocalRepositoryRootAccess({ rootURL in
        try validatedAssetLocation(
          rootURL: rootURL,
          assetRoot: profile.assetRoot,
          repositoryPath: repositoryPath
        )
      })
    else {
      throw RepositoryImageInventoryError.repositoryUnavailable
    }
    return location
  }

  static func repositoryAttachment(
    location: RepositoryImageAssetLocation, profile: SiteProfile, draft: ArticleDraft
  ) -> DraftAttachment {
    let filename = URL(fileURLWithPath: location.repositoryPath).lastPathComponent
    let sourceURL = URL(fileURLWithPath: location.absoluteFilePath)
    let assetRoot = profile.assetRoot.normalizedRelativePath()
    let publicPath: String
    if location.repositoryPath.hasPrefix(assetRoot + "/") {
      publicPath = "/" + String(location.repositoryPath.dropFirst(assetRoot.count + 1))
    } else {
      publicPath = profile.publicImagePath(filename: filename, draft: draft)
    }
    let altText = URL(fileURLWithPath: filename)
      .deletingPathExtension()
      .lastPathComponent
      .replacingOccurrences(of: "-", with: " ")
      .replacingOccurrences(of: "_", with: " ")
      .trimmedForPublishing
    return DraftAttachment(
      originalFilename: filename,
      relativePublishPath: publicPath,
      repositoryPath: location.repositoryPath,
      altText: altText,
      byteSize: location.byteSize,
      sourceFilePath: sourceURL.path
    )
  }

  private func inventory(
    drafts: [ArticleDraft],
    profile: SiteProfile,
    rootURL: URL
  ) throws -> RepositoryImageInventory {
    try Task.checkCancellation()
    let canonicalRoot = rootURL.standardizedFileURL.resolvingSymlinksInPath()
    let normalizedAssetRoot = try normalizedAssetRoot(profile.assetRoot)
    let requestedAssetURL =
      canonicalRoot
      .appendingPathComponent(normalizedAssetRoot, isDirectory: true)
      .standardizedFileURL
    let canonicalAssetURL = requestedAssetURL.standardizedFileURL.resolvingSymlinksInPath()
    guard canonicalAssetURL.path == requestedAssetURL.path,
      isDescendantOrSame(canonicalAssetURL, root: canonicalRoot)
    else {
      throw RepositoryImageInventoryError.unsafeAssetRoot
    }

    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: canonicalAssetURL.path, isDirectory: &isDirectory),
      isDirectory.boolValue
    else {
      throw RepositoryImageInventoryError.assetDirectoryUnavailable(normalizedAssetRoot)
    }

    let references = try referencesByRepositoryPath(drafts: drafts)
    let keys: Set<URLResourceKey> = [
      .isRegularFileKey,
      .isDirectoryKey,
      .isSymbolicLinkKey,
      .fileSizeKey,
      .contentModificationDateKey,
    ]
    guard
      let enumerator = FileManager.default.enumerator(
        at: canonicalAssetURL,
        includingPropertiesForKeys: Array(keys),
        options: [.skipsHiddenFiles, .skipsPackageDescendants]
      )
    else {
      throw RepositoryImageInventoryError.assetDirectoryUnavailable(normalizedAssetRoot)
    }

    var assets: [RepositoryImageAsset] = []
    var directoryPaths = [normalizedAssetRoot]
    var wasTruncated = false
    for case let fileURL as URL in enumerator {
      try Task.checkCancellation()
      let values = try? fileURL.resourceValues(forKeys: keys)
      if values?.isSymbolicLink == true {
        if values?.isDirectory == true {
          enumerator.skipDescendants()
        }
        continue
      }
      if values?.isDirectory == true {
        let canonicalDirectory = fileURL.standardizedFileURL.resolvingSymlinksInPath()
        guard canonicalDirectory.path == fileURL.standardizedFileURL.path,
          isDescendantOrSame(canonicalDirectory, root: canonicalAssetURL),
          let path = relativePath(of: canonicalDirectory, root: canonicalRoot)
        else {
          enumerator.skipDescendants()
          continue
        }
        guard directoryPaths.count < Self.maximumDirectoryCount else {
          wasTruncated = true
          break
        }
        directoryPaths.append(path.normalizedRelativePath())
        continue
      }
      guard values?.isRegularFile == true,
        ImageFileSupport.isSupportedImageURL(fileURL)
      else {
        continue
      }

      let canonicalFileURL = fileURL.standardizedFileURL.resolvingSymlinksInPath()
      guard isDescendantOrSame(canonicalFileURL, root: canonicalAssetURL),
        isDescendantOrSame(canonicalFileURL, root: canonicalRoot),
        let repositoryPath = relativePath(of: canonicalFileURL, root: canonicalRoot)
      else {
        continue
      }

      if assets.count >= Self.maximumAssetCount {
        wasTruncated = true
        break
      }
      let normalizedPath = repositoryPath.normalizedRelativePath()
      assets.append(
        RepositoryImageAsset(
          repositoryPath: normalizedPath,
          absoluteFilePath: canonicalFileURL.path,
          filename: canonicalFileURL.lastPathComponent,
          fileExtension: canonicalFileURL.pathExtension.uppercased(),
          byteSize: Int64(values?.fileSize ?? 0),
          modifiedAt: values?.contentModificationDate,
          references: references[normalizedPath] ?? []
        )
      )
    }

    assets.sort {
      $0.repositoryPath.localizedStandardCompare($1.repositoryPath) == .orderedAscending
    }
    return RepositoryImageInventory(
      profileID: profile.id,
      repositoryRootPath: canonicalRoot.path,
      assetRootPath: normalizedAssetRoot,
      assets: assets,
      directoryPaths: directoryPaths.sorted {
        $0.localizedStandardCompare($1) == .orderedAscending
      },
      wasTruncated: wasTruncated
    )
  }

  private func validatedAssetLocation(
    rootURL: URL,
    assetRoot: String,
    repositoryPath: String
  ) throws -> RepositoryImageAssetLocation {
    let canonicalRoot = rootURL.standardizedFileURL.resolvingSymlinksInPath()
    let normalizedAssetRoot = try normalizedAssetRoot(assetRoot)
    let normalizedPath = try normalizedRepositoryPath(repositoryPath)
    guard
      normalizedPath == normalizedAssetRoot
        || normalizedPath.hasPrefix(normalizedAssetRoot + "/")
    else {
      throw RepositoryImageInventoryError.pathOutsideAssetRoot
    }
    guard ImageFileSupport.isSupportedImagePath(normalizedPath) else {
      throw RepositoryImageInventoryError.unsupportedImageFormat
    }

    let canonicalAssetURL =
      canonicalRoot
      .appendingPathComponent(normalizedAssetRoot, isDirectory: true)
      .standardizedFileURL
      .resolvingSymlinksInPath()
    let requestedAssetURL =
      canonicalRoot
      .appendingPathComponent(normalizedAssetRoot, isDirectory: true)
      .standardizedFileURL
    let candidateURL =
      canonicalRoot
      .appendingPathComponent(normalizedPath)
      .standardizedFileURL
      .resolvingSymlinksInPath()
    guard canonicalAssetURL.path == requestedAssetURL.path,
      isDescendantOrSame(canonicalAssetURL, root: canonicalRoot),
      isDescendantOrSame(candidateURL, root: canonicalAssetURL),
      isDescendantOrSame(candidateURL, root: canonicalRoot)
    else {
      throw RepositoryImageInventoryError.pathOutsideAssetRoot
    }

    let values = try? candidateURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
    guard values?.isRegularFile == true else {
      throw RepositoryImageInventoryError.imageFileUnavailable(normalizedPath)
    }
    return RepositoryImageAssetLocation(
      repositoryPath: normalizedPath,
      absoluteFilePath: candidateURL.path,
      byteSize: Int64(values?.fileSize ?? 0)
    )
  }

  private func referencesByRepositoryPath(
    drafts: [ArticleDraft]
  ) throws -> [String: [RepositoryImageReference]] {
    var output: [String: [RepositoryImageReference]] = [:]
    for draft in drafts {
      try Task.checkCancellation()
      let title = draft.title.trimmedForPublishing.nilIfEmpty ?? CoreL10n.text("未命名文章")
      for attachment in draft.attachments where attachment.mediaKind == .image {
        try Task.checkCancellation()
        let path = attachment.repositoryPath.normalizedRelativePath()
        guard !path.isEmpty else { continue }
        let reference = RepositoryImageReference(
          draftID: draft.id,
          draftTitle: title,
          isCover: draft.coverAttachmentID == attachment.id
        )
        var pathReferences = output[path] ?? []
        if let existingIndex = pathReferences.firstIndex(where: { $0.draftID == draft.id }) {
          if reference.isCover, !pathReferences[existingIndex].isCover {
            pathReferences[existingIndex] = reference
          }
        } else {
          pathReferences.append(reference)
        }
        output[path] = pathReferences
      }
    }
    for key in Array(output.keys) {
      output[key]?.sort {
        $0.draftTitle.localizedStandardCompare($1.draftTitle) == .orderedAscending
      }
    }
    return output
  }

  private func normalizedAssetRoot(_ path: String) throws -> String {
    let normalized = try normalizedRepositoryPath(path)
    guard !normalized.isEmpty else {
      throw RepositoryImageInventoryError.unsafeAssetRoot
    }
    return normalized
  }

  private func normalizedRepositoryPath(_ path: String) throws -> String {
    let trimmed = path.trimmedForPublishing.replacingOccurrences(of: "\\", with: "/")
    let components = trimmed.split(separator: "/", omittingEmptySubsequences: false)
    guard !trimmed.isEmpty,
      !trimmed.hasPrefix("/"),
      !components.contains(where: { $0 == ".." })
    else {
      throw RepositoryImageInventoryError.invalidRepositoryPath
    }
    let normalized = trimmed.normalizedRelativePath()
    guard !normalized.isEmpty else {
      throw RepositoryImageInventoryError.invalidRepositoryPath
    }
    return normalized
  }

  private func isDescendantOrSame(_ candidate: URL, root: URL) -> Bool {
    let rootPath = root.path.hasSuffix("/") ? root.path : root.path + "/"
    return candidate.path == root.path || candidate.path.hasPrefix(rootPath)
  }

  private func relativePath(of candidate: URL, root: URL) -> String? {
    let rootPath = root.path.hasSuffix("/") ? root.path : root.path + "/"
    guard candidate.path.hasPrefix(rootPath) else { return nil }
    return String(candidate.path.dropFirst(rootPath.count))
  }
}

extension RepositoryImageInventoryService {
  package func duplicateReportAsync(
    inventory: RepositoryImageInventory, visiblePaths: Set<String>, profile: SiteProfile,
    verifyBytes: Bool = false
  ) async throws -> RepositoryImageDuplicateReport {
    let task = Task.detached(priority: .utility) {
      try self.duplicateReport(
        inventory: inventory, visiblePaths: visiblePaths, profile: profile, verifyBytes: verifyBytes
      )
    }
    let report = try await withTaskCancellationHandler {
      try await task.value
    } onCancel: {
      task.cancel()
    }
    try Task.checkCancellation()
    return report
  }

  func duplicateReport(
    inventory: RepositoryImageInventory, visiblePaths: Set<String>, profile: SiteProfile,
    verifyBytes: Bool = false,
    checkCancellation: () throws -> Void = { try Task.checkCancellation() }
  ) throws -> RepositoryImageDuplicateReport {
    try checkCancellation()
    let assetRoot = try normalizedAssetRoot(profile.assetRoot)
    guard inventory.profileID == profile.id, inventory.assetRootPath == assetRoot,
      inventory.assets.count <= Self.maximumAssetCount,
      visiblePaths.count <= Self.maximumAssetCount
    else { throw RepositoryImageInventoryError.pathOutsideAssetRoot }
    guard
      let report = try profile.withLocalRepositoryRootAccess({ url in
        // Foundation may shorten /private/var to /var. Compare the inventory's
        // display path but use the physical path when opening without symlinks.
        let root = AssetResourceManagerService().canonicalFileURL(url)
        let displayRoot = root.standardizedFileURL.resolvingSymlinksInPath()
        guard displayRoot.path == inventory.repositoryRootPath else {
          throw RepositoryImageInventoryError.pathOutsideAssetRoot
        }
        let directory = Darwin.open(root.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY)
        guard directory >= 0 else { throw RepositoryImageInventoryError.repositoryUnavailable }
        defer { Darwin.close(directory) }
        return try compareFiles(
          inventory: inventory, visiblePaths: visiblePaths, directory: directory,
          verifyBytes: verifyBytes, checkCancellation: checkCancellation)
      })
    else { throw RepositoryImageInventoryError.repositoryUnavailable }
    return report
  }

  private func compareFiles(
    inventory: RepositoryImageInventory, visiblePaths: Set<String>, directory: Int32,
    verifyBytes: Bool,
    checkCancellation: () throws -> Void
  ) throws -> RepositoryImageDuplicateReport {
    var bySize: [Int64: [RepositoryImageAsset]] = [:]
    var remaining = visiblePaths
    let root = URL(fileURLWithPath: inventory.repositoryRootPath, isDirectory: true)
    for asset in inventory.assets {
      try checkCancellation()
      let path = asset.repositoryPath
      guard remaining.contains(path), path.hasPrefix(inventory.assetRootPath + "/"),
        !path.contains("\0"), asset.byteSize > 0,
        asset.byteSize <= Int64.max / Int64(Self.maximumAssetCount),
        ImageFileSupport.isSupportedImagePath(path),
        root.appendingPathComponent(path).path == asset.absoluteFilePath
      else { continue }
      do {
        guard try normalizedRepositoryPath(path) == path else { continue }
      } catch { continue }
      remaining.remove(path)
      bySize[asset.byteSize, default: []].append(asset)
    }

    var skipped = remaining.count
    var groups: [RepositoryImageDuplicateReport.Group] = []
    var buffer = Data(count: 64 * 1_024)
    for files in bySize.values where files.count > 1 {
      var matches: [Data: [(RepositoryImageAsset, FileStamp)]] = [:]
      for file in files {
        try checkCancellation()
        guard
          let (fingerprint, stamp) = try digest(
            of: file, directory: directory, buffer: &buffer, checkCancellation: checkCancellation)
        else {
          skipped += 1
          continue
        }
        matches[fingerprint, default: []].append((file, stamp))
      }
      for (fingerprint, copies) in matches where copies.count > 1 {
        if verifyBytes {
          try verifyIdenticalCopies(copies, directory: directory)
        }
        // The earlier file may have moved or changed while later files were read.
        let current = try copies.compactMap { file, stamp -> RepositoryImageAsset? in
          try checkCancellation()
          let descriptor = openImage(file, directory: directory)
          guard descriptor >= 0 else { return nil }
          defer { Darwin.close(descriptor) }
          return FileStamp(descriptor, file: file) == stamp ? file : nil
        }.sorted { $0.repositoryPath < $1.repositoryPath }
        skipped += copies.count - current.count
        if current.count > 1, let first = current.first {
          groups.append(
            .init(first: first, others: Array(current.dropFirst()), fingerprint: fingerprint))
        }
      }
    }
    try checkCancellation()
    groups.sort {
      $0.extraBytes == $1.extraBytes ? $0.id < $1.id : $0.extraBytes > $1.extraBytes
    }
    return RepositoryImageDuplicateReport(
      groups: groups, skippedCount: skipped, wasTruncated: inventory.wasTruncated)
  }

  private struct FileStamp: Equatable {
    let device: dev_t
    let inode: ino_t
    let modified: (Int, Int)
    let changed: (Int, Int)

    init?(_ descriptor: Int32, file: RepositoryImageAsset) {
      var info = stat()
      guard Darwin.fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
        info.st_nlink == 1, info.st_size == file.byteSize
      else { return nil }
      let date = info.st_mtimespec
      if let expected = file.modifiedAt {
        let time = Double(date.tv_sec) + Double(date.tv_nsec) / 1_000_000_000
        guard abs(expected.timeIntervalSince1970 - time) < 0.001 else { return nil }
      }
      device = info.st_dev
      inode = info.st_ino
      modified = (date.tv_sec, date.tv_nsec)
      changed = (info.st_ctimespec.tv_sec, info.st_ctimespec.tv_nsec)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
      lhs.device == rhs.device && lhs.inode == rhs.inode
        && lhs.modified == rhs.modified && lhs.changed == rhs.changed
    }
  }

  private func openImage(_ asset: RepositoryImageAsset, directory: Int32) -> Int32 {
    // Reject links in every component, including directories replaced since the inventory scan.
    Darwin.openat(
      directory, asset.repositoryPath, O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
  }

  /// Before changing a reference, compare the actual bytes as well as the
  /// original scan digest. The caller checks every file stamp again afterward.
  private func verifyIdenticalCopies(
    _ copies: [(RepositoryImageAsset, FileStamp)], directory: Int32
  ) throws {
    guard let (first, stamp) = copies.first else { return }
    let original = openImage(first, directory: directory)
    guard original >= 0 else { throw RepositoryImageInventoryError.repositoryUnavailable }
    let left = FileHandle(fileDescriptor: original, closeOnDealloc: true)
    guard FileStamp(original, file: first) == stamp else {
      throw RepositoryImageInventoryError.imageFileUnavailable(first.filename)
    }
    for (file, expected) in copies.dropFirst() {
      try Task.checkCancellation()
      let descriptor = openImage(file, directory: directory)
      guard descriptor >= 0 else { throw RepositoryImageInventoryError.repositoryUnavailable }
      let right = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
      guard FileStamp(descriptor, file: file) == expected else {
        throw RepositoryImageInventoryError.imageFileUnavailable(file.filename)
      }
      try left.seek(toOffset: 0)
      var remaining = first.byteSize
      while remaining > 0 {
        try Task.checkCancellation()
        let count = min(64 * 1024, Int(remaining))
        guard let bytes = try left.read(upToCount: count), bytes.count == count,
          try right.read(upToCount: count) == bytes
        else { throw RepositoryImageInventoryError.imageFileUnavailable(file.filename) }
        remaining -= Int64(count)
      }
    }
  }

  private func digest(
    of file: RepositoryImageAsset, directory: Int32, buffer: inout Data,
    checkCancellation: () throws -> Void
  ) throws -> (Data, FileStamp)? {
    let descriptor = openImage(file, directory: directory)
    guard descriptor >= 0 else { return nil }
    defer { Darwin.close(descriptor) }
    guard let before = FileStamp(descriptor, file: file) else { return nil }
    var unread = file.byteSize
    var hash = SHA256()
    while unread > 0 {
      try checkCancellation()
      let count = buffer.withUnsafeMutableBytes { chunk in
        Darwin.read(descriptor, chunk.baseAddress, min(chunk.count, Int(unread)))
      }
      if count < 0, errno == EINTR { continue }
      guard count > 0 else { return nil }
      hash.update(data: buffer.prefix(count))
      unread -= Int64(count)
    }
    guard FileStamp(descriptor, file: file) == before else { return nil }
    return (Data(hash.finalize()), before)
  }
}
