import Darwin
import Foundation
import PublishingBackupCore
import PublishingCoreSupport

/// Only an absent database in an empty (or absent) RSS directory can be
/// omitted from an exit rescue. Ordinary workspace backups remain strict.
enum ExitRecoveryRSSPolicy {
  static func categories(rssDatabaseURL: URL?) throws -> Set<WorkspaceBackupCategory> {
    var categories: Set<WorkspaceBackupCategory> = [
      .workbench, .knowledgeLibrary, .operationHistory,
    ]
    guard let url = rssDatabaseURL else { return categories }
    if let parent = try attributesIfPresent(url.deletingLastPathComponent()),
      parent.st_mode & S_IFMT != S_IFDIR
    {
      throw unavailable()
    }
    if try attributesIfPresent(url) != nil {
      categories.insert(.rssReader)
      return categories
    }
    var directory = url.deletingLastPathComponent()
    while try attributesIfPresent(directory) == nil {
      let parent = directory.deletingLastPathComponent()
      guard parent != directory else { throw unavailable() }
      directory = parent
    }
    guard let attributes = try attributesIfPresent(directory),
      attributes.st_mode & S_IFMT == S_IFDIR
    else { throw unavailable() }
    // Listing proves traversal/read access; an unreadable parent is not absence.
    let entries = try FileManager.default.contentsOfDirectory(atPath: directory.path)
    if directory == url.deletingLastPathComponent(), !entries.isEmpty {
      // Includes WAL/SHM/journal, legacy JSON, media, links and unknown residues.
      throw unavailable()
    }
    return categories
  }

  private static func attributesIfPresent(_ url: URL) throws -> stat? {
    var value = stat()
    if lstat(url.path, &value) == 0 {
      guard value.st_mode & S_IFMT != S_IFLNK else { throw unavailable() }
      return value
    }
    let code = errno
    guard code == ENOENT else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(code)) }
    return nil
  }

  private static func unavailable() -> ProjectSaveRecoveryError {
    .message(CoreL10n.text("RSS 来源状态不明或仍有残留文件，未省略 RSS。请保留原文件并检查来源后重试。"))
  }
}
