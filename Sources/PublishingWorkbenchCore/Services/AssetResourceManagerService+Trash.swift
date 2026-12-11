import Darwin
import Foundation

extension AssetResourceManagerService {
  func moveOrphanedAssetsToTrash(
    repositoryRootURL: URL,
    assetRoot: String,
    profileID: UUID,
    items: [AssetResourceItem],
    reviewedReport: AssetResourceScanReport?,
    trashDirectory: URL? = nil
  ) throws -> AssetResourceCleanupResult {
    let root = canonicalFileURL(repositoryRootURL)
    let rootDescriptor = try openCleanupDirectory(root.path, relativeTo: AT_FDCWD)
    defer { Darwin.close(rootDescriptor) }
    try validateOrphanedAssetsForCleanup(
      repositoryRootURL: root, assetRoot: assetRoot,
      profileID: profileID, items: items, reviewedReport: reviewedReport
    )
    let validated = try makePathValidator(
      repositoryRootURL: root,
      assetRoot: assetRoot
    )
    var moved: [String] = []
    var needsReview: [String] = []
    var failed: [String] = []

    for item in items {
      try Task.checkCancellation()
      guard item.isOrphaned else {
        failed.append(item.repositoryPath)
        continue
      }
      do {
        _ = try validated(item)
        try moveReviewedAsset(item, from: rootDescriptor, to: trashDirectory)
        moved.append(item.repositoryPath)
      } catch AssetResourceManagerError.cleanupReviewChanged {
        needsReview.append(item.repositoryPath)
      } catch {
        failed.append(item.repositoryPath)
      }
    }

    return AssetResourceCleanupResult(
      movedToTrashPaths: moved,
      needsReviewPaths: needsReview,
      failedPaths: failed
    )
  }

  private func openCleanupDirectory(_ path: String, relativeTo start: Int32) throws -> Int32 {
    let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
    var directory = start == AT_FDCWD ? Darwin.open("/", flags) : Darwin.openat(start, ".", flags)
    guard directory >= 0 else { throw AssetResourceManagerError.cleanupReviewChanged }
    for component in path.split(separator: "/") {
      let next = String(component).withCString { Darwin.openat(directory, $0, flags) }
      Darwin.close(directory)
      guard next >= 0 else { throw AssetResourceManagerError.cleanupReviewChanged }
      directory = next
    }
    return directory
  }

  private func moveReviewedAsset(
    _ item: AssetResourceItem, from root: Int32, to trash: URL?
  ) throws {
    let components = try normalizedRelativePath(item.repositoryPath).split(separator: "/")
    guard let leaf = components.last else { throw AssetResourceManagerError.cleanupReviewChanged }
    let name = String(leaf)
    let parent = try openCleanupDirectory(
      components.dropLast().joined(separator: "/"), relativeTo: root)
    defer { Darwin.close(parent) }
    let file = name.withCString {
      Darwin.openat(parent, $0, O_EVTONLY | O_NOFOLLOW | O_CLOEXEC)
    }
    guard file >= 0 else { throw AssetResourceManagerError.cleanupReviewChanged }
    defer { Darwin.close(file) }
    var reviewed = stat()
    guard Darwin.fstat(file, &reviewed) == 0,
      reviewed.st_mode & S_IFMT == S_IFREG,
      reviewed.st_size == item.byteSize
    else { throw AssetResourceManagerError.cleanupReviewChanged }
    if let expected = item.modifiedAt {
      let actual =
        Double(reviewed.st_mtimespec.tv_sec)
        + Double(reviewed.st_mtimespec.tv_nsec) / 1_000_000_000
      guard abs(expected.timeIntervalSince1970 - actual) < 0.001 else {
        throw AssetResourceManagerError.cleanupReviewChanged
      }
    }
    let destination = try openTrashDirectory(for: file, device: reviewed.st_dev, override: trash)
    defer { Darwin.close(destination) }

    func rename(_ old: String, from source: Int32, to new: String, at target: Int32) -> Int32 {
      old.withCString { oldPath in
        new.withCString { newPath in
          Darwin.renameatx_np(source, oldPath, target, newPath, UInt32(RENAME_EXCL))
        }
      }
    }
    var trashName = name
    if rename(name, from: parent, to: trashName, at: destination) != 0 {
      guard errno == EEXIST else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
      let suffix = UUID().uuidString
      trashName = name.utf8.count <= 218 ? "\(suffix)-\(name)" : suffix
      guard rename(name, from: parent, to: trashName, at: destination) == 0 else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
      }
    }

    var moved = stat()
    let inspected = trashName.withCString {
      Darwin.fstatat(destination, $0, &moved, AT_SYMLINK_NOFOLLOW)
    }
    guard inspected == 0, moved.st_dev == reviewed.st_dev, moved.st_ino == reviewed.st_ino else {
      // Keep both entries if a concurrent rename already filled the source name.
      _ = rename(trashName, from: destination, to: name, at: parent)
      throw AssetResourceManagerError.cleanupReviewChanged
    }
  }

  private func openTrashDirectory(for file: Int32, device: dev_t, override: URL?) throws -> Int32 {
    func openIfSuitable(_ url: URL) -> Int32? {
      let descriptor: Int32
      do {
        descriptor = try openCleanupDirectory(url.path, relativeTo: AT_FDCWD)
      } catch {
        return nil
      }
      var state = stat()
      if Darwin.fstat(descriptor, &state) == 0, state.st_dev == device,
        state.st_uid == geteuid(), state.st_mode & 0o022 == 0
      {
        return descriptor
      }
      Darwin.close(descriptor)
      return nil
    }

    if let override {
      guard let descriptor = openIfSuitable(override) else {
        throw AssetResourceManagerError.cleanupReviewChanged
      }
      return descriptor
    }
    let homeTrash: URL?
    do {
      homeTrash = try fileManager.url(
        for: .trashDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
    } catch {
      homeTrash = nil
    }
    if let homeTrash, let descriptor = openIfSuitable(homeTrash) {
      return descriptor
    }
    // Foundation returns the user's usual Trash. For a different device,
    // locate an existing per-user Trash on the file descriptor's own volume.
    var volume = statfs()
    guard Darwin.fstatfs(file, &volume) == 0 else {
      throw AssetResourceManagerError.cleanupReviewChanged
    }
    let mountPath = withUnsafeBytes(of: &volume.f_mntonname) {
      String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
    }
    let volumeTrash = URL(fileURLWithPath: mountPath, isDirectory: true)
      .appendingPathComponent(".Trashes", isDirectory: true)
      .appendingPathComponent(String(geteuid()), isDirectory: true)
    guard mountPath.hasPrefix("/"), let descriptor = openIfSuitable(volumeTrash) else {
      throw AssetResourceManagerError.cleanupReviewChanged
    }
    return descriptor
  }
}
