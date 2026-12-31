import Foundation
import PublishingBackupCore

enum WorkspaceBackupInventoryResult: Sendable {
  case cancelled
  case missingFolder
  case success([WorkspaceBackupPreview], invalidCount: Int)
  case failure(String)
}

/// Only directory enumeration and inspection run here. The scheduler checks
/// the destination and generation before publishing a completed list.
enum WorkspaceBackupInventoryWorker {
  static func refresh(
    folderURL: URL,
    prefix: String,
    applicationVersion: String,
    fileManager: FileManager
  ) -> WorkspaceBackupInventoryResult {
    guard !Task.isCancelled else { return .cancelled }
    guard fileManager.fileExists(atPath: folderURL.path) else { return .missingFolder }
    guard !Task.isCancelled else { return .cancelled }
    do {
      let urls = try fileManager.contentsOfDirectory(
        at: folderURL,
        includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
        options: [.skipsHiddenFiles]
      ).filter { url in
        url.pathExtension.lowercased() == "psworkspacebackup"
          && url.lastPathComponent.hasPrefix(prefix)
      }
      // Read each date once. A selected disk may retain years of snapshots.
      var ordered: [(url: URL, modified: Date)] = []
      for url in urls {
        guard !Task.isCancelled else { return .cancelled }
        let date = try? url.resourceValues(forKeys: [.contentModificationDateKey])
          .contentModificationDate
        ordered.append((url, date ?? .distantPast))
      }
      ordered.sort { lhs, rhs in
        if lhs.modified != rhs.modified { return lhs.modified > rhs.modified }
        return lhs.url.lastPathComponent < rhs.url.lastPathComponent
      }
      let inventoryURLs = ordered.prefix(WorkspaceBackupScheduler.selectedDiskRecentInventoryLimit)
      var previews: [WorkspaceBackupPreview] = []
      var invalidCount = 0
      for (url, _) in inventoryURLs {
        guard !Task.isCancelled else { return .cancelled }
        do {
          var preview = try WorkspaceBackupService(fileManager: fileManager).inspectBackup(
            at: url, currentApplicationVersion: applicationVersion)
          // Enumeration can expand /var to /private/var. Keep the destination URL
          // used at creation so refreshing the list preserves selection and identity.
          preview.backupURL = folderURL.appendingPathComponent(
            url.lastPathComponent, isDirectory: true)
          previews.append(preview)
        } catch {
          invalidCount += 1
        }
      }
      return .success(sortedHistory(previews), invalidCount: invalidCount)
    } catch {
      return .failure(error.localizedDescription)
    }
  }

  static func sortedHistory(_ previews: [WorkspaceBackupPreview]) -> [WorkspaceBackupPreview] {
    let ordered = previews.sorted { lhs, rhs in
      if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
      return lhs.backupURL.lastPathComponent < rhs.backupURL.lastPathComponent
    }
    return Array(ordered.prefix(WorkspaceBackupScheduler.selectedDiskRecentInventoryLimit))
  }

  static func validateSelectedBackupVolume(
    _ folderURL: URL,
    expectedUUID: String?,
    fileManager: FileManager
  ) throws {
    let path = folderURL.standardizedFileURL.path
    guard path == "/Volumes" || path.hasPrefix("/Volumes/") else { return }
    guard path != "/Volumes" else {
      throw WorkspaceBackupError.selectedBackupVolumeUnavailable(path)
    }
    let firstComponent =
      path.dropFirst("/Volumes/".count).split(separator: "/").first.map(String.init) ?? ""
    let expectedMountPath = "/Volumes/\(firstComponent)"
    let mounted =
      fileManager.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: []) ?? []
    guard
      let mountedVolume = mounted.first(where: { volume in
        let mountPath = volume.standardizedFileURL.path
        return mountPath != "/" && mountPath == expectedMountPath
      })
    else {
      throw WorkspaceBackupError.selectedBackupVolumeUnavailable(path)
    }
    guard let expectedUUID else {
      throw WorkspaceBackupError.selectedBackupVolumeIdentityUnavailable(path)
    }
    guard let actualUUID = WorkspaceBackupScheduler.volumeUUID(for: mountedVolume),
      actualUUID == expectedUUID
    else {
      throw WorkspaceBackupError.selectedBackupVolumeChanged(path)
    }
  }

  static func requireSelectedDiskBackupSpace(
    estimatedBytes: Int64,
    at folderURL: URL,
    fileManager: FileManager
  ) throws {
    let attributes = try fileManager.attributesOfFileSystem(forPath: folderURL.path)
    let available = (attributes[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
    let volumeCapacity = (attributes[.systemSize] as? NSNumber)?.int64Value ?? 0
    let proportionalReserve = volumeCapacity > 0 ? volumeCapacity / 20 : 0
    let reserve = min(
      max(1 * 1_024 * 1_024 * 1_024, proportionalReserve),
      2 * 1_024 * 1_024 * 1_024
    )
    let required = estimatedBytes.addingReportingOverflow(reserve)
    guard !required.overflow else {
      throw WorkspaceBackupError.insufficientDiskSpace(
        requiredByteCount: Int64.max, availableByteCount: available
      )
    }
    guard available >= required.partialValue else {
      throw WorkspaceBackupError.insufficientDiskSpace(
        requiredByteCount: required.partialValue, availableByteCount: available
      )
    }
  }
}

enum WorkspaceBackupRetentionWorker {
  private static let automaticRetentionCount = 12
  private static let automaticRetentionAge: TimeInterval = 90 * 24 * 60 * 60
  private static let automaticRetentionTotalByteCount: Int64 = 4 * 1_024 * 1_024 * 1_024

  static func pruneAutomaticBackups(
    in folderURL: URL,
    prefix: String,
    keeping currentURL: URL,
    now: Date,
    fileManager: FileManager = .default
  ) -> [URL] {
    guard currentURL.lastPathComponent.hasPrefix(prefix),
      fileManager.fileExists(atPath: currentURL.path),
      currentURL.deletingLastPathComponent().standardizedFileURL.path
        == folderURL.standardizedFileURL.path,
      let urls = try? fileManager.contentsOfDirectory(
        at: folderURL,
        includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
        options: [.skipsHiddenFiles]
      )
    else { return [] }

    let candidates = urls.filter { url in
      url.pathExtension.lowercased() == "psworkspacebackup"
        && url.lastPathComponent.hasPrefix(prefix)
        && url.deletingLastPathComponent().standardizedFileURL.path
          == folderURL.standardizedFileURL.path
    }.sorted { lhs, rhs in
      if lhs.standardizedFileURL.path == currentURL.standardizedFileURL.path {
        return rhs.standardizedFileURL.path != currentURL.standardizedFileURL.path
      }
      if rhs.standardizedFileURL.path == currentURL.standardizedFileURL.path { return false }
      let leftDate =
        (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        ?? .distantPast
      let rightDate =
        (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        ?? .distantPast
      return leftDate > rightDate
    }

    let cutoff = now.addingTimeInterval(-automaticRetentionAge)
    let currentPath = currentURL.standardizedFileURL.path
    var keptCount = 0
    var keptByteCount: Int64 = 0
    var removedURLs: [URL] = []
    for url in candidates {
      let isCurrent = url.standardizedFileURL.path == currentPath
      let modifiedAt =
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        ?? .distantPast
      guard !Task.isCancelled else { return removedURLs }
      let byteCount = directoryByteCount(url, fileManager: fileManager)
      let exceedsCount = keptCount >= automaticRetentionCount
      let exceedsAge = modifiedAt < cutoff
      let totalAddition = keptByteCount.addingReportingOverflow(byteCount)
      let exceedsTotal =
        keptByteCount > 0
        && (totalAddition.overflow || totalAddition.partialValue > automaticRetentionTotalByteCount)
      if !isCurrent && (exceedsCount || exceedsAge || exceedsTotal) {
        guard !Task.isCancelled else { return removedURLs }
        // The scheduler owns only its explicit automatic-backup prefix. Keep
        // manual/user-named packages outside this bounded cleanup scope.
        do {
          try fileManager.removeItem(at: url)
          removedURLs.append(url)
        } catch {
          // A failed cleanup is left visible for the next maintenance pass.
        }
        continue
      }
      keptCount += 1
      let addition = keptByteCount.addingReportingOverflow(byteCount)
      keptByteCount = addition.overflow ? Int64.max : addition.partialValue
    }
    return removedURLs
  }

  private static func directoryByteCount(_ url: URL, fileManager: FileManager) -> Int64 {
    guard
      let enumerator = fileManager.enumerator(
        at: url,
        includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
        options: []
      )
    else { return 0 }
    var total: Int64 = 0
    for case let fileURL as URL in enumerator {
      guard !Task.isCancelled else { return total }
      guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
        values.isRegularFile == true
      else { continue }
      let size = Int64(values.fileSize ?? 0)
      let addition = total.addingReportingOverflow(size)
      total = addition.overflow ? Int64.max : addition.partialValue
    }
    return total
  }
}
