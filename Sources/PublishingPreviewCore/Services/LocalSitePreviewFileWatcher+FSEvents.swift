#if canImport(CoreServices)
  import CoreServices
  import Darwin
  import Foundation

  extension LocalSitePreviewFileWatcher {
    static func isCoveredCreation(
      flags: UInt32, modified: TimeInterval, changed: TimeInterval, lastRefresh: TimeInterval
    ) -> Bool {
      let exceptional = UInt32(
        kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped
          | kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagEventIdsWrapped
          | kFSEventStreamEventFlagRootChanged | kFSEventStreamEventFlagItemRemoved
          | kFSEventStreamEventFlagItemRenamed)
      return flags & UInt32(kFSEventStreamEventFlagItemCreated) != 0
        && flags & exceptional == 0 && modified < lastRefresh && changed < lastRefresh
    }

    final class FSEventWatcherBox {
      weak var watcher: LocalSitePreviewFileWatcher?
      let rootPath: String
      let excludedDirectoryNames: Set<String>
      let generation: UInt64
      let startedAtTimestamp: TimeInterval

      init(
        watcher: LocalSitePreviewFileWatcher,
        rootPath: String,
        excludedDirectoryNames: Set<String>,
        generation: UInt64,
        startedAt: Date
      ) {
        self.watcher = watcher
        self.rootPath = rootPath
        self.excludedDirectoryNames = excludedDirectoryNames
        self.generation = generation
        // Allow same-second mtime comparisons cleanly on filesystems with coarse mtimes,
        // while rejecting pre-start kernel events flushed after stop()/start().
        self.startedAtTimestamp = startedAt.timeIntervalSince1970
      }

      func shouldNotify(for rawPath: String, flags: UInt32, after lastRefresh: TimeInterval) -> Bool
      {
        let standardized = URL(fileURLWithPath: rawPath).standardizedFileURL.path
        guard standardized == rootPath || standardized.hasPrefix(rootPath + "/") else {
          return false
        }
        if standardized != rootPath {
          let relative = String(standardized.dropFirst(rootPath.count + 1))
          let components = relative.split(separator: "/").map(String.init)
          guard !components.contains(where: { excludedDirectoryNames.contains($0) }) else {
            return false
          }
        }
        var probePath = standardized
        while true {
          var metadata = stat()
          if Darwin.lstat(probePath, &metadata) == 0 {
            if (metadata.st_mode & S_IFMT) == S_IFLNK {
              return false
            }
            let modifiedAt =
              TimeInterval(metadata.st_mtimespec.tv_sec)
              + TimeInterval(metadata.st_mtimespec.tv_nsec) / 1_000_000_000
            // Only coalesce a confirmed regular-file creation. A rename, a
            // missing path, or imprecise metadata cannot prove it was covered.
            if probePath == standardized, (metadata.st_mode & S_IFMT) == S_IFREG,
              metadata.st_ctimespec.tv_nsec != 0
            {
              let changedAt =
                TimeInterval(metadata.st_ctimespec.tv_sec)
                + TimeInterval(metadata.st_ctimespec.tv_nsec) / 1_000_000_000
              if LocalSitePreviewFileWatcher.isCoveredCreation(
                flags: flags, modified: modifiedAt, changed: changedAt, lastRefresh: lastRefresh)
              {
                return false
              }
            }
            return modifiedAt >= startedAtTimestamp
          }
          if probePath == rootPath {
            return false
          }
          let parent = (probePath as NSString).deletingLastPathComponent
          if parent.isEmpty || parent == probePath {
            return false
          }
          probePath = parent
        }
      }
    }
  }
#endif
