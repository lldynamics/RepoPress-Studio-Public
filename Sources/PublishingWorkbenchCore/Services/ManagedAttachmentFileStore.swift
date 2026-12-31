import Darwin
import Foundation
import PublishingDomainContracts

public enum ManagedAttachmentFileStoreError: LocalizedError, Equatable, Sendable {
  case sourceUnavailable(String)
  case storageFailed(path: String, reason: String)
  case discardFailed(path: String, reason: String)

  public var errorDescription: String? {
    switch self {
    case .sourceUnavailable(let path):
      return CoreL10n.format("媒体源文件缺失：%@", path)
    case .storageFailed(let path, let reason):
      return CoreL10n.format("媒体源文件无法安全读取：%@。%@", path, reason)
    case .discardFailed(let path, let reason):
      return CoreL10n.format("媒体临时文件清理失败：%@。%@", path, reason)
    }
  }
}

/// Owns durable copies of user-selected draft attachments.
///
/// A user-selected `NSOpenPanel` URL is not a durable ownership boundary and may
/// become unreadable after relaunch. New attachments are therefore copied into
/// the app-owned data root (or the legacy Application Support default) before
/// their paths are added to a draft. The existing
/// `DraftAttachment.sourceFilePath` field continues to store the resolved
/// absolute path, so snapshots created by older builds remain decodable.
public struct ManagedAttachmentFileStore: Sendable {
  public let rootDirectoryURL: URL
  private let imagePrivacySanitizer: ImagePrivacySanitizingService
  private let sanitizesSensitiveImageMetadata: Bool

  public init(
    rootDirectoryURL: URL? = nil,
    imagePrivacySanitizer: ImagePrivacySanitizingService = ImagePrivacySanitizingService(),
    sanitizesSensitiveImageMetadata: Bool = true
  ) {
    self.rootDirectoryURL = rootDirectoryURL ?? Self.defaultRootDirectoryURL()
    self.imagePrivacySanitizer = imagePrivacySanitizer
    self.sanitizesSensitiveImageMetadata = sanitizesSensitiveImageMetadata
  }

  public static func defaultRootDirectoryURL(
    fileManager: FileManager = .default
  ) -> URL {
    let supportURL =
      fileManager.urls(
        for: .applicationSupportDirectory,
        in: .userDomainMask
      ).first ?? fileManager.temporaryDirectory
    return
      supportURL
      .appendingPathComponent("PersonalSitePublisherMac", isDirectory: true)
      .appendingPathComponent("ManagedAttachments", isDirectory: true)
  }

  /// Copies one attachment through a same-directory staging file.
  ///
  /// `moveItem` publishes the completed staging file as a single directory
  /// entry update. A repeated request for the same attachment identifier is
  /// idempotent and returns the already-managed regular file.
  public func storeFile(
    at sourceURL: URL,
    attachmentID: UUID,
    allowsExistingFile: Bool = true
  ) throws -> URL {
    let fileManager = FileManager.default
    let standardizedSourceURL = sourceURL.standardizedFileURL
    guard fileManager.isReadableFile(atPath: standardizedSourceURL.path),
      let sourceValues = try? standardizedSourceURL.resourceValues(
        forKeys: [.isRegularFileKey, .isSymbolicLinkKey]
      ),
      sourceValues.isRegularFile == true,
      sourceValues.isSymbolicLink != true
    else {
      throw ManagedAttachmentFileStoreError.sourceUnavailable(
        standardizedSourceURL.path
      )
    }

    let attachmentDirectoryURL =
      rootDirectoryURL
      .appendingPathComponent(attachmentID.uuidString.lowercased(), isDirectory: true)
    let destinationURL = attachmentDirectoryURL.appendingPathComponent(
      safeFilename(for: standardizedSourceURL, attachmentID: attachmentID),
      isDirectory: false
    )

    var ownsAttachmentDirectory = false
    do {
      if !allowsExistingFile {
        try fileManager.createDirectory(
          at: rootDirectoryURL, withIntermediateDirectories: true)
      }
      try fileManager.createDirectory(
        at: attachmentDirectoryURL,
        withIntermediateDirectories: allowsExistingFile
      )
      ownsAttachmentDirectory = !allowsExistingFile
      if allowsExistingFile, isRegularFile(at: destinationURL, fileManager: fileManager) {
        return destinationURL
      }

      let stagingURL = attachmentDirectoryURL.appendingPathComponent(
        ".attachment-import-\(UUID().uuidString.lowercased()).stage",
        isDirectory: false
      )
      defer { try? fileManager.removeItem(at: stagingURL) }
      if sanitizesSensitiveImageMetadata {
        do {
          let inspection = try imagePrivacySanitizer.inspect(at: standardizedSourceURL)
          if inspection.requiresSanitization {
            _ = try imagePrivacySanitizer.sanitize(
              at: standardizedSourceURL,
              to: stagingURL
            )
          } else {
            try fileManager.copyItem(at: standardizedSourceURL, to: stagingURL)
          }
        } catch ImagePrivacySanitizingError.unsupportedImage(_),
          ImagePrivacySanitizingError.invalidImage(_)
        {
          // Non-raster attachments and legacy files with image-like extensions
          // retain the existing byte-for-byte import behavior. A valid image
          // that was inspected as sensitive must sanitize successfully.
          try fileManager.copyItem(at: standardizedSourceURL, to: stagingURL)
        }
      } else {
        try fileManager.copyItem(at: standardizedSourceURL, to: stagingURL)
      }
      try fileManager.moveItem(at: stagingURL, to: destinationURL)
      return destinationURL
    } catch {
      // Two callers can import the same attachment ID at the same time. The
      // first atomic move wins; the losing move reports “file exists”, which
      // is a successful idempotent result once the winner's regular file is
      // visible.
      if allowsExistingFile, isRegularFile(at: destinationURL, fileManager: fileManager) {
        return destinationURL
      }
      if allowsExistingFile || ownsAttachmentDirectory {
        try? removeDirectoryIfEmpty(attachmentDirectoryURL, fileManager: fileManager)
      }
      throw ManagedAttachmentFileStoreError.storageFailed(
        path: standardizedSourceURL.path,
        reason: error.localizedDescription
      )
    }
  }

  /// Removes only a file previously generated below this store's exact root.
  /// Used when an asynchronous import is cancelled before the draft can adopt
  /// the managed copy.
  public func discardStoredFile(at fileURL: URL) throws {
    guard rootDirectoryURL.isFileURL, fileURL.isFileURL else { return }
    let standardizedRootURL = rootDirectoryURL.standardizedFileURL
    let standardizedFileURL = fileURL.standardizedFileURL
    guard
      standardizedFileURL.deletingLastPathComponent()
        .deletingLastPathComponent().path == standardizedRootURL.path
    else {
      return
    }

    let folder = standardizedFileURL.deletingLastPathComponent().lastPathComponent
    let name = standardizedFileURL.lastPathComponent
    guard UUID(uuidString: folder)?.uuidString.lowercased() == folder.lowercased(),
      folder.utf8.count == 36,
      !name.isEmpty, name != ".", name != "..", !name.contains("\0"), !name.contains("/")
    else { return }
    let flags = O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW
    func failure() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    do {
      let root = Darwin.open(standardizedRootURL.path, flags)
      if root < 0 && errno == ENOENT { return }
      guard root >= 0 else { throw failure() }
      defer { Darwin.close(root) }
      let directory = Darwin.openat(root, folder, flags)
      if directory < 0 && errno == ENOENT { return }
      guard directory >= 0 else { throw failure() }
      defer { Darwin.close(directory) }
      var info = stat()
      if fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0 {
        guard info.st_mode & S_IFMT == S_IFREG else { throw POSIXError(.EINVAL) }
        if unlinkat(directory, name, 0) != 0 && errno != ENOENT { throw failure() }
      } else if errno != ENOENT {
        throw failure()
      }
      if unlinkat(root, folder, AT_REMOVEDIR) != 0 && errno != ENOTEMPTY && errno != ENOENT {
        throw failure()
      }
    } catch {
      throw ManagedAttachmentFileStoreError.discardFailed(
        path: standardizedFileURL.path,
        reason: error.localizedDescription
      )
    }
  }

  private func safeFilename(for sourceURL: URL, attachmentID: UUID) -> String {
    let filename = sourceURL.lastPathComponent
    guard !filename.isEmpty, filename != ".", filename != ".." else {
      return "attachment-\(attachmentID.uuidString.lowercased())"
    }
    return filename
  }

  private func isRegularFile(
    at url: URL,
    fileManager: FileManager
  ) -> Bool {
    guard fileManager.fileExists(atPath: url.path),
      let values = try? url.resourceValues(
        forKeys: [.isRegularFileKey, .isSymbolicLinkKey]
      )
    else {
      return false
    }
    return values.isRegularFile == true && values.isSymbolicLink != true
  }

  private func removeDirectoryIfEmpty(
    _ directoryURL: URL,
    fileManager: FileManager
  ) throws {
    guard fileManager.fileExists(atPath: directoryURL.path) else { return }
    let contents = try fileManager.contentsOfDirectory(atPath: directoryURL.path)
    guard contents.isEmpty else { return }
    try fileManager.removeItem(at: directoryURL)
  }
}
