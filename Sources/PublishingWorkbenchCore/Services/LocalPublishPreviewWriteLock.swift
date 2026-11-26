import Foundation
import os

struct LocalPublishRepositoryIdentity: Hashable, Sendable {
  let device: UInt64
  let inode: UInt64

  init(rootURL: URL, fileManager: FileManager) throws {
    let attributes = try fileManager.attributesOfItem(atPath: rootURL.path)
    guard attributes[.type] as? FileAttributeType == .typeDirectory,
      let device = attributes[.systemNumber] as? NSNumber,
      let inode = attributes[.systemFileNumber] as? NSNumber
    else {
      throw LocalPublishPreviewError.repositoryDirectoryMissing(rootURL.path)
    }
    self.device = device.uint64Value
    self.inode = inode.uint64Value
  }
}

private enum LocalPublishRepositoryLocks {
  private struct Entry: Sendable {
    let lock = NSLock()
    var users = 0
  }

  private static let entries = OSAllocatedUnfairLock(
    initialState: [LocalPublishRepositoryIdentity: Entry]()
  )

  static func withLock<Result>(
    for identity: LocalPublishRepositoryIdentity,
    _ operation: () throws -> Result
  ) rethrows -> Result {
    let lock = entries.withLock { entries in
      var entry = entries[identity] ?? Entry()
      entry.users += 1
      entries[identity] = entry
      return entry.lock
    }
    defer {
      entries.withLock { entries in
        if entries[identity]?.users == 1 {
          entries.removeValue(forKey: identity)
        } else {
          entries[identity]?.users -= 1
        }
      }
    }
    return try lock.withLock(operation)
  }
}

extension LocalPublishPreviewService {
  /// Coordinate synchronous and background writes within this process. A
  /// directory identity also unifies spellings through ancestor symlinks or
  /// case aliases without changing which root paths are allowed for writes.
  func withRepositoryWriteLock<Result>(
    at rootURL: URL,
    profile: SiteProfile? = nil,
    _ operation: () throws -> Result
  ) throws -> Result {
    let root = rootURL.standardizedFileURL
    let identity: LocalPublishRepositoryIdentity
    do {
      identity = try LocalPublishRepositoryIdentity(rootURL: root, fileManager: fileManager)
    } catch {
      if let profile { try validateRepositoryRoot(profile: profile, rootURL: root) }
      throw error
    }
    return try LocalPublishRepositoryLocks.withLock(for: identity) {
      if let profile { try validateRepositoryRoot(profile: profile, rootURL: root) }
      guard try LocalPublishRepositoryIdentity(rootURL: root, fileManager: fileManager) == identity
      else {
        throw LocalPublishPreviewError.unsafePath(root.path)
      }
      return try operation()
    }
  }
}
