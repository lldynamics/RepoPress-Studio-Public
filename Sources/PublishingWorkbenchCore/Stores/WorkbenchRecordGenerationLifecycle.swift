import Foundation
import PublishingCoreSupport
import os

extension WorkbenchPersistence {
  /// Called only inside the existing exclusive record lock. Incomplete or
  /// ambiguous records are retained, never inferred to be disposable by age.
  func recordDirectoriesForRecovery(markers: [URL]) throws -> [URL] {
    let root = recordStoreDirectoryURL
    guard try storagePathExists(root) else { return [] }
    var ids = Set<UUID>()
    var hasUnreadableMarker = markers.isEmpty
    for marker in markers {
      guard try marker.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
        throw WorkbenchPersistenceError.recoveryFilesUnavailable
      }
      do {
        let bytes = try BoundedFileReader.data(
          at: marker, maximumByteCount: WorkbenchFileReadLimits.maximumRecoverySnapshotByteCount)
        if let manifest = try recordManifest(from: bytes) {
          guard manifest.directoryName == root.lastPathComponent else {
            throw WorkbenchPersistenceError.recoveryFilesUnavailable
          }
          ids.insert(manifest.storeID)
        }
      } catch {
        hasUnreadableMarker = true
      }
    }
    // When neither marker can identify its generation, preserve possible
    // evidence for manual repair instead of exporting only the broken JSON.
    if ids.isEmpty && hasUnreadableMarker {
      for name in try FileManager.default.contentsOfDirectory(atPath: root.path) {
        if let id = UUID(uuidString: name), id.uuidString == name { ids.insert(id) }
      }
    }
    return try ids.compactMap { id in
      let directory = try checkedRecordDirectory(for: id)
      guard try storagePathExists(directory) else { return nil }
      guard try directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
        throw WorkbenchPersistenceError.recoveryFilesUnavailable
      }
      return directory
    }
  }

  /// Traverse one level at a time, refusing links, special files and unexpected
  /// nesting. Never ask FileManager to recursively follow a source directory.
  func copyRecoveryItem(_ source: URL, to destination: URL, depth: Int = 0) throws {
    let manager = FileManager.default
    guard depth <= 8, try storagePathExists(source) else {
      throw WorkbenchPersistenceError.recoveryFilesUnavailable
    }
    let attributes = try source.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey])
    if attributes.isRegularFile == true {
      try manager.copyItem(at: source, to: destination)
      guard try storagePathExists(destination) else {
        throw WorkbenchPersistenceError.recoveryFilesUnavailable
      }
    } else if attributes.isDirectory == true {
      try manager.createDirectory(at: destination, withIntermediateDirectories: false)
      for child in try manager.contentsOfDirectory(at: source, includingPropertiesForKeys: nil) {
        try copyRecoveryItem(
          child, to: destination.appendingPathComponent(child.lastPathComponent),
          depth: depth + 1)
      }
    } else {
      throw WorkbenchPersistenceError.recoveryFilesUnavailable
    }
  }

  func removeVerifiedRecordDirectory(_ directory: URL) {
    do {
      guard let id = UUID(uuidString: directory.lastPathComponent),
        try checkedRecordDirectory(for: id).standardizedFileURL == directory.standardizedFileURL,
        try storagePathExists(directory)
      else { return }
      try FileManager.default.removeItem(at: directory)
    } catch {
      Logger(subsystem: "RepoPress", category: "Persistence").warning(
        "Retained a record generation after incomplete cleanup.")
    }
  }

  func retireArchivedRecordDirectories(in archive: URL, installedSnapshot: Data) {
    do {
      // An injected recovery operation can provide a different archive. Only
      // the standard, verified local archive participates in reclamation.
      let parent = recoveryArchiveDirectoryURL.standardizedFileURL
      guard archive.deletingLastPathComponent().standardizedFileURL.path == parent.path,
        archive.lastPathComponent.hasPrefix("UnrecoverableWorkbench-"),
        try storagePathExists(parent), try storagePathExists(archive)
      else { return }
      for marker in [fileURL, lastKnownGoodURL] {
        let bytes = try BoundedFileReader.data(
          at: marker, maximumByteCount: WorkbenchFileReadLimits.maximumRecoverySnapshotByteCount)
        guard bytes == installedSnapshot else { return }
      }
      let store = archive.appendingPathComponent(recordStoreDirectoryURL.lastPathComponent)
      guard try storagePathExists(store) else { return }
      var ids = Set<UUID>()
      for marker in [fileURL, lastKnownGoodURL] {
        let archivedMarker = archive.appendingPathComponent(marker.lastPathComponent)
        guard try storagePathExists(archivedMarker) else { continue }
        let bytes = try BoundedFileReader.data(
          at: archivedMarker,
          maximumByteCount: WorkbenchFileReadLimits.maximumRecoverySnapshotByteCount)
        if let manifest = try recordManifest(from: bytes),
          manifest.directoryName == store.lastPathComponent
        {
          ids.insert(manifest.storeID)
        }
      }
      for id in ids {
        let original = try checkedRecordDirectory(for: id)
        let copy = store.appendingPathComponent(id.uuidString)
        guard try storagePathExists(original), try storagePathExists(copy),
          FileManager.default.contentsEqual(atPath: original.path, andPath: copy.path)
        else { continue }
        removeVerifiedRecordDirectory(original)
      }
    } catch {
      // Recovery already committed. Any uncertainty keeps the old generation.
      Logger(subsystem: "RepoPress", category: "Persistence").warning(
        "Retained a record generation because its recovery archive could not be verified.")
    }
  }
}
